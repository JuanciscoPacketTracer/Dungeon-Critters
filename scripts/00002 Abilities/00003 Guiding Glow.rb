module Battle
  module Effects
    class Ability
      class GuidingGlow < Ability
        MESSAGE_ID = 1260

        def on_switch_event(handler, who, with)
          return if with != @target

          handler.scene.visual.show_ability(with)
          handler.scene.display_message_and_wait(parse_text_with_pokemon(19, MESSAGE_ID, with))
          ([with] + handler.logic.allies_of(with)).each do |battler|
            handler.logic.stat_change_handler.stat_change_with_process(:acc, 1, battler)
          end
        end
      end

      register(:guiding_glow, GuidingGlow)
    end
  end
end