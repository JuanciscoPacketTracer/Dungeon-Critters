require 'fileutils'
require 'openssl'
require 'optparse'
require 'socket'
require 'tmpdir'
require 'timeout'

SCENARIOS = %w[immediate delayed slow-body handshake-blocked invalid-cert].freeze

def random_serial
  OpenSSL::BN.rand(64).to_i
end

def create_key
  OpenSSL::PKey::RSA.new(2048)
end

def create_certificate(subject, key, issuer_cert, issuer_key, not_before, not_after, extensions)
  certificate = OpenSSL::X509::Certificate.new
  certificate.version = 2
  certificate.serial = random_serial
  certificate.subject = OpenSSL::X509::Name.parse(subject)
  certificate.issuer = issuer_cert ? issuer_cert.subject : certificate.subject
  certificate.public_key = key.public_key
  certificate.not_before = not_before
  certificate.not_after = not_after

  factory = OpenSSL::X509::ExtensionFactory.new
  factory.subject_certificate = certificate
  factory.issuer_certificate = issuer_cert || certificate
  extensions.each do |name, value, critical|
    certificate.add_extension(factory.create_extension(name, value, critical))
  end
  certificate.sign(issuer_key || key, OpenSSL::Digest::SHA256.new)
  certificate
end

def write_pem(path, value)
  File.binwrite(path, value)
end

def generate_certificates(directory)
  FileUtils.mkdir_p(directory)
  now = Time.now
  ca_key = create_key
  ca_certificate = create_certificate(
    '/CN=Dungeon Critters HTTPS Test CA',
    ca_key,
    nil,
    nil,
    now - 3600,
    now + (365 * 24 * 60 * 60),
    [
      ['basicConstraints', 'CA:TRUE', true],
      ['keyUsage', 'keyCertSign,cRLSign', true],
      ['subjectKeyIdentifier', 'hash', false]
    ]
  )

  server_key = create_key
  valid_server_certificate = create_certificate(
    '/CN=localhost',
    server_key,
    ca_certificate,
    ca_key,
    now - 3600,
    now + (30 * 24 * 60 * 60),
    [
      ['basicConstraints', 'CA:FALSE', true],
      ['keyUsage', 'digitalSignature,keyEncipherment', true],
      ['extendedKeyUsage', 'serverAuth', false],
      ['subjectAltName', 'DNS:localhost,IP:127.0.0.1', false]
    ]
  )
  expired_server_certificate = create_certificate(
    '/CN=localhost',
    server_key,
    ca_certificate,
    ca_key,
    now - (3 * 24 * 60 * 60),
    now - (24 * 60 * 60),
    [
      ['basicConstraints', 'CA:FALSE', true],
      ['keyUsage', 'digitalSignature,keyEncipherment', true],
      ['extendedKeyUsage', 'serverAuth', false],
      ['subjectAltName', 'DNS:localhost,IP:127.0.0.1', false]
    ]
  )

  files = {
    ca_key: File.join(directory, 'ca-key.pem'),
    ca_certificate: File.join(directory, 'ca.pem'),
    server_key: File.join(directory, 'server-key.pem'),
    server_certificate: File.join(directory, 'server-cert.pem'),
    expired_server_certificate: File.join(directory, 'server-expired-cert.pem')
  }
  write_pem(files[:ca_key], ca_key.to_pem)
  write_pem(files[:ca_certificate], ca_certificate.to_pem)
  write_pem(files[:server_key], server_key.to_pem)
  write_pem(files[:server_certificate], valid_server_certificate.to_pem)
  write_pem(files[:expired_server_certificate], expired_server_certificate.to_pem)
  files
end

def read_http_request(socket)
  request = +''
  while (line = socket.gets)
    request << line
    break if line == "\r\n"
  end
  request
end

def response_body(scenario, options)
  case scenario
  when 'immediate', 'delayed', 'invalid-cert'
    "https-phase-test scenario=#{scenario}\n"
  when 'slow-body'
    'x' * options[:body_bytes]
  else
    ''
  end
