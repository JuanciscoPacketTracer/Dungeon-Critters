require 'minitest/autorun'
require 'ostruct'

ROOT = File.expand_path('../..', __dir__)

def engine_method(klass, file, name)
  source = File.readlines(File.join(ROOT, 'psdk_scripts', file))
  tree = RubyVM::AbstractSyntaxTree.parse(source.join)
  find_method = lambda do |node|
    next unless node.is_a?(RubyVM::AbstractSyntaxTree::Node)
    next node if node.type == :DEFN && node.children.first == name
    node.children.each do |child|
      found = find_method.call(child)
      return found if found
    end
    nil
  end
  node = find_method.call(tree)
  raise "Missing engine method #{name}" unless node.is_a?(RubyVM::AbstractSyntaxTree::Node)
  klass.class_eval(source[(node.first_lineno - 1)..(node.last_lineno - 1)].join, file, node.first_lineno)
end

ABILITIES = %i[__undef__ intimidate rough_skin natural_cure blaze flash_fire neutralizing_gas tablets_of_ruin sword_of_ruin mummy parental_bond].each_with_index.to_h do |symbol, index|
  [symbol, OpenStruct.new(id: index, db_symbol: symbol, name: symbol.to_s, descr: "Description #{symbol}")]
end
def data_ability(value)
  (value.is_a?(Integer) ? ABILITIES.values.find { |entry| entry.id == value } : ABILITIES[value]) || ABILITIES[:__undef__]
end

module PFM
  class Pokemon
    attr_accessor :ability
    def initialize
      @ability = 1
    end
    def data
      OpenStruct.new(abilities: %i[intimidate rough_skin natural_cure intimidate])
    end
    alias get_data data
    def db_symbol
      :test_species
    end
    def form
      0
    end
    def ability_db_symbol
      data_ability(ability).db_symbol
    end
    def ability_name
      data_ability(ability_db_symbol).name
    end
  end
  class PokemonBattler < Pokemon
    attr_accessor :bank, :position, :effects, :original, :turn_count, :last_sent_turn
    attr_reader :cured
    def initialize(original, scene, *)
      @original, @scene = original, scene
      @ability = original.ability
      @battle_properties = {}
      @bank, @position = 0, 0
      @effects = TestEffects.new
    end
    def spd_basis
      10
    end
    alias spd spd_basis
    def dead?
      false
    end
    def cure
      @cured = true
    end
    def status_effect
      nil
    end
    def item_effect
      nil
    end
    def reset_states
      @battle_properties.clear
    end
  end
end

class TestEffects
  attr_accessor :suppressed
  def has?(name = nil)
    name == :ability_suppressed && @suppressed
  end
  def each
    return enum_for(__method__) unless block_given?
  end
end

module Battle
  class Scene
    def safari?
      false
    end
  end
  module Effects
    class Ability
      attr_reader :target, :db_symbol, :affect_allies
      attr_reader :switch_count
      attr_accessor :activated
      def initialize(logic, target, symbol)
        @logic, @target, @db_symbol = logic, target, symbol
        @affect_allies = false
        @activated = false
      end
      def on_switch_event(*)
        @switch_count = (@switch_count || 0) + 1
        @logic.events << [:switch, db_symbol]
      end
      def activated?
        @activated
      end
      def on_post_damage(*)
        @logic.events << [:damage, db_symbol]
      end
      def on_post_damage_death(*)
        @logic.events << [:death, db_symbol]
      end
      def on_end_turn_event(*)
        @logic.events << [:turn, db_symbol]
      end
      def base_power_multiplier(*)
        2
      end
      class Mummy < Ability
      end
      class NeutralizingGas < Ability
      end
      class Plus < Ability
      end
      class PrimalWeatherBase < Ability
      end
      class Commander < Ability
        COMMANDERS = {}
      end
    end
  end
  class Logic
    attr_accessor :scene, :events, :test_battlers
    class SwitchHandler
      OF_RUINS_ABILITY = %i[tablets_of_ruin sword_of_ruin]
      attr_reader :logic, :pre_checked_effects
      def initialize(logic)
        @logic = logic
        @pre_checked_effects = []
      end
      %i[execute_primal_reversion_switch_event execute_mirror_herb_switch_event update_encounter_list execute_illusion_switch_event execute_meloetta_switch_event].each do |name|
        define_method(name) { |*| nil }
      end
    end
    class DamageHandler
    end
    class AbilityChangeHandler
      CANT_OVERWRITE_ABILITIES = []
      RECEIVER_CANT_COPY_ABILITIES = []
      SKILL_BLOCKING_ABILITIES = {}
      attr_reader :logic
      def initialize(logic, scene)
        @logic, @scene = logic, scene
      end
      def handle_pre_ability_change_events(*)
      end
      def handle_post_ability_change_events(*)
      end
    end
    class BattleEndHandler
    end
    def initialize(scene)
      @scene, @events = scene, []
      @position_effects = [[TestEffects.new]]
      @bank_effects = [TestEffects.new]
      @terrain_effects = TestEffects.new
    end
    def allies_of(*)
      []
    end
    def all_alive_battlers
      @test_battlers
    end
    def switch_handler
      SwitchHandler.new(self)
    end
    def raw_weather_effect
      nil
    end
    def field_terrain_effect
      nil
    end
  end
  class Visual
    attr_reader :shown, :ticks
    def initialize
      @shown, @ticks = [], 0
      @ability_bars = {0 => [TestBar.new(self)]}
      @item_bars = {0 => [nil]}
    end
    def lock
      @locking = true
    end
    def unlock
      @locking = false
    end
    def scene_update_proc
      yield
      @ticks += 1
      @ability_bars[0][0].update
    end
    def wait_for_animation
      nil
    end
  end
