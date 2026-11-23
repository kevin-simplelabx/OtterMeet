# Proves the deploy's realtime path end to end (WIP B1), from any machine with Ruby. Stdlib only, no gems:
#
#   1. logs in through /api/auth/login and shows the Set-Cookie it got back (Path must stay "/"),
#   2. opens a WebSocket on /cable through kamal-proxy with that cookie (or ?room= + the om_pt_<ROOM> cookie for an attendee),
#   3. waits for Action Cable's "welcome", optionally subscribes to a room and holds the socket open.
#
#   ruby script/cable_check.rb https://staging.ottermeet.io --email host@example.com --room ABCD --hold 75   # prompts for the password
#   ruby script/cable_check.rb https://staging.ottermeet.io --pt seed-participant-001 --room RAFT
#   ruby script/cable_check.rb https://staging.ottermeet.io --expect reject           # no credentials
#   ruby script/cable_check.rb https://staging.ottermeet.io --origin https://evil.test --expect refuse
#
# --connect HOST:PORT dials another address but keeps the URL's Host header (like curl --resolve), for testing
# kamal-proxy on localhost. Exit status 0 means every expectation held.
require "base64"
require "digest/sha1"
require "io/console"
require "json"
require "net/http"
require "openssl"
require "optparse"
require "securerandom"
require "socket"
require "timeout"
require "uri"

class CableCheck
  GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11".freeze

  def initialize(base, opts)
    @base = URI(base)
    @opts = opts
    @origin = opts[:origin] || "#{@base.scheme}://#{@base.host}"
  end

  def run
    cookie = login if @opts[:email]
    # Attendees: the room is in the URL (public), the token in that room's cookie, never in the URL (WIP B3).
    cookie = "om_pt_#{@opts[:room].upcase}=#{@opts[:pt]}" if @opts[:pt]
    socket = upgrade(cookie)
    return finish(socket.nil?, "upgrade refused") if socket.nil? || @opts[:expect] == "refuse"

    first = read_message(socket)
    if @opts[:expect] == "reject"
      return finish(first&.dig("type") == "disconnect", "server rejected the connection: #{first.inspect}")
    end
    return finish(false, "expected welcome, got #{first.inspect}") unless first&.dig("type") == "welcome"

    say "ok", "welcome received: the socket reached Rails and the connection was authorised"
    subscribe(socket) if @opts[:room]
    hold(socket) if @opts[:hold].positive?
    finish(true, "all checks passed")
  end

  private

  def login
    res = http_request(Net::HTTP::Post.new("/api/auth/login", "content-type" => "application/json", "origin" => @origin),
                       { email: @opts[:email], password: @opts[:password] }.to_json)
    abort_with("login returned #{res.code}: #{res.body}") unless res.code == "200"

    raw = Array(res.get_fields("set-cookie")).find { |c| c.start_with?("om_session=") } or abort_with("login set no om_session cookie")
    attrs = raw.split(";").drop(1).map(&:strip)
    say "ok", "login 200, Set-Cookie attributes: #{attrs.join('; ')}"
    path = attrs.find { |a| a.downcase.start_with?("path=") }
    abort_with("cookie Path is #{path.inspect}, not Path=/: it would not reach /cable") unless path&.casecmp?("path=/")
    say "ok", "cookie Path=/ (not rewritten by the proxy), so the browser sends it to /cable"
    raw.split(";").first
  end

  def http_request(req, body)
    host, port = dial_target
    http = Net::HTTP.new(host, port)
    http.use_ssl = @base.scheme == "https"
    req["host"] = @base.host
    req.body = body
    http.start { |h| h.request(req) }
  end

  def upgrade(cookie)
    key = Base64.strict_encode64(SecureRandom.random_bytes(16))
    path = "/cable"
    path += "?room=#{URI.encode_www_form_component(@opts[:room].upcase)}" if @opts[:pt]
    headers = {
      "Host" => @base.host, "Upgrade" => "websocket", "Connection" => "Upgrade",
      "Sec-WebSocket-Key" => key, "Sec-WebSocket-Version" => "13",
      "Sec-WebSocket-Protocol" => "actioncable-v1-json", "Origin" => @origin
    }
    headers["Cookie"] = cookie if cookie

    socket = open_socket
    socket.write("GET #{path} HTTP/1.1\r\n#{headers.map { |k, v| "#{k}: #{v}\r\n" }.join}\r\n")
    status = socket.gets.to_s.strip
    response = {}
    while (line = socket.gets) && line != "\r\n"
      k, v = line.split(":", 2)
      response[k.downcase] = v.strip
    end

    unless status.include?(" 101 ")
      say(@opts[:expect] == "refuse" ? "ok" : "FAIL", "handshake answered #{status.inspect} (no upgrade)")
      return nil
    end
    expected = Base64.strict_encode64(Digest::SHA1.digest(key + GUID))
    abort_with("bad Sec-WebSocket-Accept") unless response["sec-websocket-accept"] == expected
    say "ok", "#{status} through the proxy, subprotocol #{response['sec-websocket-protocol'].inspect}"
    socket
  end

  def subscribe(socket)
    identifier = { channel: "LiveSessionChannel", room_code: @opts[:room], role: @opts[:pt] ? "participant" : "host" }.to_json
    write_text(socket, { command: "subscribe", identifier: identifier }.to_json)
    loop do
      msg = read_message(socket) or abort_with("socket closed before the subscription was answered")
      next if msg["type"] == "ping"

      case msg["type"]
      when "confirm_subscription" then return say("ok", "subscribed to #{identifier}")
      when "reject_subscription" then abort_with("subscription rejected: #{identifier}")
      end
    end
  end

  # Action Cable pings every 3s; counting them for longer than any proxy idle timeout shows nothing cuts the socket.
  def hold(socket)
    deadline = Time.now + @opts[:hold]
    pings = 0
    while Time.now < deadline
      msg = read_message(socket, timeout: 10) or abort_with("socket dropped after #{pings} pings")
      pings += 1 if msg["type"] == "ping"
    end
    say "ok", "socket stayed open #{@opts[:hold]}s (#{pings} pings)"
  end

  def open_socket
    host, port = dial_target
    tcp = Socket.tcp(host, port, connect_timeout: 10)
    return tcp unless @base.scheme == "https"

    ctx = OpenSSL::SSL::SSLContext.new
    ctx.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER)
    ssl = OpenSSL::SSL::SSLSocket.new(tcp, ctx)
    ssl.hostname = @base.host
    ssl.sync_close = true
    ssl.connect
    ssl.post_connection_check(@base.host)
    ssl
  end

  def dial_target
    return [ @base.host, @base.port ] unless @opts[:connect]

    host, port = @opts[:connect].split(":")
    [ host, Integer(port) ]
  end

  # Client frames must be masked (RFC 6455 5.3).
  def write_text(socket, text)
    bytes = text.b
    mask = SecureRandom.random_bytes(4).bytes
    header = [ 0x81 ].pack("C")
    header << (bytes.bytesize < 126 ? [ 0x80 | bytes.bytesize ].pack("C") : [ 0x80 | 126, bytes.bytesize ].pack("Cn"))
    socket.write(header + mask.pack("C*") + bytes.bytes.each_with_index.map { |b, i| b ^ mask[i % 4] }.pack("C*"))
  end

  # A blocking read under Timeout: the 101 headers were read with #gets, so the first frame may already sit in
  # the socket's userland buffer where wait_readable can't see it.
  def read_message(socket, timeout: 5)
    Timeout.timeout(timeout) do
      b1, b2 = socket.read(2)&.bytes
      return nil unless b2

      len = case b2 & 0x7f
      when 126 then socket.read(2).unpack1("n")
      when 127 then socket.read(8).unpack1("Q>")
      else b2 & 0x7f
      end
      payload = len.zero? ? "" : socket.read(len)
      return nil if (b1 & 0x0f) == 0x8 # close frame

      JSON.parse(payload)
    end
  rescue Timeout::Error
    nil
  end

  def finish(ok, message)
    say(ok ? "ok" : "FAIL", message)
    ok
  end

  def say(status, message) = puts("[#{status.ljust(4)}] #{message}")

  def abort_with(message)
    say "FAIL", message
    exit 1
  end
