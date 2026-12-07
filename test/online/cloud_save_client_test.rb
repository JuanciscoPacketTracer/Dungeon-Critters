# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../../scripts/00001 Online/00000 AuthClient'
require_relative '../../scripts/00001 Online/00002 CloudSaveClient'

class CloudSaveClientTest < Minitest::Test
  Response = Struct.new(:status, :body)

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
      { 'status' => @upload_status }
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

  def test_confirmed_snapshot_is_uploaded_asynchronously_with_current_parent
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
      assert_equal 'existing-version', upload.fetch(:parent_version_id)
      assert_equal snapshot.data, upload.fetch(:snapshot)
      assert_empty store.entries
    ensure
      DungeonCritters::Online::CloudSaveRuntime.reset_configuration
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
