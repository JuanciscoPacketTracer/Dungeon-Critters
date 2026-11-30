# frozen_string_literal: true

require 'json'

module DungeonCritters
  module Persistence
    class TrainerCodec
      SCHEMA_VERSION = 1
      TRAINER_FIELDS = %w[
        name_boy name_girl playing_girl id_boy id_girl start_time play_time badges
        region game_version current_version friend_code
      ].freeze
      CRITTER_FIELDS = %w[
        species level exp hp code form gender nature shiny loyalty ivs evs moves
        held_item ability alpha height_scalar weight_scalar
      ].freeze
      ROOT_FIELDS = %w[schema_version trainer party stored_critters].freeze

      class ValidationError < StandardError; end

      def initialize(reference_catalog:)
        @reference_catalog = reference_catalog
      end

      def read(serialized)
        document = JSON.parse(serialized)
        validate(document)
        normalize(document)
      rescue JSON::ParserError => error
        raise ValidationError, "invalid JSON: #{error.message}"
      end

      def export(trainer:, party:, stored_critters: [])
        document = {
          'schema_version' => SCHEMA_VERSION,
          'trainer' => export_trainer(trainer),
          'party' => collection_values(party).map { |critter| export_critter(critter) },
          'stored_critters' => Array(stored_critters).map { |critter| export_critter(critter) }
        }
        normalize(document)
      end

      def encode(trainer:, party:, stored_critters: [])
        JSON.generate(export(trainer: trainer, party: party, stored_critters: stored_critters))
      end

      def validate(document)
        require_hash(document, 'root')
        require_exact_keys(document, ROOT_FIELDS, 'root')
        require_integer(document['schema_version'], 'schema_version')
        reject_unless(document['schema_version'] == SCHEMA_VERSION, 'unsupported schema_version')
        validate_trainer(document['trainer'])
        validate_critters(document['party'], 'party')
        validate_critters(document['stored_critters'], 'stored_critters')
        true
      end

      def normalize(document)
        validate(document)
        deep_copy(document)
      end

      def restore(serialized_or_document, trainer:, party:, stored_critters: nil, factory:)
        document = serialized_or_document.is_a?(String) ? read(serialized_or_document) : normalize(serialized_or_document)
        party_values = document['party'].map { |data| factory.call(data) }
        stored_values = document['stored_critters'].map { |data| factory.call(data) }

        apply_trainer(trainer, document['trainer'])
        replace_collection(party, party_values)
        replace_collection(stored_critters, stored_values) unless stored_critters.nil?
        document
      end

      private

      def export_trainer(trainer)
        TRAINER_FIELDS.to_h { |field| [field, read_value(trainer, field)] }
      end

      def export_critter(critter)
        {
          'species' => symbol_value(critter, :db_symbol, :species),
          'level' => read_value(critter, 'level'),
          'exp' => read_value(critter, 'exp'),
          'hp' => read_value(critter, 'hp'),
          'code' => read_value(critter, 'code'),
          'form' => read_value(critter, 'form'),
          'gender' => read_value(critter, 'gender'),
          'nature' => symbol_value(critter, :nature_db_symbol, :nature),
          'shiny' => read_value(critter, 'shiny?'),
          'loyalty' => read_value(critter, 'loyalty'),
          'ivs' => %w[hp atk dfe spd ats dfs].map { |stat| read_value(critter, "iv_#{stat}") },
          'evs' => %w[hp atk dfe spd ats dfs].map { |stat| read_value(critter, "ev_#{stat}") },
          'moves' => export_moves(critter),
          'held_item' => optional_item_symbol(critter),
          'ability' => symbol_value(critter, :ability_db_symbol, :ability),
          'alpha' => read_value(critter, 'alpha'),
          'height_scalar' => read_value(critter, 'height_scalar'),
          'weight_scalar' => read_value(critter, 'weight_scalar')
        }
      end

      def export_moves(critter)
        moves = if critter.respond_to?(:skills_set)
                  critter.skills_set
                elsif critter.respond_to?(:moves)
                  critter.moves
                else
                  []
                end
        Array(moves).map { |move| symbol_value(move, :db_symbol, :id, :move) }
      end

      def validate_trainer(trainer)
        require_hash(trainer, 'trainer')
        require_exact_keys(trainer, TRAINER_FIELDS, 'trainer')
        %w[name_boy name_girl].each { |field| require_string(trainer[field], "trainer.#{field}") }
        require_boolean(trainer['playing_girl'], 'trainer.playing_girl')
        %w[id_boy id_girl start_time play_time region game_version current_version].each do |field|
          require_integer(trainer[field], "trainer.#{field}")
        end
        require_boolean_array(trainer['badges'], 'trainer.badges')
        reject_unless(trainer['friend_code'].nil? || trainer['friend_code'].is_a?(String), 'trainer.friend_code must be a string or null')
      end

      def validate_critters(critters, path)
        reject_unless(critters.is_a?(Array), "#{path} must be an array")
        critters.each_with_index { |critter, index| validate_critter(critter, "#{path}[#{index}]") }
      end

      def validate_critter(critter, path)
        require_hash(critter, path)
        require_exact_keys(critter, CRITTER_FIELDS, path)
        require_string(critter['species'], "#{path}.species")
        validate_reference(:species, critter['species'], "#{path}.species")
        %w[level exp hp code form gender loyalty].each { |field| require_integer(critter[field], "#{path}.#{field}") }
        reject_unless(critter['gender'].between?(0, 2), "#{path}.gender is out of range")
        reject_unless(critter['loyalty'].between?(0, 255), "#{path}.loyalty is out of range")
        require_boolean(critter['shiny'], "#{path}.shiny")
        require_boolean(critter['alpha'], "#{path}.alpha")
        %w[height_scalar weight_scalar].each do |field|
          require_integer(critter[field], "#{path}.#{field}")
          reject_unless(critter[field].between?(0, 255), "#{path}.#{field} is out of range")
        end
        %w[ivs evs].each { |field| validate_integer_array(critter[field], 6, "#{path}.#{field}") }
        require_string(critter['nature'], "#{path}.nature")
        validate_reference(:natures, critter['nature'], "#{path}.nature")
        require_optional_reference(critter['held_item'], :items, "#{path}.held_item")
        require_string(critter['ability'], "#{path}.ability")
        validate_reference(:abilities, critter['ability'], "#{path}.ability")
        reject_unless(critter['held_item'].nil? || critter['held_item'].is_a?(String), "#{path}.held_item must be a string or null")
        reject_unless(critter['moves'].is_a?(Array), "#{path}.moves must be an array")
        critter['moves'].each_with_index do |move, index|
          require_string(move, "#{path}.moves[#{index}]")
          validate_reference(:moves, move, "#{path}.moves[#{index}]")
        end
      end

      def validate_reference(group, value, path)
        allowed = @reference_catalog.fetch(group) { raise ValidationError, "reference catalog missing #{group}" }
        reject_unless(allowed.include?(value), "unknown reference at #{path}: #{value}")
      end

      def require_optional_reference(value, group, path)
        return if value.nil?
        require_string(value, path)
        validate_reference(group, value, path)
      end

      def apply_trainer(target, values)
        values.each { |field, value| target.public_send("#{field}=", value) }
      end

      def replace_collection(target, values)
        target.replace(values)
      end

      def read_value(object, name)
        object.public_send(name)
      end

      def collection_values(collection)
        return collection.actors if collection.respond_to?(:actors)
        Array(collection)
      end

      def optional_item_symbol(critter)
        value = symbol_value(critter, :item_db_symbol, :item_holding)
        return nil if value == '__undef__'
        value
      end

      def symbol_value(object, *names)
        names.each do |name|
          next unless object.respond_to?(name)
          value = object.public_send(name)
          return value.to_s
        end
        nil
      end

      def require_exact_keys(value, expected, path)
        reject_unless(value.keys.sort == expected.sort, "#{path} has unknown or missing fields")
      end

      def require_hash(value, path)
        reject_unless(value.is_a?(Hash), "#{path} must be an object")
      end

      def require_string(value, path)
        reject_unless(value.is_a?(String), "#{path} must be a string")
      end

      def require_integer(value, path)
        reject_unless(value.is_a?(Integer), "#{path} must be an integer")
      end

      def require_boolean(value, path)
        reject_unless(value == true || value == false, "#{path} must be a boolean")
      end

      def require_boolean_array(value, path)
        reject_unless(value.is_a?(Array) && value.all? { |item| item == true || item == false }, "#{path} must be an array of booleans")
      end

      def validate_integer_array(value, length, path)
        reject_unless(value.is_a?(Array) && value.length == length && value.all? { |item| item.is_a?(Integer) }, "#{path} must contain #{length} integers")
      end

      def reject_unless(condition, message)
        raise ValidationError, message unless condition
      end

      def deep_copy(value)
        case value
        when Hash
          value.each_with_object({}) { |(key, item), copy| copy[key] = deep_copy(item) }
        when Array
          value.map { |item| deep_copy(item) }
        else
          value
        end
      end
    end
  end
end
