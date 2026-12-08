# frozen_string_literal: true

require 'digest'

module DungeonCritters
  module BuildCompatibility
    FORMAT = "dungeon-critters-package-v1\0".b.freeze
    REQUIRED_FILES = [
      'Game.rb', 'ruby.exe', 'pokemonsdk/scripts/ScriptLoad.rb',
      'Data/Studio/psdk.dat', 'scripts/plugins.dat'
    ].freeze
    COMPILED_REQUIRED_FILES = [
      'Game.exe', 'Game.rb', 'Game.yarb', 'ruby.exe', 'rubyw.exe', 'msvcrt-ruby300.dll',
      'Data/Scripts.dat', 'Data/0.dat', 'Data/1.dat', 'Data/2.dat',
      'Data/3.dat', 'Data/4.dat', 'Data/5.dat', 'psdk/version.txt'
    ].freeze
    PRIVATE_NAMES = %w[.git .gameopts error.log saves cloud-save-pending.json].freeze

    module_function

    def calculate(root)
      root = File.expand_path(root)
      raise ArgumentError, 'package directory does not exist' unless File.directory?(root)
      raise ArgumentError, 'package directory cannot be a symbolic link' if File.lstat(root).symlink?

      files = []
      visit(root, '', files, {})
      paths = files.map(&:first)
      missing = [REQUIRED_FILES, COMPILED_REQUIRED_FILES].map { |required| required - paths }.min_by(&:length)
      raise ArgumentError, "package is missing required files: #{missing.join(', ')}" unless missing.empty?

      digest = Digest::SHA256.new
      digest.update(FORMAT)
      files.sort_by { |relative, _path| relative.b }.each do |relative, path|
        before = File.stat(path)
        content_digest = Digest::SHA256.file(path).digest
        after = File.stat(path)
        unless before.size == after.size && before.mtime == after.mtime
          raise IOError, "package file changed while hashing: #{relative}"
        end
        name = relative.b
        digest.update([name.bytesize].pack('Q>'))
        digest.update(name)
        digest.update([before.size].pack('Q>'))
        digest.update(content_digest)
      end
      "sha256-#{digest.hexdigest}"
    end

    def visit(directory, relative, files, seen)
      Dir.children(directory).each do |name|
        utf8_name = name.encode(Encoding::UTF_8)
        raise ArgumentError, 'invalid UTF-8 package filename' unless utf8_name.valid_encoding?
        normalized = utf8_name.unicode_normalize(:nfc)
        path = File.join(directory, name)
        stat = File.lstat(path)
        if relative.empty? && normalized.downcase == 'saves' && stat.directory? && Dir.empty?(path)
          next
        end
        if PRIVATE_NAMES.include?(normalized.downcase) || normalized.downcase == '.env' ||
           normalized.downcase.start_with?('.env.')
          raise ArgumentError, "private or mutable path in package: #{normalized}"
        end
        entry = relative.empty? ? normalized : "#{relative}/#{normalized}"
        key = entry.downcase
        raise ArgumentError, "duplicate normalized package path: #{entry}" if seen.key?(key)

        seen[key] = true
        raise ArgumentError, "symbolic links are not allowed: #{entry}" if stat.symlink?

        if stat.directory?
          visit(path, entry, files, seen)
        elsif stat.file?
          files << [entry, path]
        else
          raise ArgumentError, "unsupported package entry: #{entry}"
        end
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort 'Usage: ruby tools/build_compatibility_id.rb PACKAGE_DIRECTORY' unless ARGV.length == 1

  begin
    puts DungeonCritters::BuildCompatibility.calculate(ARGV.fetch(0))
  rescue ArgumentError, SystemCallError, IOError, EncodingError => error
    warn "Cannot calculate build compatibility ID: #{error.message}"
    exit 1
  end
end
