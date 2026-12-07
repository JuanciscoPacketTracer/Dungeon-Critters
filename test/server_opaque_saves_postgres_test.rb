# frozen_string_literal: true

require_relative 'test_helper'
require_relative '../server/lib/dungeon_critters_server'
require_relative '../server/opaque_save_api'
require 'open3'
require 'rbconfig'

if ENV.key?('TEST_DATABASE_URL')
  require 'pg'

  class ServerOpaqueSavesPostgresTest < Minitest::Test
    def setup
      database = URI.parse(ENV.fetch('TEST_DATABASE_URL'))
      unless %w[postgres postgresql].include?(database.scheme) &&
             %w[localhost 127.0.0.1 ::1].include?(database.host) &&
             database.path == '/dungeon_critters_test' && database.query.nil?
        raise ArgumentError, 'TEST_DATABASE_URL must target the local dungeon_critters_test database without query parameters'
      end

      @admin = PG.connect(database.to_s)
      schema = "opaque_save_test_#{SecureRandom.hex(12)}"
      @admin.exec("CREATE SCHEMA #{PG::Connection.quote_ident(schema)}")
      @schema = schema
      database.query = URI.encode_www_form(options: "-csearch_path=#{@schema}")
      @connection = PG.connect(database.to_s)
      %w[001_sessions.sql 002_opaque_saves_and_leaderboard.sql].each do |migration|
        @connection.exec(File.read(File.expand_path("../server/db/#{migration}", __dir__)))
      end
      @users = {}
      %w[one two unverified].each do |name|
        id = SecureRandom.uuid
        @users[name] = id
        @connection.exec_params(
          'INSERT INTO users (id, email, password_digest, verified_at) VALUES ($1, $2, $3, $4)',
          [id, "#{name}@example.invalid", 'synthetic-test-digest', name == 'unverified' ? nil : Time.now.utc]
        )
        @connection.exec_params(
          'INSERT INTO sessions (id, user_id, access_token_digest, refresh_token_digest, expires_at)
           VALUES ($1, $2, $3, $4, now() + interval \'1 hour\')',
          [SecureRandom.uuid, id, Digest::SHA256.hexdigest(name), Digest::SHA256.hexdigest("refresh-#{name}")]
        )
      end
      @database_url = database.to_s
      @repository = DungeonCritters::OpaqueSaves::PostgresRepository.new(database.to_s)
      @app = DungeonCritters::OpaqueSaves::App.new(repository: @repository)
    end

    def teardown
      @connection&.finish
      if @admin
        @admin.exec("DROP SCHEMA #{PG::Connection.quote_ident(@schema)} CASCADE") if @schema
        @admin.finish
      end
    end

    def test_binary_round_trip_and_concurrent_idempotent_replay
      body = upload_body(payload: "\x00\xFF\x80binary save\x00".b)
      responses = concurrently { upload(body) }

      responses.each { |status, _response| assert_equal 201, status }
      assert_equal responses.first.last, responses.last.last
      accepted = responses.first.last
      status, downloaded = request('GET', "/v1/saves/1/versions/#{accepted.fetch('version_id')}")
      assert_equal 200, status
      assert_equal body.fetch('payload_base64'), downloaded.fetch('payload_base64')
      assert_equal body.fetch('payload_sha256'), downloaded.fetch('payload_sha256')
      assert_equal 1, count('save_versions')
      assert_equal 1, count('save_upload_idempotency')

      changed = body.merge('client_score' => body.fetch('client_score').merge('medals' => 9))
      status, rejected = upload(changed)
      assert_equal 409, status
      assert_equal 'idempotency_key_reused', rejected.fetch('code')
      assert_equal 1, count('save_versions')
    end

    def test_isolated_staging_sql_creates_private_schema_and_refuses_existing_schema
      schema = "opaque_staging_test_#{SecureRandom.hex(12)}"
      sql, status = Open3.capture2(
        RbConfig.ruby, File.expand_path('../tools/prepare_isolated_staging_sql.rb', __dir__), schema
      )
      assert status.success?
      before = @admin.exec("SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'").first.fetch('count')
      @admin.exec(sql)
      created = true
      tables = @admin.exec_params(
        'SELECT count(*) FROM information_schema.tables WHERE table_schema = $1', [schema]
      ).first.fetch('count')
      assert_equal '8', tables
      public_privileges = @admin.exec_params(
        'SELECT count(*) FROM pg_namespace n, aclexplode(n.nspacl) acl WHERE n.nspname = $1 AND acl.grantee = 0',
        [schema]
      ).first.fetch('count')
      assert_equal '0', public_privileges
      assert_equal before, @admin.exec("SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'").first.fetch('count')
      assert_raises(PG::DuplicateSchema) { @admin.exec(sql) }
      @admin.exec('ROLLBACK')
      assert_equal '8', @admin.exec_params(
        'SELECT count(*) FROM information_schema.tables WHERE table_schema = $1', [schema]
      ).first.fetch('count')
    ensure
      if @admin && created
        @admin.exec('ROLLBACK') if @admin.transaction_status != PG::PQTRANS_IDLE
        @admin.exec("DROP SCHEMA #{PG::Connection.quote_ident(schema)} CASCADE")
      end
    end

    def test_isolated_backend_role_has_only_schema_access_and_rls_policies
      role = "opaque_role_test_#{SecureRandom.hex(12)}"
      sql, status = Open3.capture2(
        RbConfig.ruby, File.expand_path('../tools/prepare_isolated_role_sql.rb', __dir__), @schema, role
      )
      assert status.success?
      extra_table = "#{PG::Connection.quote_ident(@schema)}.unexpected_table"
      @admin.exec("CREATE TABLE #{extra_table} (id integer)")
      assert_raises(PG::RaiseException) { @admin.exec(sql) }
      @admin.exec('ROLLBACK')
      @admin.exec("DROP TABLE #{extra_table}")
      @admin.exec(sql)
      created = true
      table = "#{PG::Connection.quote_ident(@schema)}.users"
      assert_equal 't', @admin.exec_params('SELECT has_schema_privilege($1, $2, $3) AS allowed', [role, @schema, 'USAGE']).first.fetch('allowed')
      assert_equal 't', @admin.exec_params('SELECT has_table_privilege($1, $2, $3) AS allowed', [role, table, 'SELECT']).first.fetch('allowed')
      assert_equal 'f', @admin.exec_params('SELECT has_table_privilege($1, $2, $3) AS allowed', [role, table, 'TRUNCATE']).first.fetch('allowed')
      assert_equal '8', @admin.exec_params(
        'SELECT count(*) FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
         WHERE n.nspname=$1 AND c.relkind=$2 AND c.relrowsecurity', [@schema, 'r']
      ).first.fetch('count')
      @admin.exec("SET ROLE #{PG::Connection.quote_ident(role)}")
      assert_equal '3', @admin.exec("SELECT count(*) FROM #{table}").first.fetch('count')
      @admin.exec('RESET ROLE')
    ensure
      if @admin && created
        @admin.exec('RESET ROLE')
        @admin.exec("DROP OWNED BY #{PG::Connection.quote_ident(role)}")
        @admin.exec("DROP ROLE #{PG::Connection.quote_ident(role)}")
      end
    end

    def test_concurrent_divergent_uploads_preserve_one_head_and_one_conflict
      @repository.update_profile(@users.fetch('one'), 'PlayerOne', Time.now.utc)
      responses = concurrently { upload(upload_body) }
      assert_equal [201, 409], responses.map(&:first).sort
      accepted = responses.find { |status, _body| status == 201 }.last
      conflict = responses.find { |status, _body| status == 409 }.last
      assert_equal accepted.fetch('version_id'), conflict.fetch('current_version_id')
      assert_equal 'conflict', conflict.fetch('status')
      assert_equal accepted.fetch('version_id'), @repository.list_slots(@users.fetch('one')).first.fetch('current_version_id')
      assert_equal 2, count('save_versions')
      assert_equal accepted.fetch('version_id'), @connection.exec('SELECT best_version_id FROM leaderboard_entries').first.fetch('best_version_id')
      status, page = request('GET', '/v1/saves/1/versions', query: 'limit=1')
      assert_equal 200, status
      status, second = request(
        'GET', '/v1/saves/1/versions', query: URI.encode_www_form(limit: 1, before: page.fetch('next_cursor'))
      )
      assert_equal 200, status
      ids = (page.fetch('items') + second.fetch('items')).map { |version| version.fetch('version_id') }
      assert_equal [accepted.fetch('version_id'), conflict.fetch('version_id')].sort, ids.sort
      assert_nil second.fetch('next_cursor')
    end

    def test_history_and_download_are_account_scoped_and_require_verified_sessions
      _status, accepted = upload(upload_body)
      status, other_slots = request('GET', '/v1/saves', token: 'two')
      assert_equal 200, status
      assert_empty other_slots.fetch('items')
      status, other_history = request('GET', '/v1/saves/1/versions', token: 'two')
      assert_equal 200, status
      assert_empty other_history.fetch('items')
      status, _body = request('GET', "/v1/saves/1/versions/#{accepted.fetch('version_id')}", token: 'two')
      assert_equal 404, status
      status, _body = upload(upload_body, token: 'unverified')
      assert_equal 403, status
      assert_equal 1, count('save_versions')

      status, own = upload(upload_body, token: 'two')
      assert_equal 201, status
      refute_equal accepted.fetch('version_id'), own.fetch('version_id')
      assert_equal 2, count('cloud_save_slots')
    end

    def test_retention_preserves_conflicts_and_best_historical_score
      @repository.update_profile(@users.fetch('one'), 'PlayerOne', Time.now.utc)
      _status, first = upload(upload_body(medals: 9))
      status, conflict = upload(upload_body(medals: 100))
      assert_equal 409, status
      @connection.exec_params(
        'UPDATE save_versions SET accepted_at = now() - interval \'91 days\' WHERE id IN ($1, $2)',
        [first.fetch('version_id'), conflict.fetch('version_id')]
      )
      parent = first.fetch('version_id')
      11.times do
        status, accepted = upload(upload_body(parent: parent, medals: 1))
        assert_equal 201, status
        parent = accepted.fetch('version_id')
      end

      history = @repository.list_versions(@users.fetch('one'), 1, limit: 100, offset: 0)
      assert_equal 10, history.count { |version| version.fetch('status') == 'accepted' }
      assert_includes history.map { |version| version.fetch('version_id') }, conflict.fetch('version_id')
      refute_includes history.map { |version| version.fetch('version_id') }, first.fetch('version_id')
      assert_equal parent, @repository.list_slots(@users.fetch('one')).first.fetch('current_version_id')
      assert_equal 9, @repository.leaderboard(limit: 10, offset: 0).first.fetch('medals')
      assert_equal 11, count('save_upload_idempotency')
    end

    def test_leaderboard_pagination_and_own_row_do_not_expose_account_ids
      @repository.update_profile(@users.fetch('one'), 'PlayerOne', Time.now.utc)
      @repository.update_profile(@users.fetch('two'), 'PlayerTwo', Time.now.utc)
      upload(upload_body(medals: 3))
      upload(upload_body(medals: 5), token: 'two')

      status, page = request('GET', '/v1/leaderboard', query: 'limit=1')
      assert_equal 200, status
      assert_equal 'PlayerTwo', page.fetch('items').first.fetch('alias')
      refute page.fetch('items').first.fetch('is_self')
      status, second = request(
        'GET', '/v1/leaderboard', query: URI.encode_www_form(limit: 1, before: page.fetch('next_cursor'))
      )
      assert_equal 200, status
      entry = second.fetch('items').first
      assert_equal 'PlayerOne', entry.fetch('alias')
      assert_equal 2, entry.fetch('position')
      assert entry.fetch('is_self')
      refute_includes entry.keys, 'user_id'
      assert_nil second.fetch('next_cursor')
    end

    def test_equal_score_keeps_the_first_accepted_result
      @repository.update_profile(@users.fetch('one'), 'PlayerOne', Time.now.utc)
      _status, first = upload(upload_body)
      status, latest = upload(upload_body(parent: first.fetch('version_id')))
      assert_equal 201, status
      assert_equal latest.fetch('version_id'), @repository.list_slots(@users.fetch('one')).first.fetch('current_version_id')
      assert_equal first.fetch('version_id'), @connection.exec('SELECT best_version_id FROM leaderboard_entries').first.fetch('best_version_id')
    end

    def test_alias_uniqueness_and_cooldown_use_database_constraints
      @repository.update_profile(@users.fetch('one'), 'PlayerOne', Time.now.utc)
      assert_raises(DungeonCritters::OpaqueSaves::AliasUnavailableError) do
        @repository.update_profile(@users.fetch('two'), 'playerone', Time.now.utc)
      end
      assert_raises(DungeonCritters::OpaqueSaves::AliasCooldownError) do
        @repository.update_profile(@users.fetch('one'), 'NewAlias', Time.now.utc)
      end
      assert_equal 'PlayerOne', @repository.profile(@users.fetch('one')).fetch('public_alias')
    end

    def test_late_database_failure_rolls_back_slot_version_and_ranking
      @repository.update_profile(@users.fetch('one'), 'PlayerOne', Time.now.utc)
      @connection.exec(
        "ALTER TABLE save_upload_idempotency ADD CONSTRAINT forced_test_failure
         CHECK (upload_id <> 'forced-failure-upload')"
      )
      assert_raises(PG::CheckViolation) do
        upload(upload_body.merge('upload_id' => 'forced-failure-upload'))
      end
      %w[cloud_save_slots save_versions save_upload_idempotency leaderboard_entries].each do |table|
        assert_equal 0, count(table), "#{table} must roll back with the failed upload"
      end
    end

    def test_default_account_app_starts_with_the_postgres_schema
      previous_url = ENV['DATABASE_URL']
      ENV['DATABASE_URL'] = @database_url
      app = DungeonCritters::Server::App.new
      status, _headers, response = app.call(
        'REQUEST_METHOD' => 'GET',
        'PATH_INFO' => '/v1/sessions/current',
        'CONTENT_LENGTH' => '0',
        'HTTP_AUTHORIZATION' => 'Bearer one',
        'rack.input' => StringIO.new
      )
      assert_equal 200, status
      assert_equal @users.fetch('one'), JSON.parse(response.join).fetch('user_id')
    ensure
      previous_url ? ENV['DATABASE_URL'] = previous_url : ENV.delete('DATABASE_URL')
    end

    def test_account_sessions_reload_and_rotate_across_postgres_store_instances
      first_store = DungeonCritters::Server::PostgresStore.new(@database_url)
      second_store = DungeonCritters::Server::PostgresStore.new(@database_url)
      messages = []
      mailer = Object.new
      mailer.define_singleton_method(:send_verification) { |**message| messages << message }
      hasher = DungeonCritters::Server::PasswordHasher.new
      accounts = DungeonCritters::Server::AccountService.new(store: first_store, hasher: hasher, mailer: mailer)
      first_sessions = DungeonCritters::Server::SessionService.new(store: first_store, hasher: hasher)
      second_sessions = DungeonCritters::Server::SessionService.new(store: second_store, hasher: hasher)
      account = accounts.register(email: 'new-player@example.invalid', password: 'synthetic test password')
      accounts.verify_email(token: messages.first.fetch(:token))

      tokens = second_sessions.login(email: 'new-player@example.invalid', password: 'synthetic test password')
      assert_equal account.fetch('id'), first_sessions.current(access_token: tokens.fetch('access_token')).fetch('user_id')
      services = [first_sessions, second_sessions]
      responses = concurrently do |index|
        services.fetch(index).renew(refresh_token: tokens.fetch('refresh_token'))
      rescue DungeonCritters::Server::AuthenticationError
        :rejected
      end
      assert_equal 1, responses.count { |response| response == :rejected }
      renewed = responses.find { |response| response.is_a?(Hash) }
      refute_nil renewed
      second_sessions.revoke(token: renewed.fetch('access_token'), kind: :access)
      assert_raises(DungeonCritters::Server::AuthenticationError) do
        first_sessions.current(access_token: renewed.fetch('access_token'))
      end
      6.times do |index|
        services.fetch(index % 2).login(email: 'new-player@example.invalid', password: 'synthetic test password')
      end
      active = @connection.exec_params(
        'SELECT count(*) FROM sessions WHERE user_id = $1 AND revoked_at IS NULL',
        [account.fetch('id')]
      ).first.fetch('count').to_i
      assert_equal 5, active
    end

    private

    def upload_body(payload: "\x00DUNCR\xFFopaque save".b, parent: nil, medals: 5)
      {
        'upload_id' => SecureRandom.hex(16),
        'parent_version_id' => parent,
        'game_version' => 'test-build',
        'psdk_version' => '3.0.6',
        'compatibility_id' => 'postgres-test-build',
        'payload_base64' => Base64.strict_encode64(payload),
        'payload_sha256' => Digest::SHA256.hexdigest(payload),
        'client_score' => { 'medals' => medals, 'species_caught' => 12, 'play_time_seconds' => 3_600 }
      }
    end

    def upload(body, token: 'one')
      request('POST', '/v1/saves/1/versions', token: token, body: body)
    end

    def request(method, path, token: 'one', body: nil, query: '')
      payload = body ? JSON.generate(body) : ''
      status, _headers, response = @app.call(
        'REQUEST_METHOD' => method,
        'PATH_INFO' => path,
        'QUERY_STRING' => query,
        'CONTENT_LENGTH' => payload.bytesize.to_s,
        'HTTP_AUTHORIZATION' => token && "Bearer #{token}",
        'rack.input' => StringIO.new(payload)
      )
      [status, JSON.parse(response.join)]
    end

    def concurrently
      ready = Queue.new
      start = Queue.new
      workers = Array.new(2) do |index|
        Thread.new do
          ready << true
          start.pop
          yield index
        end
      end
      2.times { ready.pop }
      2.times { start << true }
      workers.map(&:value)
    ensure
      workers&.each(&:join)
    end

    def count(table)
      @connection.exec("SELECT count(*) FROM #{PG::Connection.quote_ident(table)}").first.fetch('count').to_i
    end
  end
end
