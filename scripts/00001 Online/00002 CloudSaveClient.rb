# frozen_string_literal: true

require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'securerandom'
require 'time'

module DungeonCritters
  module Online
    class ThreadedAsyncTransport
      Response = Struct.new(:status, :headers, :body)

      class Operation
        def initialize(thread)
          @thread = thread
          @cancelled = false
        end

        def cancel
          @cancelled = true
        end

        def poll
          return nil if @cancelled || @thread.alive?

          @thread.value
        end
      end

      def initialize(transport)
        @transport = transport
      end

      def request_async(method:, path:, headers: {}, body: nil)
        thread = Thread.new do
          response = @transport.request(method: method, path: path, headers: headers, body: body)
          Response.new(response.code.to_i, response.to_hash, response.body)
        end
        Operation.new(thread)
      end
    end

    class CloudSaveClient
      MAX_PAYLOAD_BYTES = 256 * 1024

      class ApiError < StandardError
        attr_reader :status, :code, :version_id, :current_version_id

        def initialize(status, code: nil, conflict: false, version_id: nil, current_version_id: nil)
          @status = status
          @code = code
          @conflict = conflict
          @version_id = version_id
          @current_version_id = current_version_id
          super("cloud save API returned HTTP #{status}")
        end

        def conflict?
          @conflict
        end
      end

      class ContractError < StandardError; end
      class SessionRequiredError < StandardError; end
      class TransportError < StandardError; end
      class AccountBindingError < StandardError; end

      def initialize(transport:, authorization_headers:)
        @transport = transport
        @authorization_headers = authorization_headers
      end

      def profile
        request(:get, '/v1/me/profile')
      end

      def slots
        self.class.validate_slots(request(:get, '/v1/saves'))
      end

      def self.validate_slots(response)
        items = response.is_a?(Hash) && response['items']
        raise ContractError, 'slots response must contain an items array' unless items.is_a?(Array)
        items.each do |item|
          unless item.is_a?(Hash) && item['slot'].is_a?(Integer) &&
                 item['slot'].between?(1, 99) &&
                 (item['current_version_id'].nil? ||
                  (item['current_version_id'].is_a?(String) && !item['current_version_id'].empty?))
            raise ContractError, 'slots response contains an invalid slot'
          end
        end

        items
      end

      def upload(snapshot:, slot:, parent_version_id:, score:, game_version:, psdk_version:,
                 compatibility_id:, upload_id:)
        raise ContractError, 'save payload exceeds the upload limit' if snapshot.bytesize > MAX_PAYLOAD_BYTES

        body = {
          'upload_id' => upload_id,
          'parent_version_id' => parent_version_id,
          'game_version' => game_version,
          'psdk_version' => psdk_version,
          'compatibility_id' => compatibility_id,
          'payload_base64' => Base64.strict_encode64(snapshot),
          'payload_sha256' => Digest::SHA256.hexdigest(snapshot),
          'client_score' => score
        }
        request(:post, "/v1/saves/#{slot}/versions", body: body)
      end

      def download(slot:, version_id:)
        request(:get, "/v1/saves/#{slot}/versions/#{version_id}")
      end

      def request_async(method:, path:, body: nil)
        headers = @authorization_headers.call
        raise SessionRequiredError if !headers.is_a?(Hash) || headers['Authorization'].to_s.empty?

        headers = headers.merge('Content-Type' => 'application/json') if body
        ThreadedAsyncTransport.new(@transport).request_async(
          method: method,
          path: path,
          headers: headers.merge('Accept' => 'application/json'),
          body: body && JSON.generate(body)
        )
      end

      private

      def request(method, path, body: nil)
        headers = @authorization_headers.call
        raise SessionRequiredError if !headers.is_a?(Hash) || headers['Authorization'].to_s.empty?

        headers = headers.merge('Accept' => 'application/json')
        headers['Content-Type'] = 'application/json' if body
        response = @transport.request(
          method: method,
          path: path,
          headers: headers,
          body: body && JSON.generate(body)
        )
        status = response.respond_to?(:status) ? response.status.to_i : response.code.to_i
        raw_body = response.body.to_s
        unless status.between?(200, 299)
          begin
            details = raw_body.empty? ? {} : JSON.parse(raw_body)
          rescue JSON::ParserError
            raise ApiError.new(status)
          end
          raise ContractError, 'API error response must be an object' unless details.is_a?(Hash)

          is_conflict = status == 409 && details['status'] == 'conflict' &&
                        details['version_id'].is_a?(String) && !details['version_id'].empty?
          if is_conflict && !details['current_version_id'].nil? &&
             (!details['current_version_id'].is_a?(String) || details['current_version_id'].empty?)
            raise ContractError, 'conflict response has an invalid current version id'
          end
          raise ApiError.new(status, code: details['code'], conflict: is_conflict,
                             version_id: is_conflict ? details['version_id'] : nil,
                             current_version_id: is_conflict ? details['current_version_id'] : nil)
        end
        return {} if raw_body.empty?

        parsed = JSON.parse(raw_body)
        raise ContractError, 'API response must be an object' unless parsed.is_a?(Hash)

        parsed
      rescue JSON::ParserError => error
        raise ContractError, "API returned invalid JSON: #{error.message}"
      rescue IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => error
        raise TransportError, "#{error.class}: #{error.message}"
      end
    end

    class CloudSaveHistoryScreen
      PAGE_SIZE = 20
      VERSION_FIELDS = %w[
        version_id parent_version_id status payload_sha256 payload_size game_version
        psdk_version compatibility_id medals species_caught play_time_seconds accepted_at
      ].freeze

      attr_reader :state, :versions, :error, :next_cursor, :selected_index, :downloaded_version

      def initialize(client, slot)
        @client = client
        @slot = slot
        @state = :idle
        @versions = []
        @next_cursor = nil
        @selected_index = 0
        @operation = nil
        @request_kind = nil
        @error = nil
        @downloaded_version = nil
        @cursor_history = [nil]
        @page_index = 0
      end

      def start_load
        return false if @state == :loading

        @versions = []
        @selected_index = 0
        @cursor_history = [nil]
        @page_index = 0
        @next_cursor = nil
        @downloaded_version = nil
        @error = nil
        request_page(nil)
      end

      def update
        return false unless @state == :loading && @operation

        response = @operation.poll
        return false unless response

        @operation = nil
        raise CloudSaveClient::ApiError.new(response.status.to_i) unless response.status.to_i.between?(200, 299)

        document = JSON.parse(response.body.to_s)
        if @request_kind == :download
          require_exact_keys(document, VERSION_FIELDS + ['payload_base64'], 'save download')
          validate_version(document.reject { |key, _value| key == 'payload_base64' })
          raise CloudSaveClient::ContractError, 'payload_base64 must be a string' unless document['payload_base64'].is_a?(String)
          unless document['version_id'] == selected_version&.fetch('version_id')
            raise CloudSaveClient::ContractError, 'downloaded version does not match the selection'
          end

          @downloaded_version = document
          @state = :downloaded
        else
          require_exact_keys(document, %w[items next_cursor], 'history response')
          raise CloudSaveClient::ContractError, 'items must be an array' unless document['items'].is_a?(Array)
          cursor = document['next_cursor']
          unless cursor.nil? || cursor.is_a?(String)
            raise CloudSaveClient::ContractError, 'next_cursor must be a string or null'
          end
          @versions = document['items'].map { |version| validate_version(version) }
          @next_cursor = cursor
          @state = :ready
        end
        true
      rescue StandardError => error
        @operation = nil
        @versions = []
        @error = error.message
        @state = :error
        true
      end

      def select(delta)
        return false if @versions.empty?

        @selected_index = (@selected_index + delta).clamp(0, @versions.length - 1)
        true
      end

      def next_page
        return false unless has_next_page?

        @page_index += 1
        @cursor_history[@page_index] = @next_cursor
        request_page(@next_cursor)
      end

      def previous_page
        return false unless has_previous_page?

        @page_index -= 1
        request_page(@cursor_history[@page_index])
      end

      def has_next_page?
        @state == :ready && !@next_cursor.nil?
      end

      def has_previous_page?
        @state == :ready && @page_index.positive?
      end

      def download_selected
        version = selected_version
        return false unless version

        @error = nil
        @downloaded_version = nil
        @operation = @client.request_async(
          method: :get,
          path: "/v1/saves/#{@slot}/versions/#{version.fetch('version_id')}"
        )
        @request_kind = :download
        @state = :loading
        true
      end

      def selected_version
        @versions[@selected_index]
      end

      def discard_download
        @downloaded_version = nil
        @state = :ready if @state == :downloaded
      end

      def cancel
        @operation.cancel if @operation&.respond_to?(:cancel)
        @operation = nil
        @downloaded_version = nil
        @state = :idle
        true
      end

      private

      def request_page(cursor)
        @selected_index = 0
        @next_cursor = nil
        path = "/v1/saves/#{@slot}/versions?limit=#{PAGE_SIZE}"
        path = "#{path}&before=#{URI.encode_www_form_component(cursor)}" unless cursor.nil?
        @operation = @client.request_async(method: :get, path: path)
        @request_kind = :list
        @state = :loading
        true
      end

      def validate_version(version)
        require_exact_keys(version, VERSION_FIELDS, 'save version')
        raise CloudSaveClient::ContractError, 'invalid version id' unless version['version_id'].is_a?(String)
        unless version['parent_version_id'].nil? || version['parent_version_id'].is_a?(String)
          raise CloudSaveClient::ContractError, 'invalid parent version id'
        end
        unless %w[accepted conflict].include?(version['status'])
          raise CloudSaveClient::ContractError, 'invalid version status'
        end
        %w[payload_size medals species_caught play_time_seconds].each do |field|
          value = version[field]
          unless value.is_a?(Integer) && value >= 0
            raise CloudSaveClient::ContractError, "invalid #{field}"
          end
        end
        unless version['payload_sha256'].is_a?(String) && version['payload_sha256'].match?(/\A[0-9a-f]{64}\z/i)
          raise CloudSaveClient::ContractError, 'invalid payload hash'
        end
        %w[game_version psdk_version compatibility_id accepted_at].each do |field|
          raise CloudSaveClient::ContractError, "invalid #{field}" unless version[field].is_a?(String)
        end
        Time.iso8601(version['accepted_at'])

        version
      rescue ArgumentError
        raise CloudSaveClient::ContractError, 'invalid accepted_at'
      end

      def require_exact_keys(value, expected, label)
        raise CloudSaveClient::ContractError, "#{label} must be an object" unless value.is_a?(Hash)

        unknown = value.keys - expected
        missing = expected - value.keys
        raise CloudSaveClient::ContractError, "#{label} fields do not match the contract" unless
          unknown.empty? && missing.empty?
      end
    end

    class CloudSaveConflictComparison
      attr_reader :state, :error, :local_version, :remote_version

      def initialize(client, slot, local_version_id, expected_local: nil)
        @client = client
        @slot = slot
        @local_version_id = local_version_id
        @expected_local = expected_local
        @history = CloudSaveHistoryScreen.new(client, slot)
        @state = :idle
      end

      def start_load
        return false if @state == :loading

        @local_version = @remote_version = @error = nil
        @head_id = nil
        @seen_cursors = []
        @operation = @client.request_async(method: :get, path: '/v1/saves')
        @state = :loading
        true
      rescue StandardError => error
        @operation = nil
        @error = error.message
        @state = :error
        false
      end

      def update
        return false unless @state == :loading

        if @operation
          response = @operation.poll
          return false unless response

          @operation = nil
          raise CloudSaveClient::ApiError.new(response.status.to_i) unless response.status.to_i.between?(200, 299)

          slots = CloudSaveClient.validate_slots(JSON.parse(response.body.to_s)).select { |item| item['slot'] == @slot }
          raise CloudSaveClient::ContractError, 'cloud slot missing or duplicated' unless slots.length == 1

          @head_id = slots.first['current_version_id']
          return @state = :ready if @head_id.nil? && @local_version_id.nil?

          @history.start_load
          return true
        end

        @history.update
        raise CloudSaveClient::ContractError, @history.error if @history.state == :error
        return false unless @history.state == :ready

        @history.versions.each do |version|
          @local_version = version if version['version_id'] == @local_version_id
          @remote_version = version if version['version_id'] == @head_id
        end
        if (@local_version_id.nil? || @local_version) && (@head_id.nil? || @remote_version)
          raise CloudSaveClient::ContractError, 'local branch is not a conflict' if
            @local_version && @local_version['status'] != 'conflict'
          raise CloudSaveClient::ContractError, 'remote head is not accepted' if
            @remote_version && @remote_version['status'] != 'accepted'
          validate_local_snapshot if @local_version && @expected_local

          @state = :ready
        elsif @history.has_next_page?
          cursor = @history.next_cursor
          raise CloudSaveClient::ContractError, 'history cursor repeated' if @seen_cursors.include?(cursor)

          @seen_cursors << cursor
          @history.next_page
        else
          raise CloudSaveClient::ContractError, 'conflict branch or remote head is missing from history'
        end
        true
      rescue StandardError => error
        @operation = nil
        @error = error.message
        @state = :error
        true
      end

      def cancel
        @operation.cancel if @operation&.respond_to?(:cancel)
        @operation = nil
        @history.cancel
        @state = :idle
      end

      private

      def validate_local_snapshot
        fields = %w[payload_sha256 parent_version_id game_version psdk_version compatibility_id]
        score = @expected_local['score']
        matches = fields.all? { |field| @local_version[field] == @expected_local[field] } &&
                  score.is_a?(Hash) &&
                  %w[medals species_caught play_time_seconds].all? { |field| @local_version[field] == score[field] }
        raise CloudSaveClient::ContractError, 'local conflict does not match pending snapshot' unless matches
      end
    end

    class PendingSnapshotStore
      FORMAT_VERSION = 1

      def initialize(path:)
        @path = path
        @mutex = Mutex.new
      end

      def enqueue(slot, entry)
        @mutex.synchronize do
          document = read_document
          key = slot.to_s
          unless document['generations'].key?(key)
            document['generations'][key] = SecureRandom.hex(16)
            document['bases'].delete(key)
            document['base_hashes'].delete(key)
          end
          entry = entry.merge('generation' => document['generations'][key])
          entries = document.fetch('slots').fetch(key, [])
          in_flight = entries.select do |existing|
            existing['in_flight'] || existing['conflict'] || existing['resolving_conflict']
          end
          document['slots'][key] = in_flight + [entry]
          write_document(document)
        end
      end

      def select_loaded_snapshot(slot, payload_sha256)
        @mutex.synchronize do
          document = read_document
          key = slot.to_s
          document['generations'][key] = SecureRandom.hex(16)
          unless payload_sha256 && document['base_hashes'][key] == payload_sha256
            document['bases'].delete(key)
            document['base_hashes'].delete(key)
          end
          write_document(document)
        end
      end

      def begin_upload(slot, upload_id, resolution_parent: nil)
        @mutex.synchronize do
          document = read_document
          key = slot.to_s
          entry = document.fetch('slots').fetch(key, []).find { |item| item.fetch('upload_id') == upload_id }
          return nil unless entry

          parent = if entry['resolving_conflict']
                     resolution_parent
                   elsif entry['generation'] && entry['generation'] == document['generations'][key]
                     document['bases'][key]
                   end
          entry['parent_version_id'] = parent
          entry['in_flight'] = true
          write_document(document)
          { 'parent_version_id' => parent }
        end
      end

      def rebase_conflict(slot, upload_id, new_upload_id, expected_head_known: false, expected_head_id: nil)
        @mutex.synchronize do
          document = read_document
          entry = document.fetch('slots').fetch(slot.to_s, []).find do |item|
            item.fetch('upload_id') == upload_id && item['conflict']
          end
          return false unless entry

          entry['upload_id'] = new_upload_id
          entry['parent_version_id'] = nil
          entry['in_flight'] = false
          entry['attempts'] = 0
          entry['exhausted'] = false
          entry['conflict'] = false
          entry['resolving_conflict'] = true
          entry.delete('conflict_version_id')
          entry.delete('conflict_current_version_id')
          entry.delete('resolution_parent_version_id')
          entry['resolution_parent_version_id'] = expected_head_id if expected_head_known
          write_document(document)
          true
        end
      end

      def account_for(slot)
        @mutex.synchronize { read_document.fetch('bindings').fetch(slot.to_s, nil) }
      end

      def base_version_for(slot)
        @mutex.synchronize { read_document.fetch('bases').fetch(slot.to_s, nil) }
      end

      def acknowledge(slot, upload_id, version_id)
        @mutex.synchronize do
          document = read_document
          entries = document.fetch('slots').fetch(slot.to_s, [])
          accepted = entries.find { |entry| entry.fetch('upload_id') == upload_id }
          return false unless accepted

          entries.reject! { |entry| entry.fetch('upload_id') == upload_id }
          document['slots'].delete(slot.to_s) if entries.empty?
          if accepted['generation'] && accepted['generation'] == document['generations'][slot.to_s]
            document['bases'][slot.to_s] = version_id
            document['base_hashes'][slot.to_s] = accepted['payload_sha256']
          end
          write_document(document)
          true
        end
      end

      def bind_account(slot, account_id)
        @mutex.synchronize do
          document = read_document
          existing = document.fetch('bindings').fetch(slot.to_s, nil)
          if existing && existing != account_id
            raise CloudSaveClient::AccountBindingError, 'local save slot is bound to another account'
          end

          document['bindings'][slot.to_s] = account_id
          write_document(document)
        end
      end

      def record_restoration(slot, account_id, version_id, payload_sha256)
        @mutex.synchronize do
          document = read_document
          key = slot.to_s
          unless document.fetch('slots').fetch(key, []).empty?
            raise CloudSaveRestorer::RestoreError, 'pending uploads must be resolved before restoring'
          end
          existing = document.fetch('bindings')[key]
          if existing && existing != account_id
            raise CloudSaveRestorer::RestoreError, 'local slot is bound to another account'
          end

          result = yield
          document['bindings'][key] = account_id
          document['generations'][key] = SecureRandom.hex(16)
          document['bases'][key] = version_id
          document['base_hashes'][key] = payload_sha256
          write_document(document)
          result
        end
      end

      def entries
        @mutex.synchronize do
          read_document.fetch('slots').flat_map do |slot, values|
            values.map { |value| [Integer(slot, 10), value.dup] }
          end
        end
      end

      def update(slot, upload_id)
        @mutex.synchronize do
          document = read_document
          entry = document.fetch('slots').fetch(slot.to_s, []).find do |item|
            item.fetch('upload_id') == upload_id
          end
          return false unless entry

          yield entry
          write_document(document)
          true
        end
      end

      def delete(slot, upload_id)
        @mutex.synchronize do
          document = read_document
          entries = document.fetch('slots').fetch(slot.to_s, [])
          entries.reject! { |entry| entry.fetch('upload_id') == upload_id }
          document['slots'].delete(slot.to_s) if entries.empty?
          write_document(document)
        end
      end

      private

      def read_document
        return { 'version' => FORMAT_VERSION, 'slots' => {}, 'bindings' => {}, 'bases' => {},
                 'base_hashes' => {}, 'generations' => {} } unless File.exist?(@path)

        document = JSON.parse(File.binread(@path))
        unless document.is_a?(Hash) && document['version'] == FORMAT_VERSION &&
               document['slots'].is_a?(Hash) && (document['bindings'].nil? || document['bindings'].is_a?(Hash)) &&
               (document['bases'].nil? || document['bases'].is_a?(Hash)) &&
               (document['base_hashes'].nil? || document['base_hashes'].is_a?(Hash)) &&
               (document['generations'].nil? || document['generations'].is_a?(Hash))
          raise CloudSaveClient::ContractError, 'pending cloud-save file has an unsupported format'
        end
        document['bindings'] ||= {}
        document['bases'] ||= {}
        document['base_hashes'] ||= {}
        document['generations'] ||= {}

        document
      rescue JSON::ParserError => error
        raise CloudSaveClient::ContractError, "pending cloud-save file is invalid: #{error.message}"
      end

      def write_document(document)
        directory = File.dirname(@path)
        FileUtils.mkdir_p(directory)
        temporary_path = "#{@path}.#{SecureRandom.hex(8)}.tmp"
        File.open(temporary_path, 'wb') do |file|
          file.write(JSON.generate(document))
          file.flush
          file.fsync
        end
        File.rename(temporary_path, @path)
      ensure
        File.delete(temporary_path) if temporary_path && File.exist?(temporary_path)
      end
    end

    class CloudSaveRestorer
      MAX_PAYLOAD_BYTES = CloudSaveClient::MAX_PAYLOAD_BYTES

      class RestoreError < StandardError; end
      class ConfirmationRequiredError < RestoreError; end

      def restore(document, destination:, expected_compatibility_id:, save_header:, confirmed:)
        raise ConfirmationRequiredError, 'explicit restore confirmation is required' unless confirmed

        payload = decode_and_validate(
          document,
          expected_compatibility_id: expected_compatibility_id,
          save_header: save_header
        )
        backup_path = nil
        installed = false
        backed_up = false
        temporary_path = File.join(File.dirname(destination), ".cloud-restore-#{SecureRandom.hex(8)}.tmp")
        File.binwrite(temporary_path, payload)
        if File.exist?(destination)
          backup_prefix = "#{destination}.pre-cloud-restore-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}"
          backup_path = "#{backup_prefix}.bak"
          backup_path = "#{backup_prefix}-#{SecureRandom.hex(4)}.bak" while File.exist?(backup_path)
          File.rename(destination, backup_path)
          backed_up = true
        end
        File.rename(temporary_path, destination)
        installed = true
        raise RestoreError, 'restored file verification failed' unless File.binread(destination) == payload

        backup_path
      rescue StandardError
        if backed_up && File.exist?(backup_path)
          File.delete(destination) if File.exist?(destination)
          File.rename(backup_path, destination)
        elsif installed && File.exist?(destination)
          File.delete(destination)
        end
        raise
      ensure
        File.delete(temporary_path) if temporary_path && File.exist?(temporary_path)
      end

      private

      def decode_and_validate(document, expected_compatibility_id:, save_header:)
        raise RestoreError, 'download must be an object' unless document.is_a?(Hash)
        raise RestoreError, 'save version is incompatible with this installation' unless
          document['compatibility_id'] == expected_compatibility_id
        raise RestoreError, 'download is missing payload bytes' unless document['payload_base64'].is_a?(String)

        payload = Base64.strict_decode64(document.fetch('payload_base64'))
        unless payload.bytesize.between?(save_header.bytesize, MAX_PAYLOAD_BYTES)
          raise RestoreError, 'save payload size is invalid'
        end
        unless document['payload_size'].is_a?(Integer) && document['payload_size'] == payload.bytesize
          raise RestoreError, 'save payload size does not match metadata'
        end
        raise RestoreError, 'save header does not match this game' unless payload.start_with?(save_header)
        raise RestoreError, 'save payload hash is invalid' unless
          Digest::SHA256.hexdigest(payload) == document['payload_sha256']

        payload
      rescue ArgumentError, CloudSaveClient::ContractError, SystemCallError => error
        raise RestoreError, "save payload encoding is invalid: #{error.message}"
      end
    end

    module CloudSaveRuntime
      RETRY_INTERVAL_SECONDS = 30

      module_function

      def configure(client:, store:, score_provider:, game_version:, psdk_version:,
                    compatibility_id:, save_header: nil, remote_restore_enabled: false,
                    clock: -> { Time.now.to_f })
        runtime_mutex.synchronize do
          @client = client
          @store = store
          @score_provider = score_provider
          @game_version = game_version.to_s
          @psdk_version = psdk_version.to_s
          @compatibility_id = compatibility_id.to_s
          @save_header = save_header
          @remote_restore_enabled = remote_restore_enabled
          @clock = clock
          @worker = nil
          @last_attempt_at = nil
          @active_slot = nil
          @has_pending = syncable_entries?(store.entries)
          @slot_status = {}
          @status = if @compatibility_id.empty?
                      [:cloud_need_compat, {}]
                    else
                      [:cloud_ready, {}]
                    end
        end
        true
      end

      def configured?
        runtime_mutex.synchronize do
          !@client.nil? && !@store.nil? && !@compatibility_id.to_s.empty?
        end
      end

      def api_available?
        runtime_mutex.synchronize { !@client.nil? }
      end

      def status
        entry, store = runtime_mutex.synchronize { [@status, @store] }
        if store
          incompatible = store.entries.find do |_slot, value|
            value['exhausted'] && %w[incompatible_build compatibility_unconfigured].include?(value['error_code'])
          end
          if incompatible
            slot, pending = incompatible
            key = pending['error_code'] == 'incompatible_build' ? :cloud_incompatible_build : :cloud_server_build_missing
            return Text.get(key, slot: slot)
          end
        end
        return nil unless entry

        key, values = entry
        values = values.merge(retry: Text.get(values[:retry])) if values[:retry]
        Text.get(key, **values)
      rescue CloudSaveClient::ContractError, SystemCallError, IOError => error
        Text.get(:cloud_pending_error, error: error.message)
      end

      def client
        runtime_mutex.synchronize { @client }
      end

      def compatibility_id
        runtime_mutex.synchronize { @compatibility_id }
      end

      def save_header
        runtime_mutex.synchronize { @save_header }
      end

      def remote_restore_enabled?
        runtime_mutex.synchronize { @remote_restore_enabled == true }
      end

      def restore_version(document, slot:, account_id:)
        unless account_id.is_a?(String) && !account_id.empty? &&
               document.is_a?(Hash) && document['version_id'].is_a?(String) && !document['version_id'].empty?
          raise CloudSaveRestorer::RestoreError, 'restore account or version is invalid'
        end
        runtime_mutex.synchronize do
          raise CloudSaveRestorer::RestoreError, 'remote restore is disabled' unless @remote_restore_enabled == true
          raise CloudSaveRestorer::RestoreError, 'cloud synchronization is in progress' if @worker&.alive?

          destination = filename_for_slot(slot)
          backup = nil
          restored = false
          begin
            @store.record_restoration(slot, account_id, document['version_id'], document['payload_sha256']) do
              backup = CloudSaveRestorer.new.restore(
                document, destination: destination, expected_compatibility_id: @compatibility_id,
                save_header: @save_header, confirmed: true
              )
              restored = true
              backup
            end
          rescue StandardError
            if restored
              File.delete(destination) if File.exist?(destination)
              File.rename(backup, destination) if backup
            end
            raise
          end
        end
      end

      def local_slot
        slot_for(GamePlay::Save.save_filename)
      end

      def slot_for_filename(filename)
        slot_for(filename)
      end

      def maximum_restore_slot
        return 1 if Configs.save_config.single_save?

        Configs.save_config.unlimited_saves? ? 99 : [Configs.save_config.maximum_save_count, 99].min
      end

      def filename_for_slot(slot)
        unless slot.is_a?(Integer) && slot.between?(1, maximum_restore_slot)
          raise CloudSaveRestorer::RestoreError, 'invalid local save slot'
        end

        original_index = GamePlay::Save.save_index
        GamePlay::Save.save_index = Configs.save_config.single_save? ? 0 : slot
        GamePlay::Save.save_filename
      ensure
        GamePlay::Save.save_index = original_index unless original_index.nil?
      end

      def available_restore_filename
        return nil if Configs.save_config.single_save?

        original_index = GamePlay::Save.save_index
        maximum = Configs.save_config.unlimited_saves? ? 99 : [Configs.save_config.maximum_save_count, 99].min
        1.upto(maximum) do |index|
          GamePlay::Save.save_index = index
          filename = GamePlay::Save.save_filename
          return filename unless File.exist?(filename)
        end
        nil
      ensure
        GamePlay::Save.save_index = original_index if original_index
      end

      def slot_status(slot)
        store = runtime_mutex.synchronize { @store }
        entries = store&.entries&.select { |entry_slot, _entry| entry_slot == slot }&.map(&:last) || []
        return :conflict if entries.any? { |entry| entry['conflict'] }
        return :error if entries.any? { |entry| (entry['resolving_conflict'] || entry['in_flight']) && entry['exhausted'] }
        return :pending if entries.any? { |entry| !entry['exhausted'] }
        return :error if entries.any? { |entry| entry['exhausted'] }

        runtime_mutex.synchronize { @slot_status&.fetch(slot, :local) || :local }
      end

      def select_loaded_game(filename, state)
        return false unless configured?

        source = runtime_mutex.synchronize do
          selected = @loaded_game_sources && @loaded_game_sources[state]
          @loaded_game_sources = nil
          selected
        end
        digest = source[1] if source && source[0] == File.expand_path(filename)
        select_lineage(filename, digest)
      end

      def remember_loaded_game(filename, state, digest)
        runtime_mutex.synchronize do
          @loaded_game_sources ||= {}.compare_by_identity
          @loaded_game_sources[state] = [File.expand_path(filename), digest]
        end
      end

      def clear_loaded_game_sources
        runtime_mutex.synchronize { @loaded_game_sources = nil }
      end

      def select_loaded_snapshot(filename, payload)
        return false unless configured?

        select_lineage(filename, Digest::SHA256.hexdigest(payload))
      end

      def select_new_game(filename)
        return false unless configured?

        clear_loaded_game_sources
        select_lineage(filename, nil)
      end

      def enqueue_confirmed_snapshot(snapshot)
        return false unless configured?

        slot = slot_for(snapshot.filename)
        store = runtime_mutex.synchronize { @store }
        if runtime_mutex.synchronize { @active_slot } != slot
          store.select_loaded_snapshot(slot, nil)
          runtime_mutex.synchronize { @active_slot = slot }
        end
        score = runtime_mutex.synchronize { @score_provider.call }
        entry = {
          'upload_id' => SecureRandom.hex(16),
          'parent_version_id' => nil,
          'account_id' => nil,
          'in_flight' => false,
          'attempts' => 0,
          'exhausted' => false,
          'conflict' => false,
          'payload_base64' => Base64.strict_encode64(snapshot.data),
          'payload_sha256' => Digest::SHA256.hexdigest(snapshot.data),
          'score' => normalize_score(score),
          'game_version' => @game_version,
          'psdk_version' => @psdk_version,
          'compatibility_id' => @compatibility_id
        }
        store.enqueue(slot, entry)
        runtime_mutex.synchronize do
          entries = store.entries
          @has_pending = syncable_entries?(entries)
          (@slot_status ||= {})[slot] = :pending
          @status = entries.any? { |entry_slot, value| entry_slot == slot && value['conflict'] } ?
            [:cloud_conflict, {}] : [:cloud_queued, {}]
        end
        sync_pending(force: true)
        true
      rescue StandardError => error
        set_status(:cloud_queue_error, error: error.message)
        false
      end

      def update
        sync_pending
      end

      def retry_pending
        return false unless sync_available?

        store = runtime_mutex.synchronize { @store }
        return false unless store

        store.entries.each do |slot, entry|
          next if entry['conflict']

          store.update(slot, entry.fetch('upload_id')) do |current|
            current['attempts'] = 0
            current['exhausted'] = false
            current.delete('error_code')
          end
        end
        runtime_mutex.synchronize { @has_pending = syncable_entries?(store.entries) }
        sync_pending(force: true)
      end

      def conflict_details(slot)
        store = runtime_mutex.synchronize { @store }
        return nil unless store

        entry = store.entries.reverse.find { |entry_slot, value| entry_slot == slot && value['conflict'] }&.last
        return nil unless entry

        payload = Base64.strict_decode64(entry.fetch('payload_base64'))
        unless Digest::SHA256.hexdigest(payload) == entry.fetch('payload_sha256')
          raise CloudSaveClient::ContractError, 'pending conflict payload hash does not match'
        end

        %w[upload_id conflict_version_id parent_version_id score game_version psdk_version compatibility_id payload_sha256].to_h do |key|
          [key, entry[key]]
        end
      rescue ArgumentError => error
        raise CloudSaveClient::ContractError, "pending conflict payload is invalid: #{error.message}"
      end

      def resolve_local_conflict(slot, upload_id: nil, expected_head_known: false, expected_head_id: nil)
        store = runtime_mutex.synchronize { @store }
        return false unless store

        entry = store.entries.reverse.find do |entry_slot, value|
          entry_slot == slot && value['conflict'] && (!upload_id || value['upload_id'] == upload_id)
        end&.last
        return false unless entry

        old_upload_id = entry.fetch('upload_id')
        new_upload_id = SecureRandom.hex(16)
        return false unless store.rebase_conflict(
          slot, old_upload_id, new_upload_id,
          expected_head_known: expected_head_known, expected_head_id: expected_head_id
        )

        runtime_mutex.synchronize do
          @has_pending = true
          @last_attempt_at = nil
          (@slot_status ||= {})[slot] = :pending
          @status = [:cloud_rebasing, {}]
        end
        sync_pending(force: true)
        true
      rescue StandardError => error
        set_status(:cloud_rebase_error, error: error.message)
        false
      end

      def wait_for_idle(timeout: nil)
        worker = runtime_mutex.synchronize { @worker }
        return true unless worker

        worker.join(timeout)
        !worker.alive?
      end

      def sync_pending(force: false)
        return false unless configured?
        return false unless sync_available?

        runtime_mutex.synchronize do
          return false if @worker&.alive?
          return false unless @has_pending
          return false if !force && @last_attempt_at &&
                          @clock.call - @last_attempt_at < RETRY_INTERVAL_SECONDS

          @last_attempt_at = @clock.call
          @worker = Thread.new { synchronize_pending }
        end
        true
      end

      def sync_available?
        !defined?(GameAuthRuntime) || !GameAuthRuntime.configured? || GameAuthRuntime.email_verified?
      end
      private_class_method :sync_available?

      def slot_for(filename)
        basename = File.basename(filename.to_s)
        match = /-(\d+)(?:\.[^.]+)?\z/.match(basename)
        match ? [Integer(match[1], 10), 1].max : 1
      end
      private_class_method :slot_for

      def select_lineage(filename, payload_sha256)
        slot = slot_for(filename)
        store = runtime_mutex.synchronize { @store }
        store.select_loaded_snapshot(slot, payload_sha256)
        runtime_mutex.synchronize { @active_slot = slot }
        true
      rescue StandardError => error
        runtime_mutex.synchronize { @active_slot = nil }
        set_status(:cloud_queue_error, error: error.message)
        warn("DungeonCritters cloud save provenance failed: #{error.class}")
        false
      end
      private_class_method :select_lineage

      def normalize_score(score)
        expected = %w[medals species_caught play_time_seconds]
        unless score.is_a?(Hash) && score.keys.map(&:to_s).sort == expected.sort
          raise CloudSaveClient::ContractError, 'score provider returned an invalid score'
        end

        expected.to_h do |field|
          value = score[field] || score[field.to_sym]
          unless value.is_a?(Integer) && value >= 0
            raise CloudSaveClient::ContractError, "#{field} must be a non-negative integer"
          end

          [field, value]
        end
      end
      private_class_method :normalize_score

      def synchronize_pending
        client, store = runtime_mutex.synchronize { [@client, @store] }
        entries = store.entries.sort_by { |_slot, entry| entry['resolving_conflict'] || entry['in_flight'] ? 0 : 1 }
        entries.each do |slot, entry|
          current_entries = store.entries
          current = current_entries.find do |entry_slot, value|
            entry_slot == slot && value['upload_id'] == entry['upload_id']
          end
          next unless current && syncable_entry?(current_entries, slot, current.last)

          begin
            synchronize_entry(client, store, slot, current.last)
          rescue CloudSaveClient::AccountBindingError => error
            record_sync_failure(store, slot, current.last, error, exhausted: true)
          rescue CloudSaveClient::TransportError, CloudSaveClient::ApiError => error
            record_sync_failure(store, slot, current.last, error)
          rescue CloudSaveClient::ContractError => error
            record_sync_failure(store, slot, current.last, error, exhausted: true)
          end
        end
        runtime_mutex.synchronize do
          entries = store.entries
          @has_pending = syncable_entries?(entries)
          key = if @has_pending
                  :cloud_pending
                elsif entries.any? { |_slot, entry| entry['conflict'] }
                  :cloud_conflict
                elsif entries.any? { |_slot, entry| entry['exhausted'] }
                  :cloud_errors
                else
                  :cloud_synced
                end
          @status = [key, {}]
        end
      rescue StandardError => error
        set_status(:cloud_pending_error, error: error.message)
      end
      private_class_method :synchronize_pending

      def syncable_entries?(entries)
        entries.any? { |slot, entry| syncable_entry?(entries, slot, entry) }
      end
      private_class_method :syncable_entries?

      def syncable_entry?(entries, slot, entry)
        return false if entry['conflict'] || entry['exhausted']
        return true if entry['resolving_conflict']

        return false if entries.any? do |entry_slot, value|
          entry_slot == slot && (value['conflict'] || value['resolving_conflict'])
        end

        first_in_flight = entries.find { |entry_slot, value| entry_slot == slot && value['in_flight'] }
        !first_in_flight || first_in_flight.last['upload_id'] == entry['upload_id']
      end
      private_class_method :syncable_entry?

      def synchronize_entry(client, store, slot, entry)
        profile = client.profile
        account_id = profile.fetch('user_id')
        unless account_id.is_a?(String) && !account_id.empty?
          raise CloudSaveClient::ContractError, 'profile response has no user_id'
        end
        bound_account = store.account_for(slot)
        if bound_account && bound_account != account_id
          raise CloudSaveClient::AccountBindingError, 'local save slot is bound to another account'
        end
        store.bind_account(slot, account_id) unless bound_account
        if entry['account_id'] && entry['account_id'] != account_id
          raise CloudSaveClient::AccountBindingError, 'pending snapshot belongs to another account'
        end

        updated = store.update(slot, entry.fetch('upload_id')) do |current|
          current['account_id'] = account_id
        end
        return unless updated
        updated = store.update(slot, entry.fetch('upload_id')) do |current|
          current['attempts'] = current.fetch('attempts', 0) + 1
        end
        return unless updated
        entry['attempts'] = entry.fetch('attempts', 0) + 1
        unless entry['in_flight']
          resolution_parent = if entry['resolving_conflict']
                                if entry.key?('resolution_parent_version_id')
                                  entry['resolution_parent_version_id']
                                else
                                  client.slots.find { |remote_slot| remote_slot['slot'] == slot }&.fetch('current_version_id')
                                end
                              end
          started = store.begin_upload(slot, entry.fetch('upload_id'), resolution_parent: resolution_parent)
          return unless started

          entry['parent_version_id'] = started.fetch('parent_version_id')
          entry['in_flight'] = true
        end

        response = client.upload(
          snapshot: Base64.strict_decode64(entry.fetch('payload_base64')),
          slot: slot,
          parent_version_id: entry['parent_version_id'],
          score: entry.fetch('score'),
          game_version: entry.fetch('game_version'),
          psdk_version: entry.fetch('psdk_version'),
          compatibility_id: entry.fetch('compatibility_id'),
          upload_id: entry.fetch('upload_id')
        )
        if response['status'] == 'accepted'
          version_id = response['version_id']
          unless version_id.is_a?(String) && !version_id.empty?
            raise CloudSaveClient::ContractError, 'accepted upload has no version id'
          end
          store.acknowledge(slot, entry.fetch('upload_id'), version_id)
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :synced }
        elsif response['status'] == 'conflict' && response['version_id'].is_a?(String) &&
              !response['version_id'].empty? &&
              (response['current_version_id'].nil? ||
               (response['current_version_id'].is_a?(String) && !response['current_version_id'].empty?))
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['in_flight'] = false
            current['conflict'] = true
            current['resolving_conflict'] = false
            current['conflict_version_id'] = response['version_id']
            current['conflict_current_version_id'] = response['current_version_id']
          end
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :conflict }
          set_status(:cloud_conflict_history)
          return
        else
          raise CloudSaveClient::ContractError, 'upload response has an invalid status or version id'
        end
      rescue CloudSaveClient::ApiError => error
        if error.conflict?
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['in_flight'] = false
            current['conflict'] = true
            current['resolving_conflict'] = false
            current['conflict_version_id'] = error.version_id
            current['conflict_current_version_id'] = error.current_version_id
          end
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :conflict }
          set_status(:cloud_conflict_history)
        elsif (error.status == 422 && error.code == 'incompatible_build') ||
              (error.status == 503 && error.code == 'compatibility_unconfigured')
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['exhausted'] = true
            current['error_code'] = error.code
            current['in_flight'] = false
          end
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :error }
        elsif error.status < 500 && error.status != 401 && error.status != 429
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['exhausted'] = true
          end
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :error }
          set_status(:cloud_http_error, status: error.status)
        else
          raise
        end

      end
      private_class_method :synchronize_entry

      def record_sync_failure(store, slot, entry, error, exhausted: false)
        store.update(slot, entry.fetch('upload_id')) do |current|
          current['attempts'] = current.fetch('attempts', 0) + 1 if
            current.fetch('attempts', 0) == entry.fetch('attempts', 0)
          current['exhausted'] = exhausted
        end
        runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :error }
        retry_message = exhausted ? :retry_manual : :retry_automatic
        set_status(:cloud_sync_error, error: error.message, retry: retry_message)
      end
      private_class_method :record_sync_failure

      def reset_configuration
        runtime_mutex.synchronize do
          @client = nil
          @store = nil
          @worker = nil
          @has_pending = false
          @remote_restore_enabled = false
          @loaded_game_sources = nil
          @slot_status = {}
          @status = [:cloud_unconfigured, {}]
        end
      end

      def set_status(key, **values)
        runtime_mutex.synchronize { @status = [key, values] }
      end
      private_class_method :set_status

      def runtime_mutex
        @runtime_mutex ||= Mutex.new
      end
      private_class_method :runtime_mutex
    end

    module LoadedGameProvenance
      def create_new_game
        CloudSaveRuntime.select_new_game(GamePlay::Save.save_filename)
        super
      end

      private

      def load_all_saves
        CloudSaveRuntime.clear_loaded_game_sources
        super
      end

      def load_game
        CloudSaveRuntime.select_loaded_game(GamePlay::Save.save_filename, @all_saves[@index])
        super
      end
    end

    module SaveLoadProvenance
      def load(filename = nil, no_load_parameter: false)
        return super unless CloudSaveRuntime.configured?

        source = filename || save_filename
        before = provenance_digest(source)
        state = super
        after = provenance_digest(source) if state && before
        CloudSaveRuntime.remember_loaded_game(source, state, before) if before && before == after
        state
      end

      private

      def provenance_digest(filename)
        return nil unless File.file?(filename)

        Digest::SHA256.file(filename).hexdigest
      rescue IOError, SystemCallError => error
        warn("DungeonCritters could not identify loaded save: #{error.class}")
        nil
      end
    end

    if defined?(GamePlay::Load) && defined?(GamePlay::Save)
      GamePlay::Load.prepend(LoadedGameProvenance) unless GamePlay::Load.ancestors.include?(LoadedGameProvenance)
      GamePlay::Save.singleton_class.prepend(SaveLoadProvenance) unless
        GamePlay::Save.singleton_class.ancestors.include?(SaveLoadProvenance)
    end

    def self.configure_cloud_saves_from_environment
      base_url = ENV['DUNGEON_CRITTERS_API_URL']
      ca_file = ENV['DUNGEON_CRITTERS_CA_FILE']
      compatibility_id = ENV['DUNGEON_CRITTERS_COMPATIBILITY_ID']
      if [base_url, ca_file].any? { |value| value.to_s.strip.empty? }
        CloudSaveRuntime.reset_configuration
        return false
      end

      transport = NetHttpTransport.new(base_url: base_url, ca_file: ca_file)
      app_data = ENV['APPDATA'].to_s
      data_root = app_data.empty? ? File.join(Dir.home, '.dungeon-critters') : File.join(app_data, 'Dungeon Critters')
      CloudSaveRuntime.configure(
        client: CloudSaveClient.new(
          transport: transport,
          authorization_headers: -> { GameAuthRuntime.authorization_headers }
        ),
        store: PendingSnapshotStore.new(path: File.join(data_root, 'cloud-save-pending.json')),
        score_provider: lambda {
          {
            'medals' => $trainer.badge_counter,
            'species_caught' => $pokedex.creature_caught,
            'play_time_seconds' => $trainer.play_time
          }
        },
        game_version: Configs.infos.game_version,
        psdk_version: PSDK_VERSION,
        compatibility_id: compatibility_id.to_s.strip,
        save_header: Configs.save_config.save_header,
        remote_restore_enabled: staging_restore_enabled?(base_url, ENV['DUNGEON_CRITTERS_STAGING_RESTORE'])
      )
      true
    rescue ArgumentError => error
      CloudSaveRuntime.reset_configuration
      warn("DungeonCritters cloud saves are not configured: #{error.message}")
      false
    end

    def self.staging_restore_enabled?(base_url, setting)
      return false if setting.nil? || setting == '' || setting == 'false'
      raise ArgumentError, 'invalid staging restore setting' unless setting == 'true'

      uri = URI.parse(base_url)
      unless uri.scheme == 'https' && uri.host == 'dungeon-critters-staging.onrender.com' &&
             uri.port == 443 && ['', '/'].include?(uri.path) && !uri.userinfo && !uri.query && !uri.fragment
        warn('DungeonCritters staging restore is unavailable for this API URL')
        return false
      end
      true
    rescue URI::InvalidURIError => error
      raise ArgumentError, "invalid API URL: #{error.message}"
    end

    def self.configure_leaderboard_from_environment
      base_url = ENV['DUNGEON_CRITTERS_API_URL']
      ca_file = ENV['DUNGEON_CRITTERS_CA_FILE']
      if [base_url, ca_file].any? { |value| value.to_s.strip.empty? } ||
         !defined?(LeaderboardMenuEntry) || !defined?(ThreadedAsyncTransport)
        LeaderboardMenuEntry.configure(nil) if defined?(LeaderboardMenuEntry)
        return false
      end

      transport = NetHttpTransport.new(base_url: base_url, ca_file: ca_file)
      LeaderboardMenuEntry.configure(ThreadedAsyncTransport.new(transport))
      true
    rescue ArgumentError => error
      warn("DungeonCritters leaderboard is not configured: #{error.message}")
      false
    end

    self.configure_cloud_saves_from_environment if defined?(GameAuthRuntime) && defined?(NetHttpTransport)
    self.configure_leaderboard_from_environment if defined?(GameAuthRuntime) && defined?(NetHttpTransport)
  end
end