end

opts = { hold: 0, expect: "welcome" }
parser = OptionParser.new do |o|
  o.banner = "Usage: ruby script/cable_check.rb BASE_URL [options]"
  o.on("--email EMAIL") { |v| opts[:email] = v }
  o.on("--password PASSWORD") { |v| opts[:password] = v }
  o.on("--pt TOKEN", "attendee token instead of a login (sent as the room's cookie; needs --room)") { |v| opts[:pt] = v }
  o.on("--room CODE", "subscribe to this live room after the welcome") { |v| opts[:room] = v }
  o.on("--hold SECONDS", Integer, "keep the socket open this long") { |v| opts[:hold] = v }
  o.on("--origin ORIGIN", "Origin header (default: the base URL)") { |v| opts[:origin] = v }
  o.on("--expect RESULT", %w[welcome reject refuse], "welcome (default), reject (Rails says unauthorized), refuse (no 101)") { |v| opts[:expect] = v }
  o.on("--connect HOST:PORT", "dial this address, keep the URL host") { |v| opts[:connect] = v }
end
parser.parse!
abort(parser.banner) if ARGV.empty?
abort("--pt needs --room: the token is sent as that room's om_pt_<ROOM> cookie") if opts[:pt] && !opts[:room]
# Prompt rather than take the password on the command line, so it stays out of shell history.
opts[:password] ||= IO.console.getpass("Password for #{opts[:email]}: ") if opts[:email]

exit(CableCheck.new(ARGV.first, opts).run ? 0 : 1)
