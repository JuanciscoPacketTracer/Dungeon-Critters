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
        attr_reader :status

        def initialize(status)
          @status = status
          super("cloud save API returned HTTP #{status}")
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
        response = request(:get, '/v1/saves')
        items = response['items']
        raise ContractError, 'slots response must contain an items array' unless items.is_a?(Array)
        items.each do |item|
          unless item.is_a?(Hash) && item['slot'].is_a?(Integer) &&
                 item['slot'].between?(1, 99) &&
                 (item['current_version_id'].nil? || item['current_version_id'].is_a?(String))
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
        raise ApiError.new(status) unless status.between?(200, 299)

        raw_body = response.body.to_s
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

    class PendingSnapshotStore
      FORMAT_VERSION = 1

      def initialize(path:)
        @path = path
        @mutex = Mutex.new
      end

      def enqueue(slot, entry)
        @mutex.synchronize do
          document = read_document
          entries = document.fetch('slots').fetch(slot.to_s, [])
          in_flight = entries.select { |existing| existing['in_flight'] || existing['conflict'] }
          document['slots'][slot.to_s] = in_flight + [entry]
          write_document(document)
        end
      end

      def rebase_conflict(slot, upload_id, new_upload_id)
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
          write_document(document)
          true
        end
      end

      def account_for(slot)
        @mutex.synchronize { read_document.fetch('bindings').fetch(slot.to_s, nil) }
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
        return { 'version' => FORMAT_VERSION, 'slots' => {}, 'bindings' => {} } unless File.exist?(@path)

        document = JSON.parse(File.binread(@path))
        unless document.is_a?(Hash) && document['version'] == FORMAT_VERSION &&
               document['slots'].is_a?(Hash) && (document['bindings'].nil? || document['bindings'].is_a?(Hash))
          raise ContractError, 'pending cloud-save file has an unsupported format'
        end
        document['bindings'] ||= {}

        document
      rescue JSON::ParserError => error
        raise ContractError, "pending cloud-save file is invalid: #{error.message}"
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
        temporary_path = "#{destination}.cloud-restore-#{SecureRandom.hex(8)}.tmp"
        File.binwrite(temporary_path, payload)
        if File.exist?(destination)
          backup_path = "#{destination}.pre-cloud-restore-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}"
          backup_path = "#{backup_path}-#{SecureRandom.hex(4)}" while File.exist?(backup_path)
          File.rename(destination, backup_path)
        end
        File.rename(temporary_path, destination)
        raise RestoreError, 'restored file verification failed' unless File.binread(destination) == payload

        backup_path
      rescue StandardError
        if backup_path && File.exist?(backup_path)
          File.delete(destination) if File.exist?(destination)
          File.rename(backup_path, destination)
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
      MAX_AUTOMATIC_RETRIES = 3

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
          @has_pending = syncable_entries?(store.entries)
          @slot_status = {}
          @status = if @compatibility_id.empty?
                      'La sincronización de partidas requiere una compatibilidad configurada.'
                    else
                      'La sincronización en la nube está lista.'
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
        runtime_mutex.synchronize { @status }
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

      def local_slot
        slot_for(GamePlay::Save.save_filename)
      end

      def slot_for_filename(filename)
        slot_for(filename)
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
        return :pending if entries.any? { |entry| !entry['conflict'] && !entry['exhausted'] }
        return :conflict if entries.any? { |entry| entry['conflict'] }
        return :error if entries.any? { |entry| entry['exhausted'] }

        runtime_mutex.synchronize { @slot_status&.fetch(slot, :local) || :local }
      end

      def enqueue_confirmed_snapshot(snapshot)
        return false unless configured?

        slot = slot_for(snapshot.filename)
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
        store = runtime_mutex.synchronize { @store }
        store.enqueue(slot, entry)
        runtime_mutex.synchronize do
          @has_pending = true
          (@slot_status ||= {})[slot] = :pending
          @status = 'Guardado local confirmado; sincronización pendiente.'
        end
        sync_pending(force: true)
        true
      rescue StandardError => error
        set_status("Guardado local confirmado; cola en la nube no disponible: #{error.message}")
        false
      end

      def update
        sync_pending
      end

      def retry_pending
        store = runtime_mutex.synchronize { @store }
        return false unless store

        store.entries.each do |slot, entry|
          next if entry['conflict']

          store.update(slot, entry.fetch('upload_id')) do |current|
            current['attempts'] = 0
            current['exhausted'] = false
          end
        end
        runtime_mutex.synchronize { @has_pending = syncable_entries?(store.entries) }
        sync_pending(force: true)
      end

      def resolve_local_conflict(slot)
        store = runtime_mutex.synchronize { @store }
        return false unless store

        entry = store.entries.reverse.find { |entry_slot, value| entry_slot == slot && value['conflict'] }&.last
        return false unless entry

        old_upload_id = entry.fetch('upload_id')
        new_upload_id = SecureRandom.hex(16)
        return false unless store.rebase_conflict(slot, old_upload_id, new_upload_id)

        runtime_mutex.synchronize do
          @has_pending = true
          @last_attempt_at = nil
          (@slot_status ||= {})[slot] = :pending
          @status = 'Preparando una nueva versión desde la rama local...'
        end
        sync_pending(force: true)
        true
      rescue StandardError => error
        set_status("No se pudo preparar la rama local: #{error.message}")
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

      def slot_for(filename)
        basename = File.basename(filename.to_s)
        match = /-(\d+)(?:\.[^.]+)?\z/.match(basename)
        match ? [Integer(match[1], 10), 1].max : 1
      end
      private_class_method :slot_for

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
        store.entries.each do |slot, entry|
          next if entry['conflict'] || entry['exhausted']

          begin
            synchronize_entry(client, store, slot, entry)
          rescue CloudSaveClient::AccountBindingError => error
            record_sync_failure(store, slot, entry, error, exhausted: true)
          rescue CloudSaveClient::TransportError, CloudSaveClient::ApiError => error
            record_sync_failure(store, slot, entry, error)
          rescue CloudSaveClient::ContractError => error
            record_sync_failure(store, slot, entry, error, exhausted: true)
          end
        end
        entries = store.entries
        pending = syncable_entries?(entries)
        runtime_mutex.synchronize { @has_pending = pending }
        if pending
          set_status('Hay sincronizaciones pendientes.')
        elsif entries.any? { |_slot, entry| entry['conflict'] }
          set_status('Conflicto de nube: conserva ambas versiones; usa la rama local para avanzar.')
        elsif entries.any? { |_slot, entry| entry['exhausted'] }
          set_status('Hay errores de sincronización que requieren reintento manual.')
        else
          set_status('Partida sincronizada con la nube.')
        end
      rescue StandardError => error
        set_status("Sincronización pendiente: #{error.message}")
      end
      private_class_method :synchronize_pending

      def syncable_entries?(entries)
        entries.any? { |_slot, entry| !entry['conflict'] && !entry['exhausted'] }
      end
      private_class_method :syncable_entries?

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

        store.update(slot, entry.fetch('upload_id')) do |current|
          current['account_id'] = account_id
        end
        store.update(slot, entry.fetch('upload_id')) do |current|
          current['attempts'] = current.fetch('attempts', 0) + 1
        end
        entry['attempts'] = entry.fetch('attempts', 0) + 1
        unless entry['in_flight']
          current_version_id = client.slots.find do |remote_slot|
            remote_slot['slot'].to_i == slot
          end&.fetch('current_version_id')
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['parent_version_id'] = current_version_id
            current['in_flight'] = true
          end
          entry['parent_version_id'] = current_version_id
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
          store.delete(slot, entry.fetch('upload_id'))
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :synced }
        else
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['in_flight'] = false
            current['conflict'] = true
          end
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :conflict }
          set_status('Conflicto de nube: conserva ambas versiones y revisa el historial.')
          return
        end
      rescue CloudSaveClient::ApiError => error
        if error.status == 409
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['in_flight'] = false
            current['conflict'] = true
          end
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :conflict }
          set_status('Conflicto de nube: conserva ambas versiones y revisa el historial.')
        elsif error.status < 500 && error.status != 429
          store.update(slot, entry.fetch('upload_id')) do |current|
            current['exhausted'] = true
          end
          runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :error }
          set_status("Error de sincronización (HTTP #{error.status}); reintenta manualmente.")
        else
          raise
        end

      end
      private_class_method :synchronize_entry

      def record_sync_failure(store, slot, entry, error, exhausted: false)
        store.update(slot, entry.fetch('upload_id')) do |current|
          current['attempts'] = current.fetch('attempts', 0) + 1 if
            current.fetch('attempts', 0) == entry.fetch('attempts', 0)
          current['exhausted'] = exhausted || current.fetch('attempts', 0) >= MAX_AUTOMATIC_RETRIES
        end
        runtime_mutex.synchronize { (@slot_status ||= {})[slot] = :error }
        retry_message = exhausted ? 'reintenta manualmente.' : 'se reintentará automáticamente.'
        set_status("Error de sincronización: #{error.message}; #{retry_message}")
      end
      private_class_method :record_sync_failure

      def reset_configuration
        runtime_mutex.synchronize do
          @client = nil
          @store = nil
          @worker = nil
          @has_pending = false
          @slot_status = {}
          @status = 'La sincronización en la nube no está configurada.'
        end
      end

      def set_status(message)
        runtime_mutex.synchronize { @status = message }
      end
      private_class_method :set_status

      def runtime_mutex
        @runtime_mutex ||= Mutex.new
      end
      private_class_method :runtime_mutex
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
        remote_restore_enabled: false
      )
      true
    rescue ArgumentError => error
      CloudSaveRuntime.reset_configuration
      warn("DungeonCritters cloud saves are not configured: #{error.message}")
      false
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
