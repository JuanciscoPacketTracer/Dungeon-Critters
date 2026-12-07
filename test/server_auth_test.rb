# frozen_string_literal: true

require 'minitest/autorun'
require 'stringio'
require_relative '../server/lib/dungeon_critters_server'

class ServerAuthTest < Minitest::Test
  FakeHasher = Struct.new(:digests) do
    def digest(password)
      "digest:#{password}"
    end

    def verify(password, digest)
      digest == "digest:#{password}"
    end
  end

  FakeMailer = Struct.new(:messages) do
    def send_verification(email:, token:)
      messages << { email: email, token: token }
    end
  end

  def setup
    @store = DungeonCritters::Server::InMemoryStore.new
    @hasher = FakeHasher.new([])
    @mailer = FakeMailer.new([])
    @clock = -> { Time.utc(2026, 1, 1) }
    @accounts = DungeonCritters::Server::AccountService.new(store: @store, hasher: @hasher, mailer: @mailer, clock: @clock)
    @sessions = DungeonCritters::Server::SessionService.new(store: @store, hasher: @hasher, clock: @clock)
  end

  def test_unverified_account_cannot_login
    @accounts.register(email: 'Player@Example.com', password: 'a secure password')
    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.login(email: 'player@example.com', password: 'a secure password')
    end
  end

  def test_verification_enables_login
    @accounts.register(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    refute_empty @sessions.login(email: 'player@example.com', password: 'a secure password')['refresh_token']
  end

  def test_only_five_sessions_remain_and_oldest_is_revoked
    @accounts.register(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    tokens = 6.times.map { @sessions.login(email: 'player@example.com', password: 'a secure password') }
    assert_equal 5, @store.sessions.values.count { |session| session.revoked_at.nil? }
    assert_raises(DungeonCritters::Server::AuthenticationError) { @sessions.renew(refresh_token: tokens.first['refresh_token']) }
  end

  def test_refresh_rotates_and_revokes_old_token
    @accounts.register(email: 'player@example.com', password: 'a secure password')
    @accounts.verify_email(token: @mailer.messages.first[:token])
    old = @sessions.login(email: 'player@example.com', password: 'a secure password')
    renewed = @sessions.renew(refresh_token: old['refresh_token'])
    refute_equal old['refresh_token'], renewed['refresh_token']
    assert_raises(DungeonCritters::Server::AuthenticationError) { @sessions.renew(refresh_token: old['refresh_token']) }
  end

  def test_verification_token_is_single_use
    @accounts.register(email: 'player@example.com', password: 'a secure password')
    token = @mailer.messages.first[:token]
    @accounts.verify_email(token: token)
    assert_raises(DungeonCritters::Server::AuthenticationError) { @accounts.verify_email(token: token) }
  end

  def test_access_token_can_read_and_revoke_current_session
    @accounts.register(email: 'player@example.com', password: 'a secure password')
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

  def test_mailer_failure_rolls_back_account
    failing_mailer = Class.new { def send_verification(**); raise 'transport failed'; end }.new
    accounts = DungeonCritters::Server::AccountService.new(store: @store, hasher: @hasher, mailer: failing_mailer, clock: @clock)
    assert_raises(RuntimeError) { accounts.register(email: 'player@example.com', password: 'a secure password') }
    assert_empty @store.users
    assert_empty @store.verifications
  end

  def test_verification_link_opens_confirmation_then_post_verifies_once
    @accounts.register(email: 'player@example.com', password: 'a secure password')
    token = @mailer.messages.first.fetch(:token)
    app = DungeonCritters::Server::App.new(account_service: @accounts, session_service: @sessions)
    status, headers, body = app.call(
      'REQUEST_METHOD' => 'GET',
      'PATH_INFO' => '/v1/accounts/verify-email',
      'CONTENT_LENGTH' => '0',
      'rack.input' => StringIO.new
    )
    assert_equal 200, status
    assert_equal 'no-store', headers.fetch('Cache-Control')
    assert_includes body.join, "button.addEventListener('click'"
    assert_raises(DungeonCritters::Server::AuthenticationError) do
      @sessions.login(email: 'player@example.com', password: 'a secure password')
    end

    payload = JSON.generate('token' => token)
    env = {
      'REQUEST_METHOD' => 'POST',
      'PATH_INFO' => '/v1/accounts/verify-email',
      'CONTENT_LENGTH' => payload.bytesize.to_s
    }
    status, _headers, response = app.call(env.merge('rack.input' => StringIO.new(payload)))
    assert_equal 200, status
    assert_equal true, JSON.parse(response.join).fetch('verified')
    status, = app.call(env.merge('rack.input' => StringIO.new(payload)))
    assert_equal 401, status
    refute_empty @sessions.login(email: 'player@example.com', password: 'a secure password').fetch('access_token')
  end

  def test_verification_mail_places_token_in_fragment_not_query
    messages = []
    mailer = DungeonCritters::Server::ResendMailer.new(
      from: 'sender@example.invalid', client: ->(payload) { messages << payload }
    )
    mailer.send_verification(email: 'player@example.invalid', token: 'test-verification-token')

    assert_includes messages.first.fetch(:html), '/v1/accounts/verify-email#token=test-verification-token'
    refute_includes messages.first.fetch(:html), '?token='
  end
end
