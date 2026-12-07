# frozen_string_literal: true

require_relative '../test_helper'

module GamePlay
  unless const_defined?(:BaseCleanUpdate)
    class BaseCleanUpdate
      def initialize(*)
      end
    end
  end

  unless const_defined?(:Menu)
    class Menu
      def self.register_button(*)
      end
    end
  end
end

unless defined?(SpriteStack)
  class SpriteStack
    Text = Struct.new(:text, :visible)

    def initialize(*)
      @texts = []
    end

    def add_text(*arguments)
      text = Text.new(arguments[4], true)
      @texts << text
      text
    end
  end
end

module UI
  class TitleControls < SpriteStack
    attr_reader :added_texts

    def add_text(*arguments)
      (@added_texts ||= []) << arguments
      super
    end
  end
end

class Scene_Title < GamePlay::BaseCleanUpdate
  attr_accessor :current_state, :title_controls
  attr_reader :scene_calls

  def initialize
    @current_state = :title_animation
    @title_controls = Struct.new(:ready) do
      def done?
        ready
      end
    end.new(true)
    @scene_calls = []
  end

  def update_inputs
    :original
  end

  def call_scene(scene)
    @scene_calls << scene
  end
end

module Input
  class << self
    attr_accessor :online_title_test_key

    def trigger?(key)
      online_title_test_key == key
    end
  end
end

require_relative '../../scripts/00001 Online/00000 AuthClient'
require_relative '../../scripts/00001 Online/00002 CloudSaveClient'
require_relative '../../scripts/00001 Online/00001 AuthScene'
require_relative '../../scripts/00000 Plugins/00013 Ranking/00000 LeaderboardScreen'
require_relative '../../scripts/00001 Online/00003 CloudSaveScene'

class OnlineTitleMenuTest < Minitest::Test
  def test_title_controls_advertise_the_online_hub
    controls = UI::TitleControls.new(nil)

    assert_equal 'X: Cuenta y nube', controls.added_texts.last.fetch(4)
  end

  def test_x_opens_online_hub_after_title_controls_finish
    Input.online_title_test_key = :X
    scene = Scene_Title.new

    assert_equal false, scene.update_inputs
    assert_equal [DungeonCritters::Online::OnlineHubScene], scene.scene_calls
  ensure
    Input.online_title_test_key = nil
  end

  def test_title_shortcut_leaves_other_title_states_untouched
    Input.online_title_test_key = :X
    scene = Scene_Title.new
    scene.current_state = :title_animation
    scene.title_controls = Struct.new(:ready) do
      def done?
        ready
      end
    end.new(false)

    assert_equal :original, scene.update_inputs
    assert_empty scene.scene_calls
  ensure
    Input.online_title_test_key = nil
  end

  def test_remote_restore_remains_disabled_until_the_manual_gate_is_enabled
    Dir.mktmpdir do |directory|
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: nil,
        store: store,
        score_provider: -> { {} },
        game_version: '1',
        psdk_version: '3',
        compatibility_id: 'build',
        remote_restore_enabled: false
      )
      scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build')

      scene.send(:activate_selection)

      assert_match(/desactivada/, scene.instance_variable_get(:@status))
      assert_equal :idle, scene.instance_variable_get(:@screen).state
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end
end
