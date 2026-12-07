# frozen_string_literal: true

require_relative 'lib/dungeon_critters_server'
require_relative 'opaque_save_api'

run DungeonCritters::OpaqueSaves::App.new(
  fallback: DungeonCritters::Server::App.new
)
