# frozen_string_literal: true

require 'minitest/autorun'
require 'rack/mock'
require 'stringio'
require 'timeout'
require_relative '../server/lib/dungeon_critters_server'

class ServerAuthTest < Minitest::Test
  FakeHasher = Struct.new(:digests) do
    def digest(password)
      "digest:#{password}"
    end

    def verify(password, digest)
      digests << digest
      digest == "digest:#{password}"
    end

    def dummy_digest
      'digest:invalid login password'
    end
  end

  FakeMailer = Struct.new(:messages) do
    def send_verification(email:, token:)
      messages << { email: email, token: token }
    end

    def send_password_recovery(email:, token:)
      messages << { email: email, token: token, purpose: 'password_recovery' }
    end
  end

  def setup
    @store = DungeonCritters::Server::InMemoryStore.new
    @hasher = FakeHasher.new([])
    @mailer = FakeMailer.new([])
    @now = Time.utc(2026, 1, 1)
    @clock = -> { @now }
    @verification_tokens = DungeonCritters::Server::VerificationTokenCodec.new(
      secrets: { 'v1' => 'test-secret' }, current_version: 'v1'
    )
    @dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: @mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    @accounts = DungeonCritters::Server::AccountService.new(
      store: @store, hasher: @hasher, verification_tokens: @verification_tokens, clock: @clock
    )
    @sessions = DungeonCritters::Server::SessionService.new(store: @store, hasher: @hasher, clock: @clock)
  end

  def register_account(email:, password:)
    result = @accounts.register(email: email, password: password)
    @dispatcher.deliver_pending
    result
  end

  def test_unverified_account_has_a_restricted_session_until_verification
    register_account(email: 'Player@Example.com', password: 'a secure password')
    session = @sessions.login(email: 'player@example.com', password: 'a secure password')
    assert_equal false, session.fetch('email_verified')
    app = DungeonCritters::Server::App.new(account_service: @accounts, session_service: @sessions)
    request = Rack::MockRequest.new(app)
    headers = { 'HTTP_AUTHORIZATION' => "Bearer #{session.fetch('access_token')}" }

    profile = request.get('/v1/profile', headers)
    assert_equal 403, profile.status
    assert_equal 'email_verification_required', JSON.parse(profile.body).fetch('code')
    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.current(access_token: session.fetch('access_token'))
    end
    resend = request.post('/v1/accounts/resend-verification', headers)
    assert_equal 200, resend.status
    @dispatcher.deliver_pending
    @accounts.verify_email(token: @mailer.messages.last[:token])

    assert_equal 200, request.get('/v1/profile', headers).status
    refute_empty @sessions.current(access_token: session.fetch('access_token')).fetch('user_id')
    assert_equal true, @sessions.renew(refresh_token: session.fetch('refresh_token')).fetch('email_verified')
  end

  def test_unknown_account_verifies_against_dummy_digest
    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.login(email: 'missing@example.com', password: 'a secure password')
    end
    assert_includes @hasher.digests, @hasher.dummy_digest
  end

  def test_argon2_work_is_serialized_across_hasher_instances
    mutex = Mutex.new
    active = 0
    maximum = 0
    native_hash = lambda do
      mutex.synchronize do
        active += 1
        maximum = [maximum, active].max
      end
      sleep 0.01
      mutex.synchronize { active -= 1 }
      'synthetic-digest'
    end
    password_class = Class.new do
      define_singleton_method(:create) { |_password, **| native_hash.call }
      define_method(:initialize) { |_digest| }
      define_method(:is_password?) { |_password| native_hash.call; true }
    end
    implementation = Module.new
    implementation.const_set(:Password, password_class)
    hashers = Array.new(2) { DungeonCritters::Server::PasswordHasher.new(implementation) }
    start = Queue.new
    threads = Array.new(8) do |index|
      Thread.new do
        start.pop
        hasher = hashers[index % hashers.length]
        digest = hasher.digest('synthetic-password')
        hasher.verify('synthetic-password', digest)
      end
    end
    threads.length.times { start << true }
    Timeout.timeout(3) { threads.each(&:value) }

    assert_equal 1, maximum
  ensure
    threads&.each { |thread| thread.join(3) }
  end

  def test_verification_enables_login
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    refute_empty @sessions.login(email: 'player@example.com', password: 'a secure password')['refresh_token']
  end

  def test_verification_link_expires_after_thirty_minutes
    register_account(email: 'player@example.test', password: 'a secure password')
    @now += 30 * 60

    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @accounts.verify_email(token: @mailer.messages.first[:token])
    end
    assert_nil @store.users.values.first.verified_at
  end

  def test_recovery_request_is_indistinguishable_for_existing_and_missing_accounts
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    app = DungeonCritters::Server::App.new(account_service: @accounts, session_service: @sessions)

    existing = post_recovery(app, email: 'player@example.com', ip: '192.0.2.10')
    missing = post_recovery(app, email: 'missing@example.com', ip: '192.0.2.10')

    assert_equal 200, existing.status
    assert_equal existing.body, missing.body
    assert_equal({ 'recovery_requested' => true }, JSON.parse(existing.body))
    assert_equal 1, @store.outbox.values.count { |message| message.purpose == 'password_recovery' }
  end

  def test_recovery_rate_limits_are_three_per_account_and_back_off_exponentially
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    3.times do
      assert_equal({ 'recovery_requested' => true },
                   @accounts.request_password_recovery(email: 'player@example.com', ip_address: '192.0.2.10'))
    end

    @accounts.request_password_recovery(email: 'player@example.com', ip_address: '192.0.2.10')
    account_key = @verification_tokens.fingerprint('account:player@example.com')
    limit = @store.recovery_rate_limits.fetch(['account', account_key])
    assert_equal 3, limit.request_count
    assert_equal @now + 60, limit.blocked_until

    @accounts.request_password_recovery(email: 'player@example.com', ip_address: '192.0.2.10')
    assert_equal @now + 120, limit.blocked_until
    12.times do
      @accounts.request_password_recovery(email: 'player@example.com', ip_address: '192.0.2.10')
    end
    assert_equal @now + DungeonCritters::Server::RECOVERY_BACKOFF_MAX, limit.blocked_until
  end

  def test_recovery_ip_limit_is_twenty_per_hour
    20.times do |index|
      @accounts.request_password_recovery(
        email: "missing-#{index}@example.com", ip_address: '192.0.2.20'
      )
    end
    @accounts.request_password_recovery(email: 'missing-20@example.com', ip_address: '192.0.2.20')

    ip_key = @verification_tokens.fingerprint('ip:192.0.2.20')
    limit = @store.recovery_rate_limits.fetch(['ip', ip_key])
    assert_equal 20, limit.request_count
    assert_equal @now + 60, limit.blocked_until
  end

  def test_expired_recovery_window_allows_a_new_request
    3.times do
      @accounts.request_password_recovery(email: 'missing@example.com', ip_address: '192.0.2.30')
    end
    @now += DungeonCritters::Server::RECOVERY_RATE_LIMIT_WINDOW

    @accounts.request_password_recovery(email: 'missing@example.com', ip_address: '192.0.2.30')

    account_key = @verification_tokens.fingerprint('account:missing@example.com')
    limit = @store.recovery_rate_limits.fetch(['account', account_key])
    assert_equal 1, limit.request_count
    assert_nil limit.blocked_until
    assert_equal 0, limit.backoff_level
  end

  def test_duplicate_registration_has_uniform_response
    first = register_account(email: 'player@example.com', password: 'a secure password')
    second = @accounts.register(email: 'player@example.com', password: 'a secure password')

    assert_equal first, second
    assert_equal({ 'registration_received' => true }, first)
    assert_equal 1, @mailer.messages.length
  end

  def test_verification_token_rotation_keeps_old_outbox_tokens_regenerable
    old = DungeonCritters::Server::VerificationTokenCodec.new(
      secrets: { 'v1' => 'old-secret' }, current_version: 'v1'
    )
    rotated = DungeonCritters::Server::VerificationTokenCodec.new(
      secrets: { 'v1' => 'old-secret', 'v2' => 'new-secret' }, current_version: 'v2'
    )
    attributes = { user_id: 'user-1', nonce: 'nonce', expires_at: @now + 60 }

    assert_equal old.issue(**attributes), rotated.issue(**attributes, key_version: 'v1')
    refute_equal old.issue(**attributes), rotated.issue(**attributes, key_version: 'v2')
  end

  def test_recovery_rate_limit_fingerprints_survive_active_token_key_rotation
    old = DungeonCritters::Server::VerificationTokenCodec.new(
      secrets: { 'v1' => 'old-secret' }, current_version: 'v1'
    )
    rotated = DungeonCritters::Server::VerificationTokenCodec.new(
      secrets: { 'v1' => 'old-secret', 'v2' => 'new-secret' }, current_version: 'v2'
    )

    assert_equal old.fingerprint('account:player@example.com'),
                 rotated.fingerprint('account:player@example.com')
  end

  def test_verification_link_reaches_end_to_end_get_flow
    sent = []
    mailer = DungeonCritters::Server::ResendMailer.new(
      api_key: 'test-key', from: 'noreply@example.com', public_api_url: 'https://api.example.test',
      environment: 'test', client: ->(payload) { sent << payload }
    )
    accounts = DungeonCritters::Server::AccountService.new(
      store: @store, hasher: @hasher, verification_tokens: @verification_tokens, clock: @clock
    )
    sessions = DungeonCritters::Server::SessionService.new(store: @store, hasher: @hasher, clock: @clock)
    app = DungeonCritters::Server::App.new(account_service: accounts, session_service: sessions)
    rack_app = ->(env) { app.call(env) }

    accounts.register(email: 'player@example.com', password: 'a secure password')
    DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: mailer, verification_tokens: @verification_tokens, clock: @clock
    ).deliver_pending
    verification_url = URI.parse(sent.first[:html][/href="([^"]+)"/, 1])
    response = Rack::MockRequest.new(rack_app).get(verification_url.request_uri)

    assert_equal 200, response.status
    assert_equal 'text/html; charset=utf-8', response['Content-Type']
    assert_includes response.body, 'window.location.hash'
    token = URI.decode_www_form_component(verification_url.fragment.delete_prefix('token='))
    refute_includes response.body, token
    assert_equal 'no-store', response['Cache-Control']
    assert_nil @store.users.values.first.verified_at
    response = Rack::MockRequest.new(rack_app).post(
      '/v1/accounts/verify-email',
      'CONTENT_TYPE' => 'application/x-www-form-urlencoded',
      input: URI.encode_www_form('token' => token)
    )
    assert_equal 200, response.status
    assert_equal({ 'verified' => true }, JSON.parse(response.body))
    refute_empty sessions.login(email: 'player@example.com', password: 'a secure password')['access_token']
  end

  def test_password_recovery_link_reaches_end_to_end_reset_flow
    sent = []
    mailer = DungeonCritters::Server::ResendMailer.new(
      api_key: 'test-key', from: 'noreply@example.com', public_api_url: 'https://api.example.test',
      environment: 'test', client: ->(payload) { sent << payload }
    )
    app = DungeonCritters::Server::App.new(account_service: @accounts, session_service: @sessions)
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    @accounts.request_password_recovery(email: 'player@example.com', ip_address: '192.0.2.60')
    recovery_dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    recovery_dispatcher.deliver_pending
    recovery_url = URI.parse(sent.first[:html][/href="([^"]+)"/, 1])
    response = Rack::MockRequest.new(app).get(recovery_url.request_uri)

    assert_equal 200, response.status
    assert_equal 'text/html; charset=utf-8', response['Content-Type']
    assert_equal 'no-store', response['Cache-Control']
    assert_equal 'no-referrer', response['Referrer-Policy']
    assert_includes response.body, '/v1/accounts/password-recovery/complete'
    token = URI.decode_www_form_component(recovery_url.fragment.delete_prefix('token='))
    refute_includes response.body, token
    response = Rack::MockRequest.new(app).post(
      '/v1/accounts/password-recovery/complete',
      'CONTENT_TYPE' => 'application/x-www-form-urlencoded',
      input: URI.encode_www_form('token' => token, 'password' => 'a newer secure password')
    )

    assert_equal 200, response.status
    refute_empty JSON.parse(response.body).fetch('access_token')
  end

  def test_password_recovery_is_single_use_and_revokes_old_sessions
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    old_sessions = 2.times.map do
      @sessions.login(email: 'player@example.com', password: 'a secure password')
    end
    @accounts.request_password_recovery(email: 'player@example.com', ip_address: '192.0.2.40')
    @dispatcher.deliver_pending
    token = @mailer.messages.last.fetch(:token)

    replacement = @sessions.complete_password_recovery(token: token, password: 'a newer secure password')

    old_sessions.each do |session|
      assert_raises(DungeonCritters::Server::AuthenticationError) do
        @sessions.current(access_token: session.fetch('access_token'))
      end
    end
    assert_equal @store.users.keys.first, @sessions.current(access_token: replacement.fetch('access_token'))['user_id']
    assert_equal 1, @store.sessions.values.count { |session| session.revoked_at.nil? }
    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.complete_password_recovery(token: token, password: 'another secure password')
    end
    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.login(email: 'player@example.com', password: 'a secure password')
    end
    refute_empty @sessions.login(email: 'player@example.com', password: 'a newer secure password')['access_token']
  end

  def test_password_recovery_token_expires_after_thirty_minutes
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    @accounts.request_password_recovery(email: 'player@example.com', ip_address: '192.0.2.50')
    @dispatcher.deliver_pending
    token = @mailer.messages.last.fetch(:token)
    @now += DungeonCritters::Server::PASSWORD_RECOVERY_TTL + 1

    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.complete_password_recovery(token: token, password: 'a newer secure password')
    end
  end

  def test_only_five_sessions_remain_and_oldest_is_revoked
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    tokens = 6.times.map { @sessions.login(email: 'player@example.com', password: 'a secure password') }
    assert_equal 5, @store.sessions.values.count { |session| session.revoked_at.nil? }
    assert_raises(DungeonCritters::Server::AuthenticationError) { @sessions.renew(refresh_token: tokens.first['refresh_token']) }
  end

  def test_concurrent_in_memory_logins_keep_five_active_sessions
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    threads = 10.times.map do
      Thread.new { @sessions.login(email: 'player@example.com', password: 'a secure password') }
    end
    threads.each(&:value)
    assert_equal 5, @store.sessions.values.count { |session| session.revoked_at.nil? }
  end

  def test_refresh_rotates_and_revokes_old_token
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    old = @sessions.login(email: 'player@example.com', password: 'a secure password')
    renewed = @sessions.renew(refresh_token: old['refresh_token'])
    refute_equal old['refresh_token'], renewed['refresh_token']
    assert_raises(DungeonCritters::Server::AuthenticationError) { @sessions.renew(refresh_token: old['refresh_token']) }
  end

  def test_expired_access_token_cannot_be_used_but_refresh_token_remains_valid
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    tokens = @sessions.login(email: 'player@example.com', password: 'a secure password')
    @now += DungeonCritters::Server::ACCESS_TOKEN_TTL + 1

    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.current(access_token: tokens['access_token'])
    end
    refute_empty @sessions.renew(refresh_token: tokens['refresh_token'])['access_token']
  end

  def test_verification_token_is_single_use
    register_account(email: 'player@example.com', password: 'a secure password')
    token = @mailer.messages.first[:token]
    @accounts.verify_email(token: token)
    assert_raises(DungeonCritters::Server::AuthenticationError) { @accounts.verify_email(token: token) }
  end

  def test_access_token_can_read_and_revoke_current_session
    register_account(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    tokens = @sessions.login(email: 'player@example.com', password: 'a secure password')
    assert_equal @store.users.keys.first, @sessions.current(access_token: tokens['access_token'])['user_id']
    @sessions.revoke(token: tokens['access_token'], kind: :access)
    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.current(access_token: tokens['access_token'])
    end
  end

  def test_http_errors_are_versioned_and_do_not_echo_credentials
    app = DungeonCritters::Server::App.new(account_service: @accounts, session_service: @sessions)
    payload = JSON.generate('email' => 'player@example.com', 'password' => 'wrong secret')
    status, headers, body = app.call(
      'REQUEST_METHOD' => 'POST',
      'PATH_INFO' => '/v1/sessions',
      'CONTENT_LENGTH' => payload.bytesize.to_s,
      'rack.input' => StringIO.new(payload)
    )
    assert_equal 401, status
    assert_equal 'application/problem+json', headers['Content-Type']
    refute_includes body.join, 'wrong secret'
    refute_includes body.join, 'player@example.com'
    refute_empty headers['X-Request-Id']
  end

  def test_unexpected_store_error_returns_safe_internal_problem
    accounts = Object.new
    accounts.define_singleton_method(:register) { |**| raise 'password=secret' }
    sessions = Object.new
    app = DungeonCritters::Server::App.new(account_service: accounts, session_service: sessions)
    payload = JSON.generate('email' => 'player@example.com', 'password' => 'a secure password')

    _status, _headers, body = app.call(
      'REQUEST_METHOD' => 'POST',
      'PATH_INFO' => '/v1/accounts',
      'CONTENT_LENGTH' => payload.bytesize.to_s,
      'rack.input' => StringIO.new(payload)
    )

    assert_equal 500, _status
    assert_equal 'application/problem+json', _headers['Content-Type']
    problem = JSON.parse(body.join)
    assert_equal 'internal_error', problem['code']
    assert_equal _headers['X-Request-Id'], problem['request_id']
    refute_includes body.join, 'password=secret'
    refute_includes body.join, 'a secure password'
  end

  def test_resend_failure_does_not_change_uniform_registration_response
    failing_mailer = Class.new { def send_verification(**); raise 'RESEND_API_KEY=secret'; end }.new
    accounts = DungeonCritters::Server::AccountService.new(
      store: @store, hasher: @hasher, verification_tokens: @verification_tokens, clock: @clock
    )
    app = DungeonCritters::Server::App.new(account_service: accounts, session_service: @sessions)
    payload = JSON.generate('email' => 'player@example.com', 'password' => 'a secure password')

    _status, _headers, body = app.call(
      'REQUEST_METHOD' => 'POST',
      'PATH_INFO' => '/v1/accounts',
      'CONTENT_LENGTH' => payload.bytesize.to_s,
      'rack.input' => StringIO.new(payload)
    )

    assert_equal 200, _status
    assert_equal 'application/json', _headers['Content-Type']
    assert_equal({ 'registration_received' => true }, JSON.parse(body.join))
    refute_includes body.join, 'RESEND_API_KEY=secret'
    refute_includes body.join, 'a secure password'
    duplicate_status, _duplicate_headers, duplicate_body = app.call(
      'REQUEST_METHOD' => 'POST',
      'PATH_INFO' => '/v1/accounts',
      'CONTENT_LENGTH' => payload.bytesize.to_s,
      'rack.input' => StringIO.new(payload)
    )
    assert_equal 200, duplicate_status
    assert_equal body.join, duplicate_body.join
    message = @store.outbox.values.first
    refute_nil message
    assert_nil message.sent_at
    assert_nil message.claimed_at
    dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: failing_mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    assert_raises(RuntimeError) { dispatcher.deliver_pending }
  end

  def test_pending_message_can_be_retried_without_client_request
    attempts = 0
    mailer = Class.new do
      define_method(:send_verification) do |**|
        attempts += 1
        raise 'temporary failure' if attempts == 1
      end
    end.new
    dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    accounts = DungeonCritters::Server::AccountService.new(
      store: @store, hasher: @hasher, verification_tokens: @verification_tokens, clock: @clock
    )
    accounts.register(email: 'player@example.com', password: 'a secure password')
    assert_raises(RuntimeError) { dispatcher.deliver_pending }
    assert_nil @store.outbox.values.first.sent_at

    assert_equal 1, dispatcher.deliver_pending
    refute_nil @store.outbox.values.first.sent_at
    assert_equal 2, attempts
  end

  def test_dispatcher_reclaims_an_expired_outbox_lease
    sent = []
    mailer = Class.new do
      define_method(:send_verification) { |**value| sent << value }
    end.new
    dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    accounts = DungeonCritters::Server::AccountService.new(
      store: @store, hasher: @hasher, verification_tokens: @verification_tokens, clock: @clock
    )
    accounts.register(email: 'player@example.com', password: 'a secure password')
    message = @store.outbox.values.first
    message.claimed_at = @now

    @now += DungeonCritters::Server::OUTBOX_CLAIM_TTL + 1
    assert_equal 1, dispatcher.deliver_pending
    assert_equal 1, sent.length
    refute_nil message.sent_at
  end

  def test_mailer_call_happens_outside_store_lock
    lock_was_available = false
    mailer = Class.new do
      define_method(:send_verification) do |**|
        store.transaction { lock_was_available = true }
      end
    end.new
    dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    accounts = DungeonCritters::Server::AccountService.new(
      store: @store, hasher: @hasher, verification_tokens: @verification_tokens, clock: @clock
    )
    mailer.instance_variable_set(:@store, @store)
    mailer.define_singleton_method(:store) { @store }

    accounts.register(email: 'player@example.com', password: 'a secure password')
    Timeout.timeout(2) { dispatcher.deliver_pending }

    assert lock_was_available
  end

  def test_mailer_failure_preserves_account_and_pending_outbox
    failing_mailer = Class.new { def send_verification(**); raise 'transport failed'; end }.new
    accounts = DungeonCritters::Server::AccountService.new(
      store: @store, hasher: @hasher, verification_tokens: @verification_tokens, clock: @clock
    )
    dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: failing_mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    accounts.register(email: 'player@example.com', password: 'a secure password')
    assert_raises(RuntimeError) { dispatcher.deliver_pending }
    refute_empty @store.users
    refute_empty @store.verifications
    refute_empty @store.outbox
    assert_nil @store.outbox.values.first.sent_at
  end

  def test_outbox_persists_digest_and_metadata_but_not_raw_token
    @accounts.register(email: 'player@example.com', password: 'a secure password')
    message = @store.outbox.values.first

    refute message.to_h.key?(:token)
    assert_match(/\A[0-9a-f]{64}\z/, message.token_digest)
    refute_nil message.nonce
    refute_nil message.key_version
  end

  def test_sent_token_is_not_retained_in_outbox
    sent = []
    mailer = Class.new do
      define_method(:send_verification) { |**value| sent << value[:token] }
    end.new
    dispatcher = DungeonCritters::Server::OutboxDispatcher.new(
      store: @store, mailer: mailer, verification_tokens: @verification_tokens, clock: @clock
    )
    @accounts.register(email: 'player@example.com', password: 'a secure password')
    dispatcher.deliver_pending

    refute_empty sent
    refute_includes @store.outbox.values.map(&:inspect).join, sent.first
  end

  def post_recovery(app, email:, ip:)
    Rack::MockRequest.new(app).post(
      '/v1/accounts/password-recovery',
      'CONTENT_TYPE' => 'application/json',
      'REMOTE_ADDR' => ip,
      input: JSON.generate('email' => email)
    )
  end
end
