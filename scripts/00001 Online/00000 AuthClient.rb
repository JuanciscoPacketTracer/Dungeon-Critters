# frozen_string_literal: true

require 'json'
require 'net/http'
require 'openssl'
require 'time'
require 'timeout'
require 'uri'

module DungeonCritters
  module Online
    class AuthClient
      Result = Struct.new(:status, :value, :error, keyword_init: true) do
        def success?
          status == :success
        end

        def cancelled?
          status == :cancelled
        end

        def failed?
          status == :failed
        end
      end

      Session = Struct.new(
        :access_token, :refresh_token, :expires_at, :access_expires_at, :refresh_expires_at,
        keyword_init: true
      )
      Cancellation = Struct.new(:error, keyword_init: true)

      class ApiError < StandardError
        attr_reader :status, :body

        def initialize(status:, body:)
          @status = status
          @body = body
          super("API request failed with HTTP #{status}")
        end
      end

      class ContractError < StandardError; end

      class SessionInvalidError < StandardError
        attr_reader :status

        def initialize(status: 401)
          @status = status
          super('session is no longer valid')
        end
      end

      class PendingRevocationError < StandardError
        attr_reader :attempted, :revoked, :already_revoked, :remaining

        def initialize(attempted:, revoked:, already_revoked:, remaining:)
          @attempted = attempted
          @revoked = revoked
          @already_revoked = already_revoked
          @remaining = remaining
          super("pending session revocations remain: #{remaining}")
        end
      end

      class PublicError < StandardError
        attr_reader :status, :code

        def initialize(status:, code:)
          @status = status
          @code = code
          super(code.to_s)
        end
      end

      class Operation
        def initialize(thread)
          @thread = thread
        end

        def wait(timeout = nil)
          return @thread.value if timeout.nil?

          return nil unless @thread.join(timeout)

          @thread.value
        end
      end

      RevocationOutcome = Struct.new(:status, :error, :retryable, keyword_init: true)
      DEFAULT_REVOCATION_BACKOFF = [0.25, 0.5].freeze
      DEFAULT_CALLBACK_ERROR_HANDLER = lambda do |error|
        warn("DungeonCritters authentication callback failed: #{error.class}")
      end

      def initialize(transport, backoff: DEFAULT_REVOCATION_BACKOFF,
                     sleeper: ->(seconds) { sleep(seconds) },
                     callback_error_handler: DEFAULT_CALLBACK_ERROR_HANDLER)
        @transport = transport
        @state_mutex = Mutex.new
        @retry_mutex = Mutex.new
        @backoff = backoff.first(2).map { |seconds| [seconds.to_f, 0.0].max }.freeze
        @sleeper = sleeper
        @session = nil
        @generation = 0
        @pending_revocations = []
        @retrying = false
        @callback_error_handler = callback_error_handler
      end

      def login(email:, password:, &callback)
        run(callback) do
          generation = current_generation
          response = request(
            method: :post,
            path: '/v1/sessions',
            body: { 'email' => email, 'password' => password }
          )
          install_session_or_cancel(response, generation: generation)
        end
      end

      def register(email:, password:, &callback)
        run(callback) do
          generation = current_generation
          response = request(method: :post, path: '/v1/accounts', body: { 'email' => email, 'password' => password })
          unless response.is_a?(Hash) && response['id'].is_a?(String) && !response['id'].empty? &&
                 response['email_verified'] == false
            raise ContractError, 'invalid registration response'
          end
          if current_generation == generation
            { 'email_verified' => false }
          else
            Cancellation.new(error: nil)
          end
        end
      end

      def refresh(&callback)
        run(callback) do
          generation, refresh_token = @state_mutex.synchronize do
            [@generation, @session&.refresh_token]
          end
          raise ApiError.new(status: 401, body: 'missing session') unless refresh_token

          begin
            response = request(
              method: :post,
              path: '/v1/sessions/refresh',
              body: { 'refresh_token' => refresh_token }
            )
            install_session_or_cancel(response, generation: generation)
          rescue ApiError => error
            if error.status == 401
              clear_session(generation: generation)
              raise SessionInvalidError.new
            end
            raise
          end
        end
      end

      def cancel_pending_operations
        @state_mutex.synchronize { @generation += 1 }
        nil
      end

      def logout(&callback)
        run(callback) do
          refresh_token = @state_mutex.synchronize do
            token = @session&.refresh_token
            @generation += 1
            @session = nil
            token
          end
          if refresh_token
            outcome = revoke_remote(refresh_token, idempotent_unauthorized: false)
            if outcome.status == :failed
              enqueue_pending_revocation(refresh_token) if outcome.retryable
              raise outcome.error
            end
            { 'logged_out' => true, 'remote_revoked' => true }
          else
            summary = retry_pending_revocations_now
            if summary['pending'].positive?
              raise PendingRevocationError.new(
                attempted: summary['attempted'],
                revoked: summary['revoked'],
                already_revoked: summary['already_revoked'],
                remaining: summary['pending']
              )
            end
            {
              'logged_out' => true,
              'remote_revoked' => summary['attempted'].positive?,
              'already_revoked' => summary['already_revoked']
            }
          end
        end
      end

      def retry_pending_revocations(&callback)
        run(callback) do
          retry_pending_revocations_now
        end
      end

      def authenticated?
        @state_mutex.synchronize { !@session.nil? }
      end

      def authorization_headers
        access_token = @state_mutex.synchronize { @session&.access_token }
        access_token ? { 'Authorization' => "Bearer #{access_token}" } : {}
      end

      def access_expires_at
        @state_mutex.synchronize { @session&.access_expires_at }
      end

      def pending_revocations_count
        @state_mutex.synchronize { @pending_revocations.length }
      end

      def pending_revocations_status
        @state_mutex.synchronize do
          { 'pending' => @pending_revocations.length, 'retrying' => @retrying }
        end
      end

      private

      def current_generation
        @state_mutex.synchronize { @generation }
      end

      def run(callback)
        thread = Thread.new do
          result = begin
            value = yield
            if value.is_a?(Cancellation)
              Result.new(status: :cancelled, error: value.error)
            else
              Result.new(status: :success, value: value)
            end
          rescue StandardError => error
            Result.new(status: :failed, error: error)
          end
          deliver_callback(callback, result)
          result
        end
        Operation.new(thread)
      end

      def deliver_callback(callback, result)
        return unless callback

        callback.call(result)
      rescue StandardError => error
        report_callback_error(error)
      end

      def report_callback_error(error)
        @callback_error_handler.call(error)
      rescue StandardError
        nil
      end

      def request(method:, path:, body: nil)
        response = @transport.request(
          method: method,
          path: path,
          headers: request_headers(body),
          body: body && JSON.generate(body)
        )
        status = response.respond_to?(:status) ? response.status.to_i : response.code.to_i
        return parse_response(response, status) if status.between?(200, 299)

        raise ApiError.new(status: status, body: response.body)
      end

      def request_headers(body)
        headers = { 'Accept' => 'application/json' }
        headers['Content-Type'] = 'application/json' if body
        headers
      end

      def parse_response(response, status)
        return {} if response.body.to_s.empty?

        JSON.parse(response.body)
      rescue JSON::ParserError => error
        raise ApiError.new(status: status, body: error.message)
      end

      def install_session_or_cancel(attributes, generation:)
        unless attributes.is_a?(Hash)
          raise ContractError, 'session response must be an object'
        end

        session = Session.new(
          access_token: required_token(attributes, 'access_token'),
          refresh_token: required_token(attributes, 'refresh_token'),
          expires_at: attributes['expires_at'],
          access_expires_at: attributes['access_expires_at'] || attributes['expires_at'],
          refresh_expires_at: attributes['refresh_expires_at']
        ).freeze
        accepted = @state_mutex.synchronize do
          next false unless @generation == generation

          @session = session
          @generation += 1
          true
        end
        return session if accepted

        outcome = revoke_remote(session.refresh_token, idempotent_unauthorized: true)
        enqueue_pending_revocation(session.refresh_token) if outcome.status == :failed && outcome.retryable
        Cancellation.new(error: outcome.error)
      end

      def required_token(attributes, key)
        token = attributes[key]
        return token if token.is_a?(String) && !token.strip.empty?

        raise ContractError, "#{key} must be a non-empty string"
      end

      def clear_session(generation:)
        @state_mutex.synchronize do
          return unless @generation == generation

          @session = nil
          @generation += 1
        end
      end

      def revoke_remote(refresh_token, idempotent_unauthorized:)
        response = request(
          method: :delete,
          path: '/v1/sessions/current',
          body: { 'refresh_token' => refresh_token }
        )
        return RevocationOutcome.new(status: :revoked) if response['revoked'] == true

        RevocationOutcome.new(
          status: :failed,
          error: ContractError.new('session revocation was not confirmed by the API'),
          retryable: true
        )
      rescue ApiError => error
        return RevocationOutcome.new(status: :already_revoked) if idempotent_unauthorized && error.status == 401

        RevocationOutcome.new(status: :failed, error: error, retryable: error.status >= 500)
      rescue StandardError => error
        RevocationOutcome.new(status: :failed, error: error, retryable: true)
      end

      def revoke_with_backoff(refresh_token)
        attempt = 0
        loop do
          outcome = revoke_remote(refresh_token, idempotent_unauthorized: true)
          return outcome unless outcome.status == :failed && outcome.retryable && attempt < @backoff.length

          @sleeper.call(@backoff[attempt])
          attempt += 1
        end
      end

      def retry_pending_revocations_now
        @retry_mutex.synchronize do
          @state_mutex.synchronize { @retrying = true }
          begin
            tokens = @state_mutex.synchronize { @pending_revocations.dup }
            attempted = tokens.length
            revoked = 0
            already_revoked = 0

            tokens.each do |token|
              outcome = revoke_with_backoff(token)
              case outcome.status
              when :revoked
                remove_pending_revocation(token)
                revoked += 1
              when :already_revoked
                remove_pending_revocation(token)
                already_revoked += 1
              end
            end

            remaining = pending_revocations_count
            if remaining.positive?
              raise PendingRevocationError.new(
                attempted: attempted,
                revoked: revoked,
                already_revoked: already_revoked,
                remaining: remaining
              )
            end
            {
              'attempted' => attempted,
              'revoked' => revoked,
              'already_revoked' => already_revoked,
              'pending' => remaining
            }
          ensure
            @state_mutex.synchronize { @retrying = false }
          end
        end
      end

      def enqueue_pending_revocation(refresh_token)
        @retry_mutex.synchronize do
          @state_mutex.synchronize do
            @pending_revocations << refresh_token unless @pending_revocations.include?(refresh_token)
          end
        end
      end

      def remove_pending_revocation(refresh_token)
        @state_mutex.synchronize { @pending_revocations.delete(refresh_token) }
      end

    end

    class GameAuth
      DEFAULT_REFRESH_BACKOFF = [1, 2, 4].freeze

      Result = Struct.new(:status, :value, :error, keyword_init: true) do
        def success?
          status == :success
        end

        def cancelled?
          status == :cancelled
        end

        def failed?
          status == :failed
        end
      end

      class Operation
        def initialize(operation, transform)
          @operation = operation
          @transform = transform
        end

        def wait(timeout = nil)
          result = @operation.wait(timeout)
          result && @transform.call(result)
        end
      end

      def initialize(transport: nil, base_url: nil, ca_file: nil,
                     backoff: AuthClient::DEFAULT_REVOCATION_BACKOFF,
                     sleeper: ->(seconds) { sleep(seconds) },
                     clock: -> { Time.now.utc }, refresh_lead: 60,
                     refresh_backoff: DEFAULT_REFRESH_BACKOFF,
                     callback_error_handler: AuthClient::DEFAULT_CALLBACK_ERROR_HANDLER)
        transport ||= NetHttpTransport.new(base_url: base_url, ca_file: ca_file)
        @client = AuthClient.new(
          transport,
          backoff: backoff,
          sleeper: sleeper,
          callback_error_handler: callback_error_handler
        )
        @callback_queue = Queue.new
        @clock = clock
        @refresh_lead = refresh_lead.to_f
        @refresh_backoff = refresh_backoff.first(3).map { |seconds| [seconds.to_f, 0.0].max }.freeze
        @next_refresh_at = nil
        @refresh_operation = nil
        @refresh_retry_index = 0
        @requires_login = false
        @status_message = nil
        @schedule_mutex = Mutex.new
        @callback_error_handler = callback_error_handler
      end

      def login(email:, password:, &callback)
        operation(:login, callback) do |completion|
          @client.login(email: email, password: password, &completion)
        end
      end

      def register(email:, password:, &callback)
        operation(:register, callback) do |completion|
          @client.register(email: email, password: password, &completion)
        end
      end

      def refresh(&callback)
        operation(:refresh, callback) { |completion| @client.refresh(&completion) }
      end

      def logout(&callback)
        operation(:logout, callback) { |completion| @client.logout(&completion) }
      end

      def retry_pending_revocations(&callback)
        operation(:retry_pending_revocations, callback) do |completion|
          @client.retry_pending_revocations(&completion)
        end
      end

      def cancel_pending_operations
        @client.cancel_pending_operations
        @schedule_mutex.synchronize do
          @next_refresh_at = nil
          @refresh_operation = nil
        end
        nil
      end

      def update
        start_automatic_refresh
        until @callback_queue.empty?
          callback, result = @callback_queue.pop(true)
          deliver_callback(callback, result)
        end
        nil
      end

      def authenticated?
        @client.authenticated?
      end

      def requires_login?
        @schedule_mutex.synchronize { @requires_login }
      end

      def status_message
        @schedule_mutex.synchronize { @status_message }
      end

      def authorization_headers
        @client.authorization_headers
      end

      private

      def deliver_callback(callback, result)
        return unless callback

        callback.call(result)
      rescue StandardError => error
        report_callback_error(error)
      end

      def report_callback_error(error)
        @callback_error_handler.call(error)
      rescue StandardError
        nil
      end

      def operation(kind, callback)
        internal = yield(->(result) do
          handle_completion(kind, result)
          @callback_queue << [callback, public_result(kind, result)]
        end)
        Operation.new(internal, ->(result) { public_result(kind, result) })
      end

      def handle_completion(kind, result)
        if result.success? && %i[login refresh].include?(kind)
          schedule_refresh(result)
        elsif kind == :refresh
          handle_refresh_failure(result)
        end
      end

      def public_result(kind, result)
        value = result.value
        value = public_value(kind, value) if result.success?
        error = result.error && public_error(result.error)
        Result.new(status: result.status, value: value, error: error)
      end

      def public_value(kind, value)
        return { 'authenticated' => true } if %i[login refresh].include?(kind)

        value
      end

      def public_error(error)
        status = error.respond_to?(:status) ? error.status : nil
        code = case error
               when AuthClient::PendingRevocationError
                 :pending_revocations
               when AuthClient::SessionInvalidError
                 :session_invalid
               when AuthClient::ApiError
                 transient_api_error?(error) ? :transient_error : :api_error
               when AuthClient::ContractError
                 :contract_error
               else
                 transient_error?(error) ? :transient_error : :operation_failed
               end
        AuthClient::PublicError.new(status: status, code: code)
      end

      def transient_api_error?(error)
        error.status == 408 || error.status == 429 || error.status >= 500
      end

      def transient_error?(error)
        error.is_a?(IOError) || error.is_a?(SystemCallError) || error.is_a?(Timeout::Error)
      end

      def schedule_refresh(result)
        expires_at = result.value.access_expires_at
        refresh_at = Time.parse(expires_at.to_s) - @refresh_lead
        @schedule_mutex.synchronize do
          @next_refresh_at = refresh_at
          @refresh_retry_index = 0
          @requires_login = false
          @status_message = nil
        end
      rescue ArgumentError, TypeError
        @schedule_mutex.synchronize { @next_refresh_at = nil }
      end

      def handle_refresh_failure(result)
        return unless result.failed?

        @schedule_mutex.synchronize do
          case refresh_failure_code(result.error)
          when :session_invalid
            @next_refresh_at = nil
            @refresh_retry_index = 0
            @requires_login = true
            @status_message = 'La sesión ya no es válida. Inicia sesión de nuevo.'
          when :transient_error
            if @refresh_retry_index < @refresh_backoff.length
              @next_refresh_at = @clock.call + @refresh_backoff[@refresh_retry_index]
              @refresh_retry_index += 1
              @status_message = 'No se pudo renovar la sesión. Reintentando...'
            else
              @next_refresh_at = nil
              @status_message = 'No se pudo renovar la sesión. Se detuvieron los reintentos.'
            end
          else
            @next_refresh_at = nil
            @status_message = 'No se pudo renovar la sesión. Se detuvieron los reintentos.'
          end
        end

      end

      def refresh_failure_code(error)
        return :session_invalid if error.is_a?(AuthClient::SessionInvalidError)
        return :transient_error if error.is_a?(AuthClient::ApiError) && transient_api_error?(error)
        return :transient_error if transient_error?(error)

        :other
      end

      def start_automatic_refresh
        sentinel = Object.new
        holder = { operation: sentinel, completed: false }
        due = @schedule_mutex.synchronize do
          if @next_refresh_at && @clock.call >= @next_refresh_at && @refresh_operation.nil?
            @refresh_operation = sentinel
            true
          else
            false
          end
        end
        return unless due

        operation = refresh do
          @schedule_mutex.synchronize do
            holder[:completed] = true
            @refresh_operation = nil if @refresh_operation.equal?(sentinel) ||
                                        @refresh_operation.equal?(holder[:operation])
          end
        end
        @schedule_mutex.synchronize do
          holder[:operation] = operation
          @refresh_operation = operation if @refresh_operation.equal?(sentinel) && !holder[:completed]
        end
      end
    end

    module GameAuthRuntime
      RUNTIME_MUTEX = Mutex.new

      module_function

      def configure(auth = nil, transport: nil, base_url: nil, ca_file: nil)
        replacement = auth || GameAuth.new(transport: transport, base_url: base_url, ca_file: ca_file)
        previous = runtime_mutex.synchronize do
          old_auth = @auth
          @auth = replacement
          @configuration_error = nil
          old_auth
        end
        previous.cancel_pending_operations if previous && !previous.equal?(replacement)
        true
      rescue ArgumentError
        previous = runtime_mutex.synchronize do
          old_auth = @auth
          @auth = nil
          @configuration_error = true
          old_auth
        end
        previous.cancel_pending_operations if previous
        false
      end

      def clear_configuration
        previous = runtime_mutex.synchronize do
          old_auth = @auth
          @auth = nil
          @configuration_error = nil
          old_auth
        end
        previous.cancel_pending_operations if previous
      end

      def configuration_message
        'La autenticación online no está configurada.'
      end

      def configure_from_environment
        base_url = ENV['DUNGEON_CRITTERS_API_URL']
        ca_file = ENV['DUNGEON_CRITTERS_CA_FILE']
        if base_url.to_s.strip.empty? || ca_file.to_s.strip.empty?
          clear_configuration
          return false
        end

        configure(base_url: base_url, ca_file: ca_file)
      end

      def configured?
        runtime_mutex.synchronize { !@auth.nil? }
      end

      def login(email:, password:, &callback)
        auth!.login(email: email, password: password, &callback)
      end

      def register(email:, password:, &callback)
        auth!.register(email: email, password: password, &callback)
      end

      def refresh(&callback)
        auth!.refresh(&callback)
      end

      def logout(&callback)
        auth!.logout(&callback)
      end

      def cancel_pending_operations
        auth!.cancel_pending_operations
      end

      def retry_pending_revocations(&callback)
        auth!.retry_pending_revocations(&callback)
      end

      def authenticated?
        auth!.authenticated?
      end

      def update
        auth = runtime_mutex.synchronize { @auth }
        auth&.update
      end

      def authorization_headers
        auth!.authorization_headers
      end

      def requires_login?
        auth!.requires_login?
      end

      def status_message
        auth!.status_message
      end

      def install_scene_map_hook
        return unless defined?(Scene_Map)
        return if Scene_Map < SceneMapAuthHook

        Scene_Map.prepend(SceneMapAuthHook)
      end

      def auth!
        runtime_mutex.synchronize do
          @auth || raise(ArgumentError, 'GameAuthRuntime is not configured')
        end
      end
      private_class_method :auth!

      def runtime_mutex
        RUNTIME_MUTEX
      end
      private_class_method :runtime_mutex
    end

    module SceneMapAuthHook
      def update
        result = super
        GameAuthRuntime.update
        CloudSaveRuntime.update if defined?(CloudSaveRuntime)
        result
      end
    end

    class NetHttpTransport
      def initialize(base_url:, ca_file:, open_timeout: 5, read_timeout: 15)
        @base_uri = parse_base_uri(base_url)
        @ca_file = validate_ca_file(ca_file)

        @open_timeout = open_timeout
        @read_timeout = read_timeout
      end

      def request(method:, path:, headers: {}, body: nil)
        uri = @base_uri + path
        request_class = Net::HTTP.const_get(method.to_s.capitalize)
        request = request_class.new(uri)
        headers.each { |name, value| request[name] = value }
        request.body = body if body

        Net::HTTP.start(
          uri.hostname,
          uri.port,
          use_ssl: true,
          verify_mode: OpenSSL::SSL::VERIFY_PEER,
          ca_file: @ca_file,
          open_timeout: @open_timeout,
          read_timeout: @read_timeout
        ) { |http| http.request(request) }
      end

      private

      def parse_base_uri(base_url)
        value = base_url.to_s.strip
        raise ArgumentError, 'base_url is required' if value.empty?

        uri = URI.parse(value)
        raise ArgumentError, 'base_url must use HTTPS' unless uri.scheme == 'https' && !uri.host.to_s.empty?

        uri
      rescue URI::InvalidURIError
        raise ArgumentError, 'base_url is invalid'
      end

      def validate_ca_file(ca_file)
        value = ca_file.to_s.strip
        raise ArgumentError, 'ca_file is required' if value.empty?
        raise ArgumentError, 'ca_file must be a readable, non-empty file' unless File.file?(value)
        raise ArgumentError, 'ca_file must be a readable, non-empty file' unless File.readable?(value)
        begin
          raise ArgumentError, 'ca_file must be a readable, non-empty file' if File.size(value).zero?
        rescue SystemCallError
          raise ArgumentError, 'ca_file must be a readable, non-empty file'
        end

        OpenSSL::X509::Store.new.add_file(value)
        value
      rescue OpenSSL::X509::CertificateError, OpenSSL::X509::StoreError
        raise ArgumentError, 'ca_file must contain valid PEM certificates'
      end
    end

    GameAuthRuntime.configure_from_environment
    GameAuthRuntime.install_scene_map_hook
  end
end
