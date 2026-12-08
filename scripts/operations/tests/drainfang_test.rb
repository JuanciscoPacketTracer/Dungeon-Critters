require 'json'
require 'minitest/autorun'
require 'ostruct'

module Battle
  module Effects
    class Ability
      REGISTRY = {}

      def self.register(symbol, klass)
        REGISTRY[symbol] = klass
      end

      def self.build(symbol, target)
        (REGISTRY[symbol] || self).new(target)
      end

      def initialize(target)
        @target = target
      end

      def on_post_damage(*)
      end
    end
  end
end

require_relative '../../00002 Abilities/00004 Drainfang'

class DrainfangTest < Minitest::Test
  Battler = Struct.new(:hp, :max_hp, :effects) do
    def dead?
      hp <= 0
    end
  end

  def setup
    effects = Object.new
    effects.define_singleton_method(:has?) { |symbol| false }
    @holder = Battler.new(40, 100, effects)
    @victim = Object.new
    @visual = Object.new
    @visual.define_singleton_method(:show_ability) { |battler| }
    @handler = Object.new
    @handler.define_singleton_method(:scene) { OpenStruct.new(visual: @visual) }
    @handler.instance_variable_set(:@visual, @visual)
    @handler.define_singleton_method(:heal) { |battler, hp| battler.hp += hp }
    @move = Object.new
    @move.define_singleton_method(:bite?) { true }
    data_path = File.expand_path('../../../Data/Studio/abilities/drain_fang.json', __dir__)
    symbol = JSON.parse(File.read(data_path)).fetch('dbSymbol').to_sym
    @ability = Battle::Effects::Ability.build(symbol, @holder)
  end

  def test_enemy_holder_heals_after_biting_damage
    @ability.on_post_damage(@handler, 32, @victim, @holder, @move)
    assert_equal 44, @holder.hp
  end

  def test_enemy_holder_heals_after_a_knockout
    @ability.on_post_damage_death(@handler, 1, @victim, @holder, @move)
    assert_equal 41, @holder.hp
  end

  def test_non_biting_moves_do_not_heal
    @move.define_singleton_method(:bite?) { false }
    @ability.on_post_damage(@handler, 32, @victim, @holder, @move)
    assert_equal 40, @holder.hp
  end
end