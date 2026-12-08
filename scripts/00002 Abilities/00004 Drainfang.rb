module Battle
  module Effects
    class Ability
      class Drainfang < Ability
        HEAL_DIVISOR = 8

        def on_post_damage(handler, hp, target, launcher, skill)
          return if launcher != @target || launcher == target
          return unless skill&.bite? && hp > 0
          return if launcher.dead? || launcher.hp >= launcher.max_hp
          return if launcher.effects.has?(:heal_block)

          handler.scene.visual.show_ability(launcher)
          handler.heal(launcher, [hp / HEAL_DIVISOR, 1].max)
        end
        alias on_post_damage_death on_post_damage
      end

      register(:drain_fang, Drainfang)
      register(:drainfang, Drainfang)
    end
  end
end