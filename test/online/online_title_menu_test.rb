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

module UI
  unless const_defined?(:Window, false)
    class Window
      Text = Struct.new(:text) do
        def multiline_text=(value)
          self.text = value
        end
      end
      attr_reader :width, :texts

      def initialize(_viewport, _x, _y, width, _height)
        @width = width
        @texts = []
      end

      def window_builder = [16, 16, 8, 8, 16, 8]

      def add_text(*arguments)
        Text.new(arguments[4]).tap { |text| @texts << text }
      end
    end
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

  class TitleControls < SpriteStack
    attr_reader :added_texts
    attr_reader :index, :play_bg, :credit_bg

    TestSprite = Struct.new(:visible, :width, :ox, :shader, :hovered) do
      def mouse_in? = hovered
    end

    def add_sprite(*_arguments)
      TestSprite.new(true, 100)
    end

    def initialize(viewport)
      super
      @play_bg = add_sprite
      @credit_bg = add_sprite
      @shader = Object.new
      self.index = 0
    end

    def index=(index)
      @index = index
      @play_bg.visible = index == 0
      @credit_bg.visible = index == 1
    end

    def done?
      true
    end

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
    @title_controls = UI::TitleControls.new(nil)
    @scene_calls = []
  end

  def update_inputs
    return false unless @title_controls&.done?
    return :original unless @current_state == :title_animation

    action_a if Input.trigger?(:A)
    action_up if Input.trigger?(:UP)
    action_down if Input.trigger?(:DOWN)
    false
  end

  def call_scene(scene)
    @scene_calls << scene
  end

  def action_a
    @scene_calls << (@title_controls.index == 0 ? :play : :credits)
  end

  def action_down
    @title_controls.index = 1 if @title_controls.index == 0
  end

  def action_up
    @title_controls.index = 0 if @title_controls.index == 1
  end

  def play_cursor_se; end
end

module Input
  unless const_defined?(:Keyboard, false)
    module Keyboard
      LShift = :left_shift
      RShift = :right_shift

      def self.press?(_key) = false
    end
  end

  class << self
    attr_accessor :online_title_test_key

    def trigger?(key)
      online_title_test_key == key
    end

    def get_text
      nil
    end

    def clear
      self.online_title_test_key = nil
    end
  end
end

