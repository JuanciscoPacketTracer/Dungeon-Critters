# frozen_string_literal: true

require_relative 'test_helper'
require 'base64'
require 'digest'
require 'json'
require 'rack/mock'
require 'securerandom'
require 'uri'
require_relative '../server/lib/dungeon_critters_server'
require_relative '../server/opaque_save_api'

class ServerOpaqueIntegrationPostgresTest < Minitest::Test
  def setup
    skip 'TEST_DATABASE_URL is not configured' unless ENV.key?('TEST_DATABASE_URL')

    require 'pg'
    database = URI.parse(ENV.fetch('TEST_DATABASE_URL'))
    unless %w[postgres postgresql].include?(database.scheme) &&
           %w[localhost 127.0.0.1 ::1].include?(database.host) &&
           database.path == '/dungeon_critters_test' && database.query.nil?
      raise ArgumentError, 'TEST_DATABASE_URL must target the isolated local dungeon_critters_test database'
    end

    @admin = PG.connect(database.to_s)
    @schema = "opaque_integration_#{SecureRandom.hex(12)}"
    @admin.exec("CREATE SCHEMA #{PG::Connection.quote_ident(@schema)}")
    database.query = URI.encode_www_form(options: "-csearch_path=#{@schema}")
    url = database.to_s
    @connection = PG.connect(url)
    %w[
      001_sessions.sql 002_outbox_retry_state.sql 003_password_recovery.sql
      20261119_34_cloud_save_versions.sql 20261120_25_public_profiles.sql 20261208_opaque_saves.sql
    ].each do |migration|
      @connection.exec(File.read(File.expand_path("../server/db/#{migration}", __dir__)))
    end

    @user = SecureRandom.uuid
    @connection.exec_params(
      'INSERT INTO users (id, email, password_digest, verified_at) VALUES ($1, $2, $3, now())',
      [@user, 'synthetic@example.invalid', 'synthetic-password-hash']
    )
    @connection.exec_params(
      "INSERT INTO sessions (id, user_id, access_token_digest, refresh_token_digest, access_expires_at, refresh_expires_at)
       VALUES ($1, $2, $3, $4, now() + interval '1 hour', now() + interval '1 day')",
      [SecureRandom.uuid, @user, Digest::SHA256.hexdigest('synthetic-access'),
       Digest::SHA256.hexdigest('synthetic-refresh')]
    )

    @store = DungeonCritters::Server::PostgresStore.new(url)
    profiles = DungeonCritters::Server::ProfileService.new(store: @store)
    repository = DungeonCritters::OpaqueSaves::PostgresRepository.new(url, profile_service: profiles)
    app = DungeonCritters::OpaqueSaves::App.new(
      repository: repository,
      compatible_build: { 'game_version' => 'test', 'psdk_version' => 'test', 'compatibility_id' => 'test' }
    )
    @request = Rack::MockRequest.new(app)
  end

  def teardown
    @store&.instance_variable_get(:@connection)&.finish
    @connection&.finish
    @admin&.exec("DROP SCHEMA #{PG::Connection.quote_ident(@schema)} CASCADE") if @schema
    @admin&.finish
  end

  def test_opaque_upload_preserves_archived_structured_version
    slot = SecureRandom.uuid
    legacy = SecureRandom.uuid
    legacy_payload = '{"trainer":"synthetic"}'
    @connection.exec_params(
      'INSERT INTO cloud_slots (id, user_id, local_slot_id) VALUES ($1, $2, $3)', [slot, @user, '1']
    )
    @connection.exec_params(
      "INSERT INTO save_versions
       (id, user_id, cloud_slot_id, upload_id, sequence, status, payload, payload_sha256, payload_length,
        codec_schema_version, game_version, psdk_version)
       VALUES ($1, $2, $3, $4, 1, 'accepted', $5, $6, $7, 1, 'old', 'old')",
      [legacy, @user, slot, 'legacy-synthetic-upload', legacy_payload,
       Digest::SHA256.hexdigest(legacy_payload), legacy_payload.bytesize]
    )

    profile = @request.patch('/v1/me/profile', auth.merge(
      'CONTENT_TYPE' => 'application/json', input: JSON.generate('public_alias' => 'Tester')
    ))
    assert_equal 200, profile.status
    assert_equal 'tester', JSON.parse(profile.body).fetch('public_alias')

    payload = "\x00DUNCR\xffsynthetic".b
    body = {
      'upload_id' => 'synthetic-upload-00000001', 'parent_version_id' => nil,
      'game_version' => 'test', 'psdk_version' => 'test', 'compatibility_id' => 'test',
      'payload_base64' => Base64.strict_encode64(payload), 'payload_sha256' => Digest::SHA256.hexdigest(payload),
      'client_score' => { 'medals' => 3, 'species_caught' => 4, 'play_time_seconds' => 60 }
    }
    upload = @request.post('/v1/saves/1/versions', auth.merge(
      'CONTENT_TYPE' => 'application/json', input: JSON.generate(body)
    ))
    assert_equal 201, upload.status
    version_id = JSON.parse(upload.body).fetch('version_id')
    replay = @request.post('/v1/saves/1/versions', auth.merge(
      'CONTENT_TYPE' => 'application/json', input: JSON.generate(body)
    ))
    assert_equal JSON.parse(upload.body), JSON.parse(replay.body)
    conflict = @request.post('/v1/saves/1/versions', auth.merge(
      'CONTENT_TYPE' => 'application/json', input: JSON.generate(body.merge('upload_id' => 'synthetic-upload-00000002'))
    ))
    assert_equal 409, conflict.status
    assert_equal version_id, JSON.parse(conflict.body).fetch('current_version_id')
    download = @request.get("/v1/saves/1/versions/#{version_id}", auth)
    assert_equal Base64.strict_encode64(payload), JSON.parse(download.body).fetch('payload_base64')

    other_user = SecureRandom.uuid
    @connection.exec_params(
      'INSERT INTO users (id, email, password_digest, verified_at) VALUES ($1, $2, $3, now())',
      [other_user, 'other-synthetic@example.invalid', 'synthetic-password-hash']
    )
    @connection.exec_params(
      "INSERT INTO sessions (id, user_id, access_token_digest, refresh_token_digest, access_expires_at, refresh_expires_at)
       VALUES ($1, $2, $3, $4, now() + interval '1 hour', now() + interval '1 day')",
      [SecureRandom.uuid, other_user, Digest::SHA256.hexdigest('other-access'),
       Digest::SHA256.hexdigest('other-refresh')]
    )
    other_auth = { 'HTTP_AUTHORIZATION' => 'Bearer other-access' }
    assert_empty JSON.parse(@request.get('/v1/saves', other_auth).body).fetch('items')
    assert_equal 404, @request.get("/v1/saves/1/versions/#{version_id}", other_auth).status
    @connection.exec_params(
      "UPDATE sessions SET access_expires_at = now() - interval '1 second' WHERE user_id = $1", [other_user]
    )
    assert_equal 401, @request.get('/v1/saves', other_auth).status

    assert_equal 'tester', JSON.parse(@request.get('/v1/leaderboard?limit=10').body).fetch('items').first.fetch('alias')
    row = @connection.exec_params('SELECT payload_sha256 FROM save_versions WHERE id = $1', [legacy]).first
    assert_equal Digest::SHA256.hexdigest(legacy_payload), row.fetch('payload_sha256')
    assert_equal '2', @connection.exec('SELECT count(*) FROM opaque_save_versions').first.fetch('count')
    begin
      @connection.exec('SET ROLE pg_read_all_data')
      assert_equal '0', @connection.exec('SELECT count(*) FROM opaque_save_versions').first.fetch('count')
    ensure
      @connection.exec('RESET ROLE')
    end
  end

  private

  def auth
    { 'HTTP_AUTHORIZATION' => 'Bearer synthetic-access' }
  end
end
