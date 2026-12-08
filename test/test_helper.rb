# frozen_string_literal: true

require 'minitest/autorun'
require 'csv'
require 'rbconfig'
require_relative '../scripts/00000 Plugins/00000 OnlineText/00000 OnlineText'

def ext_text(file_id, text_id)
  rows = CSV.read(File.expand_path("../Data/Text/Dialogs/#{file_id}.csv", __dir__))
  language = ENV.fetch('TEST_GAME_LANGUAGE', 'es')
  rows.fetch(text_id + 1).fetch(rows.first.index(language))
end

def test_ruby_executable
  executable = RbConfig.ruby
  return executable if File.file?(executable)

  bundled = File.join(RbConfig::CONFIG.fetch('exec_prefix'), 'ruby.exe')
  return bundled if File.file?(bundled)

  raise "Ruby executable not found: #{executable}"
end
