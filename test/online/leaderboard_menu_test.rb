# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/controlled_async_transport'

module UI
  unless const_defined?(:SpriteStack, false)
    class SpriteStack
      Text = Struct.new(:text, :visible) do
        def multiline_text=(value)
          self.text = value
        end
      end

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
end

module GamePlay
  class BaseCleanUpdate
    attr_reader :viewport

    def initialize
      @viewport = Object.new
    end

    def create_graphics
      true
    end

    def main_end
      true
    end
  end

  class Menu
    class << self
      attr_reader :registered_buttons

      def register_button(action, &condition)
        @registered_buttons ||= []
        @registered_buttons << [action, condition]
      end
    end
  end
end

require_relative '../../scripts/00000 Plugins/00013 Ranking/00000 LeaderboardScreen'

class LeaderboardMenuTest < Minitest::Test
  class MenuHost
    class << self
      def register_button(_action, &_condition)
      end
    end

    attr_reader :scene_call

    def call_scene(scene, transport)
      @scene_call = [scene, transport]
    end
  end

  def setup
    DungeonCritters::Online::LeaderboardMenuEntry.configure(nil)
  end

  def test_registers_a_conditional_public_ranking_action
    action, condition = GamePlay::Menu.registered_buttons.find { |registered_action, _condition| registered_action == :open_leaderboard }

    assert_equal :open_leaderboard, action
    refute condition.call

    transport = DungeonCritters::Online::ControlledAsyncTransport.new
    DungeonCritters::Online::LeaderboardMenuEntry.configure(transport)
    assert condition.call
  end

  def test_opens_a_non_blocking_scene_with_the_configured_transport
    transport = DungeonCritters::Online::ControlledAsyncTransport.new
    DungeonCritters::Online::LeaderboardMenuEntry.configure(transport)
    DungeonCritters::Online::LeaderboardMenuEntry.register_with(MenuHost)
    menu = MenuHost.new

    menu.open_leaderboard

    assert_equal DungeonCritters::Online::LeaderboardScene, menu.scene_call.first
    assert_same transport, menu.scene_call.last
  end

  def test_scene_presents_loading_and_empty_states
    transport = DungeonCritters::Online::ControlledAsyncTransport.new
    transport.enqueue_response(status: 200, headers: {}, body: '{"items":[],"next_cursor":null}')
    scene = DungeonCritters::Online::LeaderboardScene.new(transport)

    scene.send(:create_graphics)
    assert scene.screen.loading?
    scene.update_graphics

    assert scene.screen.ready?
    assert_empty scene.screen.rows
  end

  def test_scene_marks_the_authenticated_player_row
    scene = DungeonCritters::Online::LeaderboardScene.new(DungeonCritters::Online::ControlledAsyncTransport.new)
    row = {
      position: 2,
      alias: 'Luna_7',
      medals: 8,
      species_caught: 42,
      play_time: '01:02:03',
      accepted_at: '2026-11-20T21:04:05Z',
      is_self: true
    }

    assert_includes scene.send(:row_text, row), '2. * Luna_7'
  end
end
