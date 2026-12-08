module Battle
  module Effects
    class Ability
      class HangingRest < Ability
        def on_switch_event(handler, who, with)
          return if who != @target || who == with || who.hp == who.max_hp || who.dead?

          who.hp += who.max_hp / 16
        end
      end

      register(:hanging_rest, HangingRest)
    end
  end
end