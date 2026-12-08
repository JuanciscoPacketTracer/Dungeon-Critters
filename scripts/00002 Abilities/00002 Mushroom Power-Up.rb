module Battle
  module Effects
    class Ability
      class MushroomPowerUp < Ability
        MESSAGE_ID = 1259
        STATS = %i[atk dfe spd]

        def initialize(logic, target, db_symbol)
          super
          @turn_count = 0
        end

        def on_end_turn_event(logic, scene, battlers)
          return unless battlers.include?(@target)
          return if @target.dead?
          @turn_count += 1
          return unless (@turn_count % 2).zero?

          candidates = [@target] + logic.allies_of(@target)
          stat = STATS.select do |stat|
            candidates.any? { |candidate| logic.stat_change_handler.stat_increasable?(stat, candidate) }
          end.sample(random: logic.generic_rng)
          return unless stat

          target = candidates.select do |candidate|
            logic.stat_change_handler.stat_increasable?(stat, candidate)
          end.sample(random: logic.generic_rng)
          return unless target

          scene.visual.show_ability(@target)
          scene.display_message_and_wait(parse_text_with_pokemon(19, MESSAGE_ID, target))
          logic.stat_change_handler.stat_change_with_process(stat, 1, target)
        end
      end

      register(:mushroom_power_up, MushroomPowerUp)
    end
  end
end