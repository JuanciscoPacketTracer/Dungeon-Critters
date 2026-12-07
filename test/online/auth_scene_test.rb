# frozen_string_literal: true

require 'timeout'
require 'tempfile'
require_relative '../test_helper'
require_relative '../support/controlled_transport'
require_relative '../../server/lib/dungeon_critters_server'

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
    LShift = :left_shift
    RShift = :right_shift
    F2 = :f2

    def self.press?(_key) = false
  end

  def self.get_text = nil
  def self.clear; end
  def self.trigger?(_key) = false
end

module UI
  class Window
    Text = Struct.new(:text, :x, :y, :width, :height) do
      attr_reader :multiline_updates

      def multiline_text=(value)
        @multiline_updates = @multiline_updates.to_i + 1
        lines = ['']
        value.split.each do |word|
          if (lines.last.empty? ? word : "#{lines.last} #{word}").length * 7 > width && !lines.last.empty?
            lines << word
          else
            lines[-1] = lines.last.empty? ? word : "#{lines.last} #{word}"
          end
        end
        self.text = lines.join("\n")
      end
    end
    attr_reader :width, :height, :texts

    def initialize(_viewport, _x, _y, width, height)
      @width = width
      @height = height
      @texts = []
    end

    def window_builder = [16, 16, 8, 8, 16, 8]

    def add_text(x, y, width, height, text)
      Text.new(text, x, y, width, height).tap { |entry| @texts << entry }
    end
  end
end

require_relative '../../scripts/00001 Online/00000 AuthClient'

module GamePlay
  class BaseCleanUpdate
    def initialize
    end

    def create_viewport
    end
  end
end

require_relative '../../scripts/00001 Online/00001 AuthScene'

