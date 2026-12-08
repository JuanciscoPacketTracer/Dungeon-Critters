require 'csv'
require 'json'
require 'minitest/autorun'
require 'ostruct'

GAME_ROOT = File.expand_path('../../..', __dir__)
TYPE_RECORDS = Dir[File.join(GAME_ROOT, 'Data/Studio/types/*.json')].map do |path|
  JSON.parse(File.read(path))
end
TYPE_DATA = TYPE_RECORDS.to_h do |record|
  symbol = record.fetch('dbSymbol').to_sym
  [symbol, OpenStruct.new(id: record.fetch('id'), db_symbol: symbol)]
end
TYPE_DATA[:__undef__] = OpenStruct.new(id: 0, db_symbol: :__undef__)

def data_type(symbol)
  TYPE_DATA.fetch(symbol, TYPE_DATA[:__undef__])
end

module PFM
  class Pokemon
    attr_accessor :types

    def type?(type_id)
      types.include?(type_id)
    end
  end

  class Skill
    attr_accessor :type

    def type?(type_id)
      type == type_id
    end
  end
end

module Battle
  class Move < PFM::Skill
  end

  module Effects
    class Ability
      def self.register(*)
      end

      def initialize(logic, target, symbol)
        @target = target
      end
    end
  end
end

require_relative '../../00002 Abilities/00000 Type Predicates'
require_relative '../../00002 Abilities/00001 Illuminate'

class TypePredicatesTest < Minitest::Test
  def test_all_studio_symbols_and_display_names
    rows = CSV.read(File.join(GAME_ROOT, 'Data/Text/Dialogs/100003.csv'), encoding: 'UTF-8')
    [PFM::Pokemon, PFM::Skill, Battle::Move].each do |klass|
      TYPE_RECORDS.each do |record|
        subject = klass.new
        type_id = record.fetch('id')
        subject.is_a?(PFM::Pokemon) ? subject.types = [999, 998, type_id] : subject.type = type_id
        name = rows.fetch(record.fetch('textId') + 1).first.downcase
        [record.fetch('dbSymbol'), name].each do |key|
          assert subject.public_send("type_#{key}?"), "#{klass} does not match #{key}"
        end
        subject.is_a?(PFM::Pokemon) ? subject.types = [999] : subject.type = 999
        refute subject.public_send("type_#{record.fetch('dbSymbol')}?")
      end
    end
  end

  def test_illuminate_weakens_dark_and_spirit_only_while_active
    logic = OpenStruct.new(active: true)
    logic.define_singleton_method(:any_field_ability_active?) { |symbol| active && symbol == :illuminate }
    ability = Battle::Effects::Ability::Illuminate.new(nil, Object.new, :illuminate)
    move = Battle::Move.new
    move.define_singleton_method(:logic) { logic }

    %i[dark ghost].each do |symbol|
      move.type = data_type(symbol).id
      assert_equal 0.75, ability.base_power_multiplier(nil, nil, move)
    end
    move.type = data_type(:fire).id
    assert_equal 1, ability.base_power_multiplier(nil, nil, move)
    move.type = data_type(:ghost).id
    logic.active = false
    assert_equal 1, ability.base_power_multiplier(nil, nil, move)
  end
end