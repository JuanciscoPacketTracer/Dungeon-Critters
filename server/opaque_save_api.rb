# frozen_string_literal: true

require 'base64'
require 'digest'
require 'json'
require 'securerandom'
require 'stringio'
require 'time'
require 'uri'
require_relative 'lib/postgres_tls'

module DungeonCritters
  module OpaqueSaves
    MAX_REQUEST_BYTES = 512 * 1024
    MAX_PAYLOAD_BYTES = 256 * 1024
    MAX_SLOT = 99
    MAX_PAGE_SIZE = 100
    ALIAS_COOLDOWN = 30 * 24 * 60 * 60
    ALIAS_RESERVATION = 90 * 24 * 60 * 60
    UUID_PATTERN = /\A[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i
    SHA256_PATTERN = /\A[0-9a-f]{64}\z/
    PUBLIC_FIELDS = %w[position alias medals species_caught play_time_seconds accepted_at is_self].freeze
    VERSION_FIELDS = %w[
      version_id parent_version_id status payload_sha256 payload_size game_version
      psdk_version compatibility_id medals species_caught play_time_seconds accepted_at
    ].freeze

    class RequestError < StandardError; end
    class PayloadTooLargeError < RequestError; end
    class AuthenticationError < StandardError; end
    class EmailUnverifiedError < AuthenticationError; end
    class NotFoundError < StandardError; end
    class ConflictError < StandardError; end
    class AliasCooldownError < StandardError; end
    class AliasUnavailableError < StandardError; end
    class IncompatibleBuildError < StandardError; end
    class CompatibilityUnavailableError < StandardError; end

    Upload = Struct.new(
      :upload_id, :parent_version_id, :request_sha256, :payload, :payload_sha256,
      :game_version, :psdk_version, :compatibility_id, :medals, :species_caught,
      :play_time_seconds,
      keyword_init: true
    )

    class App
      def initialize(repository:, fallback: nil, clock: -> { Time.now.utc }, compatible_build: nil)
        @repository = repository
        @fallback = fallback
        @clock = clock
        fields = %w[game_version psdk_version compatibility_id]
        unless compatible_build.nil? ||
               (compatible_build.is_a?(Hash) && compatible_build.keys.sort == fields.sort &&
                fields.all? { |field| compatible_build[field].is_a?(String) && !compatible_build[field].strip.empty? })
          raise ArgumentError, 'compatible_build must contain the three non-empty build identifiers'
        end
        @compatible_build = compatible_build&.dup&.freeze
      end

      def call(env)
        request_id = SecureRandom.uuid
        response = route(env)
        return @fallback.call(env) if response == :fallback && @fallback
        return problem(404, 'not_found', request_id) if response == :fallback

        json(response.fetch(:status), response.fetch(:body), request_id)
      rescue PayloadTooLargeError
        problem(413, 'payload_too_large', request_id)
      rescue IncompatibleBuildError
        problem(422, 'incompatible_build', request_id)
      rescue CompatibilityUnavailableError
        problem(503, 'compatibility_unconfigured', request_id)
      rescue EmailUnverifiedError
        problem(403, 'email_unverified', request_id)
      rescue RequestError
        problem(400, 'validation_failed', request_id)
      rescue AuthenticationError
        problem(401, 'authentication_required', request_id)
      rescue NotFoundError
        problem(404, 'not_found', request_id)
      rescue AliasCooldownError
        problem(409, 'alias_change_limited', request_id)
      rescue AliasUnavailableError
        problem(409, 'alias_unavailable', request_id)
      rescue ConflictError
        problem(409, 'idempotency_key_reused', request_id)
      rescue JSON::ParserError
        problem(400, 'validation_failed', request_id)
    end

      private

      def route(env)
        method = env.fetch('REQUEST_METHOD', '')
        path = env.fetch('PATH_INFO', '')
        return { status: 200, body: { 'status' => 'ok' } } if method == 'GET' && path == '/health'
        return public_leaderboard(env) if method == 'GET' && path == '/v1/leaderboard'
        return public_profile(method, env, path) if path == '/v1/me/profile' && %w[GET PATCH].include?(method)

        segments = path.split('/')
        return :fallback unless segments[1] == 'v1' && segments[2] == 'saves'

        user = authenticated_user(env, require_verified: %w[GET POST].include?(method))
        if method == 'GET' && segments.length == 3
          { status: 200, body: { 'items' => @repository.list_slots(user.fetch(:id)), 'next_cursor' => nil } }
        elsif segments.length >= 4
          slot = parse_slot(segments[3])
          if method == 'GET' && segments.length == 5 && segments[4] == 'versions'
            list_versions(user.fetch(:id), slot, env)
          elsif method == 'POST' && segments.length == 5 && segments[4] == 'versions'
            upload_version(user.fetch(:id), slot, env)
          elsif method == 'GET' && segments.length == 6 && segments[4] == 'versions'
            download_version(user.fetch(:id), slot, segments[5])
          else
            raise NotFoundError
          end
        else
          raise NotFoundError
        end
      end

      def public_profile(method, env, path)
        user = authenticated_user(env, require_verified: true)
        if method == 'GET'
          { status: 200, body: @repository.profile(user.fetch(:id)).merge('user_id' => user.fetch(:id)) }
        else
          body = parse_json_body(env)
          require_exact_keys(body, %w[public_alias])
          alias_name = body.fetch('public_alias')
          unless alias_name.is_a?(String) && alias_name.match?(/\A[A-Za-z0-9_-]{3,20}\z/)
            raise RequestError, 'invalid public alias'
          end
          raise RequestError, 'reserved public alias' if %w[admin administrator moderator system].include?(alias_name.downcase)

          { status: 200, body: @repository.update_profile(user.fetch(:id), alias_name, @clock.call) }
        end
      end

      def public_leaderboard(env)
        limit, offset = pagination(env)
        rows = @repository.leaderboard(limit: limit + 1, offset: offset)
        has_more = rows.length > limit
        items = rows.first(limit)
        viewer_id = optional_leaderboard_viewer(env)
        items.each do |item|
          item['is_self'] = item.delete('user_id') == viewer_id
        end
        {
          status: 200,
          body: {
            'items' => items,
            'next_cursor' => has_more ? encode_cursor(offset + limit) : nil
          }
        }
      end

      def optional_leaderboard_viewer(env)
        return nil if env.fetch('HTTP_AUTHORIZATION', '').to_s.empty?

        authenticated_user(env, require_verified: true).fetch(:id)
      rescue AuthenticationError, EmailUnverifiedError
        nil
      end

      def list_versions(user_id, slot, env)
        limit, offset = pagination(env)
        rows = @repository.list_versions(user_id, slot, limit: limit + 1, offset: offset)
        has_more = rows.length > limit
        items = rows.first(limit)
        {
          status: 200,
          body: {
            'items' => items,
            'next_cursor' => has_more ? encode_cursor(offset + limit) : nil
          }
        }
      end

      def upload_version(user_id, slot, env)
        body = parse_json_body(env)
        required = %w[
          upload_id parent_version_id game_version psdk_version compatibility_id
          payload_base64 payload_sha256 client_score
        ]
        require_exact_keys(body, required)
        request = build_upload(body)
        compatibility_error = if !@compatible_build
                                CompatibilityUnavailableError
                              elsif %w[game_version psdk_version compatibility_id].any? do |field|
                                      request.public_send(field) != @compatible_build.fetch(field)
                                    end
                                IncompatibleBuildError
                              end
        result = @repository.upload(user_id, slot, request, compatibility_error: compatibility_error)
        { status: result.fetch('status') == 'conflict' ? 409 : 201, body: result }
      end

      def download_version(user_id, slot, version_id)
        raise RequestError, 'invalid version id' unless version_id.match?(UUID_PATTERN)

        version = @repository.download(user_id, slot, version_id)
        version['payload_base64'] = Base64.strict_encode64(version.delete('payload'))
        { status: 200, body: version }
      end

      def build_upload(body)
        upload_id = body.fetch('upload_id')
        unless upload_id.is_a?(String) && upload_id.match?(/\A[A-Za-z0-9_-]{16,128}\z/)
          raise RequestError, 'invalid upload id'
        end
        parent = body.fetch('parent_version_id')
        raise RequestError, 'invalid parent version id' unless parent.nil? || (parent.is_a?(String) && parent.match?(UUID_PATTERN))
        game_version = required_text(body.fetch('game_version'), 'game_version')
        psdk_version = required_text(body.fetch('psdk_version'), 'psdk_version')
        compatibility_id = required_text(body.fetch('compatibility_id'), 'compatibility_id')
        encoded = body.fetch('payload_base64')
        unless encoded.is_a?(String) && encoded.bytesize <= ((MAX_PAYLOAD_BYTES + 2) / 3) * 4
          raise PayloadTooLargeError
        end
        payload = Base64.strict_decode64(encoded)
        raise RequestError, 'payload is empty' if payload.empty?
        raise PayloadTooLargeError if payload.bytesize > MAX_PAYLOAD_BYTES

        declared_hash = body.fetch('payload_sha256')
        raise RequestError, 'invalid payload hash' unless declared_hash.is_a?(String) && declared_hash.match?(SHA256_PATTERN)
        actual_hash = Digest::SHA256.hexdigest(payload)
        raise RequestError, 'payload hash mismatch' unless secure_equal?(declared_hash, actual_hash)

        score = body.fetch('client_score')
        require_exact_keys(score, %w[medals species_caught play_time_seconds])
        medals = bounded_integer(score.fetch('medals'), 0, 100, 'medals')
        species = bounded_integer(score.fetch('species_caught'), 0, 100_000, 'species_caught')
        play_time = bounded_integer(score.fetch('play_time_seconds'), 0, 2_147_483_647, 'play_time_seconds')

        canonical = deep_sort(body)
        Upload.new(
          upload_id: upload_id,
          parent_version_id: parent,
          request_sha256: Digest::SHA256.hexdigest(JSON.generate(canonical)),
          payload: payload,
          payload_sha256: actual_hash,
          game_version: game_version,
          psdk_version: psdk_version,
          compatibility_id: compatibility_id,
          medals: medals,
          species_caught: species,
          play_time_seconds: play_time
        )
      rescue ArgumentError
        raise RequestError, 'invalid Base64 payload'
      end

      def authenticated_user(env, require_verified:)
        header = env.fetch('HTTP_AUTHORIZATION', '')
        match = /\ABearer ([^\s]+)\z/.match(header)
        raise AuthenticationError unless match

        user = @repository.authenticate(match[1])
        raise AuthenticationError unless user
        raise EmailUnverifiedError if require_verified && !user.fetch(:verified)

        user
      end

      def parse_json_body(env)
        content_length = Integer(env.fetch('CONTENT_LENGTH', '0'), 10)
        raise PayloadTooLargeError if content_length.negative? || content_length > MAX_REQUEST_BYTES
        input = env['rack.input'] || StringIO.new
        raw = input.read(MAX_REQUEST_BYTES + 1)
        raise PayloadTooLargeError if raw.to_s.bytesize > MAX_REQUEST_BYTES
        return {} if raw.to_s.empty?

        parsed = JSON.parse(raw)
        raise RequestError, 'request body must be an object' unless parsed.is_a?(Hash)

        parsed
      rescue ArgumentError
        raise RequestError, 'invalid content length'
      end

      def parse_slot(value)
        slot = Integer(value, 10)
        raise RequestError, 'invalid slot' unless slot.between?(1, MAX_SLOT)

        slot
      rescue ArgumentError
        raise RequestError, 'invalid slot'
      end

      def pagination(env)
        query = URI.decode_www_form(env.fetch('QUERY_STRING', '')).to_h
        limit = query.key?('limit') ? Integer(query.fetch('limit'), 10) : 20
        raise RequestError, 'invalid page size' unless limit.between?(1, MAX_PAGE_SIZE)
        raise RequestError, 'unknown query parameter' unless (query.keys - %w[limit before]).empty?

        [limit, decode_cursor(query['before'])]
      rescue ArgumentError
        raise RequestError, 'invalid pagination'
      end

      def decode_cursor(cursor)
        return 0 if cursor.nil?

        value = Base64.urlsafe_decode64(cursor + ('=' * ((4 - cursor.length % 4) % 4)))
        offset = Integer(value, 10)
        raise RequestError, 'invalid cursor' unless offset.between?(0, 1_000_000)

        offset
      rescue ArgumentError
        raise RequestError, 'invalid cursor'
      end

      def encode_cursor(offset)
        Base64.urlsafe_encode64(offset.to_s, padding: false)
      end

      def require_exact_keys(value, expected)
        unless value.is_a?(Hash) && value.keys.sort == expected.sort
          raise RequestError, 'unknown or missing fields'
        end
      end

      def required_text(value, field)
        unless value.is_a?(String) && value.bytesize.between?(1, 128)
          raise RequestError, "invalid #{field}"
        end

        value
      end

      def bounded_integer(value, minimum, maximum, field)
        unless value.is_a?(Integer) && value.between?(minimum, maximum)
          raise RequestError, "invalid #{field}"
        end

        value
      end

      def deep_sort(value)
        case value
        when Hash
          value.keys.sort.to_h { |key| [key, deep_sort(value.fetch(key))] }
        when Array
          value.map { |item| deep_sort(item) }
        else
          value
        end
      end

      def secure_equal?(left, right)
        left.bytes.zip(right.bytes).reduce(0) { |difference, pair| difference | (pair[0] ^ pair[1]) }.zero?
      end

      def json(status, body, request_id)
        [status, {
          'Content-Type' => 'application/json',
          'Cache-Control' => 'no-store',
          'X-Request-Id' => request_id
        }, [JSON.generate(body)]]
      end

      def problem(status, code, request_id)
        title = case status
                when 400 then 'Bad Request'
                when 401 then 'Unauthorized'
                when 403 then 'Forbidden'
                when 404 then 'Not Found'
                when 409 then 'Conflict'
                when 413 then 'Payload Too Large'
                else 'Request Failed'
                end
        [status, {
          'Content-Type' => 'application/problem+json',
          'Cache-Control' => 'no-store',
          'X-Request-Id' => request_id
        }, [JSON.generate(
          'type' => 'about:blank',
          'title' => title,
          'status' => status,
          'detail' => code.tr('_', ' '),
          'code' => code,
          'request_id' => request_id
        )]]
      end
    end

    class InMemoryRepository
      def initialize(clock: -> { Time.now.utc })
        @users = {}
        @profiles = {}
        @profile_changed_at = {}
        @alias_reservations = {}
        @slots = {}
        @versions = {}
        @uploads = {}
        @leaderboard = {}
        @clock = clock
      end

      def add_token(token, user_id:, verified: true)
        @users[Digest::SHA256.hexdigest(token)] = { id: user_id, verified: verified }
      end

      def authenticate(token)
        @users[Digest::SHA256.hexdigest(token)]
      end

      def profile(user_id)
        { 'public_alias' => @profiles[user_id] }
      end

      def update_profile(user_id, alias_name, now)
        normalized = alias_name.downcase
        current = @profiles[user_id]
        return { 'public_alias' => current } if current && current.downcase == normalized
        raise AliasCooldownError if current && @profile_changed_at.fetch(user_id) > now - ALIAS_COOLDOWN

        @alias_reservations.delete_if { |_name, reservation| reservation.fetch(:until) <= now }
        reservation = @alias_reservations[normalized]
        raise AliasUnavailableError if reservation && reservation.fetch(:user_id) != user_id
        if @profiles.any? { |owner, value| owner != user_id && value.downcase == normalized }
          raise AliasUnavailableError
        end
        @alias_reservations[current.downcase] = { user_id: user_id, until: now + ALIAS_RESERVATION } if current
        @alias_reservations.delete(normalized)
        @profiles[user_id] = alias_name
        @profile_changed_at[user_id] = now
        { 'public_alias' => alias_name }
      end

      def upload(user_id, slot, request, compatibility_error: nil)
        key = [user_id, request.upload_id]
        if (previous = @uploads[key])
          raise ConflictError unless previous[:digest] == request.request_sha256

          return previous[:response].dup
        end

        raise compatibility_error if compatibility_error
        slot_key = [user_id, slot]
        current = @slots[slot_key]
        status = current == request.parent_version_id ? 'accepted' : 'conflict'
        id = SecureRandom.uuid
        version = {
          'version_id' => id,
          'parent_version_id' => request.parent_version_id,
          'status' => status,
          'payload_sha256' => request.payload_sha256,
          'payload_size' => request.payload.bytesize,
          'game_version' => request.game_version,
          'psdk_version' => request.psdk_version,
          'compatibility_id' => request.compatibility_id,
          'medals' => request.medals,
          'species_caught' => request.species_caught,
          'play_time_seconds' => request.play_time_seconds,
          'accepted_at' => @clock.call.utc.iso8601
        }
        @versions[[user_id, slot, id]] = version.merge(
          'payload' => request.payload,
          'upload_id' => request.upload_id
        )
        @slots[slot_key] = id if status == 'accepted'
        if status == 'accepted'
          update_leaderboard(user_id, id, request, version['accepted_at'])
          prune_accepted_versions(user_id, slot, id)
        end
        response = {
          'version_id' => id,
          'status' => status,
          'current_version_id' => @slots[slot_key]
        }
        @uploads[key] = { digest: request.request_sha256, response: response }
        response.dup
      end

      def list_slots(user_id)
        @slots.filter_map do |(owner, slot), current|
          { 'slot' => slot, 'current_version_id' => current } if owner == user_id
        end.sort_by { |item| item.fetch('slot') }
      end

      def list_versions(user_id, slot, limit:, offset:)
        @versions.filter_map do |(owner, version_slot, _id), version|
          next unless owner == user_id && version_slot == slot

          VERSION_FIELDS.to_h { |field| [field, version[field]] }
        end.sort_by { |version| [version.fetch('accepted_at'), version.fetch('version_id')] }
          .reverse.drop(offset).first(limit)
      end

      def download(user_id, slot, version_id)
        @versions.fetch([user_id, slot, version_id]) do
          raise NotFoundError
        end.dup.tap { |version| version.delete('upload_id') }
      end

      def leaderboard(limit:, offset:)
        @leaderboard.values.select { |entry| @profiles.key?(entry.fetch('user_id')) }
          .sort_by do |entry|
            [-entry.fetch('medals'), -entry.fetch('species_caught'), entry.fetch('play_time_seconds'),
             entry.fetch('accepted_at'), entry.fetch('user_id')]
          end.map.with_index(1) do |entry, position|
            {
              'position' => position,
              'user_id' => entry.fetch('user_id'),
              'alias' => @profiles.fetch(entry.fetch('user_id')),
              'medals' => entry.fetch('medals'),
              'species_caught' => entry.fetch('species_caught'),
              'play_time_seconds' => entry.fetch('play_time_seconds'),
              'accepted_at' => entry.fetch('accepted_at')
            }
          end.drop(offset).first(limit)
      end

      private

      def update_leaderboard(user_id, version_id, request, accepted_at)
        new_score = [request.medals, request.species_caught, -request.play_time_seconds]
        old = @leaderboard[user_id]
        old_score = old && [old.fetch('medals'), old.fetch('species_caught'), -old.fetch('play_time_seconds')]
        return if old_score && (new_score <=> old_score) <= 0

        @leaderboard[user_id] = {
          'user_id' => user_id,
          'version_id' => version_id,
          'medals' => request.medals,
          'species_caught' => request.species_caught,
          'play_time_seconds' => request.play_time_seconds,
          'accepted_at' => accepted_at
        }
      end

      def prune_accepted_versions(user_id, slot, current_id)
        cutoff = @clock.call - (90 * 24 * 60 * 60)
        accepted = @versions.filter_map do |(owner, version_slot, id), version|
          [id, version] if owner == user_id && version_slot == slot && version['status'] == 'accepted'
        end.sort_by { |id, version| [id == current_id ? 1 : 0, version.fetch('accepted_at'), id] }.reverse
        accepted.each_with_index do |(id, version), index|
          expired = Time.parse(version.fetch('accepted_at')) < cutoff
          next if id == current_id || (index < 10 && !expired)

          @versions.delete([user_id, slot, id])
          @uploads.delete([user_id, version.fetch('upload_id')])
        end
      end
    end

    class PostgresRepository
      def initialize(database_url, profile_service:)
        raise ArgumentError, 'DATABASE_URL is required' if database_url.to_s.empty?

        require 'pg'
        @database_url = database_url
        @profile_service = profile_service
      rescue LoadError => error
        raise DungeonCritters::Server::ConfigurationError, "pg is required: #{error.message}"
      end

      def authenticate(token)
        with_connection do |connection|
          row = connection.exec_params(
            'SELECT users.id, users.verified_at IS NOT NULL AS verified
               FROM sessions
               JOIN users ON users.id = sessions.user_id
              WHERE sessions.access_token_digest = $1
                AND sessions.revoked_at IS NULL
                AND sessions.access_expires_at > now()',
            [Digest::SHA256.hexdigest(token)]
          ).first
          row && { id: row.fetch('id'), verified: row.fetch('verified') == 't' }
        end
      end

      def profile(user_id)
        { 'public_alias' => @profile_service.current(user_id: user_id).fetch('alias') }
      end

      def update_profile(user_id, alias_name, _now)
        result = @profile_service.set_alias(user_id: user_id, public_alias: alias_name)
        { 'public_alias' => result.fetch('alias') }
      rescue DungeonCritters::Server::AliasCooldownError
        raise AliasCooldownError
      rescue DungeonCritters::Server::AliasUnavailableError
        raise AliasUnavailableError
      rescue DungeonCritters::Server::ValidationError
        raise RequestError, 'invalid public alias'
      end

      def upload(user_id, slot, request, compatibility_error: nil)
        with_connection do |connection|
          connection.transaction do
            connection.exec_params(
              'SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))',
              [user_id, request.upload_id]
            )
            previous = connection.exec_params(
              'SELECT request_sha256, response::text FROM opaque_save_upload_idempotency
                WHERE user_id = $1 AND upload_id = $2',
              [user_id, request.upload_id]
            ).first
            if previous
              raise ConflictError unless previous.fetch('request_sha256').strip == request.request_sha256

              next JSON.parse(previous.fetch('response'))
            end

            raise compatibility_error if compatibility_error
            connection.exec_params(
              'INSERT INTO opaque_cloud_save_slots (user_id, slot) VALUES ($1, $2) ON CONFLICT DO NOTHING',
              [user_id, slot]
            )
            cloud_slot = connection.exec_params(
              'SELECT current_version_id FROM opaque_cloud_save_slots WHERE user_id = $1 AND slot = $2 FOR UPDATE',
              [user_id, slot]
            ).first
            current_id = cloud_slot['current_version_id']
            status = current_id == request.parent_version_id ? 'accepted' : 'conflict'
            version_id = SecureRandom.uuid
            row = connection.exec_params(
              'INSERT INTO opaque_save_versions
                (id, user_id, slot, parent_version_id, status, payload, payload_sha256, payload_size,
                 game_version, psdk_version, compatibility_id, medals, species_caught,
                 play_time_seconds, upload_id)
               VALUES ($1, $2, $3, $4, $5, decode($6, $7), $8, $9, $10, $11, $12, $13, $14, $15, $16)
               RETURNING accepted_at',
              [
                version_id, user_id, slot, request.parent_version_id, status,
                request.payload.unpack1('H*'), 'hex', request.payload_sha256, request.payload.bytesize,
                request.game_version, request.psdk_version, request.compatibility_id,
                request.medals, request.species_caught, request.play_time_seconds, request.upload_id
              ]
            ).first
            if status == 'accepted'
              connection.exec_params(
                'UPDATE opaque_cloud_save_slots SET current_version_id = $3 WHERE user_id = $1 AND slot = $2',
                [user_id, slot, version_id]
              )
              update_best_result(connection, user_id, version_id, request, row.fetch('accepted_at'))
              prune_accepted_versions(connection, user_id, slot, version_id)
            end
            response = {
              'version_id' => version_id,
              'status' => status,
              'current_version_id' => status == 'accepted' ? version_id : current_id
            }
            connection.exec_params(
              'INSERT INTO opaque_save_upload_idempotency (user_id, upload_id, request_sha256, response)
               VALUES ($1, $2, $3, $4::jsonb)',
              [user_id, request.upload_id, request.request_sha256, JSON.generate(response)]
            )
            response
          end
        end
      end

      def list_slots(user_id)
        with_connection do |connection|
          connection.exec_params(
            'SELECT slot, current_version_id FROM opaque_cloud_save_slots WHERE user_id = $1 ORDER BY slot',
            [user_id]
          ).map do |row|
            { 'slot' => row.fetch('slot').to_i, 'current_version_id' => row.fetch('current_version_id') }
          end
        end
      end

      def list_versions(user_id, slot, limit:, offset:)
        with_connection do |connection|
          connection.exec_params(
            'SELECT id, parent_version_id, status, payload_sha256, payload_size, game_version, psdk_version,
                    compatibility_id, medals, species_caught, play_time_seconds, accepted_at
               FROM opaque_save_versions WHERE user_id = $1 AND slot = $2
              ORDER BY accepted_at DESC, id DESC LIMIT $3 OFFSET $4',
            [user_id, slot, limit, offset]
          ).map { |row| version_json(row) }
        end
      end

      def download(user_id, slot, version_id)
        with_connection do |connection|
          row = connection.exec_params(
            "SELECT #{VERSION_COLUMNS}, encode(payload, 'hex') AS payload_hex
               FROM opaque_save_versions WHERE user_id = $1 AND slot = $2 AND id = $3",
            [user_id, slot, version_id]
          ).first
          raise NotFoundError unless row

          version_json(row).merge('payload' => [row.fetch('payload_hex')].pack('H*'))
        end
      end

      def leaderboard(limit:, offset:)
        with_connection do |connection|
          connection.exec_params(
            'WITH ranked AS (
               SELECT row_number() OVER (
                        ORDER BY entries.medals DESC, entries.species_caught DESC,
                                 entries.play_time_seconds ASC, entries.accepted_at ASC, entries.user_id ASC
                      ) AS position,
                      profiles.public_alias AS alias, entries.user_id, entries.medals,
                      entries.species_caught, entries.play_time_seconds, entries.accepted_at
                 FROM opaque_leaderboard_entries entries
                 JOIN public_profiles profiles ON profiles.user_id = entries.user_id
             )
             SELECT position, alias, user_id, medals, species_caught, play_time_seconds, accepted_at
               FROM ranked WHERE position > $1 ORDER BY position LIMIT $2',
            [offset, limit]
          ).map do |row|
            {
              'position' => row.fetch('position').to_i,
              'alias' => row.fetch('alias'),
              'user_id' => row.fetch('user_id'),
              'medals' => row.fetch('medals').to_i,
              'species_caught' => row.fetch('species_caught').to_i,
              'play_time_seconds' => row.fetch('play_time_seconds').to_i,
              'accepted_at' => timestamp(row.fetch('accepted_at'))
            }
          end
        end
      end

      private

      VERSION_COLUMNS = 'id, parent_version_id, status, payload_sha256, payload_size, game_version, psdk_version,
                         compatibility_id, medals, species_caught, play_time_seconds, accepted_at'.freeze

      def update_best_result(connection, user_id, version_id, request, accepted_at)
        connection.exec_params(
          'INSERT INTO opaque_leaderboard_entries
            (user_id, best_version_id, medals, species_caught, play_time_seconds, accepted_at)
           VALUES ($1, $2, $3, $4, $5, $6)
           ON CONFLICT (user_id) DO UPDATE SET best_version_id = EXCLUDED.best_version_id,
             medals = EXCLUDED.medals, species_caught = EXCLUDED.species_caught,
             play_time_seconds = EXCLUDED.play_time_seconds, accepted_at = EXCLUDED.accepted_at
           WHERE EXCLUDED.medals > opaque_leaderboard_entries.medals
              OR (EXCLUDED.medals = opaque_leaderboard_entries.medals AND
                  EXCLUDED.species_caught > opaque_leaderboard_entries.species_caught)
              OR (EXCLUDED.medals = opaque_leaderboard_entries.medals AND
                  EXCLUDED.species_caught = opaque_leaderboard_entries.species_caught AND
                  EXCLUDED.play_time_seconds < opaque_leaderboard_entries.play_time_seconds)',
          [user_id, version_id, request.medals, request.species_caught, request.play_time_seconds, accepted_at]
        )
      end

      def prune_accepted_versions(connection, user_id, slot, current_version_id)
        connection.exec_params(
          'WITH eligible AS (
             SELECT id, upload_id, accepted_at,
                    row_number() OVER (
                      ORDER BY CASE WHEN id = $4 THEN 0 ELSE 1 END, accepted_at DESC, id DESC
                    ) AS position
               FROM opaque_save_versions
              WHERE user_id = $1 AND slot = $2 AND status = $3
           ),
           removed AS (
             DELETE FROM opaque_save_versions
              WHERE id IN (
                SELECT id FROM eligible
                 WHERE position > 10 OR accepted_at < now() - interval \'90 days\'
              ) AND id <> $4
              RETURNING upload_id
           )
           DELETE FROM opaque_save_upload_idempotency
            WHERE user_id = $1 AND upload_id IN (SELECT upload_id FROM removed)',
          [user_id, slot, 'accepted', current_version_id]
        )
      end

      def version_json(row)
        {
          'version_id' => row.fetch('id'),
          'parent_version_id' => row.fetch('parent_version_id'),
          'status' => row.fetch('status'),
          'payload_sha256' => row.fetch('payload_sha256').strip,
          'payload_size' => row.fetch('payload_size').to_i,
          'game_version' => row.fetch('game_version'),
          'psdk_version' => row.fetch('psdk_version'),
          'compatibility_id' => row.fetch('compatibility_id'),
          'medals' => row.fetch('medals').to_i,
          'species_caught' => row.fetch('species_caught').to_i,
          'play_time_seconds' => row.fetch('play_time_seconds').to_i,
          'accepted_at' => timestamp(row.fetch('accepted_at'))
        }
      end

      def timestamp(value)
        Time.parse(value.to_s).utc.iso8601
      end

      def with_connection
        connection = DungeonCritters::Server::PostgresTls.connect(@database_url)
        yield connection
      ensure
        connection&.finish
      end
    end
  end
end
