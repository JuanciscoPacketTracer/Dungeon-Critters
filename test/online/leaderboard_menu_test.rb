# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/online_ui_stub'
require_relative '../support/controlled_async_transport'

module UI
  unless const_defined?(:Window, false)
    class Window
      Text = Struct.new(:text)
      attr_accessor :visible

      def initialize(*)
      end

      def add_text(*arguments)
        Text.new(arguments[4])
      end
    end
  end
  class Window
    attr_accessor :visible
  end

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

  def test_ranking_details_use_selected_language
    old_language = ENV['TEST_GAME_LANGUAGE']
    ENV['TEST_GAME_LANGUAGE'] = 'en'
    scene = DungeonCritters::Online::LeaderboardScene.new(DungeonCritters::Online::ControlledAsyncTransport.new)
    details = scene.send(:row_details, medals: 2, species_caught: 4, play_time: '01:02:03')
    assert_equal 'Med: 2  Sp: 4  01:02:03', details
    assert_equal 'No results yet.', scene.send(:status_text)
  ensure
    ENV['TEST_GAME_LANGUAGE'] = old_language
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

    assert_includes scene.send(:row_title, row), '2. * Luna_7'
    assert_includes scene.send(:row_details, row), 'Med: 8'
  end

  def test_scene_displays_and_scrolls_rectangular_ranking_entries
    transport = DungeonCritters::Online::ControlledAsyncTransport.new
    entries = 4.times.map do |index|
      {
        position: index + 1, alias: "Player#{index + 1}", medals: index,
        species_caught: 4, play_time_seconds: 62, accepted_at: '2026-11-20T21:04:05Z',
        is_self: index == 1
      }
    end
    transport.enqueue_response(status: 200, headers: {}, body: JSON.generate(items: entries, next_cursor: nil))
    scene = DungeonCritters::Online::LeaderboardScene.new(transport)
    scene.send(:create_graphics)
    scene.update_graphics

    windows = scene.instance_variable_get(:@row_windows)
    texts = scene.instance_variable_get(:@row_texts)
    assert_equal 3, windows.length
    assert windows.all?(&:visible)
    assert_includes texts[1][0].text, '* Player2'
    assert_equal '2026-11-20', texts[1][1].text
    assert_includes texts[1][2].text, 'Esp: 4'

    scene.send(:scroll_rows, 1)
    scene.update_graphics
    assert_includes texts.last[0].text, 'Player4'
  end
end
