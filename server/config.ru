# frozen_string_literal: true

require 'json'
require 'roda'
require_relative 'lib/dungeon_critters_server'
require_relative 'lib/save_upload'
require_relative 'opaque_save_api'

delegate = DungeonCritters::Server::App.new
opaque_setting = ENV.fetch('DUNGEON_CRITTERS_OPAQUE_SAVES_ENABLED', 'false')
unless %w[true false].include?(opaque_setting)
  raise DungeonCritters::Server::ConfigurationError, 'invalid opaque saves configuration'
end
opaque_saves = if opaque_setting == 'true'
                 build = {
                   'game_version' => ENV['DUNGEON_CRITTERS_GAME_VERSION'],
                   'psdk_version' => ENV['DUNGEON_CRITTERS_PSDK_VERSION'],
                   'compatibility_id' => ENV['DUNGEON_CRITTERS_COMPATIBILITY_ID']
                 }
                 build = nil if build.values.any? { |value| value.to_s.strip.empty? }
                 repository = DungeonCritters::OpaqueSaves::PostgresRepository.new(
                   ENV.fetch('DATABASE_URL'), profile_service: delegate.profile_service
                 )
                 DungeonCritters::OpaqueSaves::App.new(repository: repository, compatible_build: build)
               end
save_store = DungeonCritters::Server::PostgresSaveStore.new
reference_catalog = JSON.parse(ENV.fetch('SAVE_REFERENCE_CATALOG_JSON', '{}')).each_with_object({}) do |(key, values), catalog|
  catalog[key.to_sym] = values
end
save_upload = DungeonCritters::Server::SaveUploadApp.new(
  service: DungeonCritters::Server::SaveUploadService.new(
    store: save_store,
    payload_validator: DungeonCritters::Server::TrainerCodecValidator.new(
      reference_catalog: reference_catalog
    )
  ),
  authenticator: DungeonCritters::Server::SessionAuthenticator.new(
    session_service: delegate.session_service
  )
)

roda_app = Class.new(Roda) do
  route do |request|
    path = request.env['PATH_INFO'].to_s
    response_tuple = if opaque_saves &&
                        (path.match?(%r{\A/v1/saves(?:/|\z)}) ||
                         %w[/v1/leaderboard /v1/me/profile].include?(path))
                       opaque_saves.call(request.env)
                     elsif path.match?(%r{\A/v1/saves/[^/]+/versions\z})
                       save_upload.call(request.env)
                     else
                       delegate.call(request.env)
                     end
    status, headers, body = response_tuple
    response.status = status
    headers.each { |name, value| response[name] = value }
    body.join
  end
end

run roda_app
