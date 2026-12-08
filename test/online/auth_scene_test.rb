# frozen_string_literal: true

require 'timeout'
require 'tempfile'
require_relative '../test_helper'
require_relative '../support/controlled_transport'

class Scene_Map
  class << self
    attr_reader :auth_calls

    def add_call_scene(name, &block)
      @auth_calls ||= {}
      @auth_calls[name] = block
    end
  end

  def update
    true
  end
end

module Input
  module Keyboard
    module Scancode
      Escape, Up, Down, Left, Right = 36, 73, 74, 71, 72
    end
  end

  Keys = {
    B: [23, 59, Keyboard::Scancode::Escape, 38, -2],
    UP: [Keyboard::Scancode::Up, 22, -13],
    DOWN: [Keyboard::Scancode::Down, 18, -14],
    LEFT: [Keyboard::Scancode::Left, 0, -15],
    RIGHT: [Keyboard::Scancode::Right, 3, -16]
  }

  class << self
    attr_accessor :text, :triggered_key

    def clear
      self.triggered_key = nil
    end

    def get_text
      text
    end

    def trigger?(key)
      triggered_key == key
    end
  end
end

module UI
  class TitleButton
    attr_accessor :ox, :shader, :visible, :inside

    def width
      80
    end

    def mouse_in?
      !!inside
    end
  end

  class TitleControls
    attr_reader :index, :play_bg, :credit_bg

    def initialize(_viewport)
      @shader = Object.new
      @play_bg = TitleButton.new
      @credit_bg = TitleButton.new
      self.index = 0
    end

    def add_sprite(*_args)
      TitleButton.new
    end

    def add_text(*_args)
    end

    def index=(index)
      @index = index
      @play_bg.visible = index.zero?
      @credit_bg.visible = index == 1
    end
  end

  class PSDKMenuButtonBase
  end

  class Window
    Text = Struct.new(:text, :multiline_text)

    def initialize(*_args)
    end

    def add_text(*_args)
      Text.new
    end
  end
end

module Mouse
  class << self
    attr_accessor :left_pressed

    def trigger?(button)
      button == :LEFT && left_pressed
    end
  end
end

class Scene_Title
  attr_reader :opened_scene, :title_controls

  def initialize
    @title_controls = UI::TitleControls.new(nil)
  end

  def action_a
    @opened_scene = @title_controls.index
  end

  def action_up
    @title_controls.index = [@title_controls.index - 1, 0].max
  end

  def action_down
    @title_controls.index = [@title_controls.index + 1, 1].min
  end

  def call_scene(scene)
    @opened_scene = scene
  end

  def play_cursor_se
  end

  def play_buzzer_se
  end

  def update_mouse(_moved)
  end
end

require_relative '../../scripts/00001 Online/00000 AuthClient'

module GamePlay
  class BaseCleanUpdate
    def initialize
    end

    def create_viewport
    end

    def dispose
    end
  end

  class Menu
    ACTION_LIST = []

    class << self
      attr_reader :button_overwrites

      def register_button(action)
        ACTION_LIST << action
      end

      def register_button_overwrite(index, &block)
        @button_overwrites ||= {}
        @button_overwrites[index] = block.call
      end
    end
  end
end

require_relative '../../scripts/00001 Online/00001 AuthScene'

