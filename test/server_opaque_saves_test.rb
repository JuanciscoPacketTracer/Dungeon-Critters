# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'stringio'
require_relative 'test_helper'
require_relative '../server/lib/dungeon_critters_server'
require_relative '../server/opaque_save_api'

class ServerOpaqueSavesTest < Minitest::Test
  COMPATIBLE_BUILD = { 'game_version' => '1.0.0', 'psdk_version' => '3.0.6', 'compatibility_id' => 'build-a' }.freeze

  def setup
    @repository = DungeonCritters::OpaqueSaves::InMemoryRepository.new
    @repository.add_token('access-token-player-one', user_id: 'player-one')
    @repository.add_token('access-token-player-two', user_id: 'player-two')
    @repository.add_token('unverified-token-player', user_id: 'unverified', verified: false)
    @app = DungeonCritters::OpaqueSaves::App.new(repository: @repository, compatible_build: COMPATIBLE_BUILD)
    @payload = "\x00DUNCR\xFFbinary save bytes\x00".b
    @upload_id = 'upload-id-player-one-0001'
  end

  def test_postgres_repository_uses_main_tls_connection_and_session_expiry
    connection = Object.new
    query = nil
    closed = false
    connection.define_singleton_method(:exec_params) do |sql, _params|
      query = sql
      [{ 'id' => 'player', 'verified' => 't' }]
    end
    connection.define_singleton_method(:finish) { closed = true }
    repository = DungeonCritters::OpaqueSaves::PostgresRepository.new(
      'postgresql://example.invalid/test', profile_service: Object.new
    )

    DungeonCritters::Server::PostgresTls.stub(:connect, connection) do
      assert_equal({ id: 'player', verified: true }, repository.authenticate('synthetic-token'))
    end
    assert_includes query, 'sessions.access_expires_at > now()'
    refute_includes query, 'sessions.expires_at'
    assert closed
  end

  def test_postgres_profile_adapter_uses_existing_profile_policy
    service = DungeonCritters::Server::ProfileService.new(store: DungeonCritters::Server::InMemoryStore.new)
    repository = DungeonCritters::OpaqueSaves::PostgresRepository.new(
      'postgresql://example.invalid/test', profile_service: service
    )

    assert_equal({ 'public_alias' => 'tester' }, repository.update_profile('player', 'Tester', Time.now.utc))
    assert_equal({ 'public_alias' => 'tester' }, repository.profile('player'))
    assert_raises(DungeonCritters::OpaqueSaves::AliasCooldownError) do
      repository.update_profile('player', 'Another', Time.now.utc)
    end
    assert_raises(DungeonCritters::OpaqueSaves::AliasUnavailableError) do
      repository.update_profile('other', 'tester', Time.now.utc)
    end
  end

  def test_health_is_public_and_returns_only_liveness
    response = request('GET', '/health')

    assert_equal 200, response.fetch(:status)
    assert_equal({ 'status' => 'ok' }, response_body(response))
    assert_equal 404, request('POST', '/health').fetch(:status)
  end

  def test_uploads_exact_opaque_bytes_and_replays_idempotently
    response = upload

    assert_equal 201, response.fetch(:status)
    body = response_body(response)
    assert_equal 'accepted', body.fetch('status')
    assert_equal body.fetch('version_id'), body.fetch('current_version_id')

    downloaded = request(
      'GET',
      "/v1/saves/1/versions/#{body.fetch('version_id')}",
      token: 'access-token-player-one'
    )
    assert_equal 200, downloaded.fetch(:status)
    assert_equal Base64.strict_encode64(@payload), response_body(downloaded).fetch('payload_base64')

    replay = upload
    assert_equal body, response_body(replay)
    assert_equal 201, replay.fetch(:status)
  end

  def test_incompatible_builds_are_rejected_without_creating_a_version
    %w[game_version psdk_version compatibility_id].each do |field|
      response = upload(build_override: { field => 'incompatible' })
      assert_equal 422, response.fetch(:status)
      assert_equal 'incompatible_build', response_body(response).fetch('code')
    end
    assert_empty @repository.list_slots('player-one')
  end

  def test_missing_compatibility_configuration_blocks_upload_but_not_public_ranking
    @app = DungeonCritters::OpaqueSaves::App.new(repository: @repository, compatible_build: nil)
    response = upload
    assert_equal 503, response.fetch(:status)
    assert_equal 'compatibility_unconfigured', response_body(response).fetch('code')
    assert_empty @repository.list_slots('player-one')
    assert_equal 200, request('GET', '/v1/leaderboard').fetch(:status)
  end

  def test_idempotent_replay_survives_a_build_change
    original = upload
    assert_equal 201, original.fetch(:status)
    @app = DungeonCritters::OpaqueSaves::App.new(
      repository: @repository, compatible_build: COMPATIBLE_BUILD.merge('compatibility_id' => 'new-build')
    )
    replay = upload
    assert_equal 201, replay.fetch(:status)
    assert_equal response_body(original), response_body(replay)
    changed = upload(payload: @payload + 'changed')
    assert_equal 409, changed.fetch(:status)
    assert_equal 'idempotency_key_reused', response_body(changed).fetch('code')
    assert_equal 422, upload(upload_id: 'a-new-upload-id-00000001').fetch(:status)
  end

  def test_rejects_reuse_of_upload_id_with_different_content
    upload
    changed = @payload + 'changed'

    response = upload(payload: changed)

    assert_equal 409, response.fetch(:status)
    assert_equal 'idempotency_key_reused', response_body(response).fetch('code')
  end

  def test_obsolete_parent_is_kept_as_conflict_and_does_not_change_ranking
    @repository.update_profile('player-one', 'Luna_7', Time.utc(2026, 12, 1))
    first = response_body(upload)
    second = response_body(upload(
      upload_id: 'upload-id-player-one-0002',
      parent_version_id: nil,
      score: { 'medals' => 100, 'species_caught' => 100_000, 'play_time_seconds' => 1 }
    ))

    assert_equal 'conflict', second.fetch('status')
    assert_equal first.fetch('version_id'), second.fetch('current_version_id')
    assert_equal 5, @repository.leaderboard(limit: 10, offset: 0).first.fetch('medals')
  end

  def test_only_accepted_versions_contribute_and_public_ranking_hides_account_ids
    @repository.update_profile('player-one', 'Luna_7', Time.utc(2026, 12, 1))
    upload
    response = request('GET', '/v1/leaderboard')

    assert_equal 200, response.fetch(:status)
    entry = response_body(response).fetch('items').first
    assert_equal(
      %w[accepted_at alias is_self medals play_time_seconds position species_caught],
      entry.keys.sort
    )
    assert_equal 'Luna_7', entry.fetch('alias')
    refute entry.fetch('is_self')
    refute_includes entry.keys, 'user_id'
  end

  def test_authenticated_leaderboard_marks_only_the_viewers_own_row
    @repository.update_profile('player-one', 'Luna_7', Time.utc(2026, 12, 1))
    @repository.update_profile('player-two', 'Nova_2', Time.utc(2026, 12, 1))
    upload
    upload(token: 'access-token-player-two', upload_id: 'upload-id-player-two-0001')

    response = request('GET', '/v1/leaderboard', token: 'access-token-player-one')

    assert_equal 200, response.fetch(:status)
    entries = response_body(response).fetch('items')
    own_entry = entries.find { |entry| entry.fetch('alias') == 'Luna_7' }
    other_entry = entries.find { |entry| entry.fetch('alias') == 'Nova_2' }
    assert own_entry.fetch('is_self')
    refute other_entry.fetch('is_self')
    entries.each { |entry| refute_includes entry.keys, 'user_id' }
  end

  def test_requires_verified_owner_for_cloud_saves
    response = upload(token: 'unverified-token-player')

    assert_equal 403, response.fetch(:status)
    assert_equal 'email_unverified', response_body(response).fetch('code')
    assert_equal 'application/problem+json', response.fetch(:headers).fetch('Content-Type')
    assert response_body(response).key?('request_id')
  end

  def test_unverified_sessions_cannot_access_profile_but_can_read_public_ranking
    %w[GET PATCH].each do |method|
      response = request(method, '/v1/me/profile', token: 'unverified-token-player',
                         body: method == 'PATCH' ? { 'public_alias' => 'Player_1' } : nil)
      assert_equal 403, response.fetch(:status)
      assert_equal 'email_unverified', response_body(response).fetch('code')
    end
    response = request('GET', '/v1/leaderboard', token: 'unverified-token-player')
    assert_equal 200, response.fetch(:status)
  end

  def test_prevents_cross_account_download
    accepted = response_body(upload)
    response = request(
      'GET',
      "/v1/saves/1/versions/#{accepted.fetch('version_id')}",
      token: 'access-token-player-two'
    )

    assert_equal 404, response.fetch(:status)
  end

  def test_rejects_invalid_base64_and_hash_mismatch
    invalid_base64 = upload(payload_base64: 'not base64?')
    mismatched_hash = upload(
      upload_id: 'upload-id-player-one-0002',
      payload_sha256: '0' * 64
    )

    assert_equal 400, invalid_base64.fetch(:status)
    assert_equal 400, mismatched_hash.fetch(:status)
  end

  def test_rejects_unknown_score_fields
    response = upload(score: {
      'medals' => 1,
      'species_caught' => 2,
      'play_time_seconds' => 3,
      'account_id' => 'forged'
    })

    assert_equal 400, response.fetch(:status)
  end

  def test_public_alias_is_unique_case_insensitively
    @repository.update_profile('player-one', 'Luna_7', Time.utc(2026, 12, 1))
    response = request(
      'PATCH',
      '/v1/me/profile',
      token: 'access-token-player-two',
      body: { 'public_alias' => 'luna_7' }
    )

    assert_equal 409, response.fetch(:status)
  end

  def test_released_alias_is_reserved_for_its_owner_for_ninety_days
    start = Time.utc(2026, 1, 1)
    @repository.update_profile('player-one', 'OldAlias', start)
    assert_raises(DungeonCritters::OpaqueSaves::AliasCooldownError) do
      @repository.update_profile('player-one', 'NewAlias', start + 30 * 86_400 - 1)
    end
    @repository.update_profile('player-one', 'NewAlias', start + 30 * 86_400)
    assert_raises(DungeonCritters::OpaqueSaves::AliasUnavailableError) do
      @repository.update_profile('player-two', 'oldalias', start + 120 * 86_400 - 1)
    end
    assert_equal 'oldalias', @repository.update_profile(
      'player-two', 'oldalias', start + 120 * 86_400
    ).fetch('public_alias')
  end

  def test_alias_owner_can_reclaim_a_released_alias_after_cooldown
    start = Time.utc(2026, 1, 1)
    @repository.update_profile('player-one', 'OldAlias', start)
    @repository.update_profile('player-one', 'NewAlias', start + 30 * 86_400)
    assert_equal 'OldAlias', @repository.update_profile(
      'player-one', 'OldAlias', start + 60 * 86_400
    ).fetch('public_alias')
  end

  def test_reserved_alias_is_reported_as_unavailable_by_profile_api
    start = Time.utc(2026, 1, 1)
    @repository.update_profile('player-one', 'OldAlias', start)
    @repository.update_profile('player-one', 'NewAlias', start + 30 * 86_400)
    @app = DungeonCritters::OpaqueSaves::App.new(
      repository: @repository, compatible_build: COMPATIBLE_BUILD, clock: -> { start + 31 * 86_400 }
    )
    response = request('PATCH', '/v1/me/profile', token: 'access-token-player-two', body: { 'public_alias' => 'OLDALIAS' })
    assert_equal 409, response.fetch(:status)
    assert_equal 'alias_unavailable', response_body(response).fetch('code')
  end

  def test_profile_identity_is_private_and_version_listing_returns_current_pointer
    profile = request('GET', '/v1/me/profile', token: 'access-token-player-one')
    assert_equal 'player-one', response_body(profile).fetch('user_id')

    accepted = response_body(upload)
    slots = request('GET', '/v1/saves', token: 'access-token-player-one')
    assert_equal accepted.fetch('version_id'), response_body(slots).fetch('items').first.fetch('current_version_id')
  end

  def test_retains_ten_recent_accepted_versions
    now = Time.utc(2026, 12, 1)
    @repository = DungeonCritters::OpaqueSaves::InMemoryRepository.new(clock: -> { now })
    @repository.add_token('access-token-player-one', user_id: 'player-one')
    @repository.add_token('access-token-player-two', user_id: 'player-two')
    @app = DungeonCritters::OpaqueSaves::App.new(repository: @repository, clock: -> { now }, compatible_build: COMPATIBLE_BUILD)
    parent = nil
    11.times do |index|
      result = response_body(upload(
        upload_id: "upload-id-player-one-#{index.to_s.rjust(4, '0')}",
        parent_version_id: parent
      ))
      assert_equal 'accepted', result.fetch('status')
      parent = result.fetch('version_id')
    end

    history = request('GET', '/v1/saves/1/versions', token: 'access-token-player-one')
    versions = response_body(history).fetch('items')
    assert_equal 10, versions.length
    assert_equal parent, response_body(request('GET', '/v1/saves', token: 'access-token-player-one'))
      .fetch('items').first.fetch('current_version_id')
  end

  def test_expired_accepted_versions_are_pruned_but_conflict_branches_remain
    now = Time.utc(2026, 1, 1)
    @repository = DungeonCritters::OpaqueSaves::InMemoryRepository.new(clock: -> { now })
    @repository.add_token('access-token-player-one', user_id: 'player-one')
    @app = DungeonCritters::OpaqueSaves::App.new(repository: @repository, clock: -> { now }, compatible_build: COMPATIBLE_BUILD)
    first = response_body(upload)

    now += 91 * 24 * 60 * 60
    conflict = response_body(upload(
      upload_id: 'upload-id-player-one-conflict',
      parent_version_id: nil
    ))
    latest = response_body(upload(
      upload_id: 'upload-id-player-one-latest',
      parent_version_id: first.fetch('version_id')
    ))

    assert_equal 'conflict', conflict.fetch('status')
    assert_equal 'accepted', latest.fetch('status')
    history = request('GET', '/v1/saves/1/versions', token: 'access-token-player-one')
    versions = response_body(history).fetch('items')
    assert_equal %w[accepted conflict], versions.map { |version| version.fetch('status') }.sort
    refute_includes versions.map { |version| version.fetch('version_id') }, first.fetch('version_id')
  end

  private

  def upload(
    token: 'access-token-player-one',
    payload: @payload,
    payload_base64: Base64.strict_encode64(payload),
    payload_sha256: Digest::SHA256.hexdigest(payload),
    upload_id: @upload_id,
    parent_version_id: nil,
    score: { 'medals' => 5, 'species_caught' => 12, 'play_time_seconds' => 3_600 },
    build_override: {}
  )
    request(
      'POST',
      '/v1/saves/1/versions',
      token: token,
      body: {
        'upload_id' => upload_id,
        'parent_version_id' => parent_version_id,
        'game_version' => '1.0.0',
        'psdk_version' => '3.0.6',
        'compatibility_id' => 'build-a',
        'payload_base64' => payload_base64,
        'payload_sha256' => payload_sha256,
        'client_score' => score
      }.merge(build_override)
    )
  end

  def request(method, path, token: nil, body: nil)
    payload = body && JSON.generate(body)
    status, headers, response = @app.call(
      'REQUEST_METHOD' => method,
      'PATH_INFO' => path,
      'QUERY_STRING' => '',
      'CONTENT_LENGTH' => payload ? payload.bytesize.to_s : '0',
      'HTTP_AUTHORIZATION' => token && "Bearer #{token}",
      'rack.input' => StringIO.new(payload.to_s)
    )
    { status: status, headers: headers, body: response.join }
  end

  def response_body(response)
    JSON.parse(response.fetch(:body))
  end
end