end

class TestBar
  attr_accessor :z
  attr_reader :no_go_out
  def initialize(visual)
    @visual, @remaining = visual, 0
  end
  def data=(pokemon)
    @name = pokemon.ability_name
  end
  def go_in_ability(held)
    raise 'Popup overwritten before previous popup finished' unless done?
    @no_go_out = held
    @remaining = held ? 1 : 3
    @visual.shown << @name
  end
  def go_out
    @no_go_out = false
    @remaining = 2
  end
  def update
    @remaining -= 1 if @remaining > 0
  end
  def done?
    @remaining == 0
  end
end

module Configs
  def self.sounds
    OpenStruct.new(effect_activation_se: nil)
  end
end
$game_system = Object.new
def $game_system.se_play(*)
end

%i[ability ability= ability_db_symbol battle_ability_db_symbol has_ability? ability_effect].each do |name|
  engine_method(PFM::PokemonBattler, '5_Battle_03_PokemonBattler.rb', name)
end
engine_method(Battle::Logic, '5_Battle_04_Logic.rb', :each_effects)
engine_method(Battle::Visual, '5_Battle_02_Visual.rb', :show_ability)
engine_method(Battle::Visual, '5_Battle_02_Visual.rb', :hide_ability)
engine_method(Battle::Logic::SwitchHandler, '5_Battle_04_Logic.rb', :execute_switch_events)
engine_method(Battle::Logic::AbilityChangeHandler, '5_Battle_04_Logic.rb', :change_ability)
Dir[File.join(ROOT, '99999 Multiple Abilities', '*.rb')].sort.each { |file| require file }
$game_temp = OpenStruct.new(battle_turn: 0)

def parse_text_with_pokemon(*)
  ''
end

