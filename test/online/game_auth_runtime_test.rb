# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/controlled_transport'
require_relative '../../scripts/00001 Online/00000 AuthClient'

class Scene_Map
  attr_reader :updates

  def update
    @updates = (@updates || 0) + 1
  end
end

DungeonCritters::Online::GameAuthRuntime.install_scene_map_hook

class GameAuthRuntimeTest < Minitest::Test
  RESPONSE_HEADERS = { 'Content-Type' => 'application/json' }.freeze

  def test_scene_map_update_pumps_game_auth_callbacks_without_waiting
    transport = DungeonCritters::Online::ControlledTransport.new
    auth = DungeonCritters::Online::GameAuth.new(transport: transport)
    DungeonCritters::Online::GameAuthRuntime.configure(auth)
    transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: JSON.generate(
        'access_token' => 'access-1',
        'refresh_token' => 'refresh-1',
        'expires_at' => 'now',
        'access_expires_at' => 'later',
        'refresh_expires_at' => 'much-later'
      )
    )
    callback_result = nil
    operation = DungeonCritters::Online::GameAuthRuntime.login(
      email: 'player@example.com',
      password: 'test-only-password'
    ) { |result| callback_result = result }

    assert operation.wait(2).success?
    assert_nil callback_result

    scene = Scene_Map.new
    scene.update

    assert_equal 1, scene.updates
    assert callback_result.success?
    assert_equal({ 'authenticated' => true }, callback_result.value)
    refute_includes callback_result.inspect, 'refresh-1'

    transport.enqueue_response(
      status: 200,
      headers: RESPONSE_HEADERS,
      body: '{"revoked":true}'
    )
    logout_result = nil
    logout = DungeonCritters::Online::GameAuthRuntime.logout { |result| logout_result = result }

    assert logout.wait(2).success?
    assert_nil logout_result
    scene.update

    assert logout_result.success?
    assert_equal({ 'logged_out' => true, 'remote_revoked' => true }, logout_result.value)
    refute DungeonCritters::Online::GameAuthRuntime.authenticated?
  end

  def test_clear_configuration_cancels_old_auth_while_update_is_safe
    old_auth = DungeonCritters::Online::GameAuth.new(
      transport: DungeonCritters::Online::ControlledTransport.new
    )
    replacement = DungeonCritters::Online::GameAuth.new(
      transport: DungeonCritters::Online::ControlledTransport.new
    )

    DungeonCritters::Online::GameAuthRuntime.configure(old_auth)
    assert DungeonCritters::Online::GameAuthRuntime.configured?
    DungeonCritters::Online::GameAuthRuntime.configure(replacement)
    refute DungeonCritters::Online::GameAuthRuntime.authenticated?
    DungeonCritters::Online::GameAuthRuntime.update

    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    refute DungeonCritters::Online::GameAuthRuntime.configured?
    assert_nil DungeonCritters::Online::GameAuthRuntime.update
  end
end
