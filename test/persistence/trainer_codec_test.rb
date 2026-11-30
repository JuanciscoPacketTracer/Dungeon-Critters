# frozen_string_literal: true

require 'json'
require 'set'
require_relative '../test_helper'
require_relative '../../scripts/00001 LocalSave/00001 TrainerCodec'

class TrainerCodecTest < Minitest::Test
  CATALOG = {
    species: Set.new(%w[bunli]),
    natures: Set.new(%w[brave]),
    moves: Set.new(%w[tackle]),
    items: Set.new(%w[poke_ball]),
    abilities: Set.new(%w[run_away])
  }.freeze

  def setup
    @codec = DungeonCritters::Persistence::TrainerCodec.new(reference_catalog: CATALOG)
    @trainer = Struct.new(*%i[
      name_boy name_girl playing_girl id_boy id_girl start_time play_time badges
      region game_version current_version friend_code
    ]).new('Ash', 'Misty', false, 10, 20, 100, 3600, [true, false], 0, 1, 1, nil)
    @critter = Struct.new(*%i[
      db_symbol level exp hp code form gender nature_db_symbol shiny? loyalty
      iv_hp iv_atk iv_dfe iv_spd iv_ats iv_dfs ev_hp ev_atk ev_dfe ev_spd ev_ats ev_dfs
      skills_set item_db_symbol ability_db_symbol alpha height_scalar weight_scalar
    ]).new(:bunli, 5, 125, 20, 99, 0, 1, :brave, false, 40,
      1, 2, 3, 4, 5, 6, 0, 1, 2, 3, 4, 5, [Struct.new(:db_symbol).new(:tackle)],
      :poke_ball, :run_away, true, 17, 231)
  end

  def test_exports_and_restores_exact_alpha_size_values
    document = @codec.export(trainer: @trainer, party: [@critter])
    assert_equal 1, document['schema_version']
    assert_equal true, document['party'][0]['alpha']
    assert_equal 17, document['party'][0]['height_scalar']
    assert_equal 231, document['party'][0]['weight_scalar']

    target_trainer = @trainer.dup
    target_party = []
    restored = @codec.restore(JSON.generate(document), trainer: target_trainer, party: target_party, factory: ->(data) { data })
    assert_equal document, restored
    assert_equal document['party'], target_party
    assert_equal document, @codec.read(@codec.encode(trainer: @trainer, party: [@critter]))
  end

  def test_rejects_unknown_fields_and_references_without_mutating_targets
    document = @codec.export(trainer: @trainer, party: [@critter])
    document['party'][0]['extra'] = true
    target_party = [:original]

    assert_raises(DungeonCritters::Persistence::TrainerCodec::ValidationError) do
      @codec.restore(document, trainer: @trainer, party: target_party, factory: ->(data) { data })
    end
    assert_equal [:original], target_party

    document = @codec.export(trainer: @trainer, party: [@critter])
    document['party'][0]['species'] = 'unknown'
    assert_raises(DungeonCritters::Persistence::TrainerCodec::ValidationError) { @codec.normalize(document) }
  end

  def test_rejects_missing_fields_and_preserves_empty_stored_critters
    document = @codec.export(trainer: @trainer, party: [])
    document['trainer'].delete('play_time')
    assert_raises(DungeonCritters::Persistence::TrainerCodec::ValidationError) { @codec.normalize(document) }

    document = @codec.export(trainer: @trainer, party: [], stored_critters: [])
    assert_equal [], @codec.normalize(document)['stored_critters']
  end

  def test_rejects_invalid_json_and_out_of_range_size_scalars
    assert_raises(DungeonCritters::Persistence::TrainerCodec::ValidationError) { @codec.read('{') }

    document = @codec.export(trainer: @trainer, party: [@critter])
    document['party'][0]['height_scalar'] = 256
    assert_raises(DungeonCritters::Persistence::TrainerCodec::ValidationError) { @codec.normalize(document) }
  end
end
