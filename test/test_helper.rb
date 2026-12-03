require "minitest/autorun"
require "socket"
require "json"
require "superslice"

# Minimal in-process HTTP server. Queue responses with #reply; requests are
# recorded in #requests as { method:, path:, headers:, body: }.
class MockServer
  attr_reader :requests, :port

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @requests = []
    @queue = []
    @thread = Thread.new { loop { handle(@server.accept) } }
  end

  def url = "http://127.0.0.1:#{@port}"

  # reply(200, { ok: true }, "Retry-After" => "3") or reply(:drop) to cut the connection.
  def reply(status, body = nil, headers = {})
    @queue << [status, body, headers]
  end

  def close
    @thread.kill
    @server.close
  end

  private

  def handle(sock)
    line = sock.gets or return sock.close
    method, path, = line.split(" ")
    headers = {}
    while (h = sock.gets) && h != "\r\n"
      k, v = h.chomp.split(": ", 2)
      headers[k.downcase] = v
    end
    body = headers["content-length"] ? sock.read(headers["content-length"].to_i) : ""
    @requests << { method: method, path: path, headers: headers, body: body }
    status, resp, rheaders = @queue.shift || [200, {}, {}]
    return sock.close if status == :drop

    payload = resp.nil? ? "" : (resp.is_a?(String) ? resp : JSON.generate(resp))
    type = status.to_i >= 400 ? "application/problem+json" : "application/json"
    out = "HTTP/1.1 #{status} X\r\nContent-Type: #{type}\r\nContent-Length: #{payload.bytesize}\r\nConnection: close\r\n"
    rheaders.each { |k, v| out << "#{k}: #{v}\r\n" }
    sock.write(out + "\r\n" + payload)
    sock.close
  rescue IOError, SystemCallError
    nil
  end
end

class ClientTest < Minitest::Test
  def setup
    @server = MockServer.new
    @sleeps = []
    @client = Superslice::Client.new(api_key: "sk_test", base_url: @server.url,
                                     sleeper: ->(s) { @sleeps << s })
  end

  def teardown
    @server.close
  end
end
