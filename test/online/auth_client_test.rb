# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/controlled_transport'
require_relative '../../scripts/00001 Online/00000 AuthClient'
require 'open3'
require 'rbconfig'
require 'tempfile'
require 'tmpdir'

class AuthClientTest < Minitest::Test
  RESPONSE_HEADERS = { 'Content-Type' => 'application/json' }.freeze

  def test_authentication_scripts_load_from_compiled_package_without_source_files
    directory = File.expand_path('../../scripts/00001 Online', __dir__)
    files = Dir[File.join(directory, '00000*.rb')].sort
    script = <<~RUBY
      ARGV.each do |path|
        binary = RubyVM::InstructionSequence.compile(
          File.read(path), "RMXP/\#{File.basename(path)}", '.'
        ).to_binary
        RubyVM::InstructionSequence.load_from_binary(binary).eval
      end
      abort 'token store missing' unless defined?(DungeonCritters::Online::ProtectedTokenStore)
      abort 'auth client missing' unless defined?(DungeonCritters::Online::AuthClient)
    RUBY

    Dir.mktmpdir do |empty_release|
      output, status = Open3.capture2e(
        { 'DUNGEON_CRITTERS_API_URL' => '', 'DUNGEON_CRITTERS_CA_FILE' => '' },
        RbConfig.ruby, '--disable-gems', '-e', script, *files, chdir: empty_release
      )
      assert status.success?, output
    end
  end

  def setup
    @transport = DungeonCritters::Online::ControlledTransport.new
    @client = DungeonCritters::Online::AuthClient.new(
      @transport, backoff: [], sleeper: ->(_seconds) {}
    )
  end

  def test_login_runs_in_background_and_keeps_tokens_in_memory
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: JSON.generate(
        'access_token' => 'access-1',
        'refresh_token' => 'refresh-1',
        'expires_at' => '2026-11-19T10:09:53Z',
        'access_expires_at' => '2026-11-19T10:09:53Z',
        'refresh_expires_at' => '2026-12-19T09:54:53Z'
      )
    )
    callback_thread = nil
    operation = @client.login(email: 'player@example.com', password: 'test-only-password') do |result|
      callback_thread = Thread.current
      assert result.success?
    end

    result = operation.wait(2)

    assert result.success?
    assert_equal :success, result.status
    refute_equal Thread.current, callback_thread
    assert @client.authenticated?
    assert_equal({ 'Authorization' => 'Bearer access-1' }, @client.authorization_headers)
    assert_equal(
      {
        method: :post,
        path: '/v1/sessions',
        headers: {
          'Accept' => 'application/json',
          'Content-Type' => 'application/json'
        },
        body: JSON.generate('email' => 'player@example.com', 'password' => 'test-only-password')
      },
      @transport.requests.first
    )
  end

  def test_registration_recovery_and_profile_use_the_account_api
    @transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: '{"registration_received":true}'
    )
    assert_equal({ 'registration_received' => true },
                 @client.register(email: 'player@example.com', password: 'test-only-password').wait(2).value)

    @transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: '{"recovery_requested":true}'
    )
    assert_equal({ 'recovery_requested' => true },
                 @client.request_password_recovery(email: 'player@example.com').wait(2).value)

    login_success(access: 'access-1', refresh: 'refresh-1')
    @transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"alias":"player"}')
    assert_equal({ 'alias' => 'player' }, @client.profile.wait(2).value)
    @transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"alias":"new-player"}')
    assert_equal({ 'alias' => 'new-player' },
                 @client.set_alias(public_alias: 'new-player').wait(2).value)

    requests = @transport.requests
    assert_equal %i[post post post get put], requests.map { |request| request[:method] }
    assert_equal ['/v1/accounts', '/v1/accounts/password-recovery', '/v1/sessions',
                  '/v1/profile', '/v1/profile'], requests.map { |request| request[:path] }
    assert_equal({ 'email' => 'player@example.com', 'password' => 'test-only-password' },
                 JSON.parse(requests[0][:body]))
    assert_equal({ 'email' => 'player@example.com' }, JSON.parse(requests[1][:body]))
    assert_equal({ 'Authorization' => 'Bearer access-1' }, requests[3][:headers].slice('Authorization'))
    assert_equal({ 'alias' => 'new-player' }, JSON.parse(requests[4][:body]))
  end

  def test_cloud_verification_requires_an_explicit_boolean_from_the_server
    [true, false, nil, 'true'].each do |verified|
      transport = DungeonCritters::Online::ControlledTransport.new
      client = DungeonCritters::Online::AuthClient.new(transport, backoff: [], sleeper: ->(_seconds) {})
      body = { 'access_token' => 'access', 'refresh_token' => 'refresh' }
      body['email_verified'] = verified unless verified.nil?
      transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: JSON.generate(body))

      result = client.login(email: 'player@example.invalid', password: 'synthetic').wait(2)
      assert_equal verified != 'true', result.success?
      assert_equal verified == true, client.email_verified?
    end
  end

  def test_wait_returns_without_blocking_past_timeout
    transport = DelayedTransport.new(blocked_path: '/v1/sessions')
    client = DungeonCritters::Online::AuthClient.new(transport)
    transport.enqueue(
      path: '/v1/sessions',
      status: 200,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )

    operation = client.login(email: 'player@example.com', password: 'test-only-password')
    transport.started.pop

    assert_nil operation.wait(0.01)

    transport.release
    assert operation.wait(2).success?
  end

  def test_game_auth_integrates_login_and_logout_without_blocking
    transport = DelayedTransport.new(blocked_path: '/v1/sessions')
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    transport.enqueue(
      path: '/v1/sessions',
      status: 200,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )

    login = auth.login(email: 'player@example.com', password: 'test-only-password')
    transport.started.pop

    assert_nil login.wait(0.01)

    transport.release
    assert login.wait(2).success?
    assert auth.authenticated?
    assert_equal({ 'Authorization' => 'Bearer access-1' }, auth.authorization_headers)

    transport.enqueue(path: '/v1/sessions/current', status: 200, body: '{"revoked":true}')
    assert auth.logout.wait(2).success?
    refute auth.authenticated?
    assert_empty auth.authorization_headers
  end

  def test_game_auth_exposes_refresh_and_revocation_retry_without_tokens
    auth = DungeonCritters::Online::GameAuth.new(
      transport: @transport, backoff: [], sleeper: ->(_seconds) {}
    )
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )

    login_result = auth.login(email: 'player@example.com', password: 'test-only-password').wait(2)
    assert_equal({ 'authenticated' => true }, login_result.value)
    refute_includes login_result.inspect, 'access-1'
    refute_includes login_result.inspect, 'refresh-1'

    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-2', refresh: 'refresh-2')
    )
    refresh_result = auth.refresh.wait(2)
    assert refresh_result.success?
    assert_equal({ 'authenticated' => true }, refresh_result.value)
    refute_includes refresh_result.inspect, 'access-2'
    refute_includes refresh_result.inspect, 'refresh-2'

    @transport.enqueue_response(status: 503, headers: {}, body: '{"refresh_token":"secret"}')
    assert auth.logout.wait(2).failed?
    @transport.enqueue_response(status: 503, headers: {}, body: '{"refresh_token":"secret"}')
    retry_result = auth.retry_pending_revocations.wait(2)

    assert retry_result.failed?
    assert_instance_of DungeonCritters::Online::AuthClient::PublicError, retry_result.error
    refute_includes retry_result.inspect, 'secret'
    refute_includes retry_result.inspect, 'refresh-2'
  end

  def test_invalid_refresh_reports_protected_token_deletion_failure
    token_store = Class.new do
      def save(_session)
        true
      end

      def delete
        raise DungeonCritters::Online::ProtectedTokenStore::Error, 'synthetic deletion failure'
      end
    end.new
    auth = DungeonCritters::Online::GameAuth.new(
      transport: @transport, token_store: token_store
    )
    @transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    assert auth.login(email: 'player@example.com', password: 'test-only-password').wait(2).success?

    @transport.enqueue_response(status: 401, headers: {}, body: '{"code":"invalid_session"}')
    result = auth.refresh.wait(2)

    assert result.failed?
    assert_equal :protected_storage_error, result.error.code
    assert auth.requires_login?
    assert_equal 'No se pudo eliminar la sesión protegida. Inicia el juego de nuevo.',
                 auth.status_message
  end

  def test_game_auth_delivers_callbacks_during_update
    auth = DungeonCritters::Online::GameAuth.new(transport: @transport)
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    callback_result = nil

    operation = auth.login(email: 'player@example.com', password: 'test-only-password') do |result|
      callback_result = result
    end

    assert operation.wait(2).success?
    assert_nil callback_result
    auth.update
    assert callback_result.success?
    assert_equal({ 'authenticated' => true }, callback_result.value)
    refute_includes callback_result.inspect, 'refresh-1'
  end

  def test_login_rejects_missing_empty_and_invalid_tokens
    callback_errors = []
    client = DungeonCritters::Online::AuthClient.new(
      @transport,
      backoff: [],
      sleeper: ->(_seconds) {},
      callback_error_handler: ->(error) { callback_errors << error }
    )

    [
      { 'refresh_token' => 'refresh-1' },
      { 'access_token' => '', 'refresh_token' => 'refresh-1' },
      { 'access_token' => 'access-1', 'refresh_token' => '   ' },
      { 'access_token' => 1, 'refresh_token' => 'refresh-1' },
      { 'access_token' => 'access-1', 'refresh_token' => [] }
    ].each do |body|
      @transport.enqueue_response(
        status: 200,
        headers: RESPONSE_HEADERS,
        body: JSON.generate(body)
      )

      result = client.login(email: 'player@example.com', password: 'test-only-password').wait(2)

      refute result.success?
      assert_instance_of DungeonCritters::Online::AuthClient::ContractError, result.error
      refute client.authenticated?
    end

    assert_empty callback_errors
  end

  def test_auth_client_callback_failure_is_reported_without_escaping_wait
    callback_errors = []
    client = DungeonCritters::Online::AuthClient.new(
      @transport,
      callback_error_handler: ->(error) { callback_errors << error }
    )
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )

    result = client.login(email: 'player@example.com', password: 'test-only-password') do
      raise 'synthetic callback failure'
    end.wait(2)

    assert result.success?
    assert_equal 1, callback_errors.length
    assert_equal 'RuntimeError', callback_errors.first.class.name
  end

  def test_callback_failure_is_reported_without_interrupting_update_callbacks
    callback_errors = []
    auth = DungeonCritters::Online::GameAuth.new(
      transport: @transport,
      callback_error_handler: ->(error) { callback_errors << error }
    )
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    @transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"revoked":true}')
    delivered = []

    login = auth.login(email: 'player@example.com', password: 'test-only-password') do
      raise 'synthetic callback failure'
    end
    logout = nil
    assert login.wait(2).success?
    logout = auth.logout do |result|
      delivered << result.value
    end

    assert logout.wait(2).success?
    auth.update

    assert_equal [{ 'logged_out' => true, 'remote_revoked' => true }], delivered
    assert_equal 1, callback_errors.length
    assert_equal 'RuntimeError', callback_errors.first.class.name
  end

  def test_refresh_rotates_the_in_memory_session
    login_success(access: 'access-1', refresh: 'refresh-1')
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: JSON.generate(
        'access_token' => 'access-2',
        'refresh_token' => 'refresh-2',
        'expires_at' => 'later',
        'access_expires_at' => 'later',
        'refresh_expires_at' => 'much-later'
      )
    )

    result = @client.refresh.wait(2)

    assert result.success?
    assert_equal :success, result.status
    assert_equal({ 'Authorization' => 'Bearer access-2' }, @client.authorization_headers)
    assert_equal 'refresh-1', JSON.parse(@transport.requests.last[:body]).fetch('refresh_token')
  end

  def test_logout_revokes_with_refresh_token_and_clears_state
    login_success(access: 'access-1', refresh: 'refresh-1')
    @transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"revoked":true}')

    result = @client.logout.wait(2)

    assert result.success?
    assert_equal({ 'logged_out' => true, 'remote_revoked' => true }, result.value)
    refute @client.authenticated?
    assert_empty @client.authorization_headers
    assert_equal :delete, @transport.requests.last[:method]
    assert_equal '/v1/sessions/current', @transport.requests.last[:path]
    assert_equal 'refresh-1', JSON.parse(@transport.requests.last[:body]).fetch('refresh_token')
  end

  def test_network_failure_is_reported_without_blocking_local_client
    @transport.enqueue_response(status: 503, headers: {}, body: 'unavailable')

    result = @client.login(email: 'player@example.com', password: 'test-only-password').wait(2)

    refute result.success?
    assert result.failed?
    assert_instance_of DungeonCritters::Online::AuthClient::ApiError, result.error
    refute @client.authenticated?
  end

  def test_transport_exception_is_reported_without_raising_to_the_game
    result = @client.login(email: 'player@example.com', password: 'test-only-password').wait(2)

    refute result.success?
    assert result.failed?
    assert_instance_of DungeonCritters::Online::ControlledTransport::UnexpectedRequest, result.error
    refute @client.authenticated?
  end

  def test_real_transport_requires_https
    assert_raises(ArgumentError) do
      DungeonCritters::Online::NetHttpTransport.new(
        base_url: 'http://api.example.test',
        ca_file: 'test-only-ca.pem'
      )
    end
  end

  def test_real_transport_rejects_empty_or_invalid_urls
    ca_file = Tempfile.new('auth-ca')
    ca_file.write('ca')
    ca_file.close

    ['', '   ', 'not a url', 'https://'].each do |base_url|
      assert_raises(ArgumentError) do
        DungeonCritters::Online::NetHttpTransport.new(
          base_url: base_url, ca_file: ca_file.path
        )
      end
    end
  ensure
    ca_file&.unlink
  end

  def test_real_transport_rejects_missing_empty_and_non_file_ca
    missing = File.join(Dir.tmpdir, "missing-ca-#{Process.pid}-#{object_id}")
    empty = Tempfile.new('empty-ca')
    empty.close
    directory = Dir.mktmpdir('ca-directory')

    [missing, empty.path, directory].each do |ca_file|
      assert_raises(ArgumentError) do
        DungeonCritters::Online::NetHttpTransport.new(
          base_url: 'https://api.example.test', ca_file: ca_file
        )
      end
    end
  ensure
    empty&.unlink
    Dir.rmdir(directory) if directory && Dir.exist?(directory)
  end

  def test_real_transport_accepts_a_valid_ca_pem
    ca_file = Tempfile.new('valid-ca')
    ca_file.write(valid_ca_certificate.to_pem)
    ca_file.close

    transport = DungeonCritters::Online::NetHttpTransport.new(
      base_url: 'https://api.example.test', ca_file: ca_file.path
    )

    assert_instance_of DungeonCritters::Online::NetHttpTransport, transport
  ensure
    ca_file&.unlink
  end

  def test_real_transport_rejects_a_malformed_ca_pem
    ca_file = Tempfile.new('malformed-ca')
    ca_file.write('-----BEGIN CERTIFICATE-----')
    ca_file.close

    assert_raises(ArgumentError) do
      DungeonCritters::Online::NetHttpTransport.new(
        base_url: 'https://api.example.test', ca_file: ca_file.path
      )
    end
  ensure
    ca_file&.unlink
  end

  def test_invalid_refresh_clears_the_session
    login_success(access: 'access-1', refresh: 'refresh-1')
    @transport.enqueue_response(status: 401, headers: {}, body: '{"code":"invalid_session"}')

    result = @client.refresh.wait(2)

    refute result.success?
    assert result.failed?
    assert_instance_of DungeonCritters::Online::AuthClient::SessionInvalidError, result.error
    refute @client.authenticated?
    assert_empty @client.authorization_headers
  end

  def test_late_refresh_response_cannot_restore_session_after_logout
    transport = DelayedTransport.new(blocked_path: '/v1/sessions/refresh')
    client = DungeonCritters::Online::AuthClient.new(transport)
    transport.enqueue(
      path: '/v1/sessions',
      status: 200,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    assert client.login(email: 'player@example.com', password: 'test-only-password').wait(2).success?

    transport.enqueue(
      path: '/v1/sessions/refresh',
      status: 200,
      body: session_json(access: 'access-2', refresh: 'refresh-2')
    )
    transport.enqueue(path: '/v1/sessions/current', status: 200, body: '{"revoked":true}')
    transport.enqueue(path: '/v1/sessions/current', status: 200, body: '{"revoked":true}')
    refresh = client.refresh
    transport.started.pop

    logout = client.logout
    assert logout.wait(2).success?
    refute client.authenticated?

    transport.release
    refresh_result = refresh.wait(2)
    assert refresh_result.cancelled?
    refute refresh_result.success?
    refute client.authenticated?
    assert_empty client.authorization_headers
    delete_bodies = transport.requests.select { |request| request[:path] == '/v1/sessions/current' }
                              .map { |request| JSON.parse(request[:body]).fetch('refresh_token') }
    assert_equal %w[refresh-1 refresh-2].sort, delete_bodies.sort
  end

  def test_logout_clears_the_session_even_when_network_fails
    login_success(access: 'access-1', refresh: 'refresh-1')
    @transport.enqueue_response(status: 503, headers: {}, body: 'unavailable')

    result = @client.logout.wait(2)

    refute result.success?
    assert result.failed?
    refute result.cancelled?
    refute @client.authenticated?
    assert_empty @client.authorization_headers
    assert_equal 1, @client.pending_revocations_count
    refute_includes result.inspect, 'refresh-1'

    @transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"revoked":true}')
    retry_result = @client.retry_pending_revocations.wait(2)

    assert retry_result.success?
    assert_equal(
      { 'attempted' => 1, 'revoked' => 1, 'already_revoked' => 0, 'pending' => 0 },
      retry_result.value
    )
    assert_equal 0, @client.pending_revocations_count
    refute @client.authenticated?
  end

  def test_late_login_response_is_cancelled_and_compensated
    transport = DelayedTransport.new(blocked_path: '/v1/sessions')
    client = DungeonCritters::Online::AuthClient.new(transport)
    transport.enqueue(
      path: '/v1/sessions',
      status: 200,
      body: session_json(access: 'access-1', refresh: 'refresh-1')
    )
    transport.enqueue(path: '/v1/sessions/current', status: 200, body: '{"revoked":true}')
    login = client.login(email: 'player@example.com', password: 'test-only-password')
    transport.started.pop

    logout_result = client.logout.wait(2)
    assert logout_result.success?
    assert_equal(
      { 'logged_out' => true, 'remote_revoked' => false, 'already_revoked' => 0 },
      logout_result.value
    )

    transport.release
    login_result = login.wait(2)
    assert login_result.cancelled?
    refute login_result.success?
    refute client.authenticated?
    assert_equal 'refresh-1', JSON.parse(transport.requests.last[:body]).fetch('refresh_token')
  end

  def test_cancelled_refresh_reports_cleanup_failure
    transport = DelayedTransport.new(blocked_path: '/v1/sessions/refresh')
    client = DungeonCritters::Online::AuthClient.new(transport)
    transport.enqueue(path: '/v1/sessions', status: 200, body: session_json(access: 'access-1', refresh: 'refresh-1'))
    assert client.login(email: 'player@example.com', password: 'test-only-password').wait(2).success?
    transport.enqueue(path: '/v1/sessions/refresh', status: 200, body: session_json(access: 'access-2', refresh: 'refresh-2'))
    transport.enqueue(path: '/v1/sessions/current', status: 503, body: 'offline')
    transport.enqueue(path: '/v1/sessions/current', status: 503, body: 'offline')
    refresh = client.refresh
    transport.started.pop
    logout_result = client.logout.wait(2)
    refute logout_result.success?
    assert logout_result.failed?

    transport.release
    result = refresh.wait(2)

    assert result.cancelled?
    assert_instance_of DungeonCritters::Online::AuthClient::ApiError, result.error
    refute client.authenticated?
    assert_equal 2, client.pending_revocations_count

    transport.enqueue(path: '/v1/sessions/current', status: 200, body: '{"revoked":true}')
    transport.enqueue(path: '/v1/sessions/current', status: 200, body: '{"revoked":true}')
    retry_result = client.retry_pending_revocations.wait(2)

    assert retry_result.success?
    assert_equal(
      { 'attempted' => 2, 'revoked' => 2, 'already_revoked' => 0, 'pending' => 0 },
      retry_result.value
    )
    assert_equal 0, client.pending_revocations_count
    refute client.authenticated?
  end

  def test_pending_retry_failure_keeps_only_an_unexposed_count
    login_success(access: 'access-1', refresh: 'refresh-1')
    @transport.enqueue_response(status: 503, headers: {}, body: 'offline')
    assert @client.logout.wait(2).failed?
    assert_equal 1, @client.pending_revocations_count

    @transport.enqueue_response(status: 503, headers: {}, body: 'offline')
    result = @client.retry_pending_revocations.wait(2)

    refute result.success?
    assert result.failed?
    assert_instance_of DungeonCritters::Online::AuthClient::PendingRevocationError, result.error
    assert_equal 1, result.error.remaining
    assert_equal 1, @client.pending_revocations_count
    refute_includes result.inspect, 'refresh-1'
  end

  def test_repeated_logout_treats_pending_401_as_already_revoked
    login_success(access: 'access-1', refresh: 'refresh-1')
    assert @client.logout.wait(2).failed?
    assert_equal({ 'pending' => 1, 'retrying' => false }, @client.pending_revocations_status)

    @transport.enqueue_response(status: 401, headers: {}, body: '{"code":"invalid_session"}')
    result = @client.logout.wait(2)

    assert result.success?
    assert_equal(
      { 'logged_out' => true, 'remote_revoked' => true, 'already_revoked' => 1 },
      result.value
    )
    assert_equal 0, @client.pending_revocations_count
  end

  def test_direct_401_is_not_queued_as_already_revoked
    login_success(access: 'access-1', refresh: 'refresh-1')
    @transport.enqueue_response(status: 401, headers: {}, body: '{"code":"invalid_session"}')

    result = @client.logout.wait(2)

    refute result.success?
    assert result.failed?
    assert_equal 0, @client.pending_revocations_count
  end

  def test_pending_retry_uses_bounded_backoff
    sleeps = []
    client = DungeonCritters::Online::AuthClient.new(
      @transport, backoff: [0.1, 0.2], sleeper: ->(seconds) { sleeps << seconds }
    )
    login_success_for(client, access: 'access-1', refresh: 'refresh-1')
    3.times { @transport.enqueue_response(status: 503, headers: {}, body: 'offline') }
    assert client.logout.wait(2).failed?

    result = client.retry_pending_revocations.wait(2)

    refute result.success?
    assert result.failed?
    assert_equal [0.1, 0.2], sleeps
    assert_equal 1, client.pending_revocations_count
    assert_equal 4, @transport.requests.count { |request| request[:path] == '/v1/sessions/current' }
  end

  def test_pending_counter_is_stable_while_a_retry_batch_is_running
    sleeper_started = Queue.new
    release_sleeper = Queue.new
    client = DungeonCritters::Online::AuthClient.new(
      @transport,
      backoff: [0.1],
      sleeper: lambda do |_seconds|
        sleeper_started << true
        release_sleeper.pop
      end
    )
    client.send(:enqueue_pending_revocation, 'pending-a')
    2.times { @transport.enqueue_response(status: 503, headers: {}, body: 'offline') }

    retry_operation = client.retry_pending_revocations
    sleeper_started.pop
    enqueue_thread = Thread.new { client.send(:enqueue_pending_revocation, 'pending-b') }

    assert_equal 1, client.pending_revocations_count

    release_sleeper << true
    retry_result = retry_operation.wait(2)
    enqueue_thread.join(2)

    refute retry_result.success?
    assert retry_result.failed?
    assert_equal 2, client.pending_revocations_count
    refute_includes retry_result.inspect, 'pending-a'
    refute_includes retry_result.inspect, 'pending-b'
  end

  private

  def valid_ca_certificate
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = OpenSSL::X509::Name.parse('/CN=Dungeon Critters Test CA')
    certificate.issuer = certificate.subject
    certificate.public_key = key.public_key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
    certificate.add_extension(
      OpenSSL::X509::ExtensionFactory.new.create_extension('basicConstraints', 'CA:TRUE', true)
    )
    certificate.sign(key, OpenSSL::Digest::SHA256.new)
    certificate
  end

  def session_json(access:, refresh:)
    JSON.generate(
      'access_token' => access,
      'refresh_token' => refresh,
      'expires_at' => 'now',
      'access_expires_at' => 'later',
      'refresh_expires_at' => 'much-later'
    )
  end

  def login_success(access:, refresh:)
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: JSON.generate(
        'access_token' => access,
        'refresh_token' => refresh,
        'expires_at' => 'now',
        'access_expires_at' => 'later',
        'refresh_expires_at' => 'much-later'
      )
    )
    assert @client.login(email: 'player@example.com', password: 'test-only-password').wait(2).success?
  end

  def login_success_for(client, access:, refresh:)
    @transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: session_json(access: access, refresh: refresh)
    )
    assert client.login(email: 'player@example.com', password: 'test-only-password').wait(2).success?
  end

  class DelayedTransport
    Response = Struct.new(:status, :headers, :body)

    attr_reader :requests, :started

    def initialize(blocked_path:)
      @blocked_path = blocked_path
      @responses = Hash.new { |hash, path| hash[path] = [] }
      @requests = []
      @started = Queue.new
      @release = Queue.new
    end

    def enqueue(path:, status:, body:)
      @responses[path] << Response.new(status, { 'Content-Type' => 'application/json' }, body)
    end

    def request(method:, path:, headers:, body:)
      @requests << { method: method, path: path, headers: headers, body: body }
      if path == @blocked_path
        @started << true
        @release.pop
      end
      @responses.fetch(path).shift || raise("unexpected request #{method} #{path}")
    end

    def release
      @release << true
    end
  end
end
