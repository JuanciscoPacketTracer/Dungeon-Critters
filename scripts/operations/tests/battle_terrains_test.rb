# frozen_string_literal: true

require 'minitest/autorun'
require 'csv'
require 'json'
require 'ostruct'

ROOT = File.expand_path('../..', __dir__)
PROJECT = File.expand_path('..', ROOT)

def engine_method(klass, file, name)
  source = File.readlines(File.join(ROOT, 'psdk_scripts', file))
  find = lambda do |node|
    next unless node.is_a?(RubyVM::AbstractSyntaxTree::Node)
    next node if node.type == :DEFN && node.children.first == name
    node.children.each do |child|
      result = find.call(child)
      return result if result
    end
    nil
  end
  node = find.call(RubyVM::AbstractSyntaxTree.parse(source.join))
  raise "Missing engine method #{name}" unless node
  klass.class_eval(source[(node.first_lineno - 1)..(node.last_lineno - 1)].join, file, node.first_lineno)
end

def log_data(*); true; end
def parse_text(_file, id); "engine:#{id}"; end
def parse_text_with_pokemon(_file, id, _pokemon); "engine:#{id}"; end

TYPES = Dir[File.join(PROJECT, 'Data', 'Studio', 'types', '*.json')].to_h do |path|
  data = JSON.parse(File.read(path, encoding: 'UTF-8'))
  [data.fetch('dbSymbol').to_sym, OpenStruct.new(id: data.fetch('id'), db_symbol: data.fetch('dbSymbol').to_sym)]
end
def data_type(symbol)
  TYPES[symbol] || TYPES.fetch(:__undef__)
end

module Studio
  module Text
    def self.get_external(file, index)
      CSV.read(File.join(PROJECT, 'Data', 'Text', 'Dialogs', "#{file}.csv"), encoding: 'UTF-8').fetch(index + 1).first
    end
  end
end

module PFM
  class PokemonBattler
    attr_reader :hp, :level
    attr_accessor :types
    def initialize(scene, types = [])
      @scene, @types, @hp, @level = scene, types, 999, 50
    end
    def spd; 100; end
    def type_flying?; types.include?(:flying); end
    def type_ghost?; types.include?(:ghost); end
    def type_skeleton?; types.include?(:skeleton); end
    def effects; @effects ||= Object.new.tap { |e| def e.has?(*); false; end }; end
    def has_ability?(*); false; end
  end
end

module Battle
  module Effects
    class EffectBase
      def initialize(logic); @logic = logic; end
      def mod3_multiplier(*); 1; end
      def prevent_critical_hit?(*); false; end
      def force_critical_hit?(*); false; end
      def on_post_fterrain_change(*); end
    end
  end
  class Logic
    CRITICAL_RATES = { 0 => 0 }
    attr_accessor :field_terrain, :extra_effects
    attr_reader :scene, :move_damage_rng
    def initialize(scene)
      @scene = scene
      @move_damage_rng = Object.new
      def @move_damage_rng.rand(*); 100; end
      @move_critical_rng = @move_damage_rng
      init_effects
    end
    def init_effects; @field_terrain = :none; end
    def field_terrain_effect
      if !@field_terrain_effect || @field_terrain_effect.db_symbol != field_terrain
        @field_terrain_effect = Battle::Effects::FieldTerrain.new(self, field_terrain)
      end
      @field_terrain_effect
    end
    def all_alive_battlers; []; end
    def fterrain_change_handler; FTerrainChangeHandler.new(self); end
    def each_effects(*)
      effects = [field_terrain_effect] + Array(extra_effects)
      return effects.each unless block_given?
      effects.each { |effect| yield effect }
    end
    def calc_critical_count(*); 0; end
    class FTerrainChangeHandler
      FTERRAIN_SYM_TO_MSG = {
        none: { psychic_terrain: 347 },
        psychic_terrain: 346
      }.freeze
      attr_reader :logic
      def initialize(logic)
        @logic, @scene = logic, logic.scene
      end
    end
  end
  class Scene
    attr_accessor :logic
    attr_reader :messages, :visual
    def initialize
      @messages = []
      @visual = OpenStruct.new
      def @visual.show_terrain_animation(*); end
    end
    def display_message_and_wait(message); messages << message; end
    def show_enter_event; messages << :switch_events; end
  end
  class Move
    module Mechanics
      module LocationBased
        def location_type; :normal_location; end
      end
    end
    attr_reader :logic
    def initialize(logic, types = [])
      @logic, @types = logic, types
    end
    def db_symbol; :test_move; end
    def definitive_types(*); @types.map { |symbol| data_type(symbol).id }; end
    def critical_rate; 0; end
    def calc_base_power(*); 100; end
    def calc_sp_atk(*); 100; end
    def calc_sp_def(*); 100; end
    def calc_mod1(*); 1; end
    def calc_ch(*); 1; end
    def calc_mod2(*); 1; end
    def calc_r_range; 85..100; end
    def calc_stab(*); 1; end
    def calc_type_n_multiplier(_target, type, _types); type == :type1 ? 2 : 1; end
    def authentic?; false; end
    def scene; logic.scene; end
    def target_immune?(_user, target); target.types.include?(:immune); end
    def move_blocked_by_target?(_user, target); target.types.include?(:protected); end
    def proceed_move_accuracy(_user, _targets); []; end
  end
