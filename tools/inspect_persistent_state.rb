# frozen_string_literal: true

require 'json'

module DungeonCritters
  module Persistence
    module SaveStateInspector
      MAX_SAVE_BYTES = 10 * 1024 * 1024
      MAX_OBJECTS = 100_000
      MAX_PLACEHOLDER_CLASSES = 256
      MAX_LOAD_ATTEMPTS = MAX_PLACEHOLDER_CLASSES * 5
      MARSHAL_HEADER = "\x04\x08".b.freeze
      USER_CLASS_BASES = [String, Array, Hash, Regexp].freeze
      FIELD_ALIASES = {
        'self-variables' => %w[selfvariable selfvariables selfvariablesdata],
        'user-data' => %w[userdata],
        'nuzlocke-state' => %w[nuzlocke nuzlockestate],
        'berry-state' => %w[berry berrystate berries]
      }.freeze

      class Error < StandardError
        attr_reader :category

        def initialize(message, category: 'inspection-error')
          @category = category
          super(message)
        end
      end

      class Placeholder
        def marshal_load(value)
          @dc_save_inspector_marshaled_value = value
        end

        def self._load(value)
          object = allocate
          object.instance_variable_set(:@dc_save_inspector_marshaled_value, value)
          object
        end
      end

      module PlaceholderMethods
        def marshal_load(value)
          @dc_save_inspector_marshaled_value = value
        end
      end

      module PlaceholderClassMethods
        def _load(value)
          object = allocate
          object.instance_variable_set(:@dc_save_inspector_marshaled_value, value)
          object
        end
      end

      class Inspector
        def initialize(header:, save_key:)
          raise Error, 'save header must be a non-empty string' unless header.is_a?(String) && !header.empty?
          raise Error, 'nonzero save keys are not supported by this inspector' unless save_key == 0

          @header = header.b
        end

        def inspect_bytes(bytes)
          unless bytes.is_a?(String) && bytes.bytesize.between?(@header.bytesize + 2, MAX_SAVE_BYTES)
            raise Error, 'save size is outside the supported range'
          end
          raise Error, 'save header does not match the project configuration' unless bytes.start_with?(@header)

          payload = bytes.byteslice(@header.bytesize..)
          unless payload.start_with?(MARSHAL_HEADER)
            raise Error.new('save payload has an unsupported Marshal header', category: 'marshal-header-mismatch')
          end

          state = safe_marshal_load(payload)
          summarize(state)
        rescue ArgumentError, EOFError, EncodingError, NameError, RangeError, RuntimeError, TypeError => error
          raise Error.new('save payload cannot be inspected', category: marshal_error_category(error))
        end

        private

        def safe_marshal_load(payload)
          attempts = 0
          class_paths = []
          namespace_paths = []
          superclasses = {}
          loop do
            status, value = load_with_placeholders(payload, class_paths, namespace_paths, superclasses)
            case status
            when :loaded
              return value
            when :missing
              path = value
              if path.end_with?('::')
                namespace_paths << path.delete_suffix('::')
              else
                class_paths << path
              end
              raise Error, 'save references too many unknown classes' if class_paths.length + namespace_paths.length > MAX_PLACEHOLDER_CLASSES
            when :user_class
              resolved = resolve_user_class(payload, class_paths, namespace_paths, superclasses)
              raise Error.new('save contains an unsupported user class', category: 'unsupported-user-class') unless resolved

              superclasses[resolved.first] = resolved.last
            when :unsupported_struct
              raise Error.new('save contains an unsupported Struct', category: 'unsupported-struct')
            else
              raise value
            end
            attempts += 1
            raise Error, 'save requires too many placeholder resolutions' if attempts > MAX_LOAD_ATTEMPTS
          end
        end

        def load_with_placeholders(payload, class_paths, namespace_paths, superclasses)
          constants = []
          install_placeholders(class_paths, namespace_paths, superclasses, constants)
          [:loaded, Marshal.load(payload)]
        rescue ArgumentError => error
          missing = error.message.match(/undefined class\/module (.+)\z/m)&.captures&.first
          return [:missing, missing] if missing
          return [:user_class, nil] if error.message.include?('user class')

          [:failure, error]
        rescue TypeError => error
          return [:unsupported_struct, nil] if error.message.include?('not a struct')

          [:failure, error]
        rescue EOFError, EncodingError, NameError, RangeError, RuntimeError => error
          [:failure, error]
        ensure
          constants&.reverse_each do |owner, name, value|
            next unless owner.const_defined?(name, false)
            next unless owner.const_get(name, false).equal?(value)

            owner.send(:remove_const, name)
          end
        end

        def install_placeholders(class_paths, namespace_paths, superclasses, constants)
          namespace_paths.sort_by { |path| path.count(':') }.each do |path|
            define_namespace(path, constants)
          end
          class_paths.each do |path|
            names = path.sub(/\A::/, '').split('::')
            raise Error, 'save contains an invalid class path' if names.empty? || names.any?(&:empty?)

            parent_path = names[0...-1].join('::')
            define_namespace(parent_path, constants) unless parent_path.empty?
            owner = parent_path.empty? ? Object : resolve_constant_path(parent_path)
            name = names.last
            raise Error, 'save class is already defined' if owner.const_defined?(name, false)

            base = superclasses.fetch(path, Placeholder)
            placeholder = Class.new(base)
            placeholder.include(PlaceholderMethods) unless base <= Placeholder
            placeholder.extend(PlaceholderClassMethods) unless base <= Placeholder
            owner.const_set(name, placeholder)
            constants << [owner, name, placeholder]
          end
        end

        def define_namespace(path, constants)
          return if path.empty?

          owner = Object
          path.sub(/\A::/, '').split('::').each do |name|
            raise Error, 'save contains an invalid namespace path' if name.empty?

            unless owner.const_defined?(name, false)
              namespace = Module.new
              owner.const_set(name, namespace)
              constants << [owner, name, namespace]
            end
            owner = owner.const_get(name, false)
            raise Error, 'save contains an invalid namespace path' unless owner.is_a?(Module)
          end
        end

        def resolve_constant_path(path)
          path.split('::').reduce(Object) { |owner, name| owner.const_get(name, false) }
        end

        def resolve_user_class(payload, class_paths, namespace_paths, superclasses)
          class_paths.each do |path|
            USER_CLASS_BASES.each do |base|
              next if superclasses[path] == base

              trial_superclasses = superclasses.merge(path => base)
              status, = load_with_placeholders(payload, class_paths, namespace_paths, trial_superclasses)
              return [path, base] if %i[loaded missing unsupported_struct].include?(status)
            end
          end
          nil
        end

        def summarize(root)
          values = FIELD_ALIASES.keys.to_h { |field| [field, []] }
          pending = [root]
          seen = {}

          until pending.empty?
            object = pending.pop
            next if immediate_value?(object)

            identity = object.object_id
            next if seen[identity]

            seen[identity] = true
            raise Error, 'save object graph exceeds the inspection limit' if seen.length > MAX_OBJECTS

            case object
            when Hash
              object.each do |key, value|
                field = field_for(key)
                values[field] << value_category(value) if field
                pending << key
                pending << value
              end
            when Array
              pending.concat(object)
            else
              object.instance_variables.each do |name|
                value = object.instance_variable_get(name)
                field = field_for(name)
                values[field] << value_category(value) if field
                pending << value
              end
            end
          end

          values.transform_values do |categories|
            categories.empty? ? ['absent'] : categories.uniq.sort
          end
        end

        def immediate_value?(value)
          value.nil? || value.equal?(true) || value.equal?(false) || value.is_a?(Numeric) || value.is_a?(Symbol)
        end

        def field_for(key)
          normalized = key.to_s.sub(/\A@/, '').downcase.gsub(/[^a-z0-9]/, '')
          FIELD_ALIASES.find { |_field, aliases| aliases.include?(normalized) }&.first
        end

        def value_category(value, depth = 3)
          case value
          when nil then 'nil'
          when false then 'false'
          when true then 'true'
          when Numeric then value.zero? ? 'zero' : 'nonzero'
          when String then value.empty? ? 'empty-string' : 'nonempty-string'
          when Hash
            return 'empty-hash' if value.empty?

            "nonempty-hash(entries=#{value.length}; values=#{category_counts(value.values, depth - 1)})"
          when Array
            return 'empty-array' if value.empty?

            "nonempty-array(entries=#{value.length}; values=#{category_counts(value, depth - 1)})"
          else
            fields = value.instance_variables.reject { |name| name == :@dc_save_inspector_marshaled_value }
            return 'object' if fields.empty?

            field_values = fields.map { |name| value.instance_variable_get(name) }
            "object(fields=#{fields.length}; values=#{category_counts(field_values, 0)})"
          end
        end

        def category_counts(values, depth)
          values.map do |value|
            depth.positive? ? value_category(value, depth) : shallow_category(value)
          end.tally.sort.map do |category, count|
            "#{category}=#{count}"
          end.join(',')
        end

        def shallow_category(value)
          case value
          when nil then 'nil'
          when false then 'false'
          when true then 'true'
          when Numeric then value.zero? ? 'zero' : 'nonzero'
          when String then value.empty? ? 'empty-string' : 'nonempty-string'
          when Hash then value.empty? ? 'empty-hash' : 'nonempty-hash'
          when Array then value.empty? ? 'empty-array' : 'nonempty-array'
          else 'object'
          end
        end

        def marshal_error_category(error)
          case error
          when ArgumentError
            message = error.message
            return 'unknown-marshal-class' if message.include?('undefined class/module')
            return 'invalid-marshal-class-name' if message.include?('wrong constant name')
            return 'marshal-format-error' if message.include?('dump format error')

            'invalid-marshal-argument'
          when EOFError then 'truncated-marshal'
          when EncodingError then 'invalid-marshal-encoding'
          when NameError then 'invalid-marshal-name'
          when RangeError then 'marshal-range-error'
          when RuntimeError then 'marshal-runtime-error'
          when TypeError
            error.message.include?('not a struct') ? 'unsupported-struct' : 'marshal-type-error'
          else 'marshal-error'
          end
        end
      end

      def self.run(root)
        project_root = File.expand_path(root)
        config_path = File.join(project_root, 'Data', 'configs', 'save_config.json')
        config = JSON.parse(File.binread(config_path, 64 * 1024))
        raise Error, 'save configuration must be a JSON object' unless config.is_a?(Hash)

        header = config['saveHeader']
        save_key = config['saveKey']
        inspector = Inspector.new(header: header, save_key: save_key)
        paths = Dir.glob(File.join(project_root, 'Saves', 'Critter_Party-*'))
                    .select { |path| File.file?(path) && !path.end_with?('.bak') }
                    .sort
        raise Error, 'no primary Critter_Party saves were found' if paths.empty?

        aggregate = FIELD_ALIASES.keys.to_h { |field| [field, Hash.new(0)] }
        failures = Hash.new(0)
        inspected = 0
        unavailable = 0
        paths.each do |path|
          bytes = File.binread(path, MAX_SAVE_BYTES + 1)
          report = inspector.inspect_bytes(bytes)
          report.each do |field, categories|
            categories.each { |category| aggregate[field][category] += 1 }
          end
          inspected += 1
        rescue Error => error
          failures[error.category] += 1
          unavailable += 1
        rescue SystemCallError
          failures['file-io-error'] += 1
          unavailable += 1
        end
        puts "primary_saves: #{paths.length}; inspected: #{inspected}; unavailable: #{unavailable}"
        failure_summary = failures.sort.map { |category, count| "#{category}=#{count}" }
        puts "unavailable_categories: #{failure_summary.empty? ? 'none' : failure_summary.join(', ')}"
        aggregate.each do |field, categories|
          summary = categories.sort.map { |category, count| "#{category}=#{count}" }
          status = if inspected.zero?
                     'not determined'
                   elsif summary.empty?
                     'absent in inspected saves'
                   else
                     summary.join(', ')
                   end
          puts "#{field}: #{status}"
        end
        unavailable.zero? ? 0 : 1
      rescue JSON::ParserError
        warn 'Save-state inspection stopped (invalid-config). No save data was changed.'
        return 1
      rescue SystemCallError
        warn 'Save-state inspection stopped (file-io-error). No save data was changed.'
        return 1
      rescue Error => error
        warn "Save-state inspection stopped (#{error.category}). No save data was changed."
        return 1
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  root = ARGV.fetch(0, Dir.pwd)
  exit DungeonCritters::Persistence::SaveStateInspector.run(root)
end
