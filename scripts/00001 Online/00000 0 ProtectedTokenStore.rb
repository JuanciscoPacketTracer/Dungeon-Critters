# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'securerandom'
require 'time'

module DungeonCritters
  module Online
    unless const_defined?(:ProtectedTokenStore, false)
      class ProtectedTokenStore
        class Error < StandardError; end

        MAGIC = 'DCTK'.freeze
        FORMAT_VERSION = 1
        MAX_FILE_BYTES = 16 * 1024
        ENTROPY = 'Dungeon Critters:AuthTokens:v1'.freeze
        CRYPTPROTECT_UI_FORBIDDEN = 0x1

        def initialize(path: nil, entropy: ENTROPY)
          @path = path || default_path
          @entropy = entropy
          raise Error, 'DPAPI token storage is only available on Windows' unless windows?
        end

        def load
          return nil unless File.file?(@path)

          encrypted = read_payload
          attributes = JSON.parse(unprotect(encrypted))
          session_from(attributes)
        rescue Errno::ENOENT
          nil
        rescue JSON::ParserError, KeyError, ArgumentError
          raise Error, 'protected token contents are invalid'
        rescue SystemCallError => error
          raise Error, "unable to read protected token: #{error.class}"
        end

        def save(session)
          attributes = session_attributes(session)
          plaintext = JSON.generate(attributes)
          encrypted = protect(plaintext)
          contents = [MAGIC, FORMAT_VERSION, encrypted.bytesize].pack('a4V V') + encrypted
          FileUtils.mkdir_p(File.dirname(@path))
          temporary_path = "#{@path}.#{Process.pid}.#{SecureRandom.hex(8)}.tmp"
          File.open(temporary_path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
            file.binmode
            file.write(contents)
            file.flush
          end
          File.rename(temporary_path, @path)
          true
        rescue SystemCallError => error
          raise Error, "unable to write protected token: #{error.class}"
        ensure
          File.delete(temporary_path) if temporary_path && File.file?(temporary_path)
        end

        def delete
          File.delete(@path) if File.file?(@path)
          true
        rescue SystemCallError => error
          raise Error, "unable to remove protected token: #{error.class}"
        end

        private

        def default_path
          local_app_data = ENV['LOCALAPPDATA'].to_s
          raise Error, 'LOCALAPPDATA is unavailable' if local_app_data.empty?

          File.join(local_app_data, 'Dungeon Critters', 'auth-session.dat')
        end

        def windows?
          RUBY_PLATFORM.match?(/mswin|mingw/i)
        end

        def read_payload
          contents = File.binread(@path, MAX_FILE_BYTES + 1)
          raise Error, 'protected token file is too large' if contents.bytesize > MAX_FILE_BYTES
          raise Error, 'protected token header is invalid' if contents.bytesize < 12

          magic, version, length = contents.unpack('a4V V')
          payload = contents.byteslice(12, contents.bytesize - 12)
          unless magic == MAGIC && version == FORMAT_VERSION && length.positive? &&
                 length == payload.bytesize
            raise Error, 'protected token header is invalid'
          end

          payload
        end

        def session_attributes(session)
          attributes = {
            'access_token' => session.access_token,
            'refresh_token' => session.refresh_token,
            'expires_at' => session.expires_at,
            'access_expires_at' => session.access_expires_at,
            'refresh_expires_at' => session.refresh_expires_at,
            'email_verified' => session.email_verified
          }
          session_from(attributes)
          attributes
        end

        def session_from(attributes)
          raise Error, 'protected token contents are invalid' unless attributes.is_a?(Hash)

          %w[expires_at access_expires_at refresh_expires_at].each do |key|
            value = attributes.fetch(key)
            raise Error, 'protected token contents are invalid' unless value.is_a?(String)

            Time.iso8601(value)
          end
          verified = attributes['email_verified']
          unless verified.nil? || verified == true || verified == false
            raise Error, 'protected token contents are invalid'
          end
          DungeonCritters::Online::AuthClient::Session.new(
            access_token: required_token(attributes, 'access_token'),
            refresh_token: required_token(attributes, 'refresh_token'),
            expires_at: attributes.fetch('expires_at'),
            access_expires_at: attributes.fetch('access_expires_at'),
            refresh_expires_at: attributes.fetch('refresh_expires_at'),
            email_verified: verified
          ).freeze
        end

        def required_token(attributes, key)
          value = attributes.fetch(key)
          raise Error, 'protected token contents are invalid' unless
            value.is_a?(String) && !value.strip.empty? && value.bytesize <= 4096

          value
        end

        def protect(plaintext)
          transform(:protect, plaintext)
        end

        def unprotect(encrypted)
          transform(:unprotect, encrypted)
        end

        def transform(operation, bytes)
          functions = dpapi_functions
          data_pointer = Fiddle::Pointer[bytes]
          entropy_pointer = Fiddle::Pointer[@entropy]
          data_blob = blob_pointer(bytes.bytesize, data_pointer.to_i)
          entropy_blob = blob_pointer(@entropy.bytesize, entropy_pointer.to_i)
          output = Fiddle::Pointer.malloc(blob_size)
          output[0, blob_size] = "\0" * blob_size
          arguments = [
            data_blob, 0, entropy_blob, 0, 0, CRYPTPROTECT_UI_FORBIDDEN, output
          ]
          function = functions.fetch(operation)
          raise Error, 'Windows DPAPI could not process the token' if function.call(*arguments).zero?

          size, address = read_blob(output)
          raise Error, 'Windows DPAPI returned an empty token' if size.zero? || address.zero?

          Fiddle::Pointer.new(address)[0, size]
        ensure
          @local_free.call(address) if @local_free && defined?(address) && address && !address.zero?
        end

        def dpapi_functions
          return @dpapi_functions if @dpapi_functions

          begin
            require 'fiddle'
            require 'fiddle/import'
          rescue LoadError => error
            raise Error, "Windows DPAPI is unavailable: #{error.class}"
          end
          unless Fiddle.respond_to?(:win32_last_socket_error=)
            Fiddle.singleton_class.define_method(:win32_last_socket_error=) { |_value| nil }
          end

          stdcall = if Fiddle::Function.const_defined?(:STDCALL)
                      Fiddle::Function::STDCALL
                    else
                      Fiddle::Function::DEFAULT
                    end
          crypt32 = Fiddle.dlopen('crypt32.dll')
          kernel32 = Fiddle.dlopen('kernel32.dll')
          @local_free = Fiddle::Function.new(
            kernel32['LocalFree'], [Fiddle::TYPE_VOIDP], Fiddle::TYPE_VOIDP, stdcall
          )
          @dpapi_functions = {
            protect: Fiddle::Function.new(
              crypt32['CryptProtectData'],
              [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP,
               Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG, Fiddle::TYPE_VOIDP],
              Fiddle::TYPE_INT,
              stdcall
            ),
            unprotect: Fiddle::Function.new(
              crypt32['CryptUnprotectData'],
              [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP,
               Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG, Fiddle::TYPE_VOIDP],
              Fiddle::TYPE_INT,
              stdcall
            )
          }
        rescue Fiddle::DLError, NameError => error
          raise Error, "Windows DPAPI is unavailable: #{error.class}"
        end

        def blob_size
          blob_data_offset + Fiddle::SIZEOF_VOIDP
        end

        def blob_data_offset
          alignment = [Fiddle::SIZEOF_VOIDP, 4].max
          ((4 + alignment - 1) / alignment) * alignment
        end

        def blob_pointer(size, address)
          pointer = Fiddle::Pointer.malloc(blob_size)
          pointer[0, 4] = [size].pack('V')
          pointer[blob_data_offset, Fiddle::SIZEOF_VOIDP] = [address].pack(pointer_pack)
          pointer
        end

        def read_blob(pointer)
          size = pointer[0, 4].unpack1('V')
          address = pointer[blob_data_offset, Fiddle::SIZEOF_VOIDP].unpack1(pointer_pack)
          [size, address]
        end

        def pointer_pack
          Fiddle::SIZEOF_VOIDP == 8 ? 'Q<' : 'L<'
        end

      end
    end
  end
end
