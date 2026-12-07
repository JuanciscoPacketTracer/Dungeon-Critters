# frozen_string_literal: true

require_relative '../test_helper'
require_relative '../../tools/inspect_persistent_state'
require 'fileutils'
require 'tmpdir'

class SaveStateInspectorTest < Minitest::Test
  Inspector = DungeonCritters::Persistence::SaveStateInspector::Inspector

  def test_reports_only_categories_for_allowlisted_persistent_fields
    state_class = Class.new do
      def initialize
        @user_data = { private_value: 'never print this' }
        @self_variables = {}
        @nuzlocke_state = nil
        @berries = false
      end
    end
    Object.const_set(:SyntheticSaveState, state_class)

    begin
      payload = Marshal.dump(SyntheticSaveState.new)
      Object.send(:remove_const, :SyntheticSaveState)
      report = Inspector.new(header: 'DUNCR', save_key: 0).inspect_bytes("DUNCR#{payload}")

      assert_equal ['nonempty-hash(entries=1; values=nonempty-string=1)'], report.fetch('user-data')
      assert_equal ['empty-hash'], report.fetch('self-variables')
      assert_equal ['nil'], report.fetch('nuzlocke-state')
      assert_equal ['false'], report.fetch('berry-state')
      refute_includes report.inspect, 'private_value'
      refute_includes report.inspect, 'never print this'
    ensure
      Object.send(:remove_const, :SyntheticSaveState) if Object.const_defined?(:SyntheticSaveState, false)
    end
  end

  def test_untrusted_class_load_hooks_are_not_invoked
    unsafe_namespace = Module.new
    unsafe_class = Class.new do
      def _dump(_depth)
        'synthetic'
      end

      def self._load(_payload)
        raise 'class load hook must not execute'
      end
    end
    unsafe_namespace.const_set(:Payload, unsafe_class)
    Object.const_set(:SyntheticUnsafeSave, unsafe_namespace)
    payload = Marshal.dump(unsafe_class.new)
    Object.send(:remove_const, :SyntheticUnsafeSave)

    loaded = Inspector.new(header: 'DUNCR', save_key: 0).inspect_bytes("DUNCR#{payload}")

    assert_equal ['absent'], loaded.fetch('user-data')
  ensure
    Object.send(:remove_const, :SyntheticUnsafeSave) if Object.const_defined?(:SyntheticUnsafeSave, false)
  end

  def test_resolves_unknown_string_subclasses_without_loading_game_classes
    namespace = Module.new
    string_class = Class.new(String)
    namespace.const_set(:Text, string_class)
    Object.const_set(:SyntheticUserString, namespace)
    payload = Marshal.dump(string_class.new('synthetic private value'))
    Object.send(:remove_const, :SyntheticUserString)

    report = Inspector.new(header: 'DUNCR', save_key: 0).inspect_bytes("DUNCR#{payload}")

    assert_equal ['absent'], report.fetch('user-data')
    refute_includes report.inspect, 'synthetic private value'
  ensure
    Object.send(:remove_const, :SyntheticUserString) if Object.const_defined?(:SyntheticUserString, false)
  end

  def test_reports_nested_shapes_without_keys_or_values
    state_class = Class.new do
      def initialize
        @berries = { private_map: { private_event: [42, 0, 'private value'] } }
      end
    end
    Object.const_set(:SyntheticNestedSave, state_class)
    payload = Marshal.dump(SyntheticNestedSave.new)
    Object.send(:remove_const, :SyntheticNestedSave)

    report = Inspector.new(header: 'DUNCR', save_key: 0).inspect_bytes("DUNCR#{payload}")

    assert_equal [
      'nonempty-hash(entries=1; values=nonempty-hash(entries=1; values=nonempty-array(entries=3; values=nonempty-string=1,nonzero=1,zero=1)=1)=1)'
    ], report.fetch('berry-state')
    refute_includes report.inspect, 'private_map'
    refute_includes report.inspect, 'private_event'
    refute_includes report.inspect, 'private value'
    refute_includes report.inspect, '42'
  ensure
    Object.send(:remove_const, :SyntheticNestedSave) if Object.const_defined?(:SyntheticNestedSave, false)
  end

  def test_classifies_unsupported_structs_without_reporting_class_names
    namespace = Module.new
    struct_class = Struct.new(:user_data)
    namespace.const_set(:State, struct_class)
    Object.const_set(:SyntheticStructSave, namespace)
    payload = Marshal.dump(struct_class.new({ private_value: 'never print this' }))
    Object.send(:remove_const, :SyntheticStructSave)

    error = assert_raises(DungeonCritters::Persistence::SaveStateInspector::Error) do
      Inspector.new(header: 'DUNCR', save_key: 0).inspect_bytes("DUNCR#{payload}")
    end

    assert_equal 'unsupported-struct', error.category
    refute_includes error.message, 'SyntheticStructSave'
  ensure
    Object.send(:remove_const, :SyntheticStructSave) if Object.const_defined?(:SyntheticStructSave, false)
  end

  def test_command_reports_only_aggregated_categories
    Dir.mktmpdir do |root|
      config_directory = File.join(root, 'Data', 'configs')
      save_directory = File.join(root, 'Saves')
      FileUtils.mkdir_p(config_directory)
      FileUtils.mkdir_p(save_directory)
      File.write(File.join(config_directory, 'save_config.json'), JSON.generate(
        'saveHeader' => 'DUNCR', 'saveKey' => 0
      ))
      state_class = Class.new do
        def initialize
          @user_data = { private_value: 'never print this' }
        end
      end
      Object.const_set(:SyntheticSaveState, state_class)
      save_bytes = "DUNCR#{Marshal.dump(SyntheticSaveState.new)}"
      Object.send(:remove_const, :SyntheticSaveState)
      File.binwrite(File.join(save_directory, 'Critter_Party-1'), save_bytes)
      File.binwrite(File.join(save_directory, 'Critter_Party-2'), 'DUNCRjunk')

      output, errors = capture_io do
        assert_equal 1, DungeonCritters::Persistence::SaveStateInspector.run(root)
      end

      assert_match(/primary_saves: 2; inspected: 1; unavailable: 1/, output)
      assert_match(/unavailable_categories: marshal-header-mismatch=1/, output)
      assert_match(/user-data: nonempty-hash\(entries=1; values=nonempty-string=1\)=1/, output)
      refute_includes output, 'never print this'
      assert_empty errors
    ensure
      Object.send(:remove_const, :SyntheticSaveState) if Object.const_defined?(:SyntheticSaveState, false)
    end
  end

  def test_rejects_wrong_header_and_nonzero_save_key
    inspector = Inspector.new(header: 'DUNCR', save_key: 0)

    assert_raises(DungeonCritters::Persistence::SaveStateInspector::Error) do
      inspector.inspect_bytes('OTHERpayload')
    end
    assert_raises(DungeonCritters::Persistence::SaveStateInspector::Error) do
      Inspector.new(header: 'DUNCR', save_key: 1)
    end
  end
end
