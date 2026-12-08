module Battle
  module Effects
    class Ability
      class Illuminate < Ability
        def initialize(logic, target, db_symbol)
          super
          @affect_allies = true
        end

        def on_switch_event(handler, who, with)
          return if with != @target
          handler.scene.visual.show_ability(with)
          handler.scene.display_message_and_wait(parse_text_with_pokemon(19, 1256, with))
        end

        def base_power_multiplier(user, target, move)
          return 1 unless (move.type_dark? || move.type_ghost?) && move.logic.any_field_ability_active?(:illuminate)
          return 0.75
        end
      end

      register(:illuminate, Illuminate)
    end
  end
end