module Mouse
  def self.trigger?(key)
    Input.online_title_test_key == key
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

    assert_equal 'Cuenta y nube', controls.added_texts.last.fetch(4)
  end

  def test_title_navigation_and_confirmation_open_online_hub
    scene = Scene_Title.new
    controls = scene.title_controls

    Input.online_title_test_key = :DOWN
    scene.update_inputs
    assert_equal 1, controls.index
    scene.update_inputs
    assert_equal 2, controls.index
    assert controls.online_bg.visible
    Input.online_title_test_key = :A
    scene.update_inputs
    assert_equal [DungeonCritters::Online::OnlineHubScene], scene.scene_calls
    Input.online_title_test_key = :UP
    scene.update_inputs
    assert_equal 1, controls.index
    Input.online_title_test_key = :A
    scene.update_inputs
    Input.online_title_test_key = :UP
    scene.update_inputs
    Input.online_title_test_key = :A
    scene.update_inputs
    assert_equal [DungeonCritters::Online::OnlineHubScene, :credits, :play], scene.scene_calls
  ensure
    Input.online_title_test_key = nil
  end

  def test_mouse_can_select_and_open_all_three_title_options
    scene = Scene_Title.new
    controls = scene.title_controls
    controls.online_bg.hovered = true
    scene.update_mouse(true)
    assert_equal 2, controls.index
    Input.online_title_test_key = :LEFT
    scene.update_mouse(false)
    assert_equal [DungeonCritters::Online::OnlineHubScene], scene.scene_calls
    controls.online_bg.hovered = false
    controls.play_bg.hovered = true
    scene.update_mouse(true)
    assert_equal 0, controls.index
    scene.update_mouse(false)
    assert_equal [DungeonCritters::Online::OnlineHubScene, :play], scene.scene_calls
  ensure
    Input.online_title_test_key = nil
  end

  def test_title_waits_until_animation_completes
    scene = Scene_Title.new
    scene.title_controls.index = 2
    scene.title_controls.define_singleton_method(:done?) { false }
    Input.online_title_test_key = :A

    scene.update_inputs

    assert_empty scene.scene_calls
  ensure
    Input.online_title_test_key = nil
  end

  def test_confirming_online_option_creates_and_updates_hub_graphics
    scene = Scene_Title.new
    scene.title_controls.index = 2
    scene.define_singleton_method(:call_scene) do |scene_class|
      hub = scene_class.new
      hub.send(:create_graphics)
      hub.update_graphics
      @scene_calls << hub
    end
    Input.online_title_test_key = :A

    scene.update_inputs

    hub = scene.scene_calls.fetch(0)
    assert_instance_of DungeonCritters::Online::OnlineHubScene, hub
    assert_equal 'Cuenta y nube', hub.instance_variable_get(:@title_text).text
  ensure
    Input.online_title_test_key = nil
  end

  def test_cloud_history_creates_graphics_with_psdk_sprite_stack
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build')
    screen = scene.instance_variable_get(:@screen)
    screen.define_singleton_method(:start_load) { true }

    scene.send(:create_graphics)

    assert_instance_of UI::SpriteStack, scene.instance_variable_get(:@stack)
    assert_equal 8, scene.instance_variable_get(:@row_texts).length
  end

  def test_profile_scene_opens_and_closes_without_virtual_keyboard_api
    client = Object.new
    client.define_singleton_method(:request_async) { |**| Object.new }
    scene = DungeonCritters::Online::PublicProfileScene.new(client)

    scene.send(:create_graphics)
    Input.online_title_test_key = :B
    scene.update_inputs

    assert_equal false, scene.instance_variable_get(:@running)
  ensure
    Input.online_title_test_key = nil
  end

  def test_profile_saves_typed_alias_on_enter_and_ignores_control_characters
    client = Object.new
    requests = []
    loaded_response = Struct.new(:status, :body).new(200, '{"public_alias":"old_name"}')
    client.define_singleton_method(:request_async) do |**arguments|
      requests << arguments
      response = arguments[:method] == :get ? loaded_response : nil
      Struct.new(:response) { def poll = response }.new(response)
    end
    scene = DungeonCritters::Online::PublicProfileScene.new(client)
    scene.send(:create_graphics)
    scene.update_graphics
    assert_includes scene.instance_variable_get(:@window).texts.last.text, 'Enter/A: guardar'
    Input.stub(:get_text, 'Ab') { scene.update_inputs }
    Input.online_title_test_key = :B
    Input.stub(:get_text, 'x') { scene.update_inputs }
    Input.stub(:get_text, "\b") { scene.update_inputs }
    Input.online_title_test_key = :A
    Input.stub(:get_text, "\r") { scene.update_inputs }

    assert_equal 2, requests.length
    assert_equal :patch, requests.last.fetch(:method)
    assert_equal({ 'public_alias' => 'Ab' }, requests.last.fetch(:body))
    Input.stub(:get_text, "\n") { scene.update_inputs }
    assert_equal 2, requests.length
  ensure
    Input.online_title_test_key = nil
  end

  def test_escape_text_event_closes_profile
    client = Object.new
    client.define_singleton_method(:request_async) { |**| Object.new }
    scene = DungeonCritters::Online::PublicProfileScene.new(client)

    Input.stub(:get_text, "\e") { scene.update_inputs }

    assert_equal false, scene.instance_variable_get(:@running)
  end

  def test_shift_does_not_close_profile
    client = Object.new
    client.define_singleton_method(:request_async) { |**| Object.new }
    scene = DungeonCritters::Online::PublicProfileScene.new(client)
    Input.online_title_test_key = :B

    Input::Keyboard.stub(:press?, ->(key) { key == Input::Keyboard::LShift }) { scene.update_inputs }

    assert_equal true, scene.instance_variable_get(:@running)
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
