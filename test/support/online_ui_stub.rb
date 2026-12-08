# frozen_string_literal: true

module UI
  unless const_defined?(:GenericBase, false)
    class GenericBase
      DEFAULT_KEYS = %i[A X Y B].freeze

      def initialize(*, **)
      end

      def update_background_animation
      end
    end
  end
end