end

def accept_with_timeout(server, timeout)
  ready = IO.select([server], nil, nil, timeout)
  raise Timeout::Error, 'server accept timeout' unless ready

  server.accept
end

def serve_http(socket, scenario, options)
  read_http_request(socket)
  sleep(options[:delay]) if scenario == 'delayed'

  body = response_body(scenario, options)
  headers = [
    "HTTP/1.1 200 OK",
    'Content-Type: text/plain',
    "Content-Length: #{body.bytesize}",
    'Connection: close',
    "\r\n"
  ].join("\r\n")
  socket.write(headers)
  if scenario == 'slow-body'
    body.bytes.each_slice(options[:chunk_bytes]) do |chunk|
      socket.write(chunk.pack('C*'))
      sleep(options[:slow_interval])
    end

  else
    socket.write(body)
  end
end

options = {
  port: 0,
  scenario: 'immediate',
  delay: 5.0,
  body_bytes: 32 * 1024,
  chunk_bytes: 1024,
  slow_interval: 0.25,
  lifetime: 30.0,
  cert_dir: nil,
  keep_certs: false
}

OptionParser.new do |parser|
  parser.banner = 'Usage: ruby https_local_server.rb [options]'
  parser.on('--port PORT', Integer, 'TCP port; 0 selects an ephemeral port') { |value| options[:port] = value }
  parser.on('--scenario NAME', SCENARIOS, "one of: #{SCENARIOS.join(', ')}") { |value| options[:scenario] = value }
  parser.on('--delay SECONDS', Float, 'delay before HTTP headers') { |value| options[:delay] = value }
  parser.on('--body-bytes BYTES', Integer, 'slow-body response size') { |value| options[:body_bytes] = value }
  parser.on('--chunk-bytes BYTES', Integer, 'slow-body chunk size') { |value| options[:chunk_bytes] = value }
  parser.on('--slow-interval SECONDS', Float, 'delay between body chunks') { |value| options[:slow_interval] = value }
  parser.on('--lifetime SECONDS', Float, 'maximum server lifetime') { |value| options[:lifetime] = value }
  parser.on('--cert-dir DIRECTORY', 'certificate directory') { |value| options[:cert_dir] = value }
  parser.on('--keep-certs', 'keep generated certificates after exit') { options[:keep_certs] = true }
end.parse!

generated_directory = options[:cert_dir].nil?
cert_dir = options[:cert_dir] || File.join(Dir.tmpdir, "dungeon-critters-https-phase-#{Process.pid}")
files = generate_certificates(cert_dir)
server = TCPServer.new('127.0.0.1', options[:port])
port = server.addr[1]

puts "READY host=127.0.0.1 port=#{port} scenario=#{options[:scenario]} ca_file=#{files[:ca_certificate]}"
$stdout.flush

begin
  if options[:scenario] == 'handshake-blocked'
    Timeout.timeout(options[:lifetime]) do
      client = accept_with_timeout(server, options[:lifetime])
      begin
        sleep(options[:delay])
      ensure
        client.close unless client.closed?
      end
    end
  else
    certificate_path = options[:scenario] == 'invalid-cert' ? files[:expired_server_certificate] : files[:server_certificate]
    context = OpenSSL::SSL::SSLContext.new
    context.cert = OpenSSL::X509::Certificate.new(File.binread(certificate_path))
    context.key = OpenSSL::PKey::RSA.new(File.binread(files[:server_key]))
    ssl_server = OpenSSL::SSL::SSLServer.new(server, context)
    Timeout.timeout(options[:lifetime]) do
      client = accept_with_timeout(ssl_server, options[:lifetime])
      begin
        serve_http(client, options[:scenario], options)
      ensure
        client.close unless client.closed?
      end
    end
  end
ensure
  server.close unless server.closed?
  if generated_directory && !options[:keep_certs]
    FileUtils.remove_entry(cert_dir) if File.directory?(cert_dir)
  end
end
