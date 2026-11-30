# frozen_string_literal: true

require 'json'
require 'net/http'
require 'openssl'
require 'thread'
require 'timeout'
require 'uri'

module DungeonCritters
  module Online
    class HttpsLeaderboardTransport
      Response = Struct.new(:status, :headers, :body)

      class Operation
        def initialize(&work)
          @mutex = Mutex.new
          @cancelled = false
          @results = Queue.new
          @thread = Thread.new do
            result = begin
              work.call
            rescue StandardError => exception
              exception
            end
            enqueue(result)
          end
          @thread.abort_on_exception = false
        end

        def poll
          @results.pop(true)
        rescue ThreadError
          nil
        end

        def cancel
          @mutex.synchronize { @cancelled = true }
        end

        private

        def enqueue(result)
          cancelled = @mutex.synchronize { @cancelled }
          @results << result unless cancelled
        end
      end

      def initialize(base_url:, ca_file:, open_timeout: 4, read_timeout: 8, total_timeout: 10)
        @base_uri = URI(base_url)
        unless @base_uri.is_a?(URI::HTTPS) && @base_uri.host && !@base_uri.host.empty?
          raise ArgumentError, 'base_url must use HTTPS and include a host'
        end
        unless File.file?(ca_file) && File.readable?(ca_file) && !File.zero?(ca_file)
          raise ArgumentError, 'ca_file must be a readable non-empty file'
        end

        @ca_file = ca_file
        @open_timeout = open_timeout
        @read_timeout = read_timeout
        @total_timeout = total_timeout
      rescue URI::InvalidURIError
        raise ArgumentError, 'base_url must be a valid HTTPS URL'
      end

      def request_async(method:, path:, headers: {})
        raise ArgumentError, 'only GET is supported' unless method == :get
        raise ArgumentError, 'path must be an absolute API path' unless path.start_with?('/')

        Operation.new do
          request = Net::HTTP::Get.new(path)
          headers.each { |name, value| request[name] = value }
          response = Timeout.timeout(@total_timeout) do
            http = Net::HTTP.new(@base_uri.host, @base_uri.port)
            http.use_ssl = true
            http.verify_mode = OpenSSL::SSL::VERIFY_PEER
            http.ca_file = @ca_file
            http.open_timeout = @open_timeout
            http.read_timeout = @read_timeout
            http.request(request)
          end
          Response.new(response.code.to_i, response.each_header.to_h, response.body)
        end
      end
    end

    class LeaderboardScreen
      PAGE_SIZE = 20
      PUBLIC_FIELDS = %w[
        position alias medals species_caught play_time_seconds accepted_at
      ].freeze

      class InvalidResponse < StandardError; end

      attr_reader :rows, :state, :error, :next_cursor

      def initialize(transport)
        @transport = transport
        @rows = []
        @state = :idle
        @error = nil
        @operation = nil
        @before_cursor = nil
        @page_cursors = [nil]
        @page_index = 0
      end

      def start_load(before: nil, reset_history: before.nil?)
        cancel_operation
        @rows = []
        @state = :loading
        @error = nil
        if reset_history
          @page_cursors = [nil]
          @page_index = 0
        end
        @operation = @transport.request_async(
          method: :get,
          path: leaderboard_path(before),
          headers: { 'Accept' => 'application/json' }
        )
        true
      rescue StandardError => exception
        fail_load(exception)
        false
      end

      def update
        return false unless @operation

        result = @operation.poll
        return true if result.nil?

        @operation = nil
        if result.is_a?(Exception)
          fail_load(result)
        else
          consume_response(result)
        end
        true
      end

      def next_page
        return false unless @next_cursor

        @page_cursors = @page_cursors.first(@page_index + 1) << @next_cursor
        @page_index += 1
        start_load(before: @next_cursor, reset_history: false)
      end

      def previous_page
        return false if @page_index.zero?

        @page_index -= 1
        start_load(before: @page_cursors[@page_index], reset_history: false)
      end

      def has_next_page?
        !@next_cursor.nil?
      end

      def has_previous_page?
        @page_index.positive?
      end

      def cancel
        return false unless @operation

        cancel_operation
        @rows = []
        @state = :idle
        @error = nil
        true
      end

      def loading?
        @state == :loading
      end

      def ready?
        @state == :ready
      end

      def error?
        @state == :error
      end

      private

      def leaderboard_path(before)
        path = "/v1/leaderboard?limit=#{PAGE_SIZE}"
        path += "&before=#{URI.encode_www_form_component(before)}" if before
        path
      end

      def consume_response(response)
        unless response.status == 200
          raise InvalidResponse, "leaderboard request failed with #{response.status}"
        end

        payload = parse_json(response.body)
        validate_response(payload)
        @rows = payload['items'].map { |entry| public_row(entry) }
        @next_cursor = payload['next_cursor']
        @state = :ready
        @error = nil
      rescue StandardError => exception
        fail_load(exception)
      end

      def fail_load(exception)
        @state = :error
        @error = exception.message
        false
      end

      def cancel_operation
        @operation&.cancel
        @operation = nil
      end

      def parse_json(body)
        JSON.parse(body)
      rescue JSON::ParserError => error
        raise InvalidResponse, "leaderboard response is not valid JSON: #{error.message}"
      end

      def validate_response(payload)
        require_hash(payload, 'leaderboard response')
        require_exact_keys(payload, %w[items next_cursor], 'leaderboard response')
        require_array(payload['items'], 'leaderboard.items')
        unless payload['next_cursor'].nil? || payload['next_cursor'].is_a?(String)
          raise InvalidResponse, 'leaderboard.next_cursor must be a string or null'
        end
        payload['items'].each_with_index { |entry, index| validate_entry(entry, index) }
      end

      def validate_entry(entry, index)
        path = "leaderboard.items[#{index}]"
        require_hash(entry, path)
        require_exact_keys(entry, PUBLIC_FIELDS, path)
        require_integer(entry['position'], "#{path}.position")
        require_integer(entry['medals'], "#{path}.medals")
        require_integer(entry['species_caught'], "#{path}.species_caught")
        require_integer(entry['play_time_seconds'], "#{path}.play_time_seconds")
        require_string(entry['alias'], "#{path}.alias")
        require_string(entry['accepted_at'], "#{path}.accepted_at")
        %w[position medals species_caught play_time_seconds].each do |field|
          raise InvalidResponse, "#{path}.#{field} must be non-negative" if entry[field].negative?
        end
      end

      def public_row(entry)
        entry.slice(*PUBLIC_FIELDS).transform_keys(&:to_sym).tap do |row|
          row[:play_time] = format_play_time(row.delete(:play_time_seconds))
        end
      end

      def format_play_time(seconds)
        hours, remainder = seconds.divmod(3600)
        minutes, seconds = remainder.divmod(60)
        format('%02d:%02d:%02d', hours, minutes, seconds)
      end

      def require_exact_keys(hash, expected, path)
        unknown = hash.keys - expected
        missing = expected.reject { |key| hash.key?(key) }
        raise InvalidResponse, "#{path} has unknown fields: #{unknown.join(', ')}" unless unknown.empty?
        raise InvalidResponse, "#{path} is missing fields: #{missing.join(', ')}" unless missing.empty?
      end

      def require_hash(value, path)
        raise InvalidResponse, "#{path} must be an object" unless value.is_a?(Hash)
      end

      def require_array(value, path)
        raise InvalidResponse, "#{path} must be an array" unless value.is_a?(Array)
      end

      def require_integer(value, path)
        raise InvalidResponse, "#{path} must be an integer" unless value.is_a?(Integer)
      end

      def require_string(value, path)
        raise InvalidResponse, "#{path} must be a string" unless value.is_a?(String)
      end
    end
  end
