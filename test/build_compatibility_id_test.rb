# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require_relative '../tools/build_compatibility_id'

class BuildCompatibilityIdTest < Minitest::Test
  def test_same_package_has_same_id_in_different_directories
    Dir.mktmpdir do |root|
      first = File.join(root, 'first')
      second = File.join(root, 'second')
      create_package(first)
      FileUtils.cp_r(first, second)
      File.utime(Time.at(1), Time.at(1), File.join(second, 'Game.rb'))

      id = DungeonCritters::BuildCompatibility.calculate(first)
      assert_match(/\Asha256-[0-9a-f]{64}\z/, id)
      assert_equal id, DungeonCritters::BuildCompatibility.calculate(second)

      File.binwrite(File.join(second, 'Data', 'Studio', 'psdk.dat'), 'changed')
      refute_equal id, DungeonCritters::BuildCompatibility.calculate(second)
    end
  end

  def test_changed_engine_and_plugin_alter_package_id
    Dir.mktmpdir do |root|
      create_package(root)
      id = DungeonCritters::BuildCompatibility.calculate(root)
      engine = File.join(root, 'pokemonsdk', 'scripts', 'ScriptLoad.rb')
      File.binwrite(engine, 'changed engine')
      changed_engine = DungeonCritters::BuildCompatibility.calculate(root)
      refute_equal id, changed_engine
      File.binwrite(File.join(root, 'scripts', 'plugins.dat'), 'changed plugin')
      refute_equal changed_engine, DungeonCritters::BuildCompatibility.calculate(root)
    end
  end

  def test_rejects_mutable_user_data_instead_of_hashing_it
    Dir.mktmpdir do |root|
      create_package(root)
      FileUtils.mkdir_p(File.join(root, 'Saves'))
      File.binwrite(File.join(root, 'Saves', 'synthetic-save'), 'synthetic')
      error = assert_raises(ArgumentError) { DungeonCritters::BuildCompatibility.calculate(root) }
      assert_match(/private or mutable path/, error.message)
    end
  end

  def test_accepts_compiled_psdk_release_with_empty_saves
    Dir.mktmpdir do |root|
      create_compiled_package(root)
      FileUtils.mkdir_p(File.join(root, 'Saves'))

      id = DungeonCritters::BuildCompatibility.calculate(root)
      assert_match(/\Asha256-[0-9a-f]{64}\z/, id)
      File.binwrite(File.join(root, 'Data', 'Scripts.dat'), 'changed compiled scripts')
      refute_equal id, DungeonCritters::BuildCompatibility.calculate(root)

      File.binwrite(File.join(root, 'Saves', 'synthetic-save'), 'synthetic')
      assert_raises(ArgumentError) { DungeonCritters::BuildCompatibility.calculate(root) }
    end
  end

  def test_rejects_compiled_release_missing_data
    Dir.mktmpdir do |root|
      create_compiled_package(root)
      FileUtils.rm(File.join(root, 'Data', '3.dat'))

      error = assert_raises(ArgumentError) { DungeonCritters::BuildCompatibility.calculate(root) }
      assert_match(/missing required files/, error.message)
    end
  end

  def test_rejects_incomplete_packages
    Dir.mktmpdir do |root|
      create_package(root)
      FileUtils.rm(File.join(root, 'pokemonsdk', 'scripts', 'ScriptLoad.rb'))
      error = assert_raises(ArgumentError) { DungeonCritters::BuildCompatibility.calculate(root) }
      assert_match(/missing required files/, error.message)
    end
  end

  def test_cli_prints_the_same_id_as_the_library
    Dir.mktmpdir do |root|
      create_package(root)
      script = File.expand_path('../tools/build_compatibility_id.rb', __dir__)
      output, error, status = Open3.capture3(ENV.fetch('DCTK_TEST_RUBY', RbConfig.ruby), script, root)
      assert status.success?, error
      assert_equal DungeonCritters::BuildCompatibility.calculate(root), output.strip
    end
  end

  def test_rejects_symbolic_links_in_package
    Dir.mktmpdir do |root|
      create_package(root)
      begin
        File.symlink(File.join(root, 'Game.rb'), File.join(root, 'link.rb'))
      rescue NotImplementedError, Errno::EPERM, Errno::EACCES
        scripts = File.expand_path('../scripts', __dir__)
        skip 'symbolic links are unavailable' unless File.symlink?(File.join(scripts, 'psdk_scripts'))

        error = assert_raises(ArgumentError) do
          DungeonCritters::BuildCompatibility.visit(scripts, '', [], {})
        end
        assert_match(/symbolic links are not allowed/, error.message)
        next
      end
      error = assert_raises(ArgumentError) { DungeonCritters::BuildCompatibility.calculate(root) }
      assert_match(/symbolic links are not allowed/, error.message)
    end
  end

  private

  def create_package(root)
    files = {
      'Game.rb' => 'launcher',
      'ruby.exe' => 'runtime',
      'pokemonsdk/scripts/ScriptLoad.rb' => 'engine',
      'Data/Studio/psdk.dat' => 'data',
      'scripts/plugins.dat' => 'plugins',
      "graphics/\u00e9.png" => 'asset'
    }
    files.each do |relative, contents|
      path = File.join(root, *relative.split('/'))
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, contents)
    end
  end

  def create_compiled_package(root)
    files = %w[
      Game.exe Game.rb Game.yarb ruby.exe rubyw.exe msvcrt-ruby300.dll
      Data/Scripts.dat Data/0.dat Data/1.dat Data/2.dat Data/3.dat Data/4.dat Data/5.dat
      psdk/version.txt
    ]
    files.each do |relative|
      path = File.join(root, *relative.split('/'))
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, relative)
    end
  end
end
