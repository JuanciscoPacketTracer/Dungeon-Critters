# frozen_string_literal: true

schema = ARGV.fetch(0, 'dungeon_critters_staging')
role = ARGV.fetch(1, 'dungeon_critters_staging_app')
abort 'Invalid schema or role name' unless [schema, role].all? { |name| name.match?(/\A[a-z][a-z0-9_]{0,62}\z/) }

puts <<~SQL
  BEGIN;
  DO $check$
  BEGIN
    IF (SELECT count(*) FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = '#{schema}' AND c.relkind = 'r'
          AND c.relname IN ('users', 'email_verifications', 'sessions', 'public_profiles',
                            'cloud_save_slots', 'save_versions', 'save_upload_idempotency',
                            'leaderboard_entries')) <> 8
       OR (SELECT count(*) FROM pg_catalog.pg_class c
           JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname = '#{schema}' AND c.relkind = 'r') <> 8 THEN
      RAISE EXCEPTION 'Staging schema does not contain exactly the expected tables';
    END IF;
  END
  $check$;
  CREATE ROLE #{role} LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
  ALTER ROLE #{role} SET search_path = #{schema}, pg_catalog;
  GRANT USAGE ON SCHEMA #{schema} TO #{role};
  DO $security$
  DECLARE table_name text;
  BEGIN
    FOR table_name IN
      SELECT c.relname FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = '#{schema}' AND c.relkind = 'r'
    LOOP
      EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON %I.%I TO %I', '#{schema}', table_name, '#{role}');
      EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY', '#{schema}', table_name);
      EXECUTE format('CREATE POLICY backend_access ON %I.%I FOR ALL TO %I USING (true) WITH CHECK (true)',
                     '#{schema}', table_name, '#{role}');
    END LOOP;
  END
  $security$;
  COMMIT;
SQL
