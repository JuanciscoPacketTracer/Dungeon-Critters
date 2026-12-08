module DMC
  module MultipleAbilities
    def self.with_contexts(battlers, symbols, &block)
      battlers = battlers.compact.uniq
      battler, *remaining = battlers
      return block.call unless battler
      abilities = battler.respond_to?(:battle_ability_db_symbols) ? battler.battle_ability_db_symbols : battler.ability_db_symbols
      symbol = symbols.find { |value| abilities.include?(value) }
      continuation = proc { with_contexts(remaining, symbols, &block) }
      symbol ? battler.with_ability_context(symbol, &continuation) : continuation.call
    end

    def self.contextualize(klass, method_name, symbols, &selector)
      wrapper = Module.new do
        define_method(method_name) do |*args, **kwargs, &block|
          battlers = instance_exec(*args, &selector)
          MultipleAbilities.with_contexts(Array(battlers), symbols) { super(*args, **kwargs, &block) }
        end
      end
      wrapper.send(:private, method_name) if klass.private_method_defined?(method_name)
      klass.prepend(wrapper)
    end

    module MoveChecks
      def prankster_immunity?(user, target)
        return false if user.bank == target.bank || !target.type_dark? || !user.has_ability?(:prankster)
        user.ability_effect(:prankster).on_move_priority_change(user, 1, self) == 2
      end

      def single_type_multiplier_overwrite_from_scrappy(target, target_type, type)
        MultipleAbilities.with_contexts([user], %i[scrappy mind_s_eye]) { super }
      end

      def proceed_internal_parental_bond(user, targets)
        effect = user.ability_effect(:parental_bond)
        actual_targets = proceed_internal_precheck(user, targets)
        return user.add_move_to_history(self, targets) unless actual_targets
        post_accuracy_check_effects(user, actual_targets)
        post_accuracy_check_move(user, actual_targets)
        play_animation(user, targets)
        number_of_attacks = effect.number_of_attacks || 1
        number_of_attacks.times do |attack_number|
          next unless attack_number == 0 || ((one_target_from_zone_attack(user) || one_target?) && !multi_hit? && !status?)
          if targets.any?(&:dead?)
            @scene.display_message_and_wait(parse_text(18, 33, PFM::Text::NUMB[1] => attack_number.to_s))
            next
          end
          if attack_number >= 1
            effect.activated = true
            user.with_ability_context(:parental_bond) { scene.visual.show_ability(user) }
          end
          effect.attack_number = attack_number
          deal_damage(user, actual_targets) && effect_working?(user, actual_targets) && deal_status(user, actual_targets) && deal_stats(user, actual_targets) && (effect.first_effect_can_be_applied?(be_method) || attack_number > 0) && deal_effect(user, actual_targets)
        end
        @scene.display_message_and_wait(parse_text(18, 33, PFM::Text::NUMB[1] => number_of_attacks.to_s)) if effect.activated
        effect.activated = false
        user.add_move_to_history(self, actual_targets)
        user.add_successful_move_to_history(self, actual_targets)
        @scene.visual.set_info_state(:move_animation)
        @scene.visual.wait_for_animation
      ensure
        effect.activated = false if effect
      end

      def special_recoil(hp, user)
        user.with_ability_context(:parental_bond) { super }
      end
    end

    module AbilityChangingMove
      def ability_symbol(battler)
        battler.battle_ability_db_symbols
      end

      def can_be_used?(user, target)
        return false if user == target
        desired = MultipleAbilities.normalize(ability_symbol(giver(user, target)))
        return false if receiver(user, target).battle_ability_db_symbols == desired
        launcher = is_a?(Battle::Move::SimpleBeam) ? nil : giver(user, target)
        @logic.ability_change_handler.can_change_ability?(receiver(user, target), launcher, self)
      end

      def post_ability_change_message(receiver, giver)
        names = MultipleAbilities.normalize(ability_symbol(giver)).map { |symbol| data_ability(symbol).name }.join(' / ')
        parse_text_with_pokemon(19, 405, receiver, PFM::Text::ABILITY[1] => names)
      end
    end

    module BerryChecks
      def cannot_be_consumed?(force_execution = false)
        return false if force_execution
        @logic.foes_of(@target).any? { |foe| foe.alive? && (foe.has_ability?(:unnerve) || foe.has_ability?(:as_one)) }
      end
    end

    module DancerActions
      def dancer_sub_launchers
        return if @launcher.effects.has?(:snatched)
        dancers = @scene.logic.all_alive_battlers.select { |battler| battler != @launcher && battler.has_ability?(:dancer) }.sort_by(&:spd)
        dancers.each do |dancer|
          next if dancer.dead? || dancer.effects.has?(:out_of_reach_base) || dancer.effects.has?(:flinch)
          effect = dancer.ability_effect(:dancer)
          dancer.with_ability_context(:dancer) do
            @scene.visual.show_ability(dancer)
            @scene.visual.wait_for_animation
          end
          begin
            effect.activated = true
            if @launcher.bank == dancer.bank && @launcher != target
              @move.dup.proceed(dancer, @target_bank, @target_position)
            elsif @launcher.bank != dancer.bank && @launcher != target && @move.db_symbol != :lunar_dance
              @move.dup.proceed(dancer, @launcher.bank, @launcher.position)
            else
              @move.dup.proceed(dancer, dancer.bank, dancer.position)
            end
          ensure
            effect.activated = false
          end
        end
      end
    end

    module MockEffects
      def extended(logic)
        super
        battlers = logic.instance_variable_get(:@battlers).flatten.compact
        battlers.each do |battler|
          cache = battler.instance_variable_get(:@dmc_ability_effects)
          cache&.each_value do |effect|
            effect.instance_variable_set(:@logic, logic)
            effect.instance_variables.each do |variable|
              value = effect.instance_variable_get(variable)
              next unless value.is_a?(PFM::PokemonBattler)
              replacement = battlers.find { |candidate| candidate.original.equal?(value.original) }
              effect.instance_variable_set(variable, replacement) if replacement
            end
          end
        end
      end
    end

    module MockVisual
      def show_ability(*)
        nil
      end

      def hide_ability(*)
        nil
      end
    end

    module MegaAction
      def execute
        @scene.logic.mega_evolve.mark_as_mega_evolved(@user)
        @scene.display_message_and_wait(pre_mega_evolution_message)
        @user.mega_evolve
        @scene.visual.show_mega_animation(@user)
        @scene.display_message_and_wait(post_mega_evolution_message)
        @user.ability_effects.each { |effect| effect.on_switch_event(@scene.logic.switch_handler, @user, @user) }
      end
    end
  end