class AuthSceneTest < Minitest::Test
  RESPONSE_HEADERS = { 'Content-Type' => 'application/json' }.freeze

  def test_shift_does_not_cancel_or_change_mode_while_entering_email
    auth = DungeonCritters::Online::GameAuth.new(transport: DungeonCritters::Online::ControlledTransport.new)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    Input::Keyboard.stub(:press?, ->(key) { key == Input::Keyboard::LShift }) do
      Input.stub(:trigger?, ->(key) { key == :B }) { scene.update_inputs }
    end
    assert_equal :login, scene.instance_variable_get(:@mode)
    refute_equal false, scene.instance_variable_get(:@running)

    Input.stub(:get_text, '@') { scene.update_inputs }
    assert_equal '@', scene.instance_variable_get(:@form).email

    Input::Keyboard.stub(:press?, ->(key) { key == Input::Keyboard::RShift }) do
      Input.stub(:trigger?, ->(key) { key == :Y }) { scene.update_inputs }
    end
    assert_equal :login, scene.instance_variable_get(:@mode)
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_account_window_contains_all_text_surfaces
    auth = DungeonCritters::Online::GameAuth.new(transport: DungeonCritters::Online::ControlledTransport.new)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:create_graphics)
    window = scene.instance_variable_get(:@window)
    builder = window.window_builder
    content_width = window.width - builder[4] - builder[-2]
    content_height = window.height - builder[5] - builder[-1]

    window.texts.each do |text|
      assert_operator text.x + text.width, :<=, content_width
      assert_operator text.y + text.height, :<=, content_height
    end
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_status_is_wrapped_and_updated_only_when_it_changes
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:create_graphics)
    scene.instance_variable_set(:@status, +'Estado inicial')
    text = scene.instance_variable_get(:@status_text)

    2.times { scene.update_graphics }
    assert_equal 1, text.multiline_updates
    scene.instance_variable_get(:@status).replace('Estado actualizado')
    scene.update_graphics
    assert_equal 2, text.multiline_updates
    assert_equal 'Estado actualizado', text.text
  end

  def test_wrapped_status_lines_do_not_overlap_cloud_status_or_controls
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:create_graphics)
    status = scene.instance_variable_get(:@status_text)
    cloud = scene.instance_variable_get(:@cloud_status_text)
    controls = scene.instance_variable_get(:@window).texts.last
    status.multiline_text = 'No se confirmó el registro. Revisa tu correo antes de reintentar.'
    cloud.multiline_text = 'Nube: La sincronización de partidas requiere una compatibilidad configurada.'

    assert_operator status.text.lines.count, :>, 1
    assert_operator cloud.text.lines.count, :>, 1
    assert_operator status.y + status.height * status.text.lines.count, :<=, cloud.y
    assert_operator cloud.y + cloud.height * cloud.text.lines.count, :<=, controls.y
  end

  def test_cancel_still_closes_account_without_shift
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    scene = DungeonCritters::Online::GameAuthScene.new

    Input.stub(:trigger?, ->(key) { key == :B }) { scene.update_inputs }

    assert_equal false, scene.instance_variable_get(:@running)
  end

  def test_escape_text_event_closes_account
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    scene = DungeonCritters::Online::GameAuthScene.new

    Input.stub(:get_text, "\e") { scene.update_inputs }

    assert_equal false, scene.instance_variable_get(:@running)
  end

  def test_f2_switches_registration_mode_once_per_press
    auth = DungeonCritters::Online::GameAuth.new(transport: DungeonCritters::Online::ControlledTransport.new)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new

    Input::Keyboard.stub(:press?, ->(key) { key == Input::Keyboard::F2 }) do
      2.times { scene.update_inputs }
    end
    assert_equal :register, scene.instance_variable_get(:@mode)
    scene.update_inputs
    Input::Keyboard.stub(:press?, ->(key) { key == Input::Keyboard::F2 }) { scene.update_inputs }
    assert_equal :login, scene.instance_variable_get(:@mode)
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_login_form_masks_password_and_does_not_inspect_it
    form = DungeonCritters::Online::LoginForm.new
    form.input("player@example.com\nsecret-password")

    assert_equal 'player@example.com', form.email
    assert_equal 'secret-password', form.password
    assert_equal '*' * 15, form.masked_password
    refute_includes form.inspect, 'secret-password'
    refute_includes form.inspect, '***************'
  end

  def test_registration_sends_credentials_asynchronously_and_prompts_for_verification
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS,
                               body: '{"id":"new-account","email_verified":false}')
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:toggle_mode)
    form = scene.instance_variable_get(:@form)
    form.input("player@example.com\nsecret-password")

    scene.send(:submit_registration)
    assert_empty form.password
    Timeout.timeout(2) do
      sleep(0.001) while scene.instance_variable_get(:@operation_pending) && (auth.update; true)
    end

    assert_equal '/v1/accounts', transport.requests.first.fetch(:path)
    assert_equal({ 'email' => 'player@example.com', 'password' => 'secret-password' },
                 JSON.parse(transport.requests.first.fetch(:body)))
    assert_equal :login, scene.instance_variable_get(:@mode)
    assert_match(/Revisa tu correo/, scene.instance_variable_get(:@status))
    refute auth.authenticated?
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_registration_reports_existing_account_and_validates_password
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:toggle_mode)
    form = scene.instance_variable_get(:@form)
    form.input("player@example.com\nshort")
    scene.send(:submit_registration)
    assert_empty transport.requests
    assert_match(/12 caracteres/, scene.instance_variable_get(:@status))

    form.input('-long-password')
    transport.enqueue_response(status: 409, headers: RESPONSE_HEADERS, body: '{"code":"account_unavailable"}')
    scene.send(:submit_registration)
    Timeout.timeout(2) do
      sleep(0.001) while scene.instance_variable_get(:@operation_pending) && (auth.update; true)
    end
    assert_equal :register, scene.instance_variable_get(:@mode)
    assert_match(/inicia sesión/, scene.instance_variable_get(:@status))
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
  end

  def test_registration_failure_does_not_claim_success
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new
    scene.send(:toggle_mode)
    scene.instance_variable_get(:@form).input("player@example.com\nsecret-password")
    transport.enqueue_response(status: 503, headers: RESPONSE_HEADERS, body: '{"code":"service_unavailable"}')
    scene.send(:submit_registration)
    Timeout.timeout(2) do
      sleep(0.001) while scene.instance_variable_get(:@operation_pending) && (auth.update; true)
    end
    assert_equal :register, scene.instance_variable_get(:@mode)
    assert_match(/No se confirmó el registro/, scene.instance_variable_get(:@status))
  ensure
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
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

  def test_automatic_refresh_uses_current_server_session_expiry
    now = Time.utc(2026, 11, 20)
    store = DungeonCritters::Server::InMemoryStore.new
    hasher = Object.new
    def hasher.verify(password, digest) = password == digest
    store.users['test-user'] = DungeonCritters::Server::User.new(
      id: 'test-user', email: 'player@example.com', password_digest: 'test-password',
      verified_at: now, created_at: now
    )
    sessions = DungeonCritters::Server::SessionService.new(store: store, hasher: hasher, clock: -> { now })
    initial = sessions.login(email: 'player@example.com', password: 'test-password')
    transport = DungeonCritters::Online::ControlledTransport.new
    transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: JSON.generate(initial))
    auth = DungeonCritters::Online::GameAuth.new(transport: transport, clock: -> { now })
    assert auth.login(email: 'player@example.com', password: 'test-password').wait(2).success?
    now = Time.parse(initial.fetch('expires_at')) - 59
    renewed = sessions.renew(refresh_token: initial.fetch('refresh_token'))
    transport.enqueue_response(status: 200, headers: RESPONSE_HEADERS, body: JSON.generate(renewed))

    auth.update
    wait_for_requests(transport, 2)
    assert_equal '/v1/sessions/refresh', transport.requests.last.fetch(:path)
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

  def test_automatic_refresh_retries_transient_errors_with_bounded_backoff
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
    wait_for_status(auth, 'No se pudo renovar la sesión. Se detuvieron los reintentos.')
    assert_equal 'No se pudo renovar la sesión. Se detuvieron los reintentos.', auth.status_message
    refute auth.requires_login?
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
  end

  def test_configured_auth_scene_opens_and_closes_without_virtual_keyboard_api
    auth = DungeonCritters::Online::GameAuth.new(transport: DungeonCritters::Online::ControlledTransport.new)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    scene = DungeonCritters::Online::GameAuthScene.new

    scene.send(:create_graphics)
    scene.send(:cancel)

    assert_equal false, scene.instance_variable_get(:@running)
  ensure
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

  def test_project_load_order_installs_scene_hook_before_auth_entry
    assert_includes Scene_Map.ancestors, DungeonCritters::Online::SceneMapAuthHook
    assert Scene_Map.auth_calls.key?(:call_game_auth)

    files = Dir[File.expand_path('../../scripts/00001 Online/*.rb', __dir__)].sort
    assert_operator files.index { |file| file.end_with?('00000 AuthClient.rb') },
                    :<,
                    files.index { |file| file.end_with?('00001 AuthScene.rb') }
    loader = File.read(
      'C:\\Users\\JUAN2\\AppData\\Local\\Programs\\pokemon-studio\\resources\\psdk-binaries\\pokemonsdk\\scripts\\ScriptLoad.rb'
    )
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
