# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/online_ui_stub'
require_relative '../support/controlled_transport'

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
      attr_accessor :visible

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

class Scene_Map
  def self.add_call_scene(*); end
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
  def play_buzzer_se; end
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
    assert controls.account_bg.visible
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
    controls.account_bg.hovered = true
    scene.update_mouse(true)
    assert_equal 2, controls.index
    Input.online_title_test_key = :LEFT
    scene.update_mouse(false)
    assert_equal [DungeonCritters::Online::OnlineHubScene], scene.scene_calls
    controls.account_bg.hovered = false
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

  def test_online_hub_and_profile_use_selected_language
    old_language = ENV['TEST_GAME_LANGUAGE']
    ENV['TEST_GAME_LANGUAGE'] = 'en'
    hub = DungeonCritters::Online::OnlineHubScene.new
    hub.send(:create_graphics)
    assert_equal 'Account and cloud', hub.instance_variable_get(:@title_text).text
    client = Object.new
    client.define_singleton_method(:request_async) { |**| Object.new }
    profile = DungeonCritters::Online::PublicProfileScene.new(client)
    profile.send(:create_graphics)
    assert_equal 'Loading profile...', profile.instance_variable_get(:@status)
    assert_includes profile.instance_variable_get(:@window).texts.last.text, 'Esc/B: back'
  ensure
    ENV['TEST_GAME_LANGUAGE'] = old_language
  end

  def test_unverified_session_hides_cloud_options_and_explains_verification
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    transport.enqueue_response(status: 200, headers: {}, body: JSON.generate(
      'access_token' => 'restricted-access', 'refresh_token' => 'restricted-refresh', 'email_verified' => false
    ))
    assert auth.login(email: 'a', password: 'b').wait(2).success?
    hub = DungeonCritters::Online::OnlineHubScene.new
    actions = hub.instance_variable_get(:@options).map { |option| option.fetch(:action) }
    assert_includes actions, :account
    refute_includes actions, :cloud_saves
    refute_includes actions, :profile
    assert_equal DungeonCritters::Online::Text.get(:hub_verify_required), hub.send(:hub_status)
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_cloud_history_creates_graphics_with_four_visible_rows
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build')
    screen = scene.instance_variable_get(:@screen)
    screen.define_singleton_method(:start_load) { true }

    scene.send(:create_graphics)

    assert_instance_of UI::Window, scene.instance_variable_get(:@window)
    assert_equal 4, scene.instance_variable_get(:@row_texts).length
  end

  def test_cloud_menu_remains_available_without_an_online_session
    menu = Class.new do
      class << self
        attr_reader :cloud_condition

        def register_button(_action, &condition)
          @cloud_condition = condition
        end
      end

      attr_reader :opened

      def call_scene(*arguments)
        @opened = arguments
      end
    end
    DungeonCritters::Online::CloudSaveMenuEntry.register_with(menu)
    DungeonCritters::Online::GameAuthRuntime.stub(:configured?, false) do
      DungeonCritters::Online::CloudSaveRuntime.stub(:configured?, false) do
        assert menu.cloud_condition.call
        DungeonCritters::Online::CloudSaveRuntime.stub(:local_slot, 3) do
          DungeonCritters::Online::CloudSaveRuntime.stub(:client, nil) do
            DungeonCritters::Online::CloudSaveRuntime.stub(:compatibility_id, nil) do
              menu_instance = menu.new
              menu_instance.open_cloud_saves
              assert_equal [DungeonCritters::Online::CloudSaveScene, nil, 3, nil, false, true], menu_instance.opened
            end
          end
        end
      end
    end
  end

  def test_offline_cloud_screen_shows_local_status_without_requesting_history
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 3, nil, false, true)
    scene.instance_variable_get(:@screen).define_singleton_method(:start_load) { raise 'unexpected network request' }
    DungeonCritters::Online::GameAuthRuntime.stub(:configured?, false) do
      DungeonCritters::Online::CloudSaveRuntime.stub(:slot_status, :pending) do
        scene.send(:create_graphics)
        scene.update_graphics
        assert_equal DungeonCritters::Online::Text.get(:auth_unconfigured),
                     scene.instance_variable_get(:@status_text).text.gsub(/\s+/, ' ')
        assert_includes scene.instance_variable_get(:@slot_status_text).text, DungeonCritters::Online::Text.get(:slot_pending)
      end
    end
  end

  def test_restore_completion_clears_download_and_does_not_confirm_again
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save-2')
      payload = 'SAVE synthetic'
      client = Object.new
      client.define_singleton_method(:request_async) do |**_arguments|
        Struct.new(:response) { def poll = response }.new(
          Struct.new(:status, :body).new(200, '{"user_id":"account"}')
        )
      end
      scene = DungeonCritters::Online::CloudSaveScene.new(client, 1, 'build', true)
      screen = scene.instance_variable_get(:@screen)
      screen.instance_variable_set(:@state, :downloaded)
      screen.instance_variable_set(:@downloaded_version, {
        'compatibility_id' => 'build', 'payload_base64' => Base64.strict_encode64(payload),
        'payload_size' => payload.bytesize, 'payload_sha256' => Digest::SHA256.hexdigest(payload)
      })
      scene.instance_variable_set(:@confirming_restore, true)
      restore = lambda do |document, slot:, account_id:|
        assert_equal 1, slot
        assert_equal 'account', account_id
        DungeonCritters::Online::CloudSaveRestorer.new.restore(
          document, destination: destination, expected_compatibility_id: 'build', save_header: 'SAVE', confirmed: true
        )
      end
      headers = { 'Authorization' => 'Bearer synthetic' }
      DungeonCritters::Online::CloudSaveRuntime.stub(:restore_version, restore) do
        DungeonCritters::Online::GameAuthRuntime.stub(:authorization_headers, headers) do
          scene.send(:restore_selected_version)
          scene.update_graphics
        end
      end
      assert_equal payload, File.binread(destination)
      scene.update_graphics
      refute scene.instance_variable_get(:@confirming_restore)
      assert_nil screen.downloaded_version
      assert_equal :ready, screen.state
      assert_equal DungeonCritters::Online::Text.get(:restore_success, slot: 1), scene.instance_variable_get(:@status)
    end
  end

  def test_cancelling_restore_keeps_history_available
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build')
    screen = scene.instance_variable_get(:@screen)
    screen.instance_variable_set(:@state, :downloaded)
    screen.instance_variable_set(:@downloaded_version, { 'synthetic' => true })
    scene.instance_variable_set(:@confirming_restore, true)
    Input.online_title_test_key = :B
    scene.update_inputs
    assert_equal :ready, screen.state
    assert_nil screen.downloaded_version
    refute scene.instance_variable_get(:@confirming_restore)
  ensure
    Input.online_title_test_key = nil
  end

  def test_restore_does_not_replace_file_when_session_changes_during_profile_request
    response = Struct.new(:status, :body).new(200, '{"user_id":"account"}')
    client = Object.new
    client.define_singleton_method(:request_async) do |**_arguments|
      Struct.new(:response) { def poll = response }.new(response)
    end
    scene = DungeonCritters::Online::CloudSaveScene.new(client, 1, 'build', true)
    screen = scene.instance_variable_get(:@screen)
    screen.instance_variable_set(:@state, :downloaded)
    screen.instance_variable_set(:@downloaded_version, { 'synthetic' => true })
    scene.instance_variable_set(:@confirming_restore, true)
    headers = { 'Authorization' => 'Bearer first' }
    DungeonCritters::Online::GameAuthRuntime.stub(:authorization_headers, -> { headers }) do
      scene.send(:restore_selected_version)
      headers = { 'Authorization' => 'Bearer second' }
      scene.update_graphics
    end
    assert_match(/session changed/, scene.instance_variable_get(:@status))
    refute scene.instance_variable_get(:@confirming_restore)
    assert_nil screen.downloaded_version
  end

  def test_restoration_is_not_offered_from_the_in_game_history
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build')
    DungeonCritters::Online::CloudSaveRuntime.stub(:remote_restore_enabled?, true) do
      scene.send(:activate_selection)
      assert_equal DungeonCritters::Online::Text.get(:restore_gate), scene.instance_variable_get(:@status)
    end
  end

  def test_title_history_can_select_another_local_slot
    requested = []
    client = Object.new
    client.define_singleton_method(:request_async) do |**arguments|
      requested << arguments.fetch(:path)
      Object.new
    end
    scene = DungeonCritters::Online::CloudSaveScene.new(client, 1, 'build', true)
    Input.online_title_test_key = :RIGHT
    DungeonCritters::Online::TextInputControls.stub(:shift_pressed?, true) do
      DungeonCritters::Online::CloudSaveRuntime.stub(:maximum_restore_slot, 3) { scene.update_inputs }
    end
    assert_equal 2, scene.instance_variable_get(:@slot)
    assert_match(%r{/saves/2/}, requested.fetch(0))
  ensure
    Input.online_title_test_key = nil
  end

  def test_restore_confirmation_shows_each_risk_and_backup_notice_on_separate_rows
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 2, 'build', true)
    screen = scene.instance_variable_get(:@screen)
    screen.define_singleton_method(:start_load) { true }
    scene.send(:create_graphics)
    screen.instance_variable_set(:@state, :downloaded)
    screen.instance_variable_set(:@downloaded_version, { 'synthetic' => true })
    scene.update_graphics
    assert_equal DungeonCritters::Online::Text.get(:restore_replace_slot, slot: 2),
                 scene.instance_variable_get(:@slot_status_text).text
    rows = scene.instance_variable_get(:@row_texts).map { |texts| texts[0].text }
    assert_equal %i[restore_backup_notice restore_marshal_notice restore_code_notice restore_trusted_notice].map { |key| DungeonCritters::Online::Text.get(key) }, rows
  end

  def test_history_reports_a_corrupted_pending_store_instead_of_crashing
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build', true)
    scene.instance_variable_get(:@screen).define_singleton_method(:start_load) { true }
    scene.send(:create_graphics)
    broken = ->(_slot) { raise DungeonCritters::Online::CloudSaveClient::ContractError, 'corrupt pending store' }
    DungeonCritters::Online::CloudSaveRuntime.stub(:slot_status, broken) do
      2.times { scene.update_graphics }
    end
    assert_match(/corrupt\s+pending store/, scene.instance_variable_get(:@status_text).text)
  end

  def test_cloud_history_translates_version_status_and_root
    old_language = ENV['TEST_GAME_LANGUAGE']
    ENV['TEST_GAME_LANGUAGE'] = 'es'
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build')
    version = { 'status' => 'accepted', 'parent_version_id' => nil, 'accepted_at' => '2026-01-02T00:00:00Z' }
    assert_includes scene.send(:version_text, version, 0), 'Aceptada 2026-01-02 praíz'
    ENV['TEST_GAME_LANGUAGE'] = 'en'
    version['status'] = 'conflict'
    version['parent_version_id'] = '1234567890'
    assert_includes scene.send(:version_text, version, 0), 'Conflict 2026-01-02 p12345678'
  ensure
    ENV['TEST_GAME_LANGUAGE'] = old_language
  end

  def test_conflict_comparison_shows_both_branches_and_requires_explicit_local_action
    old_language = ENV['TEST_GAME_LANGUAGE']
    ENV['TEST_GAME_LANGUAGE'] = 'en'
    scene = DungeonCritters::Online::CloudSaveScene.new(nil, 1, 'build')
    scene.instance_variable_get(:@screen).define_singleton_method(:start_load) { true }
    scene.send(:create_graphics)
    version = {
      'version_id' => 'remote-head', 'status' => 'accepted', 'parent_version_id' => 'parent123',
      'accepted_at' => '2026-12-01T00:00:00Z',
      'medals' => 2, 'species_caught' => 3, 'play_time_seconds' => 4, 'game_version' => '1', 'psdk_version' => '3',
      'compatibility_id' => 'build'
    }
    comparison = Struct.new(:state, :local_version, :remote_version, :error) do
      def update; end
      def cancel; end
    end.new(:ready, version.merge('status' => 'conflict'), version, nil)
    scene.instance_variable_set(:@comparison, comparison)
    scene.instance_variable_set(:@comparison_local, { 'upload_id' => 'selected-local' })
    scene.update_graphics
    local = scene.instance_variable_get(:@comparison_local_texts).map(&:text)
    remote = scene.instance_variable_get(:@comparison_remote_texts).map(&:text)
    assert_includes local.first, 'Conflict 2026-12-01 pparent12'
    assert_includes remote.first, 'Accepted 2026-12-01 pparent12'
    assert_includes remote[1], 'Med 2'
    assert_includes scene.instance_variable_get(:@comparison_title).text, 'unverified'
    assert_equal 'A: use local | B: back', scene.instance_variable_get(:@comparison_controls).text

    calls = []
    resolver = ->(slot, upload_id:, expected_head_known:, expected_head_id:) {
      calls << [slot, upload_id, expected_head_known, expected_head_id]
      true
    }
    DungeonCritters::Online::CloudSaveRuntime.stub(:resolve_local_conflict, resolver) do
      DungeonCritters::Online::CloudSaveRuntime.stub(:status, 'pending') do
        assert_empty calls
        Input.online_title_test_key = :A
        scene.update_inputs
      end
    end
    assert_equal [[1, 'selected-local', true, 'remote-head']], calls
  ensure
    ENV['TEST_GAME_LANGUAGE'] = old_language
    Input.online_title_test_key = nil
  end

  def test_conflict_comparison_opens_with_accept_and_can_be_cancelled
    old_language = ENV['TEST_GAME_LANGUAGE']
    ENV['TEST_GAME_LANGUAGE'] = 'es'
    Dir.mktmpdir do |directory|
      version = {
        'version_id' => 'head', 'parent_version_id' => nil, 'status' => 'accepted',
        'payload_sha256' => 'a' * 64, 'payload_size' => 8, 'game_version' => '1',
        'psdk_version' => '3', 'compatibility_id' => 'build', 'medals' => 2,
        'species_caught' => 3, 'play_time_seconds' => 4, 'accepted_at' => '2026-12-01T00:00:00Z'
      }
      branch = version.merge('version_id' => 'branch', 'status' => 'conflict',
                             'payload_sha256' => Digest::SHA256.hexdigest('synthetic'))
      response = Struct.new(:status, :body)
      operation = Struct.new(:response) do
        def poll
          value = response
          self.response = nil
          value
        end
      end
      responses = [
        response.new(200, JSON.generate('items' => [], 'next_cursor' => nil)),
        response.new(200, JSON.generate('items' => [{ 'slot' => 1, 'current_version_id' => 'head' }])),
        response.new(200, JSON.generate('items' => [branch, version], 'next_cursor' => nil))
      ]
      paths = []
      client = Object.new
      client.define_singleton_method(:request_async) do |method:, path:|
        paths << path
        operation.new(responses.shift)
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.enqueue(1, {
        'upload_id' => 'local-upload', 'conflict' => true, 'conflict_version_id' => 'branch',
        'parent_version_id' => nil, 'score' => { 'medals' => 2, 'species_caught' => 3, 'play_time_seconds' => 4 },
        'game_version' => '1', 'psdk_version' => '3', 'compatibility_id' => 'build',
        'payload_base64' => Base64.strict_encode64('synthetic'), 'payload_sha256' => Digest::SHA256.hexdigest('synthetic')
      })
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: client, store: store, score_provider: -> { {} }, game_version: '1',
        psdk_version: '3', compatibility_id: 'build', remote_restore_enabled: false
      )
      scene = DungeonCritters::Online::CloudSaveScene.new(client, 1, 'build')
      scene.send(:create_graphics)
      Input.online_title_test_key = :A
      scene.update_inputs
      Input.online_title_test_key = nil
      2.times { scene.update_graphics }
      assert_equal :ready, scene.instance_variable_get(:@comparison).state
      assert_includes scene.instance_variable_get(:@comparison_local_texts).first.text, 'Conflicto'
      assert_includes scene.instance_variable_get(:@comparison_remote_texts).first.text, 'Aceptada'
      Input.online_title_test_key = :B
      scene.update_inputs
      assert_nil scene.instance_variable_get(:@comparison)
      assert_equal true, store.entries.first.last.fetch('conflict')
      assert paths.none? { |path| path.include?('/versions/branch') || path.include?('/versions/head') }
    end
  ensure
    ENV['TEST_GAME_LANGUAGE'] = old_language
    Input.online_title_test_key = nil
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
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
