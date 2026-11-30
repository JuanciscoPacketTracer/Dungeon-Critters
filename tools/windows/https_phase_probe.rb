require 'fileutils'
require 'openssl'
require 'optparse'
require 'socket'
require 'tmpdir'
require 'uri'

SCENARIOS = %w[immediate delayed slow-body handshake-blocked invalid-cert].freeze
MONOTONIC_CLOCK = Process::CLOCK_MONOTONIC

class ProbeError < StandardError; end
class ProbeTimeout < ProbeError; end

def now
  Process.clock_gettime(MONOTONIC_CLOCK)
end

def phase_result
  { started_at: nil, ended_at: nil, duration_ms: nil, result: nil, error: nil }
end

def measure_phase(phases, name)
  phase = phase_result
  phase[:started_at] = now
  begin
    phase[:result] = yield
  rescue StandardError => e
    phase[:error] = "#{e.class}: #{e.message}"
    raise
  ensure
    phase[:ended_at] = now
    phase[:duration_ms] = (phase[:ended_at] - phase[:started_at]) * 1000
    phases[name] = phase
  end
end

def wait_for_socket(socket, writable, deadline)
  remaining = deadline - now
  raise ProbeTimeout, 'socket timeout' if remaining <= 0

  readable = writable ? nil : [socket]
  writable_sockets = writable ? [socket] : nil
  ready = IO.select(readable, writable_sockets, nil, remaining)
  raise ProbeTimeout, 'socket timeout' unless ready
end

def connect_tcp(address, timeout)
  socket = Socket.new(address.pfamily, address.socktype, address.protocol)
  connected = false
  deadline = now + timeout
  result = socket.connect_nonblock(address, exception: false)
  puts "TCP connect_nonblock initial=#{result.inspect}"
  unless result == 0
    unless [:wait_readable, :wait_writable].include?(result)
      raise ProbeError, "TCP connect failed with unexpected result #{result.inspect}"
    end

    puts "TCP connect waiting=#{result.inspect}"
    wait_for_socket(socket, result == :wait_writable, deadline)
  end

  error = socket.getsockopt(Socket::SOL_SOCKET, Socket::SO_ERROR).int
  puts "TCP socket ready so_error=#{error}"
  raise ProbeError, "TCP connect failed with socket error #{error}" unless error.zero?

  connected = true
  socket
rescue ProbeTimeout => e
  raise ProbeTimeout, "TCP connection timeout: #{e.message}"
rescue SystemCallError => e
  raise ProbeError, "TCP connection error: #{e.class}: #{e.message}"
ensure
  socket.close if socket && !connected && !socket.closed?
end

def tls_connect(socket, host, ca_file, timeout)
  context = OpenSSL::SSL::SSLContext.new
  context.verify_mode = OpenSSL::SSL::VERIFY_PEER
  context.ca_file = ca_file
  context.verify_hostname = true
  ssl = OpenSSL::SSL::SSLSocket.new(socket, context)
  ssl.hostname = host
  deadline = now + timeout

  loop do
    result = ssl.connect_nonblock(exception: false)
    break if result == ssl

    case result
    when :wait_readable
      wait_for_socket(ssl.to_io, false, deadline)
    when :wait_writable
      wait_for_socket(ssl.to_io, true, deadline)
    else
      raise ProbeError, "unexpected TLS result #{result.inspect}"
    end
  end
  ssl.post_connection_check(host)
  ssl
rescue OpenSSL::SSL::SSLError
  ssl.close if ssl && !ssl.closed?
  raise
end

def write_nonblock(io, data, timeout)
  offset = 0
  deadline = now + timeout
  while offset < data.bytesize
    result = io.write_nonblock(data.byteslice(offset, data.bytesize - offset), exception: false)
    case result
    when Integer
      offset += result
    when :wait_readable
      wait_for_socket(io.to_io, false, deadline)
    when :wait_writable
      wait_for_socket(io.to_io, true, deadline)
    else
      raise ProbeError, "unexpected write result #{result.inspect}"
    end
  end
  offset
end

def read_until_headers(io, timeout)
  buffer = +''
  deadline = now + timeout
  loop do
    separator = buffer.index("\r\n\r\n")
    return [buffer, separator + 4] if separator

    result = io.read_nonblock(16 * 1024, exception: false)
    case result
    when String
      raise ProbeError, 'server closed before HTTP headers' if result.empty?

      buffer << result
    when :wait_readable
      wait_for_socket(io.to_io, false, deadline)
    when :wait_writable
      wait_for_socket(io.to_io, true, deadline)
    else
      raise ProbeError, "unexpected read result #{result.inspect}"
    end
  end
end

def read_body(io, initial, expected_length, timeout)
  body = initial
  deadline = now + timeout
  while expected_length.nil? || body.bytesize < expected_length
    result = io.read_nonblock(16 * 1024, exception: false)
    case result
    when String
      break if result.empty?

      body << result
    when :wait_readable
      wait_for_socket(io.to_io, false, deadline)
    when :wait_writable
      wait_for_socket(io.to_io, true, deadline)
    else
      raise ProbeError, "unexpected body result #{result.inspect}"
    end
  end
  body