class AuthSceneTest < Minitest::Test
  RESPONSE_HEADERS = { 'Content-Type' => 'application/json' }.freeze

  def test_login_form_masks_password_and_does_not_inspect_it
    form = DungeonCritters::Online::LoginForm.new
    form.input("player@example.com\nsecret-password")

    assert_equal 'player@example.com', form.email
    assert_equal 'secret-password', form.password
    assert_equal '*' * 15, form.masked_password
    refute_includes form.inspect, 'secret-password'
    refute_includes form.inspect, '***************'
  end

  def test_cancelled_login_cannot_install_a_late_session
    transport = BlockingTransport.new('/v1/sessions')
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    transport.enqueue('/v1/sessions', 200, session_json('access-1', 'refresh-1'))
    transport.enqueue('/v1/sessions/current', 200, '{"revoked":true}')

    operation = auth.login(email: 'player@example.com', password: 'secret-password')
    transport.started.pop
    auth.cancel_pending_operations
    transport.release

    result = operation.wait(2)

    assert result.cancelled?
    refute auth.authenticated?
    assert_equal ['refresh-1'], transport.revoked_tokens
    refute_includes result.inspect, 'secret-password'
    refute_includes result.inspect, 'refresh-1'
  end

  def test_update_starts_automatic_refresh_without_waiting
    now = Time.utc(2026, 11, 20, 20, 0, 0)
    clock = -> { now }
    transport = BlockingTransport.new('/v1/sessions/refresh')
    auth = DungeonCritters::Online::GameAuth.new(
      transport: transport, clock: clock, refresh_lead: 5
    )
    transport.enqueue('/v1/sessions', 200, session_json('access-1', 'refresh-1', access_expires_at: now + 10))
    assert auth.login(email: 'player@example.com', password: 'secret-password').wait(2).success?
    auth.update

    now += 6
    transport.enqueue('/v1/sessions/refresh', 200,
                      session_json('access-2', 'refresh-2', access_expires_at: now + 60))
    auth.update

    transport.started.pop
    assert_equal 'refresh-1', JSON.parse(transport.requests.last[:body]).fetch('refresh_token')
    assert_equal({ 'Authorization' => 'Bearer access-1' }, auth.authorization_headers)

    transport.release
    Timeout.timeout(2) do
      sleep(0.001) until auth.authorization_headers == { 'Authorization' => 'Bearer access-2' }
    end
    refute_includes auth.authorization_headers.inspect, 'refresh-2'
  end

  def test_automatic_refresh_recovers_after_extended_offline_period
    now = Time.utc(2026, 11, 20, 20, 0, 0)
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(
      transport: transport,
      clock: -> { now },
      refresh_lead: 0,
      refresh_backoff: [2, 4]
    )
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json('access-1', 'refresh-1', access_expires_at: now + 1)
    )
    assert auth.login(email: 'player@example.com', password: 'secret-password').wait(2).success?

    now += 1
    transport.enqueue_response(status: 503, headers: {}, body: 'offline')
    auth.update
    wait_for_requests(transport, 2)
    wait_for_status(auth, 'No se pudo renovar la sesión. Reintentando...')
    assert_equal 'No se pudo renovar la sesión. Reintentando...', auth.status_message
    auth.update

    now += 1
    auth.update
    assert_equal 2, transport.requests.length

    now += 1
    transport.enqueue_response(status: 503, headers: {}, body: 'offline')
    auth.update
    wait_for_requests(transport, 3)
    wait_for_status(auth, 'No se pudo renovar la sesión. Reintentando...')
    assert_equal 'No se pudo renovar la sesión. Reintentando...', auth.status_message
    auth.update

    now += 4
    transport.enqueue_response(status: 503, headers: {}, body: 'offline')
    auth.update
    auth.update
    wait_for_requests(transport, 4)
    Timeout.timeout(2) { sleep(0.001) until auth.instance_variable_get(:@next_refresh_at) == now + 30 }
    assert_equal 'No se pudo renovar la sesión. Reintentando...', auth.status_message
    refute auth.requires_login?
    now += 29
    auth.update
    assert_equal 4, transport.requests.length
    now += 1
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json('access-2', 'refresh-2', access_expires_at: now + 60)
    )
    auth.update
    Timeout.timeout(2) do
      sleep(0.001) until auth.authorization_headers == { 'Authorization' => 'Bearer access-2' }
    end
  end

  def test_invalid_automatic_refresh_stops_retries_and_requests_login
    now = Time.utc(2026, 11, 20, 20, 0, 0)
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(
      transport: transport, clock: -> { now }, refresh_lead: 0
    )
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json('access-1', 'refresh-1', access_expires_at: now + 1)
    )
    assert auth.login(email: 'player@example.com', password: 'secret-password').wait(2).success?

    now += 1
    transport.enqueue_response(status: 401, headers: {}, body: '{"code":"invalid_session"}')
    auth.update
    wait_for_requests(transport, 2)
    wait_for_status(auth, 'La sesión ya no es válida. Inicia sesión de nuevo.')

    assert auth.requires_login?
    refute auth.authenticated?
    assert_equal 'La sesión ya no es válida. Inicia sesión de nuevo.', auth.status_message
    auth.update
    assert_equal 2, transport.requests.length
  end

  def test_missing_configuration_is_shown_without_opening_authentication
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:create_graphics)

    assert_equal 'La autenticación online no está configurada.', scene.instance_variable_get(:@status)
    assert_equal :configuration, scene.instance_variable_get(:@mode)
    assert_nil scene.instance_variable_get(:@text_input_bindings)
  end

  def test_configured_scene_opens_accepts_text_and_closes_with_psdk_input_api
    bindings = Input::Keys.transform_values(&:dup)
    auth = DungeonCritters::Online::GameAuth.new(
      transport: DungeonCritters::Online::ControlledTransport.new
    )
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new

    scene.send(:create_graphics)
    assert_equal :login, scene.instance_variable_get(:@mode)
    assert_equal [Input::Keyboard::Scancode::Escape, -2], Input::Keys[:B]

    Input.text = 'player@example.test'
    assert_equal false, scene.update_inputs
    assert_equal 'player@example.test', scene.instance_variable_get(:@form).email
    Input.text = nil
    Input.triggered_key = :B
    assert_equal false, scene.update_inputs
    assert_equal false, scene.instance_variable_get(:@running)

    scene.dispose
    assert_equal bindings, Input::Keys
  ensure
    Input.text = nil
    Input.triggered_key = nil
    bindings&.each { |key, values| Input::Keys.fetch(key).replace(values) }
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_escape_closes_account_even_when_psdk_also_delivers_escape_as_text
    auth = DungeonCritters::Online::GameAuth.new(
      transport: DungeonCritters::Online::ControlledTransport.new
    )
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.instance_variable_set(:@running, true)
    scene.instance_variable_get(:@form).input("player@example.test\nsynthetic-password")
    Input.text = "\e"
    Input.triggered_key = :B

    assert_equal false, scene.update_inputs

    assert_equal false, scene.instance_variable_get(:@running)
    assert_empty scene.instance_variable_get(:@form).password
  ensure
    Input.text = nil
    Input.triggered_key = nil
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_recovery_submits_email_on_first_enter_without_a_hidden_password_field
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:cycle_mode, -1)
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: '{"recovery_requested":true}'
    )

    Input.triggered_key = :DOWN
    Input.text = nil
    scene.update_inputs
    Input.triggered_key = nil
    Input.text = "player@example.test\n"
    scene.update_inputs

    assert_equal 'Solicitando recuperación...', scene.instance_variable_get(:@status)
    assert_equal :email, scene.instance_variable_get(:@form).field
    wait_for_requests(transport, 1)
    assert_equal '/v1/accounts/password-recovery', transport.requests.first[:path]
    assert_equal({ 'email' => 'player@example.test' }, JSON.parse(transport.requests.first[:body]))
  ensure
    Input.text = nil
    Input.triggered_key = nil
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_registration_is_visible_and_reachable_with_displayed_navigation
    auth = DungeonCritters::Online::GameAuth.new(
      transport: DungeonCritters::Online::ControlledTransport.new
    )
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:create_graphics)
    scene.update_graphics

    assert_includes scene.instance_variable_get(:@tabs_text).text, 'Crear cuenta'
    assert_includes scene.instance_variable_get(:@navigation_text).text, 'Izq./Der.'
    assert_includes scene.instance_variable_get(:@back_text).text, 'Esc'

    Input.triggered_key = :RIGHT
    scene.update_inputs
    scene.update_graphics

    assert_equal :register, scene.instance_variable_get(:@mode)
    assert_equal 'Crear cuenta', scene.instance_variable_get(:@mode_text).text
  ensure
    Input.text = nil
    Input.triggered_key = nil
    scene&.dispose
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_invalid_environment_configuration_is_rejected_without_raising
    old_url = ENV['DUNGEON_CRITTERS_API_URL']
    old_ca = ENV['DUNGEON_CRITTERS_CA_FILE']
    ca_file = Tempfile.new('malformed-ca')
    ca_file.write('not a PEM certificate')
    ca_file.close
    ENV['DUNGEON_CRITTERS_API_URL'] = 'https://api.example.test'
    ENV['DUNGEON_CRITTERS_CA_FILE'] = ca_file.path

    assert_equal false, DungeonCritters::Online::GameAuthRuntime.configure_from_environment
    refute DungeonCritters::Online::GameAuthRuntime.configured?
    assert_equal 'La autenticación online no está configurada.',
                 DungeonCritters::Online::GameAuthRuntime.configuration_message
  ensure
    ENV['DUNGEON_CRITTERS_API_URL'] = old_url
    ENV['DUNGEON_CRITTERS_CA_FILE'] = old_ca
    ca_file&.unlink
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_scene_exposes_registration_and_recovery_actions
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new

    scene.send(:cycle_mode, 1)
    assert_equal :register, scene.instance_variable_get(:@mode)
    scene.instance_variable_get(:@form).input("player@example.com\nsynthetic-password\n")
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: '{"registration_received":true}'
    )
    assert scene.send(:submit_current_action).wait(2).success?
    DungeonCritters::Online::GameAuthRuntime.update
    assert_includes scene.instance_variable_get(:@status), 'verificar la cuenta'

    scene.send(:cycle_mode, 1)
    assert_equal :recovery, scene.instance_variable_get(:@mode)
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: '{"recovery_requested":true}'
    )
    assert scene.send(:submit_current_action).wait(2).success?
    DungeonCritters::Online::GameAuthRuntime.update
    assert_includes scene.instance_variable_get(:@status), 'Si la cuenta existe'
    assert_equal %w[/v1/accounts /v1/accounts/password-recovery],
                 transport.requests.map { |request| request[:path] }
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_authenticated_scene_updates_profile_alias
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS,
      body: session_json('access-1', 'refresh-1')
    )
    assert auth.login(email: 'player@example.com', password: 'synthetic-password').wait(2).success?
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.instance_variable_get(:@alias_form).replace('new_alias')
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: '{"alias":"new_alias"}'
    )

    assert scene.send(:submit_current_action).wait(2).success?
    DungeonCritters::Online::GameAuthRuntime.update

    request = transport.requests.last
    assert_equal :put, request[:method]
    assert_equal '/v1/profile', request[:path]
    assert_equal 'Bearer access-1', request[:headers]['Authorization']
    assert_equal 'new_alias', scene.instance_variable_get(:@alias_form).value
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_unverified_scene_resends_and_checks_verification_before_alias_management
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(
      transport: transport, clock: -> { Time.utc(2026, 11, 20, 20, 0, 0) }, refresh_lead: 0
    )
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: session_json('access-1', 'refresh-1')
    )
    assert auth.login(email: 'player@example.test', password: 'synthetic-password').wait(2).success?
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    transport.enqueue_response(
      status: 403, headers: { 'Content-Type' => 'application/problem+json' },
      body: '{"code":"email_verification_required"}'
    )
    assert scene.send(:load_profile).wait(2).failed?
    auth.update
    assert_equal :verification, scene.instance_variable_get(:@mode)

    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: '{"verification_requested":true}'
    )
    assert scene.send(:submit_current_action).wait(2).success?
    auth.update
    assert_equal '/v1/accounts/resend-verification', transport.requests.last[:path]
    assert_equal 'Bearer access-1', transport.requests.last[:headers]['Authorization']
    assert_includes scene.instance_variable_get(:@status), '30 minutos'

    scene.send(:cycle_mode, 1)
    assert_equal :check_verification, scene.instance_variable_get(:@mode)
    transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"alias":null}')
    assert scene.send(:submit_current_action).wait(2).success?
    auth.update
    assert_equal :profile, scene.instance_variable_get(:@mode)
    assert_equal '', scene.instance_variable_get(:@alias_form).value
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_failed_remote_logout_returns_to_login_and_explains_local_logout
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport, backoff: [])
    transport.enqueue_response(
      status: 200, headers: RESPONSE_HEADERS, body: session_json('access-1', 'refresh-1')
    )
    assert auth.login(email: 'player@example.test', password: 'synthetic-password').wait(2).success?
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:cycle_mode, 1)
    transport.enqueue_response(status: 503, headers: {}, body: 'synthetic offline failure')

    assert scene.send(:submit_current_action).wait(2).failed?
    auth.update

    assert_equal :login, scene.instance_variable_get(:@mode)
    refute scene.instance_variable_get(:@authenticated)
    assert_includes scene.instance_variable_get(:@status), 'Sesión local cerrada'
    transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: '{"revoked":true}')
    retry_result = auth.retry_pending_revocations.wait(2)
    assert retry_result.success?
    assert_equal 1, retry_result.value.fetch('attempted')
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_title_auth_button_is_reachable_by_keyboard_and_opens_account_scene
    scene = Scene_Title.new

    scene.send(:action_down)
    scene.send(:action_down)

    assert_equal 2, scene.title_controls.index
    assert scene.title_controls.account_bg.visible
    scene.send(:action_a)
    assert_same DungeonCritters::Online::GameAuthScene, scene.opened_scene

    scene.send(:action_up)
    assert_equal 1, scene.title_controls.index
    refute scene.title_controls.account_bg.visible
  end

  def test_title_mouse_can_select_and_open_account_then_other_controls
    hover_scene = Scene_Title.new
    hover_scene.title_controls.account_bg.inside = true
    hover_scene.update_mouse(true)
    assert_equal 2, hover_scene.title_controls.index
    hover_scene.title_controls.account_bg.inside = false
    hover_scene.title_controls.play_bg.inside = true
    hover_scene.update_mouse(true)
    assert_equal 0, hover_scene.title_controls.index

    scene = Scene_Title.new
    scene.title_controls.account_bg.inside = true
    Mouse.left_pressed = true
    scene.update_mouse(false)
    assert_equal 2, scene.title_controls.index
    assert_same DungeonCritters::Online::GameAuthScene, scene.opened_scene

    Mouse.left_pressed = false
  ensure
    Mouse.left_pressed = false
  end

  def test_pause_menu_auth_button_uses_account_label
    index = GamePlay::Menu::ACTION_LIST.index(:open_game_auth)
    button_class = GamePlay::Menu.button_overwrites.fetch(index)
    button = button_class.allocate

    assert_equal 'Cuenta', button.send(:text)
    assert_equal 3, button.send(:icon_index)
  end

  def test_project_load_order_installs_scene_hook_before_auth_entry
    assert_includes Scene_Map.ancestors, DungeonCritters::Online::SceneMapAuthHook
    assert Scene_Map.auth_calls.key?(:call_game_auth)
    assert_includes Scene_Title.ancestors, DungeonCritters::Online::AuthTitleScene
    assert_includes GamePlay::Menu::ACTION_LIST, :open_game_auth

    files = Dir[File.expand_path('../../scripts/00001 Online/*.rb', __dir__)].sort
    assert_operator files.index { |file| file.end_with?('00000 AuthClient.rb') },
                    :<,
                    files.index { |file| file.end_with?('00001 AuthScene.rb') }
    psdk_binary_path = ENV['PSDK_BINARY_PATH']
    loader_path = psdk_binary_path &&
                  File.join(psdk_binary_path, 'pokemonsdk', 'scripts', 'ScriptLoad.rb')
    skip 'PSDK_BINARY_PATH must point to a PSDK runtime to verify its script loader' unless
      loader_path && File.file?(loader_path)

    loader = File.read(loader_path)
    assert_operator loader.index('load_vscode_scripts(VSCODE_SCRIPT_PATH'),
                    :<,
                    loader.index('load_vscode_scripts(PROJECT_SCRIPT_PATH')
  end

  private

  def wait_for_requests(transport, count)
    Timeout.timeout(2) do
      sleep(0.001) until transport.requests.length >= count
    end
  end

  def wait_for_status(auth, status)
    Timeout.timeout(2) do
      sleep(0.001) until auth.status_message == status
    end
  end

  def session_json(access, refresh, access_expires_at: Time.utc(2026, 11, 20, 20, 0, 10))
    JSON.generate(
      'access_token' => access,
      'refresh_token' => refresh,
      'expires_at' => access_expires_at.iso8601,
      'access_expires_at' => access_expires_at.iso8601,
      'refresh_expires_at' => (access_expires_at + 86_400).iso8601
    )
  end

  class BlockingTransport
    Response = Struct.new(:status, :headers, :body)

    attr_reader :requests, :started

    def initialize(blocked_path)
      @blocked_path = blocked_path
      @responses = Hash.new { |hash, path| hash[path] = [] }
      @requests = []
      @started = Queue.new
      @release = Queue.new
    end

    def enqueue(path, status, body)
      @responses[path] << Response.new(status, RESPONSE_HEADERS, body)
    end

    def request(method:, path:, headers:, body:)
      @requests << { method: method, path: path, headers: headers, body: body }
      if path == @blocked_path
        @started << true
        @release.pop
      end
      @responses.fetch(path).shift || raise("unexpected request #{method} #{path}")
    end

    def release
      @release << true
    end

    def revoked_tokens
      @requests.select { |request| request[:path] == '/v1/sessions/current' }.map do |request|
        JSON.parse(request[:body]).fetch('refresh_token')
      end
    end
  end
end
