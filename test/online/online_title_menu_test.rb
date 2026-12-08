# frozen_string_literal: true

require_relative '../test_helper'
require 'open3'
require 'rbconfig'

class OnlineTitleMenuIsolationTest < Minitest::Test
  def test_online_title_and_cloud_scenes
    script = File.expand_path('../support/online_title_menu_scenario.rb', __dir__)
    minitest_path = $LOAD_PATH.find { |path| File.file?(File.join(path, 'minitest', 'autorun.rb')) }
    refute_nil minitest_path
    output, status = Open3.capture2e(test_ruby_executable, '--disable-gems', '-I', $LOAD_PATH.join(File::PATH_SEPARATOR), script)
    assert status.success?, output
  end
end