end

def content_length(headers)
  line = headers.lines.find { |item| item.downcase.start_with?('content-length:') }
  line && line.split(':', 2)[1].to_i
end

def report_path(scenario)
  directory = [ENV['TEMP'], ENV['TMP'], Dir.tmpdir].compact.find do |candidate|
    File.directory?(candidate) && File.writable?(candidate)
  end
  raise ProbeError, 'no writable temporary directory available' unless directory

  timestamp = Time.now.strftime('%Y%m%d-%H%M%S')
  File.join(directory, "dungeon-critters-https-phase-#{scenario}-#{Process.pid}-#{timestamp}.txt")
end

def write_report(path, data)
  lines = [
    "scenario=#{data[:scenario]}",
    "host=#{data[:host]}",
    "port=#{data[:port]}",
    "ca_file=#{data[:ca_file].inspect}",
    "result=#{data[:result].inspect}",
    "error=#{data[:error].inspect}"
  ]
  data[:phases].each do |name, phase|
    lines << "phase_#{name}_started_at=#{phase[:started_at].inspect}"
    lines << "phase_#{name}_ended_at=#{phase[:ended_at].inspect}"
    lines << "phase_#{name}_duration_ms=#{phase[:duration_ms].inspect}"
    lines << "phase_#{name}_result=#{phase[:result].inspect}"
    lines << "phase_#{name}_error=#{phase[:error].inspect}"
  end
  File.binwrite(path, lines.join("\n") + "\n")
end

options = {
  host: '127.0.0.1',
  port: nil,
  scenario: 'immediate',
  timeout: 5.0,
  path: '/'
}

OptionParser.new do |parser|
  parser.banner = 'Usage: ruby https_phase_probe.rb --port PORT [options]'
  parser.on('--host HOST', 'server host; default 127.0.0.1') { |value| options[:host] = value }
  parser.on('--port PORT', Integer, 'server TCP port') { |value| options[:port] = value }
  parser.on('--scenario NAME', SCENARIOS, "one of: #{SCENARIOS.join(', ')}") { |value| options[:scenario] = value }
  parser.on('--timeout SECONDS', Float, 'timeout per network phase') { |value| options[:timeout] = value }
  parser.on('--path PATH', 'HTTP request path') { |value| options[:path] = value }
end.parse!

raise OptionParser::MissingArgument, '--port is required' unless options[:port]

ca_file = ENV['PSDK_HTTPS_CA_FILE'].to_s
raise ProbeError, 'PSDK_HTTPS_CA_FILE must point to a readable CA bundle' if ca_file.empty? || !File.file?(ca_file) || !File.readable?(ca_file)

phases = {}
data = {
  scenario: options[:scenario],
  host: options[:host],
  port: options[:port],
  ca_file: ca_file,
  phases: phases,
  result: nil,
  error: nil
}
socket = nil
ssl = nil

begin
  addresses = measure_phase(phases, :dns) do
    Addrinfo.getaddrinfo(options[:host], options[:port], Socket::AF_UNSPEC, Socket::SOCK_STREAM)
  end
  address = addresses.first
  raise ProbeError, 'DNS returned no addresses' unless address
  puts "TCP target host=#{options[:host].inspect} port=#{options[:port]} resolved=#{address.inspect}"

  socket = measure_phase(phases, :tcp) do
    connect_tcp(address, options[:timeout])
  end[:result]
  ssl = measure_phase(phases, :tls) do
    tls_connect(socket, options[:host], ca_file, options[:timeout])
  end[:result]

  request = [
    "GET #{options[:path]} HTTP/1.1",
    "Host: #{options[:host]}",
    'Connection: close',
    '',
    ''
  ].join("\r\n")
  measure_phase(phases, :http_write) do
    write_nonblock(ssl, request, options[:timeout])
  end
  header_data = measure_phase(phases, :http_headers) do
    read_until_headers(ssl, options[:timeout])
  end[:result]
  header_bytes, body_offset = header_data
  headers = header_bytes.byteslice(0, body_offset)
  initial_body = header_bytes.byteslice(body_offset, header_bytes.bytesize - body_offset) || +''
  expected_length = content_length(headers)
  measure_phase(phases, :http_body) do
    read_body(ssl, initial_body, expected_length, options[:timeout]).bytesize
  end
  data[:result] = 'success'
rescue StandardError => e
  data[:error] = "#{e.class}: #{e.message}"
ensure
  ssl.close if ssl && !ssl.closed?
  socket.close if socket && !socket.closed?
end

path = report_path(options[:scenario])
write_report(path, data)
puts "REPORT #{path}"
puts "RESULT #{data[:result] || 'failure'} #{data[:error].inspect}"
exit(data[:result] == 'success' ? 0 : 1)
