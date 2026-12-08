# frozen_string_literal: true

module DMC
  module BattleTerrains
    # Assign map IDs to terrain symbols here.
    MAPS = {
       22 => :village_grounds,
       25 => :rocky_ground
    }.freeze
    TEXT_FILE = 190_001
    TERRAINS = %i[village_grounds rocky_ground haunted_grounds graveyard library trial_grounds].freeze
    OFFENSIVE_TYPES = {
      village_grounds: { bovine: 1.25, hearth: 1.25, demon: 0.75 },
      rocky_ground: { rock: 1.25, ground: 1.25 },
      haunted_grounds: { ghost: 1.25 },
      library: { psychic: 1.25, hearth: 1.25 }
    }.freeze

    def self.map_terrain
      return :none unless defined?($game_map) && $game_map
      terrain = MAPS.fetch($game_map.map_id, :none)
      raise "Unknown battle terrain #{terrain.inspect} for map #{$game_map.map_id}" unless terrain == :none || TERRAINS.include?(terrain)
      terrain
    end

    def self.message(terrain)
      Studio::Text.get_external(TEXT_FILE, TERRAINS.index(terrain) || raise("Unknown battle terrain #{terrain.inspect}"))
    end

    class Field < Battle::Effects::FieldTerrain
      def mod3_multiplier(user, target, move)
        return 0.75 if db_symbol == :graveyard && (target.type_ghost? || target.type_skeleton?)
        return 1.2 if db_symbol == :trial_grounds

        modifiers = OFFENSIVE_TYPES.fetch(db_symbol, {})
        move_types = move.definitive_types(user, target)
        values = modifiers.filter_map do |symbol, multiplier|
          type = data_type(symbol)
          raise "Unknown battle type #{symbol.inspect}" unless type && type.db_symbol == symbol
          multiplier if move_types.include?(type.id)
        end
        return 1.25 if values.include?(1.25)
        return 0.75 if values.include?(0.75)
        1
      end

      def prevent_critical_hit?(_user, _target)
        db_symbol == :trial_grounds
      end
    end

    TERRAINS.each { |terrain| Battle::Effects::FieldTerrain.register(terrain, Field) }

    module Logic
      private

      def init_effects
        super
        @field_terrain = BattleTerrains.map_terrain
      end
    end

    module Scene
      private

      def show_enter_event
        terrain = @logic.field_terrain
        display_message_and_wait(BattleTerrains.message(terrain)) if TERRAINS.include?(terrain)
        super
      end
    end

    module Battler
      def spd
        speed = super
        return speed unless @scene.logic.field_terrain == :rocky_ground && type_flying?
        (speed * 0.75).floor
      end
    end

    module Move
      private

      def proceed_move_accuracy(user, targets)
        return targets if logic.field_terrain == :trial_grounds
        super
      end
    end

    module LocationBased
      private

      def location_type
        return super unless TERRAINS.include?(logic.field_terrain)
        $game_map.location_type($game_player.x, $game_player.y)
      end
    end

    module TerrainMessages
      private

      def show_fterrain_message(last_fterrain, current_fterrain)
        return if last_fterrain == current_fterrain
        if TERRAINS.include?(current_fterrain)
          super(last_fterrain, :none) unless last_fterrain == :none || TERRAINS.include?(last_fterrain)
          @scene.display_message_and_wait(BattleTerrains.message(current_fterrain))
        elsif TERRAINS.include?(last_fterrain)
          super(:none, current_fterrain) unless current_fterrain == :none
        else
          super
        end
      end
    end

    module TerrainAnimation
      def show_terrain_animation(terrain, last_terrain = :none)
        return if terrain == :none && !@current_terrain_animation
        super
      end
    end
  end
end

Battle::Logic.prepend(DMC::BattleTerrains::Logic)
Battle::Scene.prepend(DMC::BattleTerrains::Scene)
PFM::PokemonBattler.prepend(DMC::BattleTerrains::Battler)
Battle::Move.prepend(DMC::BattleTerrains::Move)
Battle::Move::Mechanics::LocationBased.prepend(DMC::BattleTerrains::LocationBased)
Battle::Logic::FTerrainChangeHandler.prepend(DMC::BattleTerrains::TerrainMessages)
UI::TerrainAnimation.prepend(DMC::BattleTerrains::TerrainAnimation)
