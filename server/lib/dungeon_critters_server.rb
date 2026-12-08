# frozen_string_literal: true

require 'digest'
require 'base64'
require 'json'
require 'openssl'
require 'securerandom'
require 'time'
require 'uri'
require_relative 'postgres_tls'

module DungeonCritters
  module Server
    OUTBOX_REQUIRED_ENV = %w[
      DATABASE_URL RESEND_API_KEY RESEND_FROM_EMAIL PUBLIC_API_URL
      VERIFICATION_TOKEN_SECRETS VERIFICATION_TOKEN_KEY_VERSION
    ].freeze

    def self.require_env!(name, env: ENV)
      value = env[name].to_s
      raise ConfigurationError, "#{name} is required" if value.empty?

      value
    end

    ACCESS_TOKEN_TTL = 15 * 60
    REFRESH_TOKEN_TTL = 30 * 24 * 60 * 60
    VERIFICATION_TTL = 30 * 60
    PASSWORD_RECOVERY_TTL = 30 * 60
    RECOVERY_RATE_LIMIT_WINDOW = 60 * 60
    RECOVERY_ACCOUNT_LIMIT = 3
    RECOVERY_IP_LIMIT = 20
    RECOVERY_BACKOFF_BASE = 60
    RECOVERY_BACKOFF_MAX = 24 * 60 * 60
    ALIAS_CHANGE_INTERVAL = 30 * 24 * 60 * 60
    ALIAS_RESERVATION_TTL = 90 * 24 * 60 * 60
    OUTBOX_CLAIM_TTL = 5 * 60
    MAX_SESSIONS = 5

    class ValidationError < StandardError; end
    class AuthenticationError < StandardError; end
    class EmailVerificationRequired < AuthenticationError; end
    class ConflictError < StandardError; end
    class AliasCooldownError < ConflictError; end
    class AliasUnavailableError < ConflictError; end
    class ConfigurationError < StandardError; end
    class OutboxPersistenceError < StandardError; end
    class OutboxLeaseLostError < StandardError; end
    class PayloadTooLargeError < StandardError; end
    MAX_BODY_BYTES = 64 * 1024

    User = Struct.new(:id, :email, :password_digest, :verified_at, :created_at, keyword_init: true)
    Session = Struct.new(:id, :user_id, :access_token_digest, :refresh_token_digest,
                         :access_expires_at, :refresh_expires_at, :revoked_at, :created_at, keyword_init: true)
    Verification = Struct.new(:user_id, :token_digest, :expires_at, :used_at, keyword_init: true)
    OutboxMessage = Struct.new(:id, :email, :user_id, :token_digest, :nonce, :expires_at, :key_version,
                               :purpose, :sent_at, :claimed_at, :claim_token, :attempts, :next_attempt_at,
                               :terminal_at, :created_at, keyword_init: true)
    PasswordRecovery = Struct.new(:user_id, :token_digest, :expires_at, :used_at, keyword_init: true)
    RecoveryRateLimit = Struct.new(:scope, :key_digest, :window_started_at, :request_count, :blocked_until,
                                   :backoff_level, keyword_init: true)
    PublicProfile = Struct.new(:user_id, :public_alias, :alias_normalized, :alias_changed_at, :created_at,
                               keyword_init: true)
    AliasReservation = Struct.new(:alias_normalized, :user_id, :released_at, keyword_init: true)

    module TokenCodec
      module_function

      def issue
        SecureRandom.urlsafe_base64(32)
      end

      def digest(token)
        Digest::SHA256.hexdigest(token.to_s)
      end

      def fingerprint(value, secret:)
        OpenSSL::HMAC.hexdigest('SHA256', secret, value.to_s)
      end
    end

    class VerificationTokenCodec
      def initialize(secrets:, current_version:)
        @secrets = secrets.transform_keys(&:to_s)
        @current_version = current_version.to_s
        raise ConfigurationError if @secrets.empty? || !@secrets.key?(@current_version)

        @fingerprint_secret = @secrets.min_by { |version, _secret| version }.last
      end

      def self.from_env(environment: ENV.fetch('RACK_ENV', 'development'))
        configured = ENV['VERIFICATION_TOKEN_SECRETS'].to_s
        if configured.empty?
          raise ConfigurationError if environment == 'production'

          return new(secrets: { 'development' => 'development-only-secret' }, current_version: 'development')
        end

        secrets = JSON.parse(configured)
        new(secrets: secrets, current_version: ENV.fetch('VERIFICATION_TOKEN_KEY_VERSION'))
      rescue JSON::ParserError, KeyError, TypeError
        raise ConfigurationError
      end

      def current_version
        @current_version
      end

      def issue(user_id:, nonce:, expires_at:, key_version: @current_version)
        secret = @secrets.fetch(key_version.to_s)
        payload = [key_version, user_id, nonce, expires_at.to_i].join('|')
        Base64.urlsafe_encode64(OpenSSL::HMAC.digest('SHA256', secret, payload), padding: false)
      rescue KeyError
        raise ConfigurationError
      end

      def fingerprint(value)
        TokenCodec.fingerprint(value, secret: @fingerprint_secret)
      end

      def issue_password_recovery(user_id:, nonce:, expires_at:, key_version: @current_version)
        secret = @secrets.fetch(key_version.to_s)
        payload = ['password_recovery', key_version, user_id, nonce, expires_at.to_i].join('|')
        Base64.urlsafe_encode64(OpenSSL::HMAC.digest('SHA256', secret, payload), padding: false)
      rescue KeyError
        raise ConfigurationError
      end
    end

    class PasswordHasher
      PARAMETERS = { m_cost: 19_456, t_cost: 2, parallelism: 1 }.freeze
      HASH_MUTEX = Mutex.new

      def initialize(implementation = nil)
        @implementation = implementation || load_argon2id
        @dummy_digest = HASH_MUTEX.synchronize do
          @implementation::Password.create('invalid login password', **PARAMETERS).to_s
        end
      end

      def digest(password)
        raise ValidationError, 'invalid password' unless password.is_a?(String) && password.length >= 12

        HASH_MUTEX.synchronize { @implementation::Password.create(password, **PARAMETERS).to_s }
      end

      def verify(password, digest)
        HASH_MUTEX.synchronize { @implementation::Password.new(digest).is_password?(password) }
      rescue StandardError
        false
      end

      def dummy_digest
        @dummy_digest
      end

      private

      def load_argon2id
        require 'argon2id'
        Argon2id
      rescue LoadError => e
        raise ConfigurationError, "argon2id is required: #{e.message}"
      end
    end

    class InMemoryStore
      attr_reader :users, :sessions, :verifications, :outbox, :profiles, :alias_reservations,
                  :password_recoveries, :recovery_rate_limits

      def initialize
        @users = {}
        @sessions = {}
        @verifications = {}
        @outbox = {}
        @profiles = {}
        @alias_reservations = {}
        @password_recoveries = {}
        @recovery_rate_limits = {}
        @mutex = Mutex.new
      end

      def transaction
        @mutex.synchronize do
          snapshot = Marshal.dump([@users, @sessions, @verifications, @outbox, @profiles, @alias_reservations,
                                   @password_recoveries, @recovery_rate_limits])
          yield self
        rescue StandardError
          @users, @sessions, @verifications, @outbox, @profiles, @alias_reservations,
            @password_recoveries, @recovery_rate_limits = Marshal.load(snapshot)
          raise
        end
      end

      def read
        @mutex.synchronize { yield self }
      end
    end

    class PostgresStore < InMemoryStore
      REQUIRED_SCHEMA_COLUMNS = {
        'users' => %w[id email password_digest verified_at created_at],
        'email_verifications' => %w[token_digest user_id expires_at used_at],
        'email_outbox' => %w[id email user_id token_digest nonce expires_at key_version sent_at claimed_at claim_token
                              purpose attempts next_attempt_at terminal_at created_at],
        'sessions' => %w[id user_id access_token_digest refresh_token_digest access_expires_at refresh_expires_at
                          revoked_at created_at],
        'public_profiles' => %w[user_id public_alias alias_normalized alias_changed_at created_at],
        'public_alias_reservations' => %w[alias_normalized user_id released_at],
        'password_recoveries' => %w[token_digest user_id expires_at used_at],
        'password_recovery_rate_limits' => %w[scope key_digest window_started_at request_count blocked_until
                                               backoff_level]
      }.freeze
      REQUIRED_OUTBOX_COLUMNS = %w[
        id email user_id token_digest nonce expires_at key_version sent_at claimed_at claim_token attempts
        purpose next_attempt_at terminal_at created_at
      ].freeze

      def self.validate_outbox_columns(columns)
        names = columns.map(&:to_s)
        if names.empty?
          raise ConfigurationError, 'email_outbox is missing; apply server/db/001_sessions.sql before starting'
        end
        if names.include?('token')
          raise ConfigurationError, 'email_outbox has legacy token column; do not start until the schema is migrated'
        end

        missing = REQUIRED_OUTBOX_COLUMNS - names
        return if missing.empty?

        raise ConfigurationError, "email_outbox schema is incomplete; missing: #{missing.join(', ')}"
      end

      def self.validate_schema(columns_by_table)
        names_by_table = columns_by_table.transform_values { |columns| columns.map(&:to_s) }
        missing_tables = REQUIRED_SCHEMA_COLUMNS.keys - names_by_table.keys
        unless missing_tables.empty?
          raise ConfigurationError,
                "database schema is missing tables: #{missing_tables.join(', ')}; apply " \
                'server/db/001_sessions.sql, server/db/002_outbox_retry_state.sql, ' \
                'server/db/003_password_recovery.sql, server/db/20261119_34_cloud_save_versions.sql, then ' \
                'server/db/20261120_25_public_profiles.sql'
        end
        if names_by_table['email_outbox'].include?('token')
          raise ConfigurationError, 'email_outbox has legacy token column; do not start until the schema is migrated'
        end

        missing_columns = REQUIRED_SCHEMA_COLUMNS.each_with_object([]) do |(table, required), missing|
          absent = required - names_by_table.fetch(table)
          missing << "#{table}.#{absent.join(',')}" unless absent.empty?
        end
        return if missing_columns.empty?

        raise ConfigurationError, "database schema is incomplete; missing: #{missing_columns.join('; ')}"
      end

      def initialize(url)
        @connection = PostgresTls.connect(url)
        super()
        validate_outbox_schema
        load_rows
      rescue LoadError => e
        raise ConfigurationError, "pg is required: #{e.message}"
      rescue PostgresTls::ConfigurationError => e
        raise ConfigurationError, e.message
      end

      def transaction
        @mutex.synchronize do
          @connection.transaction do
            @connection.exec('SELECT pg_advisory_xact_lock(23)')
            load_rows
            snapshot = Marshal.dump([@users, @sessions, @verifications, @outbox, @profiles,
                                     @alias_reservations, @password_recoveries, @recovery_rate_limits,
                                     @loaded_alias_reservation_keys, @loaded_password_recovery_keys,
                                     @loaded_recovery_rate_limit_keys])
            begin
              result = yield self
              persist
              result
            rescue StandardError
              @users, @sessions, @verifications, @outbox, @profiles, @alias_reservations,
                @password_recoveries, @recovery_rate_limits,
                @loaded_alias_reservation_keys, @loaded_password_recovery_keys,
                @loaded_recovery_rate_limit_keys = Marshal.load(snapshot)
              raise
            end
          end
        end
      end

      def read
        @mutex.synchronize do
          @connection.transaction do
            # Reads acquire the same lock as writes before load_rows, so its
            # multiple SELECTs cannot straddle another connection's commit.
            @connection.exec('SELECT pg_advisory_xact_lock(23)')
            load_rows
            yield self
          end
        end
      end

      private

      def validate_outbox_schema
        rows = @connection.exec(
          "SELECT table_name, column_name FROM information_schema.columns " \
          "WHERE table_schema = current_schema() AND table_name IN " \
          "('users', 'email_verifications', 'email_outbox', 'sessions', " \
          "'public_profiles', 'public_alias_reservations', 'password_recoveries', " \
          "'password_recovery_rate_limits')"
        )
        columns_by_table = rows.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |row, columns|
          columns[row['table_name']] << row['column_name']
        end
        self.class.validate_schema(columns_by_table)
      end

      def load_rows
        @users.clear
        @sessions.clear
        @verifications.clear
        @outbox.clear
        @profiles.clear
        @alias_reservations.clear
        @password_recoveries.clear
        @recovery_rate_limits.clear
        @connection.exec('SELECT id, email, password_digest, verified_at, created_at FROM users').each do |row|
          @users[row['id']] = User.new(id: row['id'], email: row['email'], password_digest: row['password_digest'],
                                       verified_at: time(row['verified_at']), created_at: time(row['created_at']))
        end
        @connection.exec('SELECT id, user_id, access_token_digest, refresh_token_digest, access_expires_at, refresh_expires_at, revoked_at, created_at FROM sessions').each do |row|
          @sessions[row['id']] = Session.new(id: row['id'], user_id: row['user_id'],
            access_token_digest: row['access_token_digest'], refresh_token_digest: row['refresh_token_digest'],
            access_expires_at: time(row['access_expires_at']), refresh_expires_at: time(row['refresh_expires_at']),
            revoked_at: time(row['revoked_at']), created_at: time(row['created_at']))
        end
        @connection.exec('SELECT user_id, token_digest, expires_at, used_at FROM email_verifications').each do |row|
          @verifications[row['token_digest']] = Verification.new(user_id: row['user_id'],
            token_digest: row['token_digest'], expires_at: time(row['expires_at']), used_at: time(row['used_at']))
        end
        @connection.exec('SELECT id, email, user_id, token_digest, nonce, expires_at, key_version, purpose, sent_at,
                                 claimed_at, claim_token, attempts, next_attempt_at, terminal_at, created_at
                          FROM email_outbox').each do |row|
          @outbox[row['id']] = OutboxMessage.new(id: row['id'], email: row['email'], user_id: row['user_id'],
            token_digest: row['token_digest'], nonce: row['nonce'], expires_at: time(row['expires_at']),
            key_version: row['key_version'], purpose: row['purpose'], sent_at: time(row['sent_at']),
            claimed_at: time(row['claimed_at']), claim_token: row['claim_token'],
            attempts: row['attempts'].to_i, next_attempt_at: time(row['next_attempt_at']),
            terminal_at: time(row['terminal_at']), created_at: time(row['created_at']))
        end
        @connection.exec('SELECT user_id, public_alias, alias_normalized, alias_changed_at, created_at FROM public_profiles').each do |row|
          @profiles[row['user_id']] = PublicProfile.new(
            user_id: row['user_id'], public_alias: row['public_alias'], alias_normalized: row['alias_normalized'],
            alias_changed_at: time(row['alias_changed_at']), created_at: time(row['created_at'])
          )
        end
        @connection.exec('SELECT alias_normalized, user_id, released_at FROM public_alias_reservations').each do |row|
          @alias_reservations[row['alias_normalized']] = AliasReservation.new(
            alias_normalized: row['alias_normalized'], user_id: row['user_id'], released_at: time(row['released_at'])
          )
        end
        @connection.exec('SELECT token_digest, user_id, expires_at, used_at FROM password_recoveries').each do |row|
          @password_recoveries[row['token_digest']] = PasswordRecovery.new(
            user_id: row['user_id'], token_digest: row['token_digest'],
            expires_at: time(row['expires_at']), used_at: time(row['used_at'])
          )
        end
        @connection.exec(
          'SELECT scope, key_digest, window_started_at, request_count, blocked_until, backoff_level ' \
          'FROM password_recovery_rate_limits'
        ).each do |row|
          key = [row['scope'], row['key_digest']]
          @recovery_rate_limits[key] = RecoveryRateLimit.new(
            scope: row['scope'], key_digest: row['key_digest'], window_started_at: time(row['window_started_at']),
            request_count: row['request_count'].to_i, blocked_until: time(row['blocked_until']),
            backoff_level: row['backoff_level'].to_i
          )
        end
        @loaded_alias_reservation_keys = @alias_reservations.keys
        @loaded_password_recovery_keys = @password_recoveries.keys
        @loaded_recovery_rate_limit_keys = @recovery_rate_limits.keys
      end

      def persist
        deleted_aliases = @loaded_alias_reservation_keys - @alias_reservations.keys
        deleted_aliases.each do |alias_normalized|
          @connection.exec_params(
            'DELETE FROM public_alias_reservations WHERE alias_normalized = $1',
            [alias_normalized]
          )
        end
        (@loaded_password_recovery_keys - @password_recoveries.keys).each do |token_digest|
          @connection.exec_params('DELETE FROM password_recoveries WHERE token_digest = $1', [token_digest])
        end
        (@loaded_recovery_rate_limit_keys - @recovery_rate_limits.keys).each do |scope, key_digest|
          @connection.exec_params(
            'DELETE FROM password_recovery_rate_limits WHERE scope = $1 AND key_digest = $2',
            [scope, key_digest]
          )
        end
        @users.each_value do |user|
          @connection.exec_params(
            'INSERT INTO users (id, email, password_digest, verified_at, created_at) VALUES ($1,$2,$3,$4,$5)
             ON CONFLICT (id) DO UPDATE SET email=$2, password_digest=$3, verified_at=$4',
            [user.id, user.email, user.password_digest, user.verified_at, user.created_at]
          )
        end
        @sessions.each_value do |session|
          @connection.exec_params(
            'INSERT INTO sessions (id, user_id, access_token_digest, refresh_token_digest, access_expires_at,
             refresh_expires_at, revoked_at, created_at) VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
             ON CONFLICT (id) DO UPDATE SET revoked_at=$7, access_expires_at=$5, refresh_expires_at=$6',
            [session.id, session.user_id, session.access_token_digest, session.refresh_token_digest,
             session.access_expires_at, session.refresh_expires_at, session.revoked_at, session.created_at]
          )
        end
        @verifications.each_value do |verification|
          @connection.exec_params(
            'INSERT INTO email_verifications (token_digest, user_id, expires_at, used_at) VALUES ($1,$2,$3,$4)
             ON CONFLICT (token_digest) DO UPDATE SET used_at=$4',
            [verification.token_digest, verification.user_id, verification.expires_at, verification.used_at]
          )
        end
        @outbox.each_value do |message|
          @connection.exec_params(
            'INSERT INTO email_outbox (id, email, user_id, token_digest, nonce, expires_at, key_version, purpose,
             sent_at, claimed_at, claim_token, attempts, next_attempt_at, terminal_at, created_at)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15)
             ON CONFLICT (id) DO UPDATE SET sent_at=$9, claimed_at=$10, claim_token=$11, attempts=$12,
             next_attempt_at=$13, terminal_at=$14',
            [message.id, message.email, message.user_id, message.token_digest, message.nonce, message.expires_at,
             message.key_version, message.purpose || 'verification', message.sent_at, message.claimed_at,
             message.claim_token, message.attempts, message.next_attempt_at, message.terminal_at, message.created_at]
          )
        end
        @profiles.each_value do |profile|
          @connection.exec_params(
            'INSERT INTO public_profiles (user_id, public_alias, alias_normalized, alias_changed_at, created_at)
             VALUES ($1,$2,$3,$4,$5)
             ON CONFLICT (user_id) DO UPDATE SET public_alias=$2, alias_normalized=$3, alias_changed_at=$4',
            [profile.user_id, profile.public_alias, profile.alias_normalized, profile.alias_changed_at, profile.created_at]
          )
        end
        @alias_reservations.each_value do |reservation|
          @connection.exec_params(
            'INSERT INTO public_alias_reservations (alias_normalized, user_id, released_at)
             VALUES ($1,$2,$3)
             ON CONFLICT (alias_normalized) DO UPDATE
             SET user_id=$2, released_at=$3',
            [reservation.alias_normalized, reservation.user_id, reservation.released_at]
          )
        end
        @password_recoveries.each_value do |recovery|
          @connection.exec_params(
            'INSERT INTO password_recoveries (token_digest, user_id, expires_at, used_at) VALUES ($1,$2,$3,$4)
             ON CONFLICT (token_digest) DO UPDATE SET used_at=$4',
            [recovery.token_digest, recovery.user_id, recovery.expires_at, recovery.used_at]
          )
        end
        @recovery_rate_limits.each_value do |limit|
          @connection.exec_params(
            'INSERT INTO password_recovery_rate_limits
             (scope, key_digest, window_started_at, request_count, blocked_until, backoff_level)
             VALUES ($1,$2,$3,$4,$5,$6)
             ON CONFLICT (scope, key_digest) DO UPDATE SET window_started_at=$3, request_count=$4,
             blocked_until=$5, backoff_level=$6',
            [limit.scope, limit.key_digest, limit.window_started_at, limit.request_count,
             limit.blocked_until, limit.backoff_level]
          )
        end
        @loaded_alias_reservation_keys = @alias_reservations.keys
        @loaded_password_recovery_keys = @password_recoveries.keys
        @loaded_recovery_rate_limit_keys = @recovery_rate_limits.keys
      end

      def time(value)
        value && Time.parse(value.to_s)
      end
    end

    class ResendMailer
      def initialize(api_key: ENV['RESEND_API_KEY'], from: ENV['RESEND_FROM_EMAIL'], client: nil,
                     public_api_url: ENV['PUBLIC_API_URL'], environment: ENV.fetch('RACK_ENV', 'development'))
        @api_key = api_key
        @from = from
        @client = client
        @public_api_url = public_api_url
        @environment = environment
        @public_api_base = validated_public_api_base
      end

      def send_verification(email:, token:)
        validate_configuration!

        payload = {
          from: @from,
          to: [email],
          subject: 'Verify your Dungeon Critters account',
          html: "<p><a href=\"#{verification_url(token)}\">Verify email</a></p>"
        }
        return @client.call(payload) if @client

        require 'resend'
        Resend.api_key = @api_key
        Resend::Emails.send(payload)
      end

      def send_password_recovery(email:, token:)
        validate_configuration!

        payload = {
          from: @from,
          to: [email],
          subject: 'Reset your Dungeon Critters password',
          html: "<p><a href=\"#{password_recovery_url(token)}\">Reset password</a></p>"
        }
        return @client.call(payload) if @client

        require 'resend'
        Resend.api_key = @api_key
        Resend::Emails.send(payload)
      end

      def validate_configuration!
        return if @client
        raise ConfigurationError, 'Resend is not configured' if @api_key.to_s.empty? || @from.to_s.empty?
      end

      private

      def verification_url(token)
        "#{@public_api_base}/v1/accounts/verify-email#token=#{URI.encode_www_form_component(token)}"
      end

      def password_recovery_url(token)
        "#{@public_api_base}/v1/accounts/password-recovery#token=#{URI.encode_www_form_component(token)}"
      end

      def validated_public_api_base
        uri = URI.parse(@public_api_url.to_s.empty? ? 'http://localhost:9292' : @public_api_url)
        if @environment == 'production'
          raise ConfigurationError unless uri.scheme == 'https' && uri.host && uri.userinfo.nil?
        elsif uri.host.nil? || !%w[http https].include?(uri.scheme)
          raise ConfigurationError
        end
        uri.to_s.sub(%r{/+\z}, '')
      rescue URI::InvalidURIError
        raise ConfigurationError
      end
    end

    class OutboxDispatcher
      def initialize(store:, mailer:, verification_tokens:, clock: -> { Time.now.utc })
        @store = store
        @mailer = mailer
        @verification_tokens = verification_tokens
        @clock = clock
      end

      def validate_configuration!
        @mailer.validate_configuration! if @mailer.respond_to?(:validate_configuration!)
      end

      def deliver_pending(limit: 100, max_attempts: nil, on_failure: nil)
        delivered = 0
        limit.times do
          message = claim_pending(max_attempts: max_attempts)
          break unless message

          begin
            if message.purpose == 'password_recovery'
              token = @verification_tokens.issue_password_recovery(
                user_id: message.user_id, nonce: message.nonce, expires_at: message.expires_at,
                key_version: message.key_version
              )
              @mailer.send_password_recovery(email: message.email, token: token)
            else
              token = @verification_tokens.issue(
                user_id: message.user_id, nonce: message.nonce, expires_at: message.expires_at,
                key_version: message.key_version
              )
              @mailer.send_verification(email: message.email, token: token)
            end
          rescue StandardError
            handle_failure(message, on_failure)
            raise
          end

          begin
            mark_delivered(message)
            delivered += 1
          rescue OutboxLeaseLostError
            raise
          rescue StandardError => error
            raise OutboxPersistenceError, "unable to persist delivered outbox message #{message.id}: #{error.class}"
          end
        end
        delivered
      end

      private

      def claim_pending(max_attempts:)
        @store.transaction do
          now = @clock.call
          pending = @store.outbox.values.find do |candidate|
            next false unless candidate.sent_at.nil? &&
                              candidate.terminal_at.nil? &&
                              (candidate.next_attempt_at.nil? || candidate.next_attempt_at <= now) &&
                              (candidate.claimed_at.nil? || candidate.claimed_at <= now - OUTBOX_CLAIM_TTL)

            if max_attempts && candidate.attempts.to_i >= max_attempts
              candidate.terminal_at = now
              candidate.next_attempt_at = nil
              candidate.claimed_at = nil
              candidate.claim_token = nil
              false
            else
              true
            end
          end
          pending&.tap do |candidate|
            candidate.attempts = candidate.attempts.to_i + 1
            candidate.claimed_at = now
            candidate.claim_token = SecureRandom.uuid
          end
        end
      rescue StandardError => error
        raise OutboxPersistenceError, "unable to claim outbox message: #{error.class}"
      end

      def mark_delivered(message)
        @store.transaction do
          current = @store.outbox.fetch(message.id)
          unless current.claim_token == message.claim_token && current.sent_at.nil?
            raise OutboxLeaseLostError, "outbox lease lost for #{message.id}"
          end

          current.sent_at = @clock.call
          current.claimed_at = nil
          current.claim_token = nil
          current.next_attempt_at = nil
        end
      end

      def handle_failure(message, on_failure)
        if on_failure
          on_failure.call(message)
        else
          release_claim(message)
        end
      rescue OutboxPersistenceError
        raise
      rescue OutboxLeaseLostError
        raise
      rescue StandardError => error
        raise OutboxPersistenceError, "unable to persist failed outbox message #{message.id}: #{error.class}"
      end

      def release_claim(message)
        @store.transaction do
          current = @store.outbox.fetch(message.id)
          if current.claim_token == message.claim_token
            current.claimed_at = nil
            current.claim_token = nil
          end
        end
      end
    end

    class OutboxWorker
      DEFAULT_POLL_INTERVAL = 5
      DEFAULT_BACKOFF_BASE = 1
      DEFAULT_BACKOFF_MAX = 60
      DEFAULT_MAX_ATTEMPTS = 5

      def initialize(store:, dispatcher:, poll_interval: DEFAULT_POLL_INTERVAL, backoff_base: DEFAULT_BACKOFF_BASE,
                     backoff_max: DEFAULT_BACKOFF_MAX, max_attempts: DEFAULT_MAX_ATTEMPTS,
                     clock: -> { Time.now.utc },
                     logger: $stderr, sleeper: ->(seconds) { sleep(seconds) })
        @store = store
        @dispatcher = dispatcher
        @poll_interval = positive_number(poll_interval, 'poll interval')
        @backoff_base = positive_number(backoff_base, 'backoff base')
        @backoff_max = positive_number(backoff_max, 'backoff maximum')
        @max_attempts = Integer(max_attempts)
        raise ConfigurationError, 'max attempts must be positive' unless @max_attempts.positive?

        @clock = clock
        @logger = logger
        @sleeper = sleeper
        @next_wait = nil
        @dispatcher.validate_configuration!
      end

      def run_once
        @next_wait = nil
        @dispatcher.deliver_pending(
          max_attempts: @max_attempts,
          on_failure: ->(message) { schedule_failure(message) }
        )
      rescue OutboxLeaseLostError
        log('outbox delivery outcome uncertain; lease ownership changed before acknowledgement')
        0
      rescue OutboxPersistenceError => error
        log("outbox persistence failed error=#{error.class}")
        0
      rescue StandardError => error
        log("outbox delivery failed error=#{error.class}")
        0
      end

      def run(stop: -> { false })
        until stop.call
          run_once
          wait = @next_wait || @poll_interval
          @sleeper.call(wait) unless stop.call
        end
      end

      private

      def schedule_failure(message)
        @store.transaction do
          current = @store.outbox.fetch(message.id)
          unless current.claim_token == message.claim_token && current.sent_at.nil?
            raise OutboxLeaseLostError, "outbox lease lost for #{message.id}"
          end

          now = @clock.call
          if current.attempts >= @max_attempts
            current.terminal_at = now
            current.next_attempt_at = nil
            @next_wait = @poll_interval
          else
            delay = [@backoff_base * (2**(current.attempts - 1)), @backoff_max].min
            current.next_attempt_at = now + delay
            @next_wait = delay
          end
          current.claimed_at = nil
          current.claim_token = nil
        end
      rescue OutboxLeaseLostError
        raise
      rescue StandardError => error
        raise OutboxPersistenceError, "unable to persist retry state for #{message.id}: #{error.class}"
      end

      def positive_number(value, name)
        number = Float(value)
        raise ConfigurationError, "#{name} must be positive" unless number.positive?

        number
      rescue ArgumentError, TypeError
        raise ConfigurationError, "#{name} must be positive"
      end

      def log(message)
        @logger.warn(message)
      end
    end

    class AccountService
      EMAIL = /\A[^@\s]+@[^@\s]+\.[^@\s]+\z/

      def initialize(store:, hasher:, verification_tokens:, clock: -> { Time.now.utc })
        @store = store
        @hasher = hasher
        @verification_tokens = verification_tokens
        @clock = clock
      end

      def register(email:, password:)
        email = normalize_email(email)
        raise ValidationError, 'invalid email' unless email.match?(EMAIL)
        raise ValidationError, 'invalid password' unless password.is_a?(String) && password.length >= 12

        @store.transaction do
          next if @store.users.values.any? { |candidate| candidate.email == email }

          now = @clock.call
          user = User.new(id: SecureRandom.uuid, email: email, password_digest: @hasher.digest(password),
                          verified_at: nil, created_at: now)
          @store.users[user.id] = user
          enqueue_verification(user, now)
        end
        { 'registration_received' => true }
      end

      def resend_verification(user_id:)
        @store.transaction do
          user = @store.users.fetch(user_id)
          enqueue_verification(user, @clock.call) unless user.verified_at
        end
        { 'verification_requested' => true }
      end

      def verify_email(token:)
        raise ValidationError, 'invalid verification token' unless token.is_a?(String) && token.length >= 20

        @store.transaction do
          verification = @store.verifications[TokenCodec.digest(token)]
          raise AuthenticationError, 'invalid verification token' unless verification && verification.used_at.nil? &&
            verification.expires_at > @clock.call

          user = @store.users.fetch(verification.user_id)
          now = @clock.call
          verification.used_at = now
          user.verified_at = now
        end
        { 'verified' => true }
      end

      def request_password_recovery(email:, ip_address:)
        email = normalize_email(email)
        raise ValidationError, 'invalid email' unless email.match?(EMAIL)

        @store.transaction do
          now = @clock.call
          @store.password_recoveries.delete_if { |_digest, recovery| recovery.expires_at <= now }
          @store.recovery_rate_limits.delete_if do |_key, rate_limit|
            (!rate_limit.blocked_until || rate_limit.blocked_until <= now) &&
              rate_limit.window_started_at + RECOVERY_RATE_LIMIT_WINDOW <= now
          end
          account_key = @verification_tokens.fingerprint("account:#{email}")
          ip = ip_address.to_s.empty? ? 'unknown' : ip_address
          ip_key = @verification_tokens.fingerprint("ip:#{ip}")
          account_allowed = consume_recovery_limit(
            scope: 'account', key_digest: account_key, limit: RECOVERY_ACCOUNT_LIMIT, now: now
          )
          ip_allowed = consume_recovery_limit(
            scope: 'ip', key_digest: ip_key, limit: RECOVERY_IP_LIMIT, now: now
          )

          if account_allowed && ip_allowed
            user = @store.users.values.find { |candidate| candidate.email == email && candidate.verified_at }
            enqueue_password_recovery(user, now) if user
          end
        end
        { 'recovery_requested' => true }
      end

      private

      def enqueue_verification(user, now)
        nonce = SecureRandom.hex(16)
        key_version = @verification_tokens.current_version
        token = @verification_tokens.issue(
          user_id: user.id, nonce: nonce, expires_at: now + VERIFICATION_TTL, key_version: key_version
        )
        digest = TokenCodec.digest(token)
        @store.verifications[digest] = Verification.new(
          user_id: user.id, token_digest: digest, expires_at: now + VERIFICATION_TTL, used_at: nil
        )
        id = SecureRandom.uuid
        @store.outbox[id] = OutboxMessage.new(
          id: id, email: user.email, user_id: user.id, token_digest: digest, nonce: nonce,
          expires_at: now + VERIFICATION_TTL, key_version: key_version, purpose: 'verification',
          sent_at: nil, claimed_at: nil, claim_token: nil, attempts: 0, next_attempt_at: nil, terminal_at: nil,
          created_at: now
        )
      end

      def consume_recovery_limit(scope:, key_digest:, limit:, now:)
        key = [scope, key_digest]
        rate_limit = @store.recovery_rate_limits[key]
        if !rate_limit || ((!rate_limit.blocked_until || rate_limit.blocked_until <= now) &&
                           rate_limit.window_started_at + RECOVERY_RATE_LIMIT_WINDOW <= now)
          rate_limit = RecoveryRateLimit.new(
            scope: scope, key_digest: key_digest, window_started_at: now,
            request_count: 0, blocked_until: nil, backoff_level: 0
          )
          @store.recovery_rate_limits[key] = rate_limit
        end

        if rate_limit.blocked_until && rate_limit.blocked_until > now
          schedule_recovery_backoff(rate_limit, now)
          return false
        end
        if rate_limit.request_count >= limit
          schedule_recovery_backoff(rate_limit, now)
          return false
        end

        rate_limit.request_count += 1
        true
      end

      def schedule_recovery_backoff(rate_limit, now)
        exponent = [rate_limit.backoff_level, 12].min
        delay = [RECOVERY_BACKOFF_BASE * (2**exponent), RECOVERY_BACKOFF_MAX].min
        rate_limit.blocked_until = now + delay
        rate_limit.backoff_level = [rate_limit.backoff_level + 1, 13].min
      end

      def enqueue_password_recovery(user, now)
        @store.password_recoveries.each_value do |recovery|
          recovery.used_at = now if recovery.user_id == user.id && recovery.used_at.nil?
        end
        nonce = SecureRandom.hex(16)
        key_version = @verification_tokens.current_version
        expires_at = now + PASSWORD_RECOVERY_TTL
        token = @verification_tokens.issue_password_recovery(
          user_id: user.id, nonce: nonce, expires_at: expires_at, key_version: key_version
        )
        digest = TokenCodec.digest(token)
        @store.password_recoveries[digest] = PasswordRecovery.new(
          user_id: user.id, token_digest: digest, expires_at: expires_at, used_at: nil
        )
        id = SecureRandom.uuid
        @store.outbox[id] = OutboxMessage.new(
          id: id, email: user.email, user_id: user.id, token_digest: digest, nonce: nonce,
          expires_at: expires_at, key_version: key_version, purpose: 'password_recovery',
          sent_at: nil, claimed_at: nil, claim_token: nil, attempts: 0, next_attempt_at: nil, terminal_at: nil,
          created_at: now
        )
      end

      def normalize_email(email)
        raise ValidationError, 'invalid email' unless email.is_a?(String)

        email.strip.downcase
      end
    end

    class ProfileService
      ALIAS = /\A[A-Za-z0-9_-]{3,20}\z/
      RESERVED_ALIASES = %w[
        admin administrator moderator support system official
      ].freeze

      def initialize(store:, clock: -> { Time.now.utc })
        @store = store
        @clock = clock
      end

      def current(user_id:)
        @store.read do
          profile = @store.profiles[user_id]
          profile ? public_profile(profile) : { 'alias' => nil }
        end
      end

      def set_alias(user_id:, public_alias:)
        normalized = normalize_alias(public_alias)
        @store.transaction do
          now = @clock.call
          profile = @store.profiles[user_id]
          return public_profile(profile) if profile && profile.alias_normalized == normalized

          validate_change_window(profile, now)
          validate_available(normalized, user_id, now)
          @store.alias_reservations.delete(normalized) if reusable_reservation?(normalized, now)

          if profile && profile.alias_normalized != normalized
            @store.alias_reservations[profile.alias_normalized] = AliasReservation.new(
              alias_normalized: profile.alias_normalized,
              user_id: user_id,
              released_at: now
            )
          end

          profile ||= PublicProfile.new(
            user_id: user_id,
            created_at: now
          )
          profile.public_alias = normalized
          profile.alias_normalized = normalized
          profile.alias_changed_at = now
          @store.profiles[user_id] = profile
          public_profile(profile)
        end
      rescue StandardError => error
        if defined?(PG::UniqueViolation) && error.is_a?(PG::UniqueViolation)
          raise AliasUnavailableError, 'alias is already in use'
        end

        raise
      end

      private

      def normalize_alias(public_alias)
        raise ValidationError, 'invalid alias' unless public_alias.is_a?(String)

        value = public_alias.strip
        raise ValidationError, 'invalid alias' unless value.match?(ALIAS)
        raise ValidationError, 'invalid alias' if RESERVED_ALIASES.include?(value.downcase)

        value.downcase
      end

      def validate_change_window(profile, now)
        return unless profile && profile.alias_changed_at + ALIAS_CHANGE_INTERVAL > now

        raise AliasCooldownError, 'alias change is not available yet'
      end

      def validate_available(normalized, user_id, now)
        current = @store.profiles.values.find { |profile| profile.alias_normalized == normalized }
        return if current && current.user_id == user_id
        raise AliasUnavailableError, 'alias is already in use' if current

        reservation = @store.alias_reservations[normalized]
        return unless reservation && reservation.released_at + ALIAS_RESERVATION_TTL > now

        raise AliasUnavailableError, 'alias is reserved'
      end

      def reusable_reservation?(normalized, now)
        reservation = @store.alias_reservations[normalized]
        reservation && reservation.released_at + ALIAS_RESERVATION_TTL <= now
      end

      def public_profile(profile)
        { 'alias' => profile.public_alias }
      end
    end

    class SessionService
      def initialize(store:, hasher:, clock: -> { Time.now.utc })
        @store = store
        @hasher = hasher
        @clock = clock
      end

      def login(email:, password:)
        @store.transaction do
          user = @store.users.values.find { |candidate| candidate.email == email.to_s.strip.downcase }
          password_digest = user ? user.password_digest : @hasher.dummy_digest
          password_valid = @hasher.verify(password, password_digest)
          unless user && password_valid
            raise AuthenticationError, 'invalid credentials'
          end

          issue(user)
        end
      end

      def renew(refresh_token:)
        @store.transaction do
          session = find_active(refresh_token, :refresh)
          user = @store.users.fetch(session.user_id)
          session.revoked_at = @clock.call
          issue(user)
        end
      end

      def revoke(token:, kind: :refresh)
        @store.transaction do
          session = find_active(token, kind)
          session.revoked_at = @clock.call
          { 'revoked' => true }
        end
      end

      def complete_password_recovery(token:, password:)
        raise ValidationError, 'invalid recovery token' unless token.is_a?(String) && token.length >= 20
        raise ValidationError, 'invalid password' unless password.is_a?(String) && password.length >= 12

        password_digest = @hasher.digest(password)
        @store.transaction do
          recovery = @store.password_recoveries[TokenCodec.digest(token)]
          unless recovery && recovery.used_at.nil? && recovery.expires_at > @clock.call
            raise AuthenticationError, 'invalid recovery token'
          end

          user = @store.users.fetch(recovery.user_id)
          now = @clock.call
          user.password_digest = password_digest
          recovery.used_at = now
          @store.sessions.each_value do |session|
            session.revoked_at = now if session.user_id == user.id && session.revoked_at.nil?
          end
          issue(user)
        end
      end

      def current(access_token:, require_verified: true)
        @store.transaction do
          session = find_active(access_token, :access)
          user = @store.users.fetch(session.user_id)
          raise EmailVerificationRequired, 'email verification required' if require_verified && !user.verified_at

          {
            'user_id' => session.user_id, 'expires_at' => session.access_expires_at.iso8601,
            'email_verified' => !user.verified_at.nil?
          }
        end
      end

      private

      def find_active(token, kind)
        session = @store.sessions.values.find do |candidate|
          candidate.public_send("#{kind}_token_digest") == TokenCodec.digest(token)
        end
        expires_at = session&.public_send("#{kind}_expires_at")
        raise AuthenticationError, 'invalid session' unless session && session.revoked_at.nil? && expires_at > @clock.call

        session
      end

      def issue(user)
        now = @clock.call
        active = @store.sessions.values.select do |session|
          session.user_id == user.id && session.revoked_at.nil? && session.refresh_expires_at > now
        end.sort_by(&:created_at)
        active.first.revoked_at = now if active.length >= MAX_SESSIONS

        access_token = TokenCodec.issue
        refresh_token = TokenCodec.issue
        session = Session.new(id: SecureRandom.uuid, user_id: user.id,
                              access_token_digest: TokenCodec.digest(access_token),
                              refresh_token_digest: TokenCodec.digest(refresh_token),
                              access_expires_at: now + ACCESS_TOKEN_TTL,
                              refresh_expires_at: now + REFRESH_TOKEN_TTL, revoked_at: nil,
                              created_at: now + (@store.sessions.length / 1_000_000.0))
        @store.sessions[session.id] = session
        {
          'access_token' => access_token,
          'refresh_token' => refresh_token,
          'expires_at' => session.access_expires_at.iso8601,
          'access_expires_at' => session.access_expires_at.iso8601,
          'refresh_expires_at' => session.refresh_expires_at.iso8601,
          'email_verified' => !user.verified_at.nil?
        }
      end
    end

    class App
      attr_reader :session_service, :profile_service

      def initialize(account_service: nil, session_service: nil, profile_service: nil)
        @store = if account_service || session_service
                   InMemoryStore.new
                 elsif ENV['DATABASE_URL'].to_s.empty?
                   raise ConfigurationError, 'DATABASE_URL is required'
                 else
                   PostgresStore.new(ENV['DATABASE_URL'])
                 end
        hasher = PasswordHasher.new
        verification_tokens = VerificationTokenCodec.from_env
        @accounts = account_service || AccountService.new(
          store: @store, hasher: hasher, verification_tokens: verification_tokens
        )
        @sessions = session_service || SessionService.new(store: @store, hasher: hasher)
        @profiles = profile_service || ProfileService.new(store: @store)
        @session_service = @sessions
        @profile_service = @profiles
      end

      def call(env)
        request_id = SecureRandom.uuid
        response = route(env['REQUEST_METHOD'], env['PATH_INFO'].to_s, parse_body(env), env)
        return verification_page(request_id) if response['verification_required']
        return password_recovery_page(request_id) if response['password_recovery_required']

        json(200, response, request_id)
      rescue ValidationError
        problem(400, 'invalid_request', request_id)
      rescue ConflictError
        problem(409, 'account_unavailable', request_id)
      rescue EmailVerificationRequired
        problem(403, 'email_verification_required', request_id)
      rescue AuthenticationError
        problem(401, 'authentication_failed', request_id)
      rescue ConfigurationError
        problem(503, 'service_unavailable', request_id)
      rescue PayloadTooLargeError
        problem(413, 'payload_too_large', request_id)
      rescue JSON::ParserError
        problem(400, 'invalid_json', request_id)
      rescue KeyError
        problem(400, 'invalid_request', request_id)
      rescue StandardError => error
        warn("internal error request_id=#{request_id} class=#{error.class}")
        problem(500, 'internal_error', request_id)
      end

      private

      def route(method, path, body, env)
        case [method, path]
        when ['POST', '/v1/accounts']
          @accounts.register(email: body.fetch('email'), password: body.fetch('password'))
        when ['POST', '/v1/accounts/verify-email']
          @accounts.verify_email(token: body.fetch('token'))
        when ['POST', '/v1/accounts/resend-verification']
          @accounts.resend_verification(user_id: authenticated_user(env, require_verified: false))
        when ['GET', '/v1/accounts/verify-email']
          { 'verification_required' => true }
        when ['POST', '/v1/accounts/password-recovery']
          @accounts.request_password_recovery(email: body.fetch('email'), ip_address: env['REMOTE_ADDR'])
        when ['POST', '/v1/accounts/password-recovery/complete']
          @sessions.complete_password_recovery(token: body.fetch('token'), password: body.fetch('password'))
        when ['GET', '/v1/accounts/password-recovery']
          { 'password_recovery_required' => true }
        when ['POST', '/v1/sessions']
          @sessions.login(email: body.fetch('email'), password: body.fetch('password'))
        when ['POST', '/v1/sessions/refresh']
          @sessions.renew(refresh_token: token(env, body, 'refresh_token'))
        when ['DELETE', '/v1/sessions/current']
          @sessions.revoke(token: token(env, body, 'refresh_token'), kind: token_kind(env))
        when ['GET', '/v1/sessions/current']
          @sessions.current(access_token: token(env, body, 'access_token'), require_verified: false)
        when ['GET', '/v1/profile']
          @profiles.current(user_id: authenticated_user(env))
        when ['PUT', '/v1/profile']
          @profiles.set_alias(user_id: authenticated_user(env), public_alias: body.fetch('alias'))
        else
          raise ValidationError, 'not found'
        end
      end

      def token(env, body, key)
        authorization = env['HTTP_AUTHORIZATION'].to_s
        return authorization.delete_prefix('Bearer ').strip if authorization.start_with?('Bearer ')

        body.fetch(key)
      end

      def token_kind(env)
        env['HTTP_AUTHORIZATION'].to_s.start_with?('Bearer ') ? :access : :refresh
      end

      def authenticated_user(env, require_verified: true)
        authorization = env['HTTP_AUTHORIZATION'].to_s
        access_token = authorization.delete_prefix('Bearer ').strip
        raise AuthenticationError, 'authentication required' if access_token.empty?

        @sessions.current(access_token: access_token, require_verified: require_verified).fetch('user_id')
      end

      def parse_body(env)
        content_length = env['CONTENT_LENGTH'].to_i
        raise PayloadTooLargeError if content_length > MAX_BODY_BYTES
        return {} unless content_length.positive? || env['HTTP_TRANSFER_ENCODING']

        input = env['rack.input']
        raise ValidationError unless input

        body = input.read(MAX_BODY_BYTES + 1)
        raise PayloadTooLargeError if body.bytesize > MAX_BODY_BYTES

        if env['CONTENT_TYPE'].to_s.start_with?('application/x-www-form-urlencoded')
          URI.decode_www_form(body).to_h
        else
          JSON.parse(body)
        end
      rescue ArgumentError
        raise ValidationError
      end

      def json(status, data, request_id, extra_headers = {})
        headers = { 'Content-Type' => 'application/json', 'X-Request-Id' => request_id }.merge(extra_headers)
        [status, headers, [JSON.generate(data)]]
      end

      def verification_page(request_id)
        html = <<~HTML
          <!doctype html>
          <html><body>
          <h1>Confirm email verification</h1>
          <button id="verify" type="button">Verify email</button>
          <p id="result">Click the button to verify your email.</p>
          <script>
          document.getElementById('verify').addEventListener('click', async () => {
            const token = window.location.hash.startsWith('#token=') ? decodeURIComponent(window.location.hash.slice(7)) : '';
            if (!token) {
              document.getElementById('result').textContent = 'Verification link is incomplete.';
              return;
            }
            const response = await fetch('/v1/accounts/verify-email', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ token })
            });
            document.getElementById('result').textContent = response.ok ? 'Email verified.' : 'Verification failed.';
          });
          </script>
          </body></html>
        HTML
        [
          200,
          {
            'Content-Type' => 'text/html; charset=utf-8',
            'Cache-Control' => 'no-store',
            'Referrer-Policy' => 'no-referrer',
            'X-Request-Id' => request_id
          },
          [html]
        ]
      end

      def password_recovery_page(request_id)
        html = <<~HTML
          <!doctype html>
          <html><body>
          <h1>Reset your Dungeon Critters password</h1>
          <label for="password">New password</label>
          <input id="password" type="password" autocomplete="new-password" minlength="12" required>
          <button id="reset" type="button">Reset password</button>
          <p id="result">Enter a new password of at least 12 characters.</p>
          <script>
          document.getElementById('reset').addEventListener('click', async () => {
            const token = window.location.hash.startsWith('#token=') ? decodeURIComponent(window.location.hash.slice(7)) : '';
            const password = document.getElementById('password').value;
            if (!token || password.length < 12) {
              document.getElementById('result').textContent = 'The link or password is invalid.';
              return;
            }
            const response = await fetch('/v1/accounts/password-recovery/complete', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ token, password })
            });
            document.getElementById('password').value = '';
            document.getElementById('result').textContent = response.ok
              ? 'Password reset. You can now sign in to the game.'
              : 'Password reset failed. Request a new link and try again.';
            window.history.replaceState(null, '', window.location.pathname);
          });
          </script>
          </body></html>
        HTML
        [
          200,
          {
            'Content-Type' => 'text/html; charset=utf-8',
            'Cache-Control' => 'no-store',
            'Referrer-Policy' => 'no-referrer',
            'X-Request-Id' => request_id
          },
          [html]
        ]
      end

      def problem(status, code, request_id)
        [status, { 'Content-Type' => 'application/problem+json', 'X-Request-Id' => request_id },
         [JSON.generate('code' => code, 'request_id' => request_id)]]
      end
    end
  end
end