end

if defined?(SpriteStack)
  module UI
    class Leaderboard < SpriteStack
      VISIBLE_ROWS = 8

      def initialize(viewport, screen)
        super(viewport, 0, 0, default_cache: :interface)
        @screen = screen
        @status = add_text(8, 4, 304, 16, '', color: 0)
        @rows = Array.new(VISIBLE_ROWS) do |index|
          add_text(8, 24 + index * 20, 304, 16, '', color: 0)
        end
        refresh
      end

      def refresh
        @status.text = status_text
        @rows.each_with_index do |text, index|
          row = @screen.rows[index]
          text.visible = !row.nil?
          next unless row

          text.text = format(
            '%3d %-20s %2d %3d %8s %s',
            row[:position],
            row[:alias],
            row[:medals],
            row[:species_caught],
            row[:play_time],
            row[:accepted_at][0, 10]
          )
        end
      end

      private

      def status_text
        return 'Cargando clasificación...' if @screen.loading?
        return "No se pudo cargar la clasificación: #{@screen.error}" if @screen.error?
        return 'No hay resultados públicos.' if @screen.rows.empty?

        'Clasificación pública'
      end
    end
  end

  if defined?(GamePlay::BaseCleanUpdate) && defined?(UI::Leaderboard)
    module DungeonCritters
      module Online
        class LeaderboardScene < GamePlay::BaseCleanUpdate
          attr_reader :screen

          def initialize(transport)
            super()
            @screen = LeaderboardScreen.new(transport)
          end

          def update_graphics
            @screen.update
            @ui.refresh
            true
          end

          private

          def create_graphics
            super
            @screen.start_load
            @ui = UI::Leaderboard.new(@viewport, @screen)
          end

          def main_end
            @screen.cancel
            super
          end
        end
      end
    end
  end
end

module DungeonCritters
  module Online
    module LeaderboardMenuEntry
      module_function

      def configure(transport)
        @transport = transport
      end

      def configure_from_environment
        base_url = ENV['DUNGEON_CRITTERS_API_URL']
        ca_file = ENV['DUNGEON_CRITTERS_CA_FILE']
        return false if base_url.to_s.strip.empty? || ca_file.to_s.strip.empty?

        configure(
          HttpsLeaderboardTransport.new(base_url: base_url, ca_file: ca_file)
        )
        true
      rescue ArgumentError
        @transport = nil
        false
      end

      def configured?
        !@transport.nil?
      end

      def open(menu_scene)
        return false unless configured?

        menu_scene.call_scene(LeaderboardScene, @transport)
      end

      def register_with(menu_class)
        entry = self
        menu_class.class_eval do
          define_method(:open_leaderboard) { entry.open(self) }
        end
        menu_class.register_button(:open_leaderboard) { entry.configured? }
      end
    end
  end
end

if defined?(GamePlay::Menu) && defined?(GamePlay::BaseCleanUpdate) && defined?(UI::Leaderboard)
  DungeonCritters::Online::LeaderboardMenuEntry.configure_from_environment
  DungeonCritters::Online::LeaderboardMenuEntry.register_with(GamePlay::Menu)
end
