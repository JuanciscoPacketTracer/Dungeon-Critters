# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/controlled_async_transport'
require_relative '../../scripts/00000 Plugins/00013 Ranking/00000 LeaderboardScreen'

class LeaderboardScreenTest < Minitest::Test
  def test_starts_loading_without_inventing_rows
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    assert screen.start_load
    assert_equal :loading, screen.state
    assert_empty screen.rows
  end

  def test_consumes_the_public_agent_contract
    transport.enqueue_response(
      status: 200,
      headers: { 'Content-Type' => 'application/json' },
      body: JSON.generate(
        'items' => [
          {
            'position' => 3,
            'alias' => 'Luna_7',
            'medals' => 8,
            'species_caught' => 42,
            'play_time_seconds' => 3723,
            'accepted_at' => '2026-11-20T21:04:05Z',
            'is_self' => true
          }
        ],
        'next_cursor' => nil
      )
    )
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    screen.start_load
    screen.update

    assert_equal :ready, screen.state
    assert_equal(
      [
        {
          position: 3,
          alias: 'Luna_7',
          medals: 8,
          species_caught: 42,
          play_time: '01:02:03',
          accepted_at: '2026-11-20T21:04:05Z',
          is_self: true
        }
      ],
      screen.rows
    )
    assert_equal '/v1/leaderboard?limit=20', transport.requests.first[:path]
    assert_equal({ 'Accept' => 'application/json' }, transport.requests.first[:headers])
    assert_nil screen.next_cursor
  end

  def test_sends_optional_session_headers_and_marks_own_row
    transport.enqueue_response(
      status: 200,
      headers: {},
      body: JSON.generate(
        'items' => [
          {
            'position' => 1,
            'alias' => 'Luna_7',
            'medals' => 8,
            'species_caught' => 42,
            'play_time_seconds' => 3723,
            'accepted_at' => '2026-11-20T21:04:05Z',
            'is_self' => true
          }
        ],
        'next_cursor' => nil
      )
    )
    screen = DungeonCritters::Online::LeaderboardScreen.new(
      transport,
      authorization_headers: -> { { 'Authorization' => 'Bearer current-session' } }
    )

    screen.start_load
    screen.update

    assert_equal 'Bearer current-session', transport.requests.first[:headers].fetch('Authorization')
    assert screen.rows.first.fetch(:is_self)
  end

  def test_handles_an_empty_public_ranking
    transport.enqueue_response(status: 200, headers: {}, body: '{"items":[],"next_cursor":null}')
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    screen.start_load
    screen.update

    assert screen.ready?
    assert_empty screen.rows
  end

  def test_reports_network_errors_without_rows
    transport.enqueue_response(status: 503, headers: {}, body: '{"code":"ranking_unavailable"}')
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    screen.start_load
    screen.update

    assert screen.error?
    assert_match(/503/, screen.error)
    assert_empty screen.rows
  end

  def test_rejects_private_or_uncontracted_fields
    transport.enqueue_response(
      status: 200,
      headers: {},
      body: JSON.generate(
        'items' => [
          {
            'position' => 1,
            'alias' => 'Public',
            'medals' => 1,
            'species_caught' => 2,
            'play_time_seconds' => 3,
            'accepted_at' => '2026-11-20T21:04:05Z',
            'account_id' => 'private-account'
          }
        ],
        'next_cursor' => nil
      )
    )
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    screen.start_load
    screen.update

    assert screen.error?
    assert_match(/unknown fields: account_id/, screen.error)
    refute_includes screen.rows.inspect, 'private-account'
  end

  def test_cancels_and_discards_a_response_after_leaving
    transport.enqueue_response(status: 200, headers: {}, body: '{"items":[],"next_cursor":null}')
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    screen.start_load
    assert screen.cancel
    refute screen.update
    assert_equal :idle, screen.state
    assert_empty screen.rows
  end

  def test_rejects_the_previous_contract_shape
    transport.enqueue_response(status: 200, headers: {}, body: '{"data":[]}')
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    screen.start_load
    screen.update

    assert screen.error?
    assert_match(/unknown fields: data/, screen.error)
  end

  def test_paginates_with_limit_and_before_cursor
    transport.enqueue_response(
      status: 200,
      headers: {},
      body: JSON.generate('items' => [], 'next_cursor' => 'cursor 2')
    )
    transport.enqueue_response(
      status: 200,
      headers: {},
      body: JSON.generate('items' => [], 'next_cursor' => nil)
    )
    transport.enqueue_response(
      status: 200,
      headers: {},
      body: JSON.generate('items' => [], 'next_cursor' => 'cursor 2')
    )
    screen = DungeonCritters::Online::LeaderboardScreen.new(transport)

    screen.start_load
    screen.update
    assert screen.has_next_page?
    assert screen.next_page
    screen.update
    assert_equal '/v1/leaderboard?limit=20&before=cursor+2', transport.requests.last[:path]
    refute screen.has_next_page?
    assert screen.has_previous_page?
    assert screen.previous_page
    screen.update
    assert_equal '/v1/leaderboard?limit=20', transport.requests.last[:path]
  end

  private

  def transport
    @transport ||= DungeonCritters::Online::ControlledAsyncTransport.new
  end
end
