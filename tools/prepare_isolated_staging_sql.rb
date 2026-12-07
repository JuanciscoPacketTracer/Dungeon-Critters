# frozen_string_literal: true

schema = ARGV.fetch(0, 'dungeon_critters_staging')
abort 'Invalid schema name' unless schema.match?(/\A[a-z][a-z0-9_]{0,62}\z/)

migrations = %w[001_sessions.sql 002_opaque_saves_and_leaderboard.sql].map do |name|
  File.read(File.expand_path("../server/db/#{name}", __dir__))
end

puts <<~SQL
  BEGIN;
  CREATE SCHEMA #{schema};
  REVOKE ALL ON SCHEMA #{schema} FROM PUBLIC;
  SET LOCAL search_path = #{schema}, pg_catalog;
SQL
puts migrations
puts <<~SQL
  REVOKE ALL ON ALL TABLES IN SCHEMA #{schema} FROM PUBLIC;
  DO $permissions$
  DECLARE role_name text;
  BEGIN
    FOR role_name IN
      SELECT rolname FROM pg_catalog.pg_roles
      WHERE rolname IN ('anon', 'authenticated', 'service_role')
    LOOP
      EXECUTE format('REVOKE ALL ON SCHEMA %I FROM %I', '#{schema}', role_name);
      EXECUTE format('REVOKE ALL ON ALL TABLES IN SCHEMA %I FROM %I', '#{schema}', role_name);
    END LOOP;
  END
  $permissions$;
  COMMIT;
SQL
