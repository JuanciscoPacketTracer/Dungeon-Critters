# frozen_string_literal: true

module DungeonCritters
  module Online
    class ControlledAsyncTransport
      Response = Struct.new(:status, :headers, :body)

      class Operation
        def initialize(response)
          @response = response
          @cancelled = false
        end

        def cancel
          @cancelled = true
        end

        def poll
          return nil if @cancelled

          response = @response
          @response = nil
          response
        end
      end

      attr_reader :requests

      def initialize
        @requests = []
        @responses = []
      end

      def enqueue_response(status:, headers:, body:)
        @responses << Response.new(status, headers, body)
      end

      def request_async(method:, path:, headers: {})
        @requests << { method: method, path: path, headers: headers }
        Operation.new(@responses.shift)
      end
    end
  end
end
