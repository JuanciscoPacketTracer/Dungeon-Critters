module DMC
  module MultipleAbilities
    module SwitchEvents
      def execute_pre_switch_events(who, with)
        return unless with.has_ability?(:illusion)
        logic.transform_handler.initialize_transform_attempt(with)
      end

      private

      def execute_neutralizing_gas_switch_event(who, with)
        battlers = (logic.all_alive_battlers + [who, with]).compact.uniq
        owners = battlers.select { |battler| battler.has_ability?(:neutralizing_gas) }
        return if owners.empty?
        pre_checked_effects.concat(owners.map { |battler| battler.ability_effect(:neutralizing_gas) })
        remaining = who == with ? owners : owners - [who]
        owner = remaining.find { |battler| battler.ability_effect(:neutralizing_gas).activated? } || remaining.max_by(&:spd)
        owner ||= who
        owner.ability_effect(:neutralizing_gas).on_switch_event(self, owner == who ? who : owner, owner == who ? with : owner)
      end

      def execute_commander_switch_event(who, with)
        commander = logic.all_alive_battlers.find do |battler|
          entry = Battle::Effects::Ability::Commander::COMMANDERS[battler.db_symbol]
          battler.bank == with.bank && battler.has_ability?(:commander) && entry && entry[:ally] == with.db_symbol && !with.effects.has?(:commanded)
        end
        return unless commander
        effect = commander.ability_effect(:commander)
        effect.on_switch_event(self, who, with)
        pre_checked_effects << effect
      end

      def execute_tablets_of_ruins_switch_event(who, with)
        self.class::OF_RUINS_ABILITY.each do |symbol|
          if who != with && who.has_ability?(symbol)
            effect = who.ability_effect(symbol)
            if effect.activated?
              effect.on_switch_event(self, who, with)
              pre_checked_effects << effect
            end
          end
          next unless with.has_ability?(symbol)
          owners = logic.all_alive_battlers.select { |battler| battler.has_ability?(symbol) }
          effects = owners.map { |battler| battler.ability_effect(symbol) }
          pre_checked_effects.concat(effects)
          next if owners.empty? || effects.any?(&:activated?)
          owner = owners.max_by(&:spd)
          owner.ability_effect(symbol).on_switch_event(self, owner, owner)
        end
      end
    end

    module DamageEvents
      private

      def handle_mummy_post_damage_event(hp, target, launcher, skill)
        target.ability_effects.grep(Battle::Effects::Ability::Mummy).each do |effect|
          event = target.hp > 0 ? :on_post_damage : :on_post_damage_death
          effect.public_send(event, self, hp, target, launcher, skill)
          pre_checked_effects << effect
        end
      end
    end

    module AbilityChanges
      def change_ability(target, symbols, launcher = nil, skill = nil)
        return super unless symbols.is_a?(Array)
        dmc_change_abilities(target, MultipleAbilities.normalize(symbols), launcher, skill)
      end

      def apply_ability_change(target, symbols, launcher, skill = nil, &message)
        if !symbols.is_a?(Array) && launcher && (skill.nil? || %i[entrainment role_play].include?(skill.db_symbol))
          context = launcher.instance_variable_get(:@dmc_ability_context)
          symbols = launcher.battle_ability_db_symbols unless %i[mummy lingering_aroma wandering_spirit].include?(context)
        end
        @scene.visual.show_ability(target)
        @scene.visual.wait_for_animation
        change_ability(target, symbols, launcher, skill)
        @scene.visual.show_ability(target)
        @scene.visual.wait_for_animation
        @scene.display_message_and_wait(message.call) if message
        return unless ability_changed?(target)
        target.ability_effects.each { |effect| effect.on_switch_event(@logic.switch_handler, target, target) }
      end

      def ability_changed?(battler)
        battler.ability_db_symbols != battler.original.ability_db_symbols
      end

      def apply_ability_swap(user, target, skill = nil)
        user_abilities = user.battle_ability_db_symbols
        target_abilities = target.battle_ability_db_symbols
        @scene.visual.show_ability(user)
        @scene.visual.show_ability(target)
        @scene.visual.wait_for_animation
        dmc_change_abilities(target, user_abilities, user, skill)
        dmc_change_abilities(user, target_abilities, target, skill)
        @scene.visual.show_ability(user)
        @scene.visual.show_ability(target)
        @scene.visual.wait_for_animation
        @scene.display_message_and_wait(parse_text_with_pokemon(19, 508, user))
        [user, target].each do |battler|
          next unless ability_changed?(battler)
          battler.ability_effects.each { |effect| effect.on_switch_event(@logic.switch_handler, battler, battler) }
        end
      end

      private

      def dmc_change_abilities(target, symbols, launcher, skill)
        primary = symbols.first || :__undef__
        handle_pre_ability_change_events(target, primary, launcher, skill)
        target.battle_abilities = symbols
        handle_post_ability_change_events(target, primary, launcher, skill)
      end

      def can_ability_change?(target, launcher, skill)
        return false if self.class::CANT_OVERWRITE_ABILITIES.any? { |symbol| target.has_ability?(symbol) }
        return false if launcher && self.class::RECEIVER_CANT_COPY_ABILITIES.any? { |symbol| launcher.has_ability?(symbol) }
        blocked = skill && self.class::SKILL_BLOCKING_ABILITIES[skill.db_symbol]
        return false if blocked && blocked.any? { |symbol| target.has_ability?(symbol) }
        logic.each_effects(launcher, target) { |effect| effect.on_ability_change_prevention(self, target, launcher, skill) } != :prevent
      end
    end

    module NeutralizingGas
      private

      def retrieve_abilities(ability_owner)
        return unless @activated
        @logic.scene.display_message_and_wait(parse_text(60, 408))
        @logic.all_alive_battlers.each do |battler|
          effect = battler.effects.get(:ability_suppressed)
          next unless effect && effect.origin == db_symbol
          battler.effects.delete(:ability_suppressed)
          battler.ability_effects.each { |ability| ability.on_switch_event(@logic.switch_handler, battler, battler) }
        end
        @activated = false
        @activated_turn = -1
      end

      def find_replacement(ability_owner)
        owners = @logic.all_alive_battlers.select { |battler| battler != ability_owner && battler.has_ability?(db_symbol) }
        return retrieve_abilities(ability_owner) if owners.empty?
        owner = owners.max_by(&:spd)
        owner.ability_effect(db_symbol).on_switch_event(@logic.switch_handler, owner, owner)
      end
    end

    module Plus
      def ats_modifier
        @logic.allies_of(@target).any? { |ally| ally.has_ability?(:plus) || ally.has_ability?(:minus) } ? 1.5 : 1
      end
    end

    module PrimalWeather
      private

      def fastest_primal_weather_candidate(logic)
        logic.all_alive_battlers.select do |battler|
          battler != @target && battler.ability_effects.any? { |effect| effect.is_a?(Battle::Effects::Ability::PrimalWeatherBase) }
        end.max_by(&:spd)
      end

      def relay_or_clear_primal_weather(handler)
        candidate = fastest_primal_weather_candidate(handler.logic)
        return handler.logic.weather_change_handler.weather_change(:none) unless candidate
        effect = candidate.ability_effects.find { |ability| ability.is_a?(Battle::Effects::Ability::PrimalWeatherBase) }
        effect.on_switch_in(handler, candidate)
      end
    end

    module BattleEnd
      def handle_natural_cure_event(creatures)
        creatures.each { |pokemon| pokemon.cure if pokemon.original.has_ability?(:natural_cure) }
      end

      def handle_honey_gathering_event(creatures)
        creatures.each do |pokemon|
          next unless pokemon.original.has_ability?(:honey_gather) && pokemon.item_holding == 0
          next if pokemon.original.egg? || logic.generic_rng.rand(100) >= pokemon.level / 2
          pokemon.item_holding = data_item(:honey).id
        end
      end

      def handle_pickup_event(creatures)
        creatures.each do |pokemon|
          next unless pokemon.original.has_ability?(:pickup) && pokemon.item_holding == 0
          next unless logic.battle_result == 0 && !pokemon.original.egg? && logic.generic_rng.rand(100) < 10
          pokemon.item_holding = pickup_item(pokemon.original)
        end
      end
    end
  end
end

if defined?(Battle::Logic::SwitchHandler)
  Battle::Logic::SwitchHandler.prepend(DMC::MultipleAbilities::SwitchEvents)
  Battle::Logic::DamageHandler.prepend(DMC::MultipleAbilities::DamageEvents)
  Battle::Logic::AbilityChangeHandler.prepend(DMC::MultipleAbilities::AbilityChanges)
  Battle::Logic::BattleEndHandler.prepend(DMC::MultipleAbilities::BattleEnd)
  Battle::Effects::Ability::NeutralizingGas.prepend(DMC::MultipleAbilities::NeutralizingGas)
  Battle::Effects::Ability::Plus.prepend(DMC::MultipleAbilities::Plus)
  Battle::Effects::Ability::PrimalWeatherBase.prepend(DMC::MultipleAbilities::PrimalWeather)
end