end

module UI
  class TerrainAnimation
    def show_terrain_animation(terrain, _last = :none)
      @current_terrain_animation.dispose_terrain_animation if terrain == :none
    end
  end
end

require File.join(ROOT, 'psdk_scripts', '5_Battle_06_Effects_07_Field_Terrain_Effects')
engine_method(Battle::Logic, '5_Battle_04_Logic.rb', :calc_critical_hit)
engine_method(Battle::Logic::FTerrainChangeHandler, '5_Battle_04_Logic.rb', :fterrain_change)
engine_method(Battle::Logic::FTerrainChangeHandler, '5_Battle_04_Logic.rb', :show_fterrain_message)
engine_method(Battle::Move, '5_Battle_10_Move.rb', :damages)
engine_method(Battle::Move, '5_Battle_10_Move.rb', :calc_mod3)
engine_method(Battle::Move, '5_Battle_10_Move.rb', :accuracy_immunity_test)
require File.join(ROOT, '99999 Battle Terrains', '00000 Battle Terrains')

class BattleTerrainsTest < Minitest::Test
  def setup
    @scene = Battle::Scene.new
    @logic = Battle::Logic.new(@scene)
    @scene.logic = @logic
    @user = PFM::PokemonBattler.new(@scene)
    @target = PFM::PokemonBattler.new(@scene)
  end

  def multiplier(terrain, types, target_types = [])
    @logic.field_terrain = terrain
    @target.types = target_types
    @logic.field_terrain_effect.mod3_multiplier(@user, @target, Battle::Move.new(@logic, types))
  end

  def test_offensive_types_use_effective_move_types_and_never_stack
    { village_grounds: %i[bovine hearth], rocky_ground: %i[rock ground],
      haunted_grounds: %i[ghost], library: %i[psychic hearth] }.each do |terrain, types|
      types.each { |type| assert_equal 1.25, multiplier(terrain, [type]) }
      assert_equal 1.25, multiplier(terrain, types)
      assert_equal 1, multiplier(terrain, [:water])
    end
    assert_equal 0.75, multiplier(:village_grounds, [:demon])
    assert_equal 1.25, multiplier(:village_grounds, %i[demon bovine])
  end

  def test_defense_and_trial_damage_preserve_type_effectiveness
    assert_equal 0.75, multiplier(:graveyard, [:water], %i[ghost skeleton])
    assert_equal 1, multiplier(:graveyard, [:water], [:water])
    assert_equal 1.2, multiplier(:trial_grounds, [:water])
    move = Battle::Move.new(@logic, [:water])
    @logic.field_terrain = :none
    base = move.damages(@user, @target)
    @logic.field_terrain = :trial_grounds
    assert_equal (base * 1.2).floor, move.damages(@user, @target)
    @logic.field_terrain = :graveyard
    @target.types = [:ghost]
    assert_equal (base * 0.75).floor, move.damages(@user, @target)
  end

  def test_rocky_speed_is_removed_after_terrain_changes
    @user.types = %i[flying rock]
    @logic.field_terrain = :rocky_ground
    assert_equal 75, @user.spd
    @logic.field_terrain = :psychic_terrain
    assert_equal 100, @user.spd
  end

  def test_trial_stops_critical_and_accuracy_roll_without_changing_other_terrain
    @logic.field_terrain = :trial_grounds
    forced = Battle::Effects::EffectBase.new(@logic)
    def forced.force_critical_hit?(*); true; end
    @logic.extra_effects = [forced]
    refute @logic.calc_critical_hit(@user, @target, 10)
    move = Battle::Move.new(@logic)
    assert_equal [@target], move.send(:proceed_move_accuracy, @user, [@target])
    immune = PFM::PokemonBattler.new(@scene, [:immune])
    protected_target = PFM::PokemonBattler.new(@scene, [:protected])
    assert_equal [@target], move.send(:accuracy_immunity_test, @user, [@target, immune, protected_target])
    @logic.field_terrain = :none
    assert_equal [], move.send(:proceed_move_accuracy, @user, [@target])
  end

  def test_map_configuration_and_terrain_replacement
    maps = DMC::BattleTerrains.send(:remove_const, :MAPS)
    DMC::BattleTerrains.const_set(:MAPS, { 10 => :library }.freeze)
    $game_map = OpenStruct.new(map_id: 10)
    first = Battle::Logic.new(@scene)
    assert_equal :library, first.field_terrain
    assert_equal Float::INFINITY, first.field_terrain_effect.internal_counter
    @scene.logic = first
    @scene.send(:show_enter_event)
    assert_equal :switch_events, @scene.messages.last
    assert_includes @scene.messages.first, 'Psychic'
    handler = Battle::Logic::FTerrainChangeHandler.new(first)
    handler.fterrain_change(:psychic_terrain, 5)
    assert_equal :psychic_terrain, first.field_terrain
    assert_equal 5, first.field_terrain_effect.internal_counter
    5.times { first.field_terrain_effect.on_end_turn_event(first, @scene, []) }
    assert_equal :none, first.field_terrain
    assert_equal :library, Battle::Logic.new(@scene).field_terrain
  ensure
    DMC::BattleTerrains.send(:remove_const, :MAPS)
    DMC::BattleTerrains.const_set(:MAPS, maps)
    $game_map = nil
  end

  def test_missing_animation_is_safe
    UI::TerrainAnimation.new.show_terrain_animation(:none, :library)
  end

  def test_location_based_moves_keep_map_behavior_on_custom_terrain
    @logic.field_terrain = :library
    $game_map = Object.new
    def $game_map.location_type(x, y); [x, y]; end
    $game_player = OpenStruct.new(x: 3, y: 4)
    instance = Object.new.extend(Battle::Move::Mechanics::LocationBased)
    logic = @logic
    instance.define_singleton_method(:logic) { logic }
    assert_equal [3, 4], instance.send(:location_type)
    @logic.field_terrain = :psychic_terrain
    assert_equal :normal_location, instance.send(:location_type)
  ensure
    $game_map = nil
    $game_player = nil
  end

  def test_localization_sources_and_compiled_files_match
    source = File.join(PROJECT, 'Data', 'Text', 'Dialogs', '190001.csv')
    mirror = File.join(PROJECT, 'resources', 'Data', 'Text', 'Dialogs', '190001.csv')
    assert_equal File.binread(source), File.binread(mirror)
    rows = CSV.read(source, encoding: 'UTF-8')
    assert_equal %w[en es], rows.first
    assert_equal DMC::BattleTerrains::TERRAINS.size, rows.size - 1
    rows.first.each_with_index do |language, index|
      compiled = Marshal.load(File.binread(source.sub('.csv', ".#{language}.dat")))
      assert_equal rows.drop(1).map { |row| row.fetch(index) }, compiled
    end
  end
end
