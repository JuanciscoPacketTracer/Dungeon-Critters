# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/controlled_transport'
require_relative '../../scripts/00001 Online/00000 AuthClient'

class Scene_Map
  attr_reader :updates

  def update
    @updates = (@updates || 0) + 1
  end
end

DungeonCritters::Online::GameAuthRuntime.install_scene_map_hook

class GameAuthRuntimeTest < Minitest::Test
  RESPONSE_HEADERS = { 'Content-Type' => 'application/json' }.freeze

  class MemoryTokenStore
    attr_reader :saved, :deleted

    def save(session)
      @saved = session
    end

    def delete
      @deleted = true
    end
  end

  def test_scene_map_update_pumps_game_auth_callbacks_without_waiting
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: JSON.generate(
        'access_token' => 'access-1',
        'refresh_token' => 'refresh-1',
        'expires_at' => 'now',
        'access_expires_at' => 'later',
        'refresh_expires_at' => 'much-later'
      )
    )
    callback_result = nil
    operation = DungeonCritters::Online::GameAuthRuntime.login(
      email: 'player@example.com',
      password: 'test-only-password'
    ) { |result| callback_result = result }

    assert operation.wait(2).success?
    assert_nil callback_result

    scene = Scene_Map.new
    scene.update

    assert_equal 1, scene.updates
    assert callback_result.success?
    assert_equal({ 'authenticated' => true }, callback_result.value)
    refute_includes callback_result.inspect, 'refresh-1'

    transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: '{"revoked":true}'
    )
    logout_result = nil
    logout = DungeonCritters::Online::GameAuthRuntime.logout { |result| logout_result = result }

    assert logout.wait(2).success?
    assert_nil logout_result
    scene.update

    assert logout_result.success?
    assert_equal({ 'logged_out' => true, 'remote_revoked' => true }, logout_result.value)
    refute DungeonCritters::Online::GameAuthRuntime.authenticated?
  end

  def test_clear_configuration_cancels_old_auth_while_update_is_safe
    old_auth = DungeonCritters::Online::GameAuth.new(
      transport: DungeonCritters::Online::ControlledTransport.new
    )
    replacement = DungeonCritters::Online::GameAuth.new(
      transport: DungeonCritters::Online::ControlledTransport.new
    )

    DungeonCritters::Online::GameAuthRuntime.configure(old_auth)
    assert DungeonCritters::Online::GameAuthRuntime.configured?
    DungeonCritters::Online::GameAuthRuntime.configure(replacement)
    refute DungeonCritters::Online::GameAuthRuntime.authenticated?
    DungeonCritters::Online::GameAuthRuntime.update

    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    refute DungeonCritters::Online::GameAuthRuntime.configured?
    assert_nil DungeonCritters::Online::GameAuthRuntime.update
  end

  def test_login_and_refresh_persist_rotated_session_and_logout_deletes_it
    store = MemoryTokenStore.new
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport, token_store: store)
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )

    assert auth.login(email: 'player@example.com', password: 'synthetic-password').wait(2).success?
    assert_equal 'refresh-1', store.saved.refresh_token

    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-2', refresh: 'refresh-2')
    )
    assert auth.refresh.wait(2).success?
    assert_equal 'refresh-2', store.saved.refresh_token

    transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"revoked":true}')
    assert auth.logout.wait(2).success?
    assert store.deleted
  end

  def test_protected_storage_failure_is_not_reported_as_success
    store = Object.new
    store.define_singleton_method(:save) do |_session|
      raise DungeonCritters::Online::ProtectedTokenStore::Error, 'synthetic write failure'
    end
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport, token_store: store)
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )

    result = auth.login(email: 'player@example.com', password: 'synthetic-password').wait(2)

    assert result.failed?
    assert_instance_of DungeonCritters::Online::AuthClient::PublicError, result.error
    assert_equal :protected_storage_error, result.error.code
    refute auth.authenticated?
  end

  def test_logout_without_network_removes_persisted_session
    store = MemoryTokenStore.new
    transport = DungeonCritters::Online::ControlledTransport.new
    now = Time.utc(2026, 11, 20, 20, 0, 0)
    auth = DungeonCritters::Online::GameAuth.new(
      transport: transport, token_store: store, clock: -> { now },
      backoff: [], sleeper: ->(_seconds) {}
    )
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    assert auth.login(email: 'player@example.test', password: 'synthetic-password').wait(2).success?
    transport.define_singleton_method(:request) do |**request|
      requests << request
      raise IOError, 'synthetic offline failure'
    end

    result = auth.logout.wait(2)

    assert result.failed?
    assert_equal :transient_error, result.error.code
    refute auth.authenticated?
    assert store.deleted
    assert_equal 2, transport.requests.length
    auth.define_singleton_method(:refresh) { raise 'logout must stop automatic refresh' }
    now += 3600
    auth.update
  end

  def test_logout_deletes_persisted_session_before_waiting_for_the_server
    store = MemoryTokenStore.new
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport, token_store: store)
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    assert auth.login(email: 'player@example.test', password: 'synthetic-password').wait(2).success?
    release = Queue.new
    transport.define_singleton_method(:request) do |**|
      release.pop
      DungeonCritters::Online::ControlledTransport::Response.new(200, RESPONSE_HEADERS, '{"revoked":true}')
    end

    operation = auth.logout
    assert store.deleted
    release << true
    assert operation.wait(2).success?
  ensure
    release << true if release
    operation&.wait(2)
  end

  def test_logout_cannot_leave_a_session_written_by_a_concurrent_login_completion
    saving = Queue.new
    release_save = Queue.new
    store = Object.new
    store.define_singleton_method(:save) do |session|
      saving << true
      release_save.pop
      @session = session
    end
    store.define_singleton_method(:delete) { @session = nil; true }
    store.define_singleton_method(:load) { @session }
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport, token_store: store)
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    login = auth.login(email: 'player@example.test', password: 'synthetic-password')
    Timeout.timeout(2) { saving.pop }
    transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"revoked":true}')
    logout = Thread.new { auth.logout.wait(2) }
    Timeout.timeout(2) do
      Thread.pass until !logout.alive? || logout.status == 'sleep'
    end
    release_save << true
    assert login.wait(2).success?
    assert logout.value.success?

    refute auth.authenticated?
    assert_nil store.load
  ensure
    release_save << true if release_save
    login&.wait(2)
    logout&.join(2)
  end

  def test_game_auth_restores_a_protected_session_and_schedules_refresh
    now = Time.utc(2026, 11, 20, 20, 0, 0)
    transport = DungeonCritters::Online::ControlledTransport.new
    store = MemoryTokenStore.new
    session = DungeonCritters::Online::AuthClient::Session.new(
      access_token: 'restored-access', refresh_token: 'restored-refresh',
      expires_at: (now + 60).iso8601, access_expires_at: (now + 60).iso8601,
      refresh_expires_at: (now + 86_400).iso8601
    ).freeze
    auth = DungeonCritters::Online::GameAuth.new(
      transport: transport, token_store: store,
      clock: -> { now }, refresh_lead: 5, restored_session: session
    )

    assert auth.authenticated?
    assert_equal({ 'Authorization' => 'Bearer restored-access' }, auth.authorization_headers)
    now += 56
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'refreshed-access', refresh: 'refreshed-refresh')
    )
    auth.update
    Timeout.timeout(2) do
      sleep(0.001) until auth.authorization_headers == { 'Authorization' => 'Bearer refreshed-access' }
    end
    assert_equal 'refreshed-refresh', store.saved.refresh_token
  end

  private

  def session_json(access:, refresh:)
    access_expiry = Time.utc(2026, 11, 20, 20, 1, 0)
    JSON.generate(
      'access_token' => access,
      'refresh_token' => refresh,
      'expires_at' => access_expiry.iso8601,
      'access_expires_at' => access_expiry.iso8601,
      'refresh_expires_at' => (access_expiry + 86_400).iso8601
    )
  end
end
