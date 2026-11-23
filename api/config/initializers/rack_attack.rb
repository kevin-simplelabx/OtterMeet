# Rate limits for the unauthenticated endpoints (WIP B2): login, signup and join. Limits and reasoning: .notes/rate-limiting.md.
# Counters live in Redis (shared by every Puma process, survives a deploy). These are separate from the per-second
# limits inside LiveSessionChannel (LiveStore.allow?), which Rack::Attack never sees: WebSocket frames are not HTTP requests.
require "digest"
require "json"

class Rack::Attack
  # Fixed windows, like the rest of the app (C5). `limit` requests per `period` seconds.
  LIMITS = {
    "login/ip" => { limit: 20, period: 5.minutes },
    "login/email" => { limit: 8, period: 15.minutes },
    "signup/ip" => { limit: 10, period: 1.hour },
    "signup/email" => { limit: 3, period: 1.hour },
    # A whole room can sit behind one venue Wi-Fi (one IP). 150 people x (lookup + join) is 300, so leave headroom.
    "join/ip" => { limit: 600, period: 1.minute }
  }.freeze

  # Room-code guessing: lookups of codes that don't exist, per IP. Past the limit the IP gets no answers at all for
  # a while (real codes included), so a guesser can't tell hits from misses. Generous because a venue shares one IP
  # and people mistype; at 60 misses per 10 minutes even a 4-character code space takes years to sweep.
  ROOM_MISSES = { maxretry: 60, findtime: 10.minutes, bantime: 10.minutes }.freeze
  JOIN_PATH = %r{\A/api/join/([^/]+)/?\z}

  MAX_BODY_BYTES = 16.kilobytes
  RETRY_MESSAGE = "Easy there, otter. Too many tries in a row. Wait a moment and try again.".freeze

  # Same Redis as the app, own key namespace. Kept out of Rails.cache on purpose: that one may become something else.
  self.cache.store = ActiveSupport::Cache::RedisCacheStore.new(
    url: ENV.fetch("REDIS_URL", "redis://localhost:6379/2"), namespace: "om:attack",
    # A Redis outage must not turn into a login outage: log and let the request through.
    error_handler: ->(method:, returning:, exception:) { Rails.logger.error("Rack::Attack #{method}: #{exception.class} #{exception.message}") }
  )

  # Escape hatch for load tests (k6 runs from one IP, WIP D6): RACK_ATTACK_DISABLED=1.
  self.enabled = ENV["RACK_ATTACK_DISABLED"].blank?

  class << self
    # The visitor's IP as Rails resolves it: X-Forwarded-For is only believed when it comes from a trusted proxy
    # (kamal-proxy sits on a private Docker address), so a client cannot pick its own bucket by sending the header.
    def client_ip(req) = (req.env["action_dispatch.remote_ip"] || req.ip).to_s

    # Email from a form or JSON body, normalized like AuthController does. Hashed so Redis keys carry no addresses.
    def email_key(req)
      email = body_params(req)["email"].to_s.strip.downcase
      Digest::SHA256.hexdigest(email)[0, 32] if email.present?
    end

    def body_params(req)
      return req.params unless req.media_type.to_s.end_with?("json")
      return {} if req.content_length.to_i > MAX_BODY_BYTES

      body = req.body.read(MAX_BODY_BYTES)
      req.body.rewind
      parsed = JSON.parse(body.to_s)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end

    def unknown_room?(req)
      code = req.path[JOIN_PATH, 1].to_s.upcase
      !LiveSession.exists?(room_code: code)
    end

    def throttle_rule(name, &discriminator)
      rule = LIMITS.fetch(name)
      throttle(name, limit: rule[:limit], period: rule[:period], &discriminator)
    end
  end

  throttle_rule("login/ip") { |req| client_ip(req) if req.post? && req.path == "/api/auth/login" }
  throttle_rule("login/email") { |req| email_key(req) if req.post? && req.path == "/api/auth/login" }
  throttle_rule("signup/ip") { |req| client_ip(req) if req.post? && req.path == "/api/auth/signup" }
  throttle_rule("signup/email") { |req| email_key(req) if req.post? && req.path == "/api/auth/signup" }
  # Only the two calls that take a room code without a token (lookup, join): the room-code guessing surface.
  # /me polling carries a participant token, so it is not counted against the venue's shared IP.
  throttle_rule("join/ip") { |req| client_ip(req) if JOIN_PATH.match?(req.path) && (req.get? || req.post?) }

  # Misses still get their normal 404 until the limit; then every lookup and join from that IP is refused (429).
  blocklist("join/guessing") do |req|
    next false unless JOIN_PATH.match?(req.path) && (req.get? || req.post?)

    Allow2Ban.filter("join/#{client_ip(req)}", ROOM_MISSES) { unknown_room?(req) }
  end

  self.blocklisted_responder = lambda do |_req|
    retry_after = ROOM_MISSES[:bantime].to_i
    [ 429, { "content-type" => "application/json", "retry-after" => retry_after.to_s }, [ { error: RETRY_MESSAGE, retry_after: }.to_json ] ]
  end

  self.throttled_responder = lambda do |req|
    match = req.env["rack.attack.match_data"]
    retry_after = (match[:period] - (match[:epoch_time] % match[:period])).to_i
    [ 429, { "content-type" => "application/json", "retry-after" => retry_after.to_s }, [ { error: RETRY_MESSAGE, retry_after: }.to_json ] ]
  end

  ActiveSupport::Notifications.subscribe("throttle.rack_attack") do |_name, _start, _finish, _id, payload|
    req = payload[:request]
    Rails.logger.warn("Rack::Attack throttled #{req.env['rack.attack.matched']} #{req.request_method} #{req.path} ip=#{client_ip(req)}")
  end
end
