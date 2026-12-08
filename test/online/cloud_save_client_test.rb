# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../support/controlled_transport'
require_relative '../../scripts/00001 Online/00000 AuthClient'
require_relative '../../scripts/00001 Online/00002 CloudSaveClient'
require_relative '../../server/opaque_save_api'
require 'stringio'

class CloudSaveClientTest < Minitest::Test
  def setup
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def teardown
    DungeonCritters::Online::GameAuthRuntime.clear_configuration
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  Response = Struct.new(:status, :body) do
    def code = status.to_s
    def to_hash = {}
  end

  class Transport
    attr_reader :requests

    def initialize(*responses)
      @responses = responses
      @requests = []
    end

    def request(method:, path:, headers:, body: nil)
      @requests << { method: method, path: path, headers: headers, body: body }
      @responses.shift
    end
  end

  class AsyncClient
    Response = Struct.new(:status, :body)
    Operation = Struct.new(:response) do
      def poll
        value = response
        self.response = nil
        value
      end
    end

    class HttpResponse
      attr_reader :body

      def initialize(body)
        @body = body
      end

      def code
        '200'
      end

      def to_hash
        { 'content-type' => ['application/json'] }
      end
    end

    attr_reader :requests

    def initialize(*responses)
      @responses = responses
      @requests = []
    end

    def request_async(method:, path:)
      @requests << { method: method, path: path }
      Operation.new(@responses.shift)
    end
  end

  class SyncClient
    attr_reader :uploads, :profile_calls

    def initialize(account_id: 'player-one', current_slots: nil, upload_status: 'accepted')
      @uploads = Queue.new
      @account_id = account_id
      @current_slots = current_slots || [{ 'slot' => 2, 'current_version_id' => 'existing-version' }]
      @upload_status = upload_status
      @profile_calls = 0
    end

    def profile
      @profile_calls += 1
      { 'user_id' => @account_id }
    end

    def slots
      @current_slots
    end

    def upload(**attributes)
      @uploads << attributes
      { 'status' => @upload_status, 'version_id' => 'accepted-version' }
    end
  end

  def test_upload_encodes_exact_binary_and_authenticates_request
    transport = Transport.new(Response.new(201, '{"status":"accepted"}'))
    client = build_client(transport)
    payload = "\x00DUNCR\xFFsave\x00".b

    result = client.upload(
      snapshot: payload,
      slot: 2,
      parent_version_id: 'parent',
      score: { 'medals' => 2, 'species_caught' => 3, 'play_time_seconds' => 4 },
      game_version: '1',
      psdk_version: '3',
      compatibility_id: 'build',
      upload_id: 'stable-upload-id'
    )

    request = transport.requests.fetch(0)
    body = JSON.parse(request.fetch(:body))
    assert_equal 'accepted', result.fetch('status')
    assert_equal :post, request.fetch(:method)
    assert_equal '/v1/saves/2/versions', request.fetch(:path)
    assert_equal 'Bearer test-token', request.fetch(:headers).fetch('Authorization')
    assert_equal payload, Base64.strict_decode64(body.fetch('payload_base64'))
    assert_equal Digest::SHA256.hexdigest(payload), body.fetch('payload_sha256')
    assert_equal 'stable-upload-id', body.fetch('upload_id')
  end

  def test_requires_an_authenticated_session
    client = DungeonCritters::Online::CloudSaveClient.new(
      transport: Transport.new,
      authorization_headers: -> { {} }
    )

    assert_raises(DungeonCritters::Online::CloudSaveClient::SessionRequiredError) { client.profile }
  end

  def test_profile_alias_update_uses_authenticated_json_patch
    transport = Transport.new
    transport.define_singleton_method(:request) do |method:, path:, headers:, body: nil|
      @requests << { method: method, path: path, headers: headers, body: body }
      AsyncClient::HttpResponse.new('{"public_alias":"Luna_7"}')
    end
    client = build_client(transport)
    operation = client.request_async(
      method: :patch,
      path: '/v1/me/profile',
      body: { 'public_alias' => 'Luna_7' }
    )
    response = nil
    Timeout.timeout(2) do
      loop do
        response = operation.poll
        break if response
        Thread.pass
      end
    end

    request = transport.requests.fetch(0)
    assert_equal 200, response.status
    assert_equal :patch, request.fetch(:method)
    assert_equal '/v1/me/profile', request.fetch(:path)
    assert_equal 'application/json', request.fetch(:headers).fetch('Content-Type')
    assert_equal 'Luna_7', JSON.parse(request.fetch(:body)).fetch('public_alias')
  end

  def test_pending_store_replaces_unsent_snapshot_but_preserves_in_flight_work
    Dir.mktmpdir do |directory|
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      in_flight = { 'upload_id' => 'in-flight', 'in_flight' => true }
      old_pending = { 'upload_id' => 'old-pending', 'in_flight' => false }
      latest = { 'upload_id' => 'latest', 'in_flight' => false }
      store.enqueue(1, in_flight)
      store.enqueue(1, old_pending)
      store.enqueue(1, latest)

      assert_equal %w[in-flight latest], store.entries.map { |_slot, entry| entry.fetch('upload_id') }
    end
  end

  def test_local_slot_account_binding_survives_queue_completion
    Dir.mktmpdir do |directory|
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.bind_account(1, 'player-one')

      assert_equal 'player-one', store.account_for(1)
      assert_raises(DungeonCritters::Online::CloudSaveClient::AccountBindingError) do
        store.bind_account(1, 'player-two')
      end
    end
  end

  def test_pending_snapshot_is_not_uploaded_to_a_different_account
    Dir.mktmpdir do |directory|
      client = SyncClient.new(account_id: 'player-two')
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.bind_account(1, 'player-one')
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: client,
        store: store,
        score_provider: -> { { medals: 1, species_caught: 2, play_time_seconds: 3 } },
        game_version: '1',
        psdk_version: '3',
        compatibility_id: 'build'
      )
      snapshot = Struct.new(:filename, :data).new('save', "\x00save".b)

      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)

      assert_equal 0, client.uploads.size
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      refute_empty store.entries
    ensure
      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
    end
  end

  def test_restore_requires_confirmation_and_preserves_a_recoverable_copy
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save.dat')
      File.binwrite(destination, 'current save')
      payload = "DUNCR\x00remote save".b
      document = download_document(payload)
      restorer = DungeonCritters::Online::CloudSaveRestorer.new

      assert_raises(DungeonCritters::Online::CloudSaveRestorer::ConfirmationRequiredError) do
        restorer.restore(
          document,
          destination: destination,
          expected_compatibility_id: 'build-a',
          save_header: 'DUNCR'.b,
          confirmed: false
        )
      end
      assert_equal 'current save', File.binread(destination)

      backup = restorer.restore(
        document,
        destination: destination,
        expected_compatibility_id: 'build-a',
        save_header: 'DUNCR'.b,
        confirmed: true
      )

      assert_equal payload, File.binread(destination)
      assert_equal 'current save', File.binread(backup)
    end
  end

  def test_restore_rejects_incompatible_or_corrupted_payload_before_replacing_save
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save.dat')
      File.binwrite(destination, 'current save')
      payload = "DUNCR\x00remote save".b
      restorer = DungeonCritters::Online::CloudSaveRestorer.new

      assert_raises(DungeonCritters::Online::CloudSaveRestorer::RestoreError) do
        restorer.restore(
          download_document(payload),
          destination: destination,
          expected_compatibility_id: 'different-build',
          save_header: 'DUNCR'.b,
          confirmed: true
        )
      end
      corrupted = download_document(payload).merge('payload_sha256' => '0' * 64)
      assert_raises(DungeonCritters::Online::CloudSaveRestorer::RestoreError) do
        restorer.restore(
          corrupted,
          destination: destination,
          expected_compatibility_id: 'build-a',
          save_header: 'DUNCR'.b,
          confirmed: true
        )
      end
      assert_equal 'current save', File.binread(destination)
    end
  end

  def test_restore_backup_is_not_mistaken_for_a_save_slot_by_psdk
    Dir.mktmpdir do |directory|
      base_filename = File.join(directory, 'Critter_Party')
      destination = "#{base_filename}-3"
      File.binwrite(destination, 'local save')
      backup = DungeonCritters::Online::CloudSaveRestorer.new.restore(
        download_document('DUNCR remote'), destination: destination,
        expected_compatibility_id: 'build-a', save_header: 'DUNCR', confirmed: true
      )
      slots = Dir["#{base_filename}*"].reject { |path| path.end_with?('.bak') }.map do |path|
        path.sub(base_filename, '').gsub(/[^0-9]/, '').to_i
      end
      assert_equal [3], slots
      assert_equal 'local save', File.binread(backup)
    end
  end

  def test_restore_temporary_file_is_not_mistaken_for_a_save_slot_by_psdk
    Dir.mktmpdir do |directory|
      base_filename = File.join(directory, 'Critter_Party')
      destination = "#{base_filename}-3"
      File.binwrite(destination, 'local save')
      rename = File.method(:rename)
      slots_during_restore = nil
      File.stub(:rename, lambda { |source, target|
        slots_during_restore ||= Dir["#{base_filename}*"].reject { |path| path.end_with?('.bak') }.map do |path|
          path.sub(base_filename, '').gsub(/[^0-9]/, '').to_i
        end
        rename.call(source, target)
      }) do
        DungeonCritters::Online::CloudSaveRestorer.new.restore(
          download_document('DUNCR remote'), destination: destination,
          expected_compatibility_id: 'build-a', save_header: 'DUNCR', confirmed: true
        )
      end
      assert_equal [3], slots_during_restore
      assert_equal 'DUNCR remote', File.binread(destination)
    end
  end

  def test_restore_backups_created_in_the_same_second_remain_distinct
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save-3')
      File.binwrite(destination, 'original')
      restorer = DungeonCritters::Online::CloudSaveRestorer.new
      backups = Time.stub(:now, Time.utc(2026, 12, 1)) do
        %w[first second].map do |value|
          restorer.restore(download_document("DUNCR #{value}"), destination: destination,
                           expected_compatibility_id: 'build-a', save_header: 'DUNCR', confirmed: true)
        end
      end
      refute_equal backups[0], backups[1]
      assert backups.all? { |path| path.end_with?('.bak') }
      assert_equal ['original', 'DUNCR first'], backups.map { |path| File.binread(path) }
    end
  end

  def test_restore_replaces_selected_slot_with_backup_and_records_its_account_and_base
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save-2')
      File.binwrite(destination, 'local save')
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: SyncClient.new, store: store, score_provider: -> { {} }, game_version: '1',
        psdk_version: '3', compatibility_id: 'build-a', save_header: 'DUNCR',
        remote_restore_enabled: true
      )
      payload = 'DUNCR remote save'
      document = download_document(payload).merge('version_id' => 'remote-version')
      backup = DungeonCritters::Online::CloudSaveRuntime.stub(:filename_for_slot, destination) do
        DungeonCritters::Online::CloudSaveRuntime.restore_version(document, slot: 2, account_id: 'player-one')
      end
      assert_equal payload, File.binread(destination)
      assert_equal 'local save', File.binread(backup)
      assert_equal 'player-one', store.account_for(2)
      assert_equal 'remote-version', store.base_version_for(2)
    ensure
      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
    end
  end

  def test_restore_preserves_existing_save_if_queue_or_account_binding_prevents_replacement
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save-2')
      File.binwrite(destination, 'local save')
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: SyncClient.new, store: store, score_provider: -> { {} }, game_version: '1',
        psdk_version: '3', compatibility_id: 'build-a', save_header: 'DUNCR',
        remote_restore_enabled: true
      )
      document = download_document('DUNCR remote').merge('version_id' => 'remote-version')
      store.bind_account(2, 'another-account')
      DungeonCritters::Online::CloudSaveRuntime.stub(:filename_for_slot, destination) do
        assert_raises(DungeonCritters::Online::CloudSaveRestorer::RestoreError) do
          DungeonCritters::Online::CloudSaveRuntime.restore_version(document, slot: 2, account_id: 'player-one')
        end
        assert_equal 'local save', File.binread(destination)
        store.enqueue(2, 'upload_id' => 'pending')
        assert_raises(DungeonCritters::Online::CloudSaveRestorer::RestoreError) do
          DungeonCritters::Online::CloudSaveRuntime.restore_version(document, slot: 2, account_id: 'another-account')
        end
      end
      assert_equal 'local save', File.binread(destination)
    ensure
      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
    end
  end

  def test_restore_rolls_back_file_if_provenance_cannot_be_saved
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save-2')
      File.binwrite(destination, 'local save')
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.define_singleton_method(:write_document) { |_document| raise IOError, 'synthetic write failure' }
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: SyncClient.new, store: store, score_provider: -> { {} }, game_version: '1',
        psdk_version: '3', compatibility_id: 'build-a', save_header: 'DUNCR',
        remote_restore_enabled: true
      )
      document = download_document('DUNCR remote').merge('version_id' => 'remote-version')
      DungeonCritters::Online::CloudSaveRuntime.stub(:filename_for_slot, destination) do
        assert_raises(IOError) do
          DungeonCritters::Online::CloudSaveRuntime.restore_version(document, slot: 2, account_id: 'player-one')
        end
      end
      assert_equal 'local save', File.binread(destination)
      assert_nil store.account_for(2)
    ensure
      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
    end
  end

  def test_restore_preserves_local_save_when_provenance_store_is_corrupted
    Dir.mktmpdir do |directory|
      destination = File.join(directory, 'save-2')
      File.binwrite(destination, 'local save')
      path = File.join(directory, 'pending.json')
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: path)
      runtime = DungeonCritters::Online::CloudSaveRuntime
      runtime.configure(client: SyncClient.new, store: store, score_provider: -> { {} }, game_version: '1',
                        psdk_version: '3', compatibility_id: 'build-a', save_header: 'DUNCR',
                        remote_restore_enabled: true)
      File.binwrite(path, '{')
      document = download_document('DUNCR remote').merge('version_id' => 'remote-version')
      runtime.stub(:filename_for_slot, destination) do
        assert_raises(DungeonCritters::Online::CloudSaveClient::ContractError) do
          runtime.restore_version(document, slot: 2, account_id: 'player-one')
        end
      end
      assert_equal 'local save', File.binread(destination)
    ensure
      runtime&.reset_configuration
    end
  end

  def test_restore_environment_opt_in_only_allows_the_staging_endpoint
    staging = 'https://dungeon-critters-staging.onrender.com'
    assert DungeonCritters::Online.staging_restore_enabled?(staging, 'true')
    refute DungeonCritters::Online.staging_restore_enabled?(staging, nil)
    _out, error = capture_io do
      refute DungeonCritters::Online.staging_restore_enabled?('https://example.invalid', 'true')
      refute DungeonCritters::Online.staging_restore_enabled?("#{staging}.example.invalid", 'true')
      refute DungeonCritters::Online.staging_restore_enabled?("#{staging}/other", 'true')
      refute DungeonCritters::Online.staging_restore_enabled?('http://dungeon-critters-staging.onrender.com', 'true')
    end
    assert_match(/unavailable/, error)
    assert_raises(ArgumentError) { DungeonCritters::Online.staging_restore_enabled?(staging, 'yes') }
  end

  def test_restore_is_blocked_when_disabled_or_a_sync_worker_is_active
    Dir.mktmpdir do |directory|
      runtime = DungeonCritters::Online::CloudSaveRuntime
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      options = { client: SyncClient.new, store: store, score_provider: -> { {} }, game_version: '1',
                  psdk_version: '3', compatibility_id: 'build-a', save_header: 'DUNCR' }
      document = download_document('DUNCR remote').merge('version_id' => 'remote-version')
      runtime.configure(**options)
      error = assert_raises(DungeonCritters::Online::CloudSaveRestorer::RestoreError) do
        runtime.restore_version(document, slot: 2, account_id: 'player-one')
      end
      assert_match(/disabled/, error.message)
      runtime.configure(**options, remote_restore_enabled: true)
      runtime.instance_variable_set(:@worker, Struct.new(:alive?).new(true))
      error = assert_raises(DungeonCritters::Online::CloudSaveRestorer::RestoreError) do
        runtime.restore_version(document, slot: 2, account_id: 'player-one')
      end
      assert_match(/synchronization/, error.message)
      runtime.reset_configuration
      refute runtime.remote_restore_enabled?
    ensure
      runtime&.reset_configuration
    end
  end

  def test_history_screen_lists_versions_and_downloads_only_the_selected_version
    payload = 'DUNCRsave'.b
    version = {
      'version_id' => 'version-one',
      'parent_version_id' => nil,
      'status' => 'accepted',
      'payload_sha256' => 'a' * 64,
      'payload_size' => payload.bytesize,
      'game_version' => '1',
      'psdk_version' => '3',
      'compatibility_id' => 'build-a',
      'medals' => 2,
      'species_caught' => 3,
      'play_time_seconds' => 4,
      'accepted_at' => '2026-12-01T00:00:00Z'
    }
    downloaded = version.merge('payload_base64' => Base64.strict_encode64(payload))
    client = AsyncClient.new(
      AsyncClient::Response.new(200, JSON.generate('items' => [version], 'next_cursor' => nil)),
      AsyncClient::Response.new(200, JSON.generate(downloaded))
    )
    screen = DungeonCritters::Online::CloudSaveHistoryScreen.new(client, 1)

    assert screen.start_load
    screen.update
    assert_equal 'version-one', screen.selected_version.fetch('version_id')
    assert screen.download_selected
    screen.update

    assert_equal :downloaded, screen.state
    assert_equal 'version-one', screen.downloaded_version.fetch('version_id')
    assert_equal '/v1/saves/1/versions?limit=20', client.requests.first.fetch(:path)
    assert_equal '/v1/saves/1/versions/version-one', client.requests.last.fetch(:path)
  end

  def test_conflict_comparison_finds_local_branch_and_current_head_across_pages_without_downloading
    version = {
      'version_id' => 'head', 'parent_version_id' => nil, 'status' => 'accepted',
      'payload_sha256' => 'a' * 64, 'payload_size' => 8, 'game_version' => '1',
      'psdk_version' => '3', 'compatibility_id' => 'build', 'medals' => 2,
      'species_caught' => 3, 'play_time_seconds' => 4, 'accepted_at' => '2026-12-01T00:00:00Z'
    }
    branch = version.merge('version_id' => 'branch', 'parent_version_id' => 'older',
                           'status' => 'conflict', 'medals' => 1)
    client = AsyncClient.new(
      AsyncClient::Response.new(200, JSON.generate('items' => [{ 'slot' => 1, 'current_version_id' => 'head' }])),
      AsyncClient::Response.new(200, JSON.generate('items' => [version], 'next_cursor' => 'next')),
      AsyncClient::Response.new(200, JSON.generate('items' => [branch], 'next_cursor' => nil))
    )
    screen = DungeonCritters::Online::CloudSaveConflictComparison.new(client, 1, 'branch')
    assert screen.start_load
    3.times { screen.update }
    assert_equal :ready, screen.state
    assert_equal branch, screen.local_version
    assert_equal version, screen.remote_version
    assert_equal ['/v1/saves', '/v1/saves/1/versions?limit=20',
                  '/v1/saves/1/versions?limit=20&before=next'], client.requests.map { |request| request.fetch(:path) }
  end

  def test_conflict_comparison_fails_explicitly_when_branch_is_missing
    client = AsyncClient.new(
      AsyncClient::Response.new(200, JSON.generate('items' => [{ 'slot' => 1, 'current_version_id' => nil }])),
      AsyncClient::Response.new(200, JSON.generate('items' => [], 'next_cursor' => nil))
    )
    screen = DungeonCritters::Online::CloudSaveConflictComparison.new(client, 1, 'missing')
    assert screen.start_load
    2.times { screen.update }
    assert_equal :error, screen.state
    refute_empty screen.error
  end

  def test_conflict_comparison_reports_a_session_failure_without_crashing
    client = Object.new
    client.define_singleton_method(:request_async) { |**| raise IOError, 'offline' }
    screen = DungeonCritters::Online::CloudSaveConflictComparison.new(client, 1, nil)
    refute screen.start_load
    assert_equal :error, screen.state
    assert_equal 'offline', screen.error
  end

  def test_conflict_comparison_handles_legacy_branch_without_remote_identifier
    client = AsyncClient.new(
      AsyncClient::Response.new(200, JSON.generate('items' => [{ 'slot' => 1, 'current_version_id' => nil }]))
    )
    screen = DungeonCritters::Online::CloudSaveConflictComparison.new(client, 1, nil)
    assert screen.start_load
    screen.update
    assert_equal :ready, screen.state
    assert_nil screen.local_version
    assert_nil screen.remote_version
    assert_equal ['/v1/saves'], client.requests.map { |request| request.fetch(:path) }
  end

  def test_conflict_comparison_rejects_a_branch_that_does_not_match_local_snapshot
    version = {
      'version_id' => 'branch', 'parent_version_id' => nil, 'status' => 'conflict',
      'payload_sha256' => 'a' * 64, 'payload_size' => 8, 'game_version' => '1',
      'psdk_version' => '3', 'compatibility_id' => 'build', 'medals' => 2,
      'species_caught' => 3, 'play_time_seconds' => 4, 'accepted_at' => '2026-12-01T00:00:00Z'
    }
    client = AsyncClient.new(
      AsyncClient::Response.new(200, JSON.generate('items' => [{ 'slot' => 1, 'current_version_id' => nil }])),
      AsyncClient::Response.new(200, JSON.generate('items' => [version], 'next_cursor' => nil))
    )
    screen = DungeonCritters::Online::CloudSaveConflictComparison.new(client, 1, 'branch', expected_local: {
      'payload_sha256' => 'b' * 64, 'parent_version_id' => nil,
      'score' => { 'medals' => 2, 'species_caught' => 3, 'play_time_seconds' => 4 },
      'game_version' => '1', 'psdk_version' => '3', 'compatibility_id' => 'build'
    })
    assert screen.start_load
    2.times { screen.update }
    assert_equal :error, screen.state
    assert_match(/does not match/, screen.error)
  end

  def test_resolving_a_stale_comparison_does_not_choose_another_conflict
    Dir.mktmpdir do |directory|
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.enqueue(1, conflict_entry('new conflict'.b).merge('upload_id' => 'new-conflict'))
      configure_runtime(SyncClient.new, store)
      refute DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1, upload_id: 'old-conflict')
      assert_equal 'new-conflict', store.entries.first.last.fetch('upload_id')
      assert store.entries.first.last.fetch('conflict')
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_compared_empty_head_is_preserved_through_restart
    Dir.mktmpdir do |directory|
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.enqueue(1, conflict_entry('conflict'.b))
      assert store.rebase_conflict(1, 'old-conflict-upload', 'resolution', expected_head_known: true, expected_head_id: nil)
      client = SyncClient.new(current_slots: [{ 'slot' => 1, 'current_version_id' => 'new-head' }])
      configure_runtime(client, store)
      assert DungeonCritters::Online::CloudSaveRuntime.update
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_nil client.uploads.pop.fetch(:parent_version_id)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_confirmed_snapshot_with_unknown_base_is_uploaded_asynchronously
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: client,
        store: store,
        score_provider: -> { { medals: 1, species_caught: 2, play_time_seconds: 3 } },
        game_version: '1',
        psdk_version: '3',
        compatibility_id: 'build'
      )
      snapshot = Struct.new(:filename, :data).new('save-2', "\x00save".b)

      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      upload = client.uploads.pop
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)

      assert_equal 2, upload.fetch(:slot)
      assert_nil upload.fetch(:parent_version_id)
      assert_equal snapshot.data, upload.fetch(:snapshot)
      assert_empty store.entries
    ensure
      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
    end
  end

  def test_unverified_session_does_not_consume_or_bind_pending_uploads
    Dir.mktmpdir do |directory|
      transport = DungeonCritters::Online::ControlledTransport.new
      auth = DungeonCritters::Online::GameAuth.new(transport: transport)
      DungeonCritters::Online::GameAuthRuntime.configure(auth)
      client = SyncClient.new
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      transport.enqueue_response(status: 200, headers: {}, body: JSON.generate(
        'access_token' => 'a1', 'refresh_token' => 'r1', 'email_verified' => false
      ))
      assert auth.login(email: 'a', password: 'b').wait(2).success?
      snapshot = Struct.new(:filename, :data).new('save-2', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      refute DungeonCritters::Online::CloudSaveRuntime.retry_pending
      refute DungeonCritters::Online::CloudSaveRuntime.update
      assert_equal 0, client.profile_calls
      assert_nil store.account_for(2)
      assert_equal 0, store.entries.first.last.fetch('attempts')

      transport.enqueue_response(status: 200, headers: {}, body: JSON.generate(
        'access_token' => 'a2', 'refresh_token' => 'r2', 'email_verified' => true
      ))
      assert auth.refresh.wait(2).success?
      assert DungeonCritters::Online::CloudSaveRuntime.sync_pending(force: true)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal snapshot.data, client.uploads.pop.fetch(:snapshot)
      assert_empty store.entries
    ensure
      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      DungeonCritters::Online::GameAuthRuntime.clear_configuration
    end
  end

  def test_conflict_is_paused_until_local_branch_is_explicitly_rebased
    Dir.mktmpdir do |directory|
      client = SyncClient.new(current_slots: [{ 'slot' => 1, 'current_version_id' => 'remote-head' }])
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      payload = "\x00DUNCR\xFFlocal branch".b
      store.enqueue(1, conflict_entry(payload))
      configure_runtime(client, store)

      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      refute DungeonCritters::Online::CloudSaveRuntime.update
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal 0, client.profile_calls

      assert DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      upload = client.uploads.pop

      assert_equal 'remote-head', upload.fetch(:parent_version_id)
      refute_equal 'old-conflict-upload', upload.fetch(:upload_id)
      assert_equal payload, upload.fetch(:snapshot)
      assert_equal :synced, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_empty store.entries
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_resolving_one_local_conflict_preserves_other_conflict_branches
    Dir.mktmpdir do |directory|
      client = SyncClient.new(current_slots: [{ 'slot' => 1, 'current_version_id' => 'remote-head' }])
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      first_branch = conflict_entry('first local branch'.b)
      second_branch = conflict_entry('second local branch'.b).merge('upload_id' => 'second-conflict-upload')
      store.enqueue(1, first_branch)
      store.enqueue(1, second_branch)
      configure_runtime(client, store)

      assert DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)

      assert_equal 'second local branch'.b, client.uploads.pop.fetch(:snapshot)
      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      remaining_entries = store.entries.select { |entry_slot, _entry| entry_slot == 1 }.map(&:last)
      assert_equal ['old-conflict-upload'], remaining_entries.map { |entry| entry.fetch('upload_id') }
      assert remaining_entries.first.fetch('conflict')
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_a_rebased_branch_that_conflicts_again_remains_queued_for_explicit_resolution
    Dir.mktmpdir do |directory|
      client = SyncClient.new(
        current_slots: [{ 'slot' => 1, 'current_version_id' => 'remote-head' }],
        upload_status: 'conflict'
      )
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.enqueue(1, conflict_entry('local branch'.b))
      configure_runtime(client, store)

      assert DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)

      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert store.entries.first.last.fetch('conflict')
      refute_equal 'old-conflict-upload', store.entries.first.last.fetch('upload_id')
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_conflicted_slot_pauses_new_snapshots_but_other_slots_continue
    Dir.mktmpdir do |directory|
      client = SyncClient.new(current_slots: [{ 'slot' => 1, 'current_version_id' => 'remote-head' }])
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.enqueue(1, conflict_entry('conflicted'.b))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data)

      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'newer'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_equal 0, client.uploads.size
      assert_equal 2, store.entries.count { |slot, _| slot == 1 }

      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-2', 'other'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal 2, client.uploads.pop.fetch(:slot)
      assert_equal 0, client.uploads.size
      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)

      assert DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      uploads = []
      uploads << client.uploads.pop until client.uploads.empty?
      assert_equal ['conflicted'.b, 'newer'.b], uploads.map { |upload| upload.fetch(:snapshot) }
      assert_empty store.entries
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_new_conflict_during_batch_pauses_later_entries_in_that_slot
    Dir.mktmpdir do |directory|
      client = SyncClient.new(upload_status: 'conflict')
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      first = conflict_entry('first'.b).merge('conflict' => false, 'in_flight' => true)
      second = conflict_entry('second'.b).merge('upload_id' => 'next', 'conflict' => false)
      store.enqueue(1, first)
      store.enqueue(1, second)
      configure_runtime(client, store)

      assert DungeonCritters::Online::CloudSaveRuntime.update
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal 1, client.uploads.size
      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_equal 2, store.entries.length
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_failed_resolution_blocks_later_saves_even_after_restart
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      def client.upload(**)
        raise DungeonCritters::Online::CloudSaveClient::TransportError, 'offline'
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.enqueue(1, conflict_entry('conflicted'.b))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'newer'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)

      pending = store.entries.map(&:last)
      assert_equal 2, pending.size
      assert pending.first.fetch('resolving_conflict')
      assert_equal 0, pending.last.fetch('attempts')

      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      replacement = SyncClient.new
      configure_runtime(replacement, store)
      assert DungeonCritters::Online::CloudSaveRuntime.update
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      uploads = []
      uploads << replacement.uploads.pop until replacement.uploads.empty?
      assert_equal ['conflicted'.b, 'newer'.b], uploads.map { |upload| upload.fetch(:snapshot) }
      assert_empty store.entries
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_pending_save_syncs_after_prolonged_network_outage
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      attempts = 0
      client.define_singleton_method(:profile) do
        attempts += 1
        raise DungeonCritters::Online::CloudSaveClient::TransportError, 'offline' if attempts <= 4

        super()
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      now = 0
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: client, store: store,
        score_provider: -> { { medals: 1, species_caught: 2, play_time_seconds: 3 } },
        game_version: '1', psdk_version: '3', compatibility_id: 'build', clock: -> { now }
      )
      snapshot = Struct.new(:filename, :data).new('save-1', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      4.times do
        now += 30
        assert DungeonCritters::Online::CloudSaveRuntime.update
        assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      end
      assert_equal 5, attempts
      assert_equal 'save'.b, client.uploads.pop.fetch(:snapshot)
      assert_empty store.entries
      assert_equal :synced, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_pending_save_retries_unauthorized_upload_after_session_recovers
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      attempts = []
      client.define_singleton_method(:upload) do |**attributes|
        attempts << attributes
        raise DungeonCritters::Online::CloudSaveClient::ApiError.new(401) if attempts.size == 1

        super(**attributes)
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      now = 0
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: client, store: store,
        score_provider: -> { { medals: 1, species_caught: 2, play_time_seconds: 3 } },
        game_version: '1', psdk_version: '3', compatibility_id: 'build', clock: -> { now }
      )
      snapshot = Struct.new(:filename, :data).new('save-1', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      refute store.entries.first.last.fetch('exhausted')
      now += 30
      assert DungeonCritters::Online::CloudSaveRuntime.update
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal attempts.first.fetch(:upload_id), attempts.last.fetch(:upload_id)
      assert_nil attempts.first.fetch(:parent_version_id)
      assert_nil attempts.last.fetch(:parent_version_id)
      assert_equal 'save'.b, client.uploads.pop.fetch(:snapshot)
      assert_empty store.entries
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_enqueue_does_not_replace_a_resolution_waiting_to_upload
    Dir.mktmpdir do |directory|
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.enqueue(1, conflict_entry('conflicted'.b))
      assert store.rebase_conflict(1, 'old-conflict-upload', 'resolution-id')
      store.enqueue(1, conflict_entry('newer'.b).merge('upload_id' => 'newer', 'conflict' => false))

      assert_equal %w[resolution-id newer], store.entries.map { |_slot, entry| entry.fetch('upload_id') }
    end
  end

  def test_replaced_unsent_snapshot_is_not_uploaded_after_profile_request
    resume = nil
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      started = Queue.new
      resume = Queue.new
      client.define_singleton_method(:profile) do
        started << true
        resume.pop
        super()
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'old'.b))
      Timeout.timeout(3) { started.pop }
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'new'.b))
      resume << true
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)

      assert_equal 0, client.uploads.size
      assert_equal 'new'.b, Base64.strict_decode64(store.entries.fetch(0).last.fetch('payload_base64'))
    end
  ensure
    resume << true if resume
    DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_enqueue_during_worker_completion_remains_scheduled
    release = Queue.new
    paused = Queue.new
    writer = nil
    now = 0
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      store.define_singleton_method(:entries) do
        result = super()
        if Thread.current != Thread.main && result.empty? && !@paused_once
          @paused_once = true
          paused << true
          release.pop
        end
        result
      end
      DungeonCritters::Online::CloudSaveRuntime.configure(
        client: client, store: store,
        score_provider: -> { { medals: 1, species_caught: 2, play_time_seconds: 3 } },
        game_version: '1', psdk_version: '3', compatibility_id: 'build', clock: -> { now }
      )
      snapshot = Struct.new(:filename, :data)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'first'.b))
      Timeout.timeout(3) { paused.pop }
      writer = Thread.new do
        DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'second'.b))
      end
      writer.join(0.25)
      release << true
      assert writer.join(3), 'enqueue did not finish'
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 3)
      unless store.entries.empty?
        now = 31
        assert DungeonCritters::Online::CloudSaveRuntime.update, 'queued snapshot was not scheduled'
        assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 3)
      end
      assert_empty store.entries
      uploads = []
      uploads << client.uploads.pop until client.uploads.empty?
      assert_equal ['first'.b, 'second'.b], uploads.map { |upload| upload.fetch(:snapshot) }
    end
  ensure
    release << true
    writer&.join(3)
    DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 3)
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_normal_upload_uses_last_local_base_instead_of_latest_remote_head
    Dir.mktmpdir do |directory|
      client = SyncClient.new(current_slots: [{ 'slot' => 1, 'current_version_id' => 'new-remote-head' }])
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'local bytes'.b)

      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      upload = client.uploads.pop
      assert_nil upload.fetch(:parent_version_id), 'unknown local ancestry must not silently adopt the remote head'
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_accepted_local_base_survives_restart_and_is_used_for_next_snapshot
    Dir.mktmpdir do |directory|
      client = SyncClient.new(current_slots: [])
      def client.upload(**attributes)
        @uploads << attributes
        { 'status' => 'accepted', 'version_id' => 'accepted-local-version' }
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'first'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      client.uploads.pop

      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      client.instance_variable_set(:@current_slots, [{ 'slot' => 1, 'current_version_id' => 'different-remote-version' }])
      configure_runtime(client, store)
      assert DungeonCritters::Online::CloudSaveRuntime.select_loaded_snapshot('save-1', 'first'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal 'accepted-local-version', client.uploads.pop.fetch(:parent_version_id)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_late_acknowledgement_does_not_change_the_selected_save_base
    Dir.mktmpdir do |directory|
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      old_hash = Digest::SHA256.hexdigest('old save')
      store.enqueue(1, { 'upload_id' => 'old', 'payload_sha256' => old_hash })
      assert store.begin_upload(1, 'old')
      assert store.acknowledge(1, 'old', 'version-old')
      store.enqueue(1, { 'upload_id' => 'in-flight', 'payload_sha256' => Digest::SHA256.hexdigest('new save') })
      assert_equal 'version-old', store.begin_upload(1, 'in-flight').fetch('parent_version_id')

      store.select_loaded_snapshot(1, old_hash)
      assert store.acknowledge(1, 'in-flight', 'version-new')
      store.enqueue(1, { 'upload_id' => 'after-load', 'payload_sha256' => Digest::SHA256.hexdigest('fork') })
      assert_equal 'version-old', store.begin_upload(1, 'after-load').fetch('parent_version_id')
    end
  end

  def test_legacy_base_is_not_used_without_a_matching_payload_hash
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'pending.json')
      File.binwrite(path, JSON.generate('version' => 1, 'slots' => {}, 'bindings' => {}, 'bases' => { '1' => 'legacy' }))
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: path)
      store.enqueue(1, { 'upload_id' => 'new', 'payload_sha256' => Digest::SHA256.hexdigest('snapshot') })
      assert_nil store.begin_upload(1, 'new').fetch('parent_version_id')
    end
  end

  def test_new_game_does_not_inherit_an_existing_remote_base
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'old'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      client.uploads.pop
      assert DungeonCritters::Online::CloudSaveRuntime.select_new_game('save-1')
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'new game'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_nil client.uploads.pop.fetch(:parent_version_id)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_saving_to_another_slot_does_not_inherit_its_previous_base
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-2', 'other'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      client.uploads.pop
      assert DungeonCritters::Online::CloudSaveRuntime.select_loaded_snapshot('save-1', 'current'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-2', 'copied'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_nil client.uploads.pop.fetch(:parent_version_id)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_unconfirmed_upload_blocks_later_snapshot_until_its_retry_succeeds
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      calls = 0
      client.define_singleton_method(:upload) do |**attributes|
        @uploads << attributes
        calls += 1
        raise DungeonCritters::Online::CloudSaveClient::TransportError, 'lost response' if calls <= 2

        { 'status' => 'accepted', 'version_id' => "version-#{calls}" }
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'first'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'second'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)

      uploads = []
      uploads << client.uploads.pop until client.uploads.empty?
      assert_equal ['first'.b, 'first'.b], uploads.map { |upload| upload.fetch(:snapshot) }
      assert_equal uploads[0].fetch(:upload_id), uploads[1].fetch(:upload_id)
      assert DungeonCritters::Online::CloudSaveRuntime.retry_pending
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal 2, client.uploads.size, "status: #{DungeonCritters::Online::CloudSaveRuntime.status}"
      assert_equal 'first'.b, client.uploads.pop.fetch(:snapshot)
      second = client.uploads.pop
      assert_equal 'second'.b, second.fetch(:snapshot)
      assert_equal 'version-3', second.fetch(:parent_version_id)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_two_local_stores_preserve_divergent_versions_through_real_api
    Dir.mktmpdir do |directory|
      repository = DungeonCritters::OpaqueSaves::InMemoryRepository.new
      repository.add_token('synthetic-token', user_id: 'player-one')
      app = DungeonCritters::OpaqueSaves::App.new(
        repository: repository,
        compatible_build: { 'game_version' => '1', 'psdk_version' => '3', 'compatibility_id' => 'build' }
      )
      transport = Object.new
      transport.define_singleton_method(:request) do |method:, path:, headers:, body: nil|
        uri = URI.parse(path)
        status, _headers, response = app.call(
          'REQUEST_METHOD' => method.to_s.upcase,
          'PATH_INFO' => uri.path,
          'QUERY_STRING' => uri.query.to_s,
          'HTTP_AUTHORIZATION' => headers.fetch('Authorization'),
          'CONTENT_LENGTH' => body.to_s.bytesize.to_s,
          'rack.input' => StringIO.new(body.to_s)
        )
        Response.new(status, response.join)
      end
      client = DungeonCritters::Online::CloudSaveClient.new(
        transport: transport,
        authorization_headers: -> { { 'Authorization' => 'Bearer synthetic-token' } }
      )
      first_store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'first.json'))
      second_store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'second.json'))
      snapshot = Struct.new(:filename, :data)

      configure_runtime(client, first_store)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'first device'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      first_head = repository.list_slots('player-one').first.fetch('current_version_id')
      assert_equal first_head, first_store.base_version_for(1)

      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      configure_runtime(client, second_store)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'second device'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_equal first_head, repository.list_slots('player-one').first.fetch('current_version_id')
      assert DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      second_head = repository.list_slots('player-one').first.fetch('current_version_id')
      refute_equal first_head, second_head

      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      configure_runtime(client, first_store)
      assert DungeonCritters::Online::CloudSaveRuntime.select_loaded_snapshot('save-1', 'first device'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'first device later'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_equal second_head, repository.list_slots('player-one').first.fetch('current_version_id')
      versions = repository.list_versions('player-one', 1, limit: 20, offset: 0)
      assert_equal 2, versions.count { |version| version['status'] == 'conflict' }
      local_branch = versions.find { |version| version['payload_sha256'] == Digest::SHA256.hexdigest('first device later') }
      assert_equal first_head, local_branch.fetch('parent_version_id')
      pending = first_store.entries.first.last
      assert_equal local_branch.fetch('version_id'), pending.fetch('conflict_version_id')
      assert_equal second_head, pending.fetch('conflict_current_version_id')
      local = DungeonCritters::Online::CloudSaveRuntime.conflict_details(1)
      comparison = DungeonCritters::Online::CloudSaveConflictComparison.new(
        client, 1, local.fetch('conflict_version_id'), expected_local: local
      )
      assert comparison.start_load
      Timeout.timeout(3) do
        while comparison.state == :loading
          comparison.update
          Thread.pass
        end
      end
      assert_equal :ready, comparison.state, comparison.error
      assert_equal local_branch.fetch('version_id'), comparison.local_version.fetch('version_id')
      assert_equal second_head, comparison.remote_version.fetch('version_id')

      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      configure_runtime(client, second_store)
      assert DungeonCritters::Online::CloudSaveRuntime.select_loaded_snapshot('save-1', 'second device'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'second device newer'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      third_head = repository.list_slots('player-one').first.fetch('current_version_id')
      refute_equal second_head, third_head

      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      configure_runtime(client, first_store)
      assert DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(
        1, upload_id: pending.fetch('upload_id'), expected_head_known: true, expected_head_id: second_head
      )
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :conflict, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_equal third_head, repository.list_slots('player-one').first.fetch('current_version_id')
      assert_equal second_head, first_store.entries.first.last.fetch('parent_version_id')
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_idempotency_rejection_is_an_error_not_a_resolvable_branch
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      def client.upload(**)
        raise DungeonCritters::Online::CloudSaveClient::ApiError.new(409, code: 'idempotency_key_reused')
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      refute store.entries.first.last.fetch('conflict')
      refute DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_incompatible_build_stays_queued_with_actionable_error_after_restart
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      def client.upload(**attributes)
        @uploads << attributes
        raise DungeonCritters::Online::CloudSaveClient::ApiError.new(422, code: 'incompatible_build')
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_match(/incompatible/i, DungeonCritters::Online::CloudSaveRuntime.status)
      refute DungeonCritters::Online::CloudSaveRuntime.update
      assert_equal 1, client.uploads.size
      assert_equal 'save'.b, Base64.strict_decode64(store.entries.first.last.fetch('payload_base64'))

      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
      configure_runtime(client, store)
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_match(/incompatible/i, DungeonCritters::Online::CloudSaveRuntime.status)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_missing_server_build_configuration_is_not_retried_automatically
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      def client.upload(**attributes)
        @uploads << attributes
        raise DungeonCritters::Online::CloudSaveClient::ApiError.new(503, code: 'compatibility_unconfigured')
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_match(/servidor/i, DungeonCritters::Online::CloudSaveRuntime.status)
      refute DungeonCritters::Online::CloudSaveRuntime.update
      assert_equal 1, client.uploads.size
      def client.upload(**attributes)
        @uploads << attributes
        { 'status' => 'accepted', 'version_id' => 'new-version' }
      end
      newer = Struct.new(:filename, :data).new('save-1', 'newer'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(newer)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal 2, client.uploads.size
      assert_equal ['save'.b, 'newer'.b], 2.times.map { client.uploads.pop.fetch(:snapshot) }
      assert_empty store.entries
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_new_save_can_replace_a_definitively_rejected_old_build
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      first = true
      client.define_singleton_method(:upload) do |**attributes|
        @uploads << attributes
        if first
          first = false
          raise DungeonCritters::Online::CloudSaveClient::ApiError.new(422, code: 'incompatible_build')
        end
        { 'status' => 'accepted', 'version_id' => 'new-version' }
      end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'old'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot.new('save-1', 'new'.b))
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal 2, client.uploads.size
      assert_equal ['old'.b, 'new'.b], 2.times.map { client.uploads.pop.fetch(:snapshot) }
      assert_empty store.entries
      assert_equal :synced, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_invalid_upload_acknowledgement_preserves_pending_snapshot
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      def client.upload(**); { 'status' => 'accepted' }; end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      assert_nil store.base_version_for(1)
      assert_equal 'save'.b, Base64.strict_decode64(store.entries.first.last.fetch('payload_base64'))
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_unrecognized_upload_response_is_an_error_not_a_conflict
    Dir.mktmpdir do |directory|
      client = SyncClient.new
      def client.upload(**); {}; end
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      configure_runtime(client, store)
      snapshot = Struct.new(:filename, :data).new('save-1', 'save'.b)
      assert DungeonCritters::Online::CloudSaveRuntime.enqueue_confirmed_snapshot(snapshot)
      assert DungeonCritters::Online::CloudSaveRuntime.wait_for_idle(timeout: 2)
      assert_equal :error, DungeonCritters::Online::CloudSaveRuntime.slot_status(1)
      refute store.entries.first.last.fetch('conflict')
      refute DungeonCritters::Online::CloudSaveRuntime.resolve_local_conflict(1)
      assert_equal 'save'.b, Base64.strict_decode64(store.entries.first.last.fetch('payload_base64'))
    end
  ensure
    DungeonCritters::Online::CloudSaveRuntime.reset_configuration
  end

  def test_non_json_server_error_remains_a_retryable_api_error
    client = build_client(Transport.new(Response.new(502, '<html>gateway unavailable</html>')))
    error = assert_raises(DungeonCritters::Online::CloudSaveClient::ApiError) { client.profile }
    assert_equal 502, error.status
    refute error.conflict?
  end

  def test_conflict_response_rejects_invalid_current_version
    body = JSON.generate('status' => 'conflict', 'version_id' => 'branch', 'current_version_id' => [])
    client = build_client(Transport.new(Response.new(409, body)))
    assert_raises(DungeonCritters::Online::CloudSaveClient::ContractError) { client.profile }
  end

  private

  def configure_runtime(client, store)
    DungeonCritters::Online::CloudSaveRuntime.configure(
      client: client,
      store: store,
      score_provider: -> { { medals: 1, species_caught: 2, play_time_seconds: 3 } },
      game_version: '1',
      psdk_version: '3',
      compatibility_id: 'build'
    )
  end

  def conflict_entry(payload)
    {
      'upload_id' => 'old-conflict-upload',
      'parent_version_id' => 'stale-parent',
      'account_id' => 'player-one',
      'in_flight' => false,
      'attempts' => 1,
      'exhausted' => false,
      'conflict' => true,
      'payload_base64' => Base64.strict_encode64(payload),
      'payload_sha256' => Digest::SHA256.hexdigest(payload),
      'score' => { 'medals' => 1, 'species_caught' => 2, 'play_time_seconds' => 3 },
      'game_version' => '1',
      'psdk_version' => '3',
      'compatibility_id' => 'build'
    }
  end

  def build_client(transport)
    DungeonCritters::Online::CloudSaveClient.new(
      transport: transport,
      authorization_headers: -> { { 'Authorization' => 'Bearer test-token' } }
    )
  end

  def download_document(payload)
    {
      'compatibility_id' => 'build-a',
      'payload_base64' => Base64.strict_encode64(payload),
      'payload_sha256' => Digest::SHA256.hexdigest(payload),
      'payload_size' => payload.bytesize
    }
  end
end
