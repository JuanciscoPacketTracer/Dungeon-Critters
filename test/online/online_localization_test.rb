# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/controlled_transport'
require_relative '../../scripts/00001 Online/00000 AuthClient'
require_relative '../../scripts/00001 Online/00002 CloudSaveClient'

class OnlineLocalizationTest < Minitest::Test
  def test_catalog_matches_resource_mirror_compiled_assets_and_placeholders
    root = File.expand_path('../..', __dir__)
    source = File.join(root, 'Data', 'Text', 'Dialogs', '190000.csv')
    mirror = File.join(root, 'resources', 'Data', 'Text', 'Dialogs', '190000.csv')
    assert_equal File.binread(source), File.binread(mirror)
    rows = CSV.read(source)
    assert_equal %w[en es], rows.first
    assert_equal DungeonCritters::Online::Text::KEYS.length, rows.length - 1
    rows.drop(1).each do |english, spanish|
      refute_nil english
      refute_nil spanish
      refute_empty english.strip
      refute_empty spanish.strip
      assert_equal english.scan(/%\{[a-z_]+\}/).sort, spanish.scan(/%\{[a-z_]+\}/).sort
    end
    rows.first.each_with_index do |language, index|
      compiled = Marshal.load(File.binread(File.join(root, 'Data', 'Text', 'Dialogs', "190000.#{language}.dat")))
      assert_equal rows.drop(1).map { |row| row.fetch(index).gsub('\\nl', "\n") }, compiled
    end
  end

  def test_runtime_statuses_follow_language_changes
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
    old_language = ENV['TEST_GAME_LANGUAGE']
    ENV['TEST_GAME_LANGUAGE'] = 'en'
    assert_equal 'Cloud synchronization is not configured.', DungeonCritters::Online::CloudSaveRuntime.status
    ENV['TEST_GAME_LANGUAGE'] = 'es'
    assert_equal 'La sincronización en la nube no está configurada.', DungeonCritters::Online::CloudSaveRuntime.status
  ensure
    ENV['TEST_GAME_LANGUAGE'] = old_language
  end

  def test_restore_success_directs_player_to_title_without_restart
    old_language = ENV['TEST_GAME_LANGUAGE']
    ENV['TEST_GAME_LANGUAGE'] = 'en'
    assert_equal 'Restored to slot 3. Return to the title and select Play.',
                 DungeonCritters::Online::Text.get(:restore_success, slot: 3)
    ENV['TEST_GAME_LANGUAGE'] = 'es'
    assert_equal 'Partida recuperada en la ranura 3. Vuelve al título y elige Jugar.',
                 DungeonCritters::Online::Text.get(:restore_success, slot: 3)
  ensure
    ENV['TEST_GAME_LANGUAGE'] = old_language
  end
end