class MultipleAbilitiesTest < Minitest::Test
  def setup
    @scene = Battle::Scene.new
    @logic = Battle::Logic.new(@scene)
    @scene.define_singleton_method(:logic) { @test_logic }
    @scene.instance_variable_set(:@test_logic, @logic)
    $scene = @scene
    @pokemon = PFM::Pokemon.new
    @battler = PFM::PokemonBattler.new(@pokemon, @scene)
    @logic.test_battlers = [@battler]
    @logic.singleton_class.class_eval do
      def each_effects(*battlers, &block)
        return super unless block
        super(*battlers) { |effect| block.call(effect) if effect }
      end
    end
    @scene.define_singleton_method(:visual) { @test_visual }
    @scene.instance_variable_set(:@test_visual, Battle::Visual.new)
    @scene.define_singleton_method(:display_message_and_wait) { |*| nil }
  end

  def test_species_abilities_are_unique_and_all_active
    assert_equal %i[intimidate rough_skin natural_cure], @battler.ability_db_symbols
    assert @battler.has_ability?(:rough_skin)
  end

  def test_every_ability_receives_each_event
    %i[on_switch_event on_post_damage on_post_damage_death on_end_turn_event].each do |event|
      @logic.events.clear
      @logic.each_effects(@battler) { |effect| effect&.public_send(event, nil) }
      assert_equal %i[intimidate rough_skin natural_cure], @logic.events.map(&:last)
    end
  end

  def test_modifiers_stack
    product = @logic.each_effects(@battler).compact.reduce(1) { |value, effect| value * effect.base_power_multiplier }
    assert_equal 8, product
  end

  def test_state_is_independent
    @battler.ability_effect(:intimidate).activated = true
    refute @battler.ability_effect(:rough_skin).activated
    assert_same @battler.ability_effect(:intimidate), @battler.ability_effect(:intimidate)
  end

  def test_suppression_does_not_destroy_state
    effect = @battler.ability_effect(:intimidate)
    @battler.effects.suppressed = true
    refute @battler.has_ability?(:intimidate)
    assert_empty @battler.battle_ability_db_symbols
    @battler.effects.suppressed = false
    assert_same effect, @battler.ability_effect(:intimidate)
  end

  def test_replacement_and_nil_reset
    @battler.ability = data_ability(:blaze).id
    assert_equal [:blaze], @battler.ability_db_symbols
    @battler.ability = nil
    assert_equal @pokemon.ability_db_symbols, @battler.ability_db_symbols
  end

  def test_popups_wait_and_use_exact_ability_name
    visual = Battle::Visual.new
    %i[intimidate rough_skin].each do |symbol|
      @battler.with_ability_context(symbol) { visual.show_ability(@battler) }
    end
    assert_equal %w[intimidate rough_skin], visual.shown
    assert_operator visual.ticks, :>=, 3
  end

  def test_held_popup_is_closed_before_next_popup
    visual = Battle::Visual.new
    @battler.with_ability_context(:intimidate) { visual.show_ability(@battler, true) }
    @battler.with_ability_context(:rough_skin) { visual.show_ability(@battler) }
    assert_equal %w[intimidate rough_skin], visual.shown
  end

  def test_ability_prevention_stops_later_effects
    visited = []
    result = @logic.each_effects(@battler) do |effect|
      next unless effect
      visited << effect.db_symbol
      :prevent if effect.db_symbol == :rough_skin
    end
    assert_equal :prevent, result
    assert_equal %i[intimidate rough_skin], visited
  end

  def test_nested_lookup_uses_the_matching_ability_state
    @battler.ability_effect(:rough_skin).activated = true
    @battler.with_ability_context(:intimidate) do
      assert @battler.has_ability?(:rough_skin)
      assert @battler.ability_effect.activated
      assert_equal :intimidate, @battler.popup_ability
    end
  end

  def test_ai_clone_has_independent_effect_state
    original_effect = @battler.ability_effect(:intimidate)
    original_effect.instance_variable_set(:@stats, [[:atk, 1]])
    clone = @battler.clone
    clone_effect = clone.ability_effect(:intimidate)
    clone_effect.activated = true
    clone_effect.instance_variable_get(:@stats).first << :changed
    refute original_effect.activated
    assert_equal [[:atk, 1]], original_effect.instance_variable_get(:@stats)
    assert_same clone, clone_effect.target
  end

  def test_summary_names_follow_runtime_overrides
    @pokemon.abilities = %i[blaze flash_fire blaze]
    assert_equal 'blaze / flash_fire', @pokemon.abilities_name
    battler = PFM::PokemonBattler.new(@pokemon, @scene)
    assert_equal %i[blaze flash_fire], battler.ability_db_symbols
    assert_equal :blaze, battler.ability_effect.db_symbol
    assert_equal :blaze, battler.battle_ability_db_symbol
  end

  def test_ally_only_effects_do_not_leak_other_abilities
    ally = PFM::PokemonBattler.new(@pokemon, @scene)
    ally.ability_effect(:rough_skin).instance_variable_set(:@affect_allies, true)
    @logic.define_singleton_method(:allies_of) { |pokemon| pokemon.equal?(ally) ? [] : [ally] }
    effects = @logic.each_effects(@battler).compact
    assert_equal [:rough_skin], effects.select { |effect| effect.target.equal?(ally) }.map(&:db_symbol)
  end

  def test_actual_switch_in_dispatches_each_ability_once
    @logic.switch_handler.execute_switch_events(@battler, @battler)
    assert_equal %i[intimidate rough_skin natural_cure], @logic.events.map(&:last)
    @battler.ability_effects.each { |effect| assert_equal 1, effect.switch_count }
  end

  def test_special_gas_dispatch_does_not_duplicate_or_skip_other_abilities
    @pokemon.abilities = %i[neutralizing_gas intimidate rough_skin]
    @battler = PFM::PokemonBattler.new(@pokemon, @scene)
    @logic.test_battlers = [@battler]
    @logic.switch_handler.execute_switch_events(@battler, @battler)
    assert_equal %i[neutralizing_gas intimidate rough_skin], @logic.events.map(&:last)
  end

  def test_each_ruin_ability_is_dispatched_once
    @pokemon.abilities = %i[tablets_of_ruin sword_of_ruin rough_skin]
    @battler = PFM::PokemonBattler.new(@pokemon, @scene)
    @logic.test_battlers = [@battler]
    @logic.switch_handler.execute_switch_events(@battler, @battler)
    assert_equal %i[tablets_of_ruin sword_of_ruin rough_skin], @logic.events.map(&:last)
  end

  def test_natural_cure_at_battle_end_uses_original_pool
    @battler.effects.suppressed = true
    Battle::Logic::BattleEndHandler.new.handle_natural_cure_event([@battler])
    assert @battler.cured
  end

  def test_copy_transfers_full_pool_and_activates_each_once
    receiver = PFM::Pokemon.new
    receiver.abilities = [:blaze]
    target = PFM::PokemonBattler.new(receiver, @scene)
    handler = Battle::Logic::AbilityChangeHandler.new(@logic, @scene)
    handler.apply_ability_change(target, :intimidate, @battler)
    assert_equal @battler.ability_db_symbols, target.ability_db_symbols
    target.ability_effects.each { |effect| assert_equal 1, effect.switch_count }
  end

  def test_fixed_replacement_does_not_copy_donor_pool
    handler = Battle::Logic::AbilityChangeHandler.new(@logic, @scene)
    handler.apply_ability_change(@battler, :flash_fire, @battler, OpenStruct.new(db_symbol: :simple_beam))
    assert_equal [:flash_fire], @battler.ability_db_symbols
  end

  def test_parental_bond_keeps_exact_state_after_other_ability_checks
    @pokemon.abilities = %i[intimidate parental_bond]
    user = PFM::PokemonBattler.new(@pokemon, @scene)
    effect = user.ability_effect(:parental_bond)
    effect.define_singleton_method(:number_of_attacks) { 2 }
    effect.define_singleton_method(:first_effect_can_be_applied?) { |*| true }
    effect.singleton_class.attr_accessor :attack_number
    user.define_singleton_method(:add_move_to_history) { |*| nil }
    user.define_singleton_method(:add_successful_move_to_history) { |*| nil }
    @scene.visual.define_singleton_method(:set_info_state) { |*| nil }
    move = Object.new
    move.extend(DMC::MultipleAbilities::MoveChecks)
    move.instance_variable_set(:@scene, @scene)
    move.define_singleton_method(:scene) { @scene }
    move.define_singleton_method(:proceed_internal_precheck) { |_user, targets| targets }
    move.define_singleton_method(:post_accuracy_check_effects) { |*| nil }
    move.define_singleton_method(:post_accuracy_check_move) { |*| nil }
    move.define_singleton_method(:play_animation) { |battler, _targets| battler.has_ability?(:intimidate) }
    move.define_singleton_method(:one_target_from_zone_attack) { |*| false }
    move.define_singleton_method(:one_target?) { true }
    move.define_singleton_method(:multi_hit?) { false }
    move.define_singleton_method(:status?) { false }
    move.define_singleton_method(:be_method) { :s_basic }
    %i[deal_damage effect_working? deal_status deal_stats deal_effect].each do |name|
      move.define_singleton_method(name) { |battler, _targets| battler.has_ability?(:intimidate) }
    end
    move.define_singleton_method(:parse_text) { |*| '' }
    PFM.const_set(:Text, Module.new) unless PFM.const_defined?(:Text)
    PFM::Text.const_set(:NUMB, [nil, 'number']) unless PFM::Text.const_defined?(:NUMB)
    move.proceed_internal_parental_bond(user, [@battler])
    assert_equal 1, effect.attack_number
    refute effect.activated
    refute user.ability_effect(:intimidate).activated
    assert_equal ['parental_bond'], @scene.visual.shown
  end
end