end

if defined?(Battle::Move)
  patch = DMC::MultipleAbilities
  Battle::Move.prepend(patch::MoveChecks)
  Battle::Move::AbilityChanging.prepend(patch::AbilityChangingMove)
  patch.contextualize(Battle::Move::Captivate, :target_immune?, %i[oblivious]) { |_user, target| target }
  patch.contextualize(Battle::Move::ChangeType, :condition, %i[multitype rks_system]) { |target| target }
  [Battle::Move::GearUp, Battle::Move::MagneticFlux].each do |klass|
    patch.contextualize(klass, :effect_working?, %i[plus minus]) { |_user, targets| targets }
    patch.contextualize(klass, :deal_effect, %i[plus minus]) { |_user, targets| targets }
  end
  [Battle::Move::KnockOff, Battle::Move::Thief].each do |klass|
    patch.contextualize(klass, :deal_effect, %i[rough_skin iron_barbs]) { |_user, targets| targets }
  end
  patch.contextualize(Battle::Move::FellStinger, :deal_stats, %i[moxie chilling_neigh as_one]) { |user, _targets| user }
  patch.contextualize(Battle::Move::Yawn, :move_usable_by_user, %i[sweet_veil flower_veil]) { |_user, _targets| @logic.all_alive_battlers }
  patch.contextualize(Battle::Move::Yawn, :move_blocked_by_target?, %i[insomnia vital_spirit comatose]) { |_user, target| target }
  Battle::Move.constants(false).each do |name|
    klass = Battle::Move.const_get(name)
    next unless klass.is_a?(Class) && klass < Battle::Move
    next unless klass.const_defined?(:BLOCKING_ABILITY, false) && klass.const_get(:BLOCKING_ABILITY).include?(:aroma_veil)
    patch.contextualize(klass, :deal_effect, %i[aroma_veil]) { |_user, targets| (targets + targets.flat_map { |target| @logic.allies_of(target) }).uniq }
  end
  Battle::Effects::Item::Berry.prepend(patch::BerryChecks)
  patch.contextualize(Battle::Effects::Weather::Hail, :hail_immunity?, Battle::Effects::Weather::Hail::HAIL_BLOCKING_ABILITIES) { |battler| battler }
  patch.contextualize(Battle::Effects::Weather::Sandstorm, :sandstorm_immunity?, Battle::Effects::Weather::Sandstorm::SANDSTORM_BLOCKING_ABILITIES) { |battler| battler }
  patch.contextualize(Battle::Effects::CenterOfAttention, :target_redirection, %i[stalwart propeller_tail]) { |user, _targets, _move| user }
  Battle::Actions::Attack.prepend(patch::DancerActions)
  Battle::Actions::Mega.prepend(patch::MegaAction)
  patch.contextualize(Battle::Actions::Attack, :<=>, %i[stall]) { |other| [@launcher, (other.launcher if other.is_a?(Battle::Actions::Attack))] }
  patch.contextualize(Battle::Actions::Attack, :mycelium_might_priority, %i[mycelium_might]) { |other| [@launcher, other.launcher] }
  Battle::LogicMock.singleton_class.prepend(patch::MockEffects)
  Battle::VisualMock.prepend(patch::MockVisual)
  patch.contextualize(Battle::Logic::TransformHandler, :handle_illusion_initialize, %i[illusion]) { |target| target.original }
  patch.contextualize(Battle::Logic::DamageHandler, :handle_post_damage_illusion_event, %i[illusion]) { |_hp, target, _launcher, _skill| target.original }
  patch.contextualize(Battle::Logic::SwitchHandler, :execute_illusion_switch_event, %i[illusion]) { |who, _with| who.original }
  patch.contextualize(Battle::Logic::AbilityChangeHandler, :handle_illusion_ability_change_event, %i[illusion]) { |target, _symbol, _launcher, _skill| target.original }
end