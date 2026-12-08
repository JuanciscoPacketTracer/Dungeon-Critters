# frozen_string_literal: true

require 'tmpdir'
require_relative '../test_helper'
require_relative '../../scripts/00001 Online/00000 AuthClient'

class ProtectedTokenStoreTest < Minitest::Test
  Online = DungeonCritters::Online

  def setup
    skip 'Windows DPAPI is unavailable on this platform' unless RUBY_PLATFORM.match?(/mswin|mingw/i)

    @directory = Dir.mktmpdir('dctk-protected-session')
    @path = File.join(@directory, 'protected', 'session.dat')
    @store = Online::ProtectedTokenStore.new(path: @path)
    @session = Online::AuthClient::Session.new(
      access_token: 'synthetic-access-token',
      refresh_token: 'synthetic-refresh-token',
      expires_at: '2026-11-20T20:00:00Z',
      access_expires_at: '2026-11-20T20:00:00Z',
      refresh_expires_at: '2026-12-20T20:00:00Z',
      email_verified: true
    ).freeze
  end

  def teardown
    FileUtils.remove_entry(@directory) if @directory && File.directory?(@directory)
  end

  def test_missing_session_is_not_an_error
    assert_nil @store.load
  end

  def test_session_is_protected_round_trips_and_can_be_replaced
    @store.save(@session)
    first_contents = File.binread(@path)
    refute_includes first_contents, @session.access_token
    refute_includes first_contents, @session.refresh_token
    assert_equal @session.to_h, @store.load.to_h

    replacement = @session.dup
    replacement.access_token = 'replacement-access-token'
    replacement.refresh_token = 'replacement-refresh-token'
    @store.save(replacement)

    assert_equal replacement.to_h, @store.load.to_h
  end

  def test_wrong_entropy_and_corrupt_headers_are_rejected
    @store.save(@session)
    wrong_entropy = Online::ProtectedTokenStore.new(path: @path, entropy: 'wrong context')
    assert_raises(Online::ProtectedTokenStore::Error) { wrong_entropy.load }

    contents = File.binread(@path)
    File.binwrite(@path, 'BAD!' + contents.byteslice(4..))
    assert_raises(Online::ProtectedTokenStore::Error) { @store.load }
  end

  def test_old_session_with_unknown_verification_cannot_enable_cloud
    attributes = @store.send(:session_attributes, @session)
    attributes.delete('email_verified')
    restored = @store.send(:session_from, attributes)
    assert_nil restored.email_verified
    attributes['email_verified'] = 'true'
    assert_raises(Online::ProtectedTokenStore::Error) { @store.send(:session_from, attributes) }
  end

  def test_delete_removes_the_protected_session
    @store.save(@session)

    assert @store.delete
    refute File.exist?(@path)
    assert_nil @store.load
  end

  def test_invalid_version_is_rejected_before_decryption
    @store.save(@session)
    contents = File.binread(@path)
    contents[4, 4] = [2].pack('V')
    File.binwrite(@path, contents)
    @store.define_singleton_method(:unprotect) { |_payload| raise 'unexpected DPAPI call' }

    assert_raises(Online::ProtectedTokenStore::Error) { @store.load }
  end

  def test_corrupt_encrypted_payload_is_rejected
    @store.save(@session)
    contents = File.binread(@path)
    contents.setbyte(contents.bytesize - 1, contents.getbyte(contents.bytesize - 1) ^ 0xff)
    File.binwrite(@path, contents)

    assert_raises(Online::ProtectedTokenStore::Error) { @store.load }
  end
end
