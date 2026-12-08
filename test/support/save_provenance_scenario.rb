# frozen_string_literal: true

require_relative '../test_helper'
require 'stringio'

module Configs
  def self.save_config
    Struct.new(:save_header) do
      def single_save? = false
      def unlimited_saves? = false
      def maximum_save_count = 8
    end.new('DUNCR')
  end
end

module GamePlay
  class Load
    def initialize(saves, index)
      @all_saves = saves
      @index = index
    end

    def load_game
      @all_saves[@index]
    end

    def create_new_game
      :new_game
    end
  end

  class Save < Load
    class << self
      attr_accessor :save_index, :root_path
    end
    self.save_index = 1

    def self.save_filename
      filename = "save-#{save_index}"
      root_path ? File.join(root_path, filename) : filename
    end

    def self.encrypt(data)
      data
    end
    private_class_method :encrypt

    def self.load(filename = nil, no_load_parameter: false)
      filename ||= save_filename
      return nil unless File.exist?(filename)

      Marshal.load(File.binread(filename).byteslice(5..))
    end
  end
end

require_relative '../../scripts/00001 Online/00000 AuthClient'
require_relative '../../scripts/00001 Online/00002 CloudSaveClient'
require_relative '../../server/opaque_save_api'

class SaveProvenanceScenario < Minitest::Test
  Response = Struct.new(:status, :body)
  Snapshot = Struct.new(:filename, :data)

  class MutatingState
    def initialize = @value = 'saved state'
    def marshal_dump = @value
    def marshal_load(value) = @value = "#{value} after load"
  end

  def test_loading_a_saved_state_uses_original_bytes_for_its_cloud_parent
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
        runtime = DungeonCritters::Online::CloudSaveRuntime
        runtime.configure(client: Object.new, store: store, score_provider: -> { {} }, game_version: '1',
                          psdk_version: '3', compatibility_id: 'build')
        payload = 'DUNCR' + Marshal.dump(MutatingState.new)
        File.binwrite('save-1', payload)
        store.record_restoration(1, 'account', 'version-a', Digest::SHA256.hexdigest(payload)) { true }
        state = GamePlay::Save.load('save-1', no_load_parameter: true)
        refute_equal payload, 'DUNCR' + Marshal.dump(state)
        File.binwrite('save-1', 'DUNCR another file')
        GC.start
        GamePlay::Load.new([state], 0).send(:load_game)
        store.enqueue(1, 'upload_id' => 'after-restart')
        assert_equal 'version-a', store.begin_upload(1, 'after-restart').fetch('parent_version_id')
      ensure
        runtime&.reset_configuration
      end
    end
  end

  def test_a_save_changed_during_loading_does_not_inherit_the_previous_cloud_parent
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
        runtime = DungeonCritters::Online::CloudSaveRuntime
        runtime.configure(client: Object.new, store: store, score_provider: -> { {} }, game_version: '1',
                          psdk_version: '3', compatibility_id: 'build')
        payload = 'DUNCR' + Marshal.dump('original')
        File.binwrite('save-1', payload)
        store.record_restoration(1, 'account', 'version-a', Digest::SHA256.hexdigest(payload)) { true }
        binread = File.method(:binread)
        state = File.stub(:binread, lambda { |path|
          bytes = binread.call(path)
          File.binwrite(path, 'DUNCR changed during load')
          bytes
        }) { GamePlay::Save.load('save-1', no_load_parameter: true) }
        GamePlay::Load.new([state], 0).send(:load_game)
        store.enqueue(1, 'upload_id' => 'after-race')
        assert_nil store.begin_upload(1, 'after-race').fetch('parent_version_id')
      ensure
        runtime&.reset_configuration
      end
    end
  end

  def test_slot_filename_restores_the_original_save_index
    runtime = DungeonCritters::Online::CloudSaveRuntime
    GamePlay::Save.save_index = 4
    assert_equal 'save-2', runtime.filename_for_slot(2)
    assert_equal 4, GamePlay::Save.save_index
    assert_raises(DungeonCritters::Online::CloudSaveRestorer::RestoreError) { runtime.filename_for_slot(9) }
    assert_equal 4, GamePlay::Save.save_index
  ensure
    GamePlay::Save.save_index = 1
  end

  def test_loading_an_older_selected_save_does_not_advance_the_remote_head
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
        status, _, response = app.call(
          'REQUEST_METHOD' => method.to_s.upcase, 'PATH_INFO' => uri.path, 'QUERY_STRING' => uri.query.to_s,
          'HTTP_AUTHORIZATION' => headers.fetch('Authorization'), 'CONTENT_LENGTH' => body.to_s.bytesize.to_s,
          'rack.input' => StringIO.new(body.to_s)
        )
        Response.new(status, response.join)
      end
      client = DungeonCritters::Online::CloudSaveClient.new(
        transport: transport, authorization_headers: -> { { 'Authorization' => 'Bearer synthetic-token' } }
      )
      store = DungeonCritters::Online::PendingSnapshotStore.new(path: File.join(directory, 'pending.json'))
      runtime = DungeonCritters::Online::CloudSaveRuntime
      runtime.configure(
        client: client, store: store, score_provider: -> { { medals: 1, species_caught: 2, play_time_seconds: 3 } },
        game_version: '1', psdk_version: '3', compatibility_id: 'build'
      )
      GamePlay::Save.root_path = directory
      old = { 'progress' => 'old' }
      newer = { 'progress' => 'newer' }
      select_saved_state([old], 0)
      upload(runtime, old)
      upload(runtime, newer)
      select_saved_state([old, newer], 1)
      previous_head = repository.list_slots('player-one').first.fetch('current_version_id')
      upload(runtime, { 'progress' => 'newer again' })
      remote_head = repository.list_slots('player-one').first.fetch('current_version_id')
      refute_equal previous_head, remote_head

      select_saved_state([newer, old], 1)
      upload(runtime, { 'progress' => 'from old' })

      assert_equal remote_head, repository.list_slots('player-one').first.fetch('current_version_id')
      assert_equal :conflict, runtime.slot_status(1)
    ensure
      GamePlay::Save.root_path = nil
      runtime&.reset_configuration
    end
  end

  private

  def select_saved_state(states, index)
    filename = GamePlay::Save.save_filename
    File.binwrite(filename, Configs.save_config.save_header + Marshal.dump(states[index]))
    states = states.dup
    states[index] = GamePlay::Save.load(filename, no_load_parameter: true)
    GamePlay::Load.new(states, index).send(:load_game)
  end

  def upload(runtime, state)
    bytes = Configs.save_config.save_header + Marshal.dump(state)
    assert runtime.enqueue_confirmed_snapshot(Snapshot.new('save-1', bytes))
    assert runtime.wait_for_idle(timeout: 3)
  end
end
