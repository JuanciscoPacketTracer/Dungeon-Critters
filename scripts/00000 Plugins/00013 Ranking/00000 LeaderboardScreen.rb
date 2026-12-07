# frozen_string_literal: true

require 'json'
require 'time'
require 'uri'

module DungeonCritters
  module Online
    class LeaderboardScreen
      PAGE_SIZE = 20
      ENTRY_FIELDS = %w[position alias medals species_caught play_time_seconds accepted_at is_self].freeze

      attr_reader :state, :rows, :error, :next_cursor

      def initialize(transport, authorization_headers: -> { {} })
        @transport = transport
        @authorization_headers = authorization_headers
        @state = :idle
        @rows = []
        @cursor_history = [nil]
        @page_index = 0
        @next_cursor = nil
        @operation = nil
        @error = nil
      end

      def start_load
        return false if @state == :loading

        @cursor_history = [nil]
        @page_index = 0
        request_page(nil)
      end

      def update
        return false unless @state == :loading && @operation

        response = @operation.poll
        return false unless response

        @operation = nil
        consume_response(response)
        true
      rescue StandardError => error
        @operation = nil
        @rows = []
        @next_cursor = nil
        @error = "No se pudo consultar el ranking: #{error.message}"
        @state = :error
        true
      end

      def cancel
        @operation.cancel if @operation&.respond_to?(:cancel)
        @operation = nil
        @rows = []
        @next_cursor = nil
        @error = nil
        @state = :idle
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

      def request_page(cursor)
        @rows = []
        @error = nil
        @next_cursor = nil
        @state = :loading
        query = { 'limit' => PAGE_SIZE }
        query['before'] = cursor unless cursor.nil?
        @operation = @transport.request_async(
          method: :get,
          path: "/v1/leaderboard?#{URI.encode_www_form(query)}",
          headers: @authorization_headers.call.merge('Accept' => 'application/json')
        )
        true
      end

      def consume_response(response)
        status = response.status.to_i
        unless status.between?(200, 299)
          raise ApiResponseError, "HTTP #{status}"
        end

        document = JSON.parse(response.body.to_s)
        require_exact_keys(document, %w[items next_cursor], 'ranking response')
        raise ContractError, 'items must be an array' unless document['items'].is_a?(Array)
        cursor = document['next_cursor']
        raise ContractError, 'next_cursor must be a string or null' unless cursor.nil? || cursor.is_a?(String)

        rows = document['items'].map { |item| normalize_entry(item) }
        @rows = rows
        @next_cursor = cursor
        @state = :ready
      end

      def normalize_entry(entry)
        require_exact_keys(entry, ENTRY_FIELDS, 'leaderboard entry')
        integer_fields = %w[position medals species_caught play_time_seconds]
        integer_fields.each do |field|
          value = entry[field]
          raise ContractError, "#{field} must be a non-negative integer" unless value.is_a?(Integer) && value >= 0
        end
        raise ContractError, 'position must be positive' unless entry['position'].positive?
        raise ContractError, 'alias must be a string' unless entry['alias'].is_a?(String)
        raise ContractError, 'is_self must be a boolean' unless [true, false].include?(entry['is_self'])
        raise ContractError, 'accepted_at must be a timestamp' unless entry['accepted_at'].is_a?(String)

        Time.iso8601(entry['accepted_at'])
        {
          position: entry['position'],
          alias: entry['alias'],
          medals: entry['medals'],
          species_caught: entry['species_caught'],
          play_time: format_play_time(entry['play_time_seconds']),
          accepted_at: entry['accepted_at'],
          is_self: entry['is_self']
        }
      rescue ArgumentError
        raise ContractError, 'accepted_at must be a timestamp'
      end

      def format_play_time(seconds)
        hours, remainder = seconds.divmod(3_600)
        minutes, seconds = remainder.divmod(60)
        format('%02d:%02d:%02d', hours, minutes, seconds)
      end

      def require_exact_keys(value, expected, label)
        raise ContractError, "#{label} must be an object" unless value.is_a?(Hash)

        unknown = value.keys - expected
        missing = expected - value.keys
        details = []
        details << "unknown fields: #{unknown.sort.join(', ')}" unless unknown.empty?
        details << "missing fields: #{missing.sort.join(', ')}" unless missing.empty?
        raise ContractError, details.join('; ') unless details.empty?
      end

      class ApiResponseError < StandardError; end
      class ContractError < StandardError; end
    end

    class LeaderboardMenuEntry
      class << self
        attr_reader :transport

        def configure(transport)
          @transport = transport
        end

        def register_with(menu)
          menu.register_button(:open_leaderboard) { !@transport.nil? }
          menu.prepend(MenuMethods) unless menu.ancestors.include?(MenuMethods)
        end
      end

      module MenuMethods
        def open_leaderboard
          call_scene(LeaderboardScene, LeaderboardMenuEntry.transport)
        end
      end
    end

    if defined?(GamePlay::Menu)
      LeaderboardMenuEntry.register_with(GamePlay::Menu)
    end

    self.configure_leaderboard_from_environment if
      defined?(DungeonCritters::Online::NetHttpTransport) &&
      DungeonCritters::Online.respond_to?(:configure_leaderboard_from_environment)

    if defined?(GamePlay::BaseCleanUpdate)
      class LeaderboardScene < GamePlay::BaseCleanUpdate
        attr_reader :screen

        def initialize(transport)
          super()
          @screen = LeaderboardScreen.new(
            transport,
            authorization_headers: lambda {
              if defined?(GameAuthRuntime) && GameAuthRuntime.configured? && GameAuthRuntime.authenticated?
                GameAuthRuntime.authorization_headers
              else
                {}
              end
            }
          )
        end

        def update_inputs
          return close if Input.trigger?(:B)
          return @screen.start_load if Input.trigger?(:A) && @screen.error?
          return scroll_rows(-1) if Input.trigger?(:UP) && @visible_offset.positive?
          return scroll_rows(1) if Input.trigger?(:DOWN) && @visible_offset < @screen.rows.length - 8
          return navigate_page(-1) if Input.trigger?(:LEFT) && @screen.has_previous_page?
          return navigate_page(1) if Input.trigger?(:RIGHT) && @screen.has_next_page?

          true
        end

        def update_graphics
          @screen.update
          @status_text.text = status_text if @status_text
          @row_texts&.each_with_index do |text, index|
            row = @screen.rows[@visible_offset + index]
            text.text = row ? row_text(row) : ''
          end
          @page_text.text = page_text if @page_text
        end

        private

        def create_graphics
          create_viewport if respond_to?(:create_viewport, true)
          @stack = UI::SpriteStack.new(@viewport)
          @status_text = @stack.add_text(8, 8, 280, 24, '')
          @row_texts = 8.times.map { |index| @stack.add_text(8, 36 + (index * 22), 280, 20, '') }
          @page_text = @stack.add_text(8, 220, 280, 20, '')
          @visible_offset = 0
          @screen.start_load
        end

        def status_text
          return 'Consultando ranking...' if @screen.loading?
          return "Error: #{@screen.error}" if @screen.error?
          return 'No hay resultados todavía.' if @screen.rows.empty?

          'Ranking casual (score declarado; *: tu fila)'
        end

        def row_text(row)
          accepted_on = Time.iso8601(row[:accepted_at]).strftime('%Y-%m-%d')
          own_marker = row[:is_self] ? ' *' : ''
          "#{row[:position]}.#{own_marker} #{row[:alias]}  Medallas: #{row[:medals]}  Especies: #{row[:species_caught]}  #{row[:play_time]}  #{accepted_on}"
        end

        def page_text
          controls = []
          controls << 'Izquierda: anterior' if @screen.has_previous_page?
          controls << 'Derecha: siguiente' if @screen.has_next_page?
          controls << 'Arriba/abajo: posiciones' if @screen.rows.length > @row_texts.length
          controls << 'A: reintentar' if @screen.error?
          controls << 'B: volver'
          controls.join(' | ')
        end

        def scroll_rows(delta)
          maximum = [@screen.rows.length - @row_texts.length, 0].max
          @visible_offset = (@visible_offset + delta).clamp(0, maximum)
          false
        end

        def navigate_page(direction)
          @visible_offset = 0
          direction.negative? ? @screen.previous_page : @screen.next_page
        end

        def close
          @screen.cancel
          @running = false
          false
        end
      end
    end
  end
end
