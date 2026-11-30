# Sonda HTTPS para el Ruby de PSDK. Solo URLs públicas, sin credenciales.
# NO mide el bucle gráfico real de PSDK (Graphics.update).
require 'net/http'
require 'openssl'
require 'uri'
require 'socket'
# En este Ruby, require 'resolv' falla (win32/registry vs Fiddle); se aísla y se informa.
begin
  require 'resolv'
  RESOLV_STATUS = 'cargado'
rescue Exception => e
  RESOLV_STATUS = "FALLA al cargar: #{e.class}: #{e.message}"
end

OK_URL = 'https://example.com/'
BAD_URL = 'https://expired.badssl.com/'
TIMEOUT = 5
# Archivo de CA propio opcional (PROBE_CA_FILE); sigue usando VERIFY_PEER.
CA_FILE = ENV['PROBE_CA_FILE']

def get(url, open_t: TIMEOUT, read_t: TIMEOUT)
  uri = URI(url)
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.verify_mode = OpenSSL::SSL::VERIFY_PEER
  http.ca_file = CA_FILE if CA_FILE
  http.open_timeout = open_t
  http.read_timeout = read_t
  http.get(uri.request_uri)
end

def section(t)
  puts "\n=== #{t} ==="
end

def heartbeat(stop)
  max = 0.0
  n = 0
  last = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  until stop.call
    sleep 0.016
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    gap = now - last
    max = gap if gap > max
    last = now
    n += 1
  end
  [max, n]
end

puts RUBY_DESCRIPTION
puts "OpenSSL #{OpenSSL::OPENSSL_LIBRARY_VERSION}"
puts "resolv: #{RESOLV_STATUS}"
puts "PROBE_CA_FILE=#{CA_FILE.inspect} existe=#{CA_FILE ? File.exist?(CA_FILE) : 'n/a'}"

section '1. Almacén de certificados y GET con VERIFY_PEER'
f = OpenSSL::X509::DEFAULT_CERT_FILE
d = OpenSSL::X509::DEFAULT_CERT_DIR
puts "DEFAULT_CERT_FILE=#{f} existe=#{File.exist?(f)}"
puts "DEFAULT_CERT_DIR=#{d} existe=#{Dir.exist?(d)}"
puts "SSL_CERT_FILE=#{ENV['SSL_CERT_FILE'].inspect} SSL_CERT_DIR=#{ENV['SSL_CERT_DIR'].inspect}"
begin
  r = get(OK_URL)
  puts "#{OK_URL} -> HTTP #{r.code}, #{r.body.to_s.bytesize} bytes"
rescue StandardError => e
  puts "FALLO #{e.class}: #{e.message}"
end

section '2. Certificado inválido'
begin
  get(BAD_URL)
  puts 'INESPERADO: la petición tuvo éxito'
rescue OpenSSL::SSL::SSLError => e
  puts "Capturado #{e.class}: #{e.message}"
rescue StandardError => e
  puts "Otro error #{e.class}: #{e.message}"
end

section '3. Latido de 16 ms con y sin petición en segundo plano'
def run_heartbeat(duration: nil, work: nil)
  done = false
  result = nil
  hb = Thread.new { heartbeat(-> { done }) }
  if work
    t = Thread.new { work.call }
    t.join
    result = t.value
  else
    sleep duration
  end
  done = true
  max, n = hb.value
  [max, n, result]
end

base_max, base_n, = run_heartbeat(duration: 3)
puts format('Sin petición: max pausa %.1f ms (%d ticks)', base_max * 1000, base_n)

dns_t = nil
work = lambda do
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  addr = Addrinfo.getaddrinfo('example.com', 443, nil, :STREAM).first.ip_address rescue nil
  dns_t = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    r = get(OK_URL, open_t: 5, read_t: 5)
    "HTTP #{r.code} en #{((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t1) * 1000).round} ms (DNS #{addr})"
  rescue StandardError => e
    "FALLO #{e.class}: #{e.message}"
  end
end
req_max, req_n, res = run_heartbeat(work: work)
puts "Resultado petición: #{res}"
puts format('DNS (Addrinfo.getaddrinfo): %.0f ms', dns_t * 1000)
puts format('Con petición: max pausa %.1f ms (%d ticks)', req_max * 1000, req_n)

section '3b. Latido durante conexión a destino no enrutable (open_timeout=2s)'
slow = lambda do
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    get('https://10.255.255.1/', open_t: 2, read_t: 2)
  rescue StandardError, Timeout::Error => e
    format('%s tras %.0f ms', e.class, (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000)
  end
end
slow_max, slow_n, slow_res = run_heartbeat(work: slow)
puts "Resultado: #{slow_res}"
puts format('Con conexión colgada: max pausa %.1f ms (%d ticks)', slow_max * 1000, slow_n)

section '4. Sin red / sin respuesta'
{
  'DNS inexistente' => 'https://no-existe.invalid/',
  'Puerto cerrado (127.0.0.1:1)' => 'https://127.0.0.1:1/',
  'No enrutable, open_timeout=2s (10.255.255.1)' => 'https://10.255.255.1/'
}.each do |label, url|
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    get(url, open_t: 2, read_t: 2)
    puts "#{label}: INESPERADO éxito"
  rescue StandardError, Timeout::Error => e
    puts format('%s: %s (%s) tras %.0f ms', label, e.class, e.message[0, 80],
                (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000)
  end
end
