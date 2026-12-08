module DMC
  module MultipleAbilities
    SPECIES_ABILITIES = {}
    EXCLUDED_ABILITIES = {}
    EFFECT_CONTEXTS = {}

    def self.copy_state(value, memo = {})
      return value unless value.is_a?(Array) || value.is_a?(Hash)
      return memo[value.object_id] if memo.key?(value.object_id)
      copy = value.dup
      memo[value.object_id] = copy
      if copy.is_a?(Array)
        copy.map! { |entry| copy_state(entry, memo) }
      else
        copy.transform_values! { |entry| copy_state(entry, memo) }
      end
      copy
    end

    def self.normalize(values)
      Array(values).compact.map { |value| data_ability(value).db_symbol }.reject { |symbol| symbol == :__undef__ }.uniq
    end

    def self.prepare_effect(klass)
      return if EFFECT_CONTEXTS[klass]
      wrapper = Module.new
      methods = klass.instance_methods - Object.instance_methods
      methods -= %i[target db_symbol affect_allies]
      methods.each do |method_name|
        wrapper.define_method(method_name) do |*args, **kwargs, &block|
          if method_name == :on_switch_event && args[2].equal?(target) && target.respond_to?(:dead?) && target.dead?
            next nil
          end
          target.with_ability_context(db_symbol) { super(*args, **kwargs, &block) }
        end
      end
      EFFECT_CONTEXTS[klass] = wrapper
      klass.prepend(wrapper)
    end

    module Pokemon
      def with_ability_context(symbol)
        previous = @dmc_ability_context
        @dmc_ability_context = symbol
        yield
      ensure
        @dmc_ability_context = previous
      end

      def ability_db_symbol
        @dmc_ability_context || super
      end

      def ability_db_symbols
        configured = SPECIES_ABILITIES[[db_symbol, form]] || SPECIES_ABILITIES[db_symbol] if respond_to?(:db_symbol)
        values = @dmc_abilities || configured || data.abilities
        excluded = EXCLUDED_ABILITIES[db_symbol] || [] if respond_to?(:db_symbol)
        MultipleAbilities.normalize(values) - MultipleAbilities.normalize(excluded)
      end

      def abilities=(values)
        @dmc_abilities = values.nil? ? nil : MultipleAbilities.normalize(values)
      end

      def ability_list
        ability_db_symbols
      end

      def has_ability?(value)
        ability_db_symbols.include?(data_ability(value).db_symbol)
      end

      def abilities_name
        ability_db_symbols.map { |symbol| data_ability(symbol).name }.join(' / ')
      end

      def abilities_descr
        ability_db_symbols.map { |symbol| "#{data_ability(symbol).name}: #{data_ability(symbol).descr}" }.join("\n")
      end
    end

    module Battler
      attr_reader :last_checked_ability

      def initialize(original, scene, *args, **kwargs)
        super
        @dmc_abilities = original.instance_variable_get(:@dmc_abilities)&.dup
      end

      def ability_db_symbols
        return @battle_properties[:dmc_abilities].dup if @battle_properties[:dmc_abilities]
        return MultipleAbilities.normalize([@battle_properties[:ability]]) if @battle_properties[:ability]
        super
      end

      def battle_ability_db_symbols
        return [] if @scene.safari? || effects.has?(:ability_suppressed)
        ability_db_symbols
      end

      def has_ability?(value)
        symbol = data_ability(value).db_symbol
        return false unless battle_ability_db_symbols.include?(symbol)
        @last_checked_ability = symbol
        true
      end

      def with_ability_context(symbol)
        previous = @dmc_ability_context
        previous_checked = @last_checked_ability
        @dmc_ability_context = symbol
        @last_checked_ability = symbol
        yield
      ensure
        @dmc_ability_context = previous
        @last_checked_ability = previous_checked
      end

      def ability_db_symbol
        @dmc_ability_context || super
      end

      def battle_ability_db_symbol
        symbols = battle_ability_db_symbols
        return :__undef__ if symbols.empty?
        primary = @dmc_ability_context || super
        symbols.include?(primary) ? primary : symbols.first
      end

      def ability_name
        data_ability(@dmc_popup_ability || @dmc_ability_context || @last_checked_ability || ability_db_symbol).name
      end

      def popup_ability
        @dmc_ability_context || @last_checked_ability || battle_ability_db_symbol
      end

      def with_popup_ability(symbol)
        previous = @dmc_popup_ability
        @dmc_popup_ability = symbol
        yield
      ensure
        @dmc_popup_ability = previous
      end

      def ability=(value)
        value.nil? ? @battle_properties.delete(:ability) : super
        @battle_properties.delete(:dmc_abilities)
        @dmc_ability_effects = nil
        @last_checked_ability = nil
      end

      def battle_abilities=(values)
        symbols = MultipleAbilities.normalize(values)
        self.ability = data_ability(symbols.first || :__undef__).id
        @battle_properties[:dmc_abilities] = symbols
      end

      def restore_ability
        super
        @battle_properties.delete(:ability)
        @battle_properties.delete(:dmc_abilities)
        @dmc_ability_effects = nil
        @last_checked_ability = nil
      end

      def reset_states
        super
        @dmc_ability_effects = nil
        @last_checked_ability = nil
        @dmc_ability_context = nil
      end

      def transform=(pokemon)
        super
        self.battle_abilities = pokemon.ability_db_symbols if pokemon
      end

      def ability_effect(symbol = nil)
        symbols = battle_ability_db_symbols
        symbol ||= [@last_checked_ability, @dmc_ability_context, battle_ability_db_symbol].find { |candidate| symbols.include?(candidate) }
        symbol = :__undef__ unless symbols.include?(symbol)
        @dmc_ability_effects ||= {}
        @dmc_ability_effects[symbol] ||= begin
          effect = Battle::Effects::Ability.new(@scene.logic, self, symbol)
          MultipleAbilities.prepare_effect(effect.class)
          effect
        end
      end

      def ability_effects
        battle_ability_db_symbols.map { |symbol| ability_effect(symbol) }
      end

      def battle_item_db_symbol
        return :__undef__ if has_ability?(:klutz)
        super
      end

      def current_ability_ignoring_ability?
        return true if self.class::ABILITIES_IGNORING_ABILITIES.any? { |symbol| has_ability?(symbol) }
        super
      end

      def initialize_copy(other)
        super
        @battle_properties = @battle_properties.dup
        @battle_properties[:dmc_abilities] = @battle_properties[:dmc_abilities]&.dup if @battle_properties.key?(:dmc_abilities)
        @dmc_abilities = @dmc_abilities&.dup
        @dmc_ability_effects = @dmc_ability_effects&.transform_values do |effect|
          copy = effect.clone
          copy.instance_variables.each do |variable|
            copy.instance_variable_set(variable, MultipleAbilities.copy_state(copy.instance_variable_get(variable)))
          end
          copy.instance_variable_set(:@target, self)
          copy.instance_variable_set(:@logic, @scene.logic)
          copy
        end
      end
    end

    module Logic
      def each_effects(*battlers)
        return to_enum(__method__, *battlers) unless block_given?
        selected = battlers.compact.uniq.sort_by(&:spd_basis).reverse
        yielder = proc do |effect|
          result = yield(effect)
          return result if result.is_a?(Symbol)
        end
        selected.each { |battler| battler.effects.each(&yielder) }
        selected.each { |battler| yielder.call(battler.status_effect) }
        selected.each { |battler| @position_effects[battler.bank][battler.position]&.each(&yielder) }
        selected.map(&:bank).uniq.each { |bank| @bank_effects[bank]&.each(&yielder) }
        yielder.call(raw_weather_effect)
        yielder.call(field_terrain_effect)
        @terrain_effects.each(&yielder)
        selected.each { |battler| battler.ability_effects.each(&yielder) }
        allies = selected.flat_map { |pokemon| allies_of(pokemon) }.uniq - selected
        allies.each do |ally|
          ally.ability_effects.select(&:affect_allies).each(&yielder)
        end
        selected.each { |battler| yielder.call(battler.item_effect) }
        nil
      end

      def weather_effects_disabled?
        all_alive_battlers.any? { |battler| battler.has_ability?(:air_lock) || battler.has_ability?(:cloud_nine) }
      end
    end

    module Visual
      def show_ability(target, no_go_out = false)
        return if target.position.nil? || target.position < 0
        previous = @dmc_last_ability_bar
        if previous
          previous.go_out if previous.no_go_out
          dmc_wait_for_ability_bar(previous)
        end
        bar = @ability_bars[target.bank]&.[](target.position)
        return unless bar
        dmc_wait_for_ability_bar(bar) unless bar.equal?(previous)
        bar.animation_handler[:in_out] = nil if bar.respond_to?(:animation_handler)
        target.with_popup_ability(target.popup_ability) { super }
        @dmc_last_ability_bar = bar
      end

      def hide_ability(target)
        return if target.position.nil? || target.position < 0
        bar = @ability_bars[target.bank]&.[](target.position)
        return unless bar
        super
      end

      private

      def dmc_wait_for_ability_bar(bar)
        was_locked = @locking
        lock unless was_locked
        scene_update_proc {} until bar.done?
      ensure
        unlock unless was_locked
      end
    end
  end
end

PFM::Pokemon.prepend(DMC::MultipleAbilities::Pokemon)
PFM::PokemonBattler.prepend(DMC::MultipleAbilities::Battler)
Battle::Logic.prepend(DMC::MultipleAbilities::Logic)
Battle::Visual.prepend(DMC::MultipleAbilities::Visual)