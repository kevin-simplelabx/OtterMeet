require "rails_helper"

# Rack::Attack rules from config/initializers/rack_attack.rb (WIP B2). Counters are in Redis (flushed before every
# example, spec/support/redis.rb). Windows are fixed, so each example freezes the clock a few seconds into a window.
RSpec.describe "Rate limiting", type: :request do
  let(:limits) { Rack::Attack::LIMITS }
  let(:proxy_addr) { "172.18.0.5" } # kamal-proxy: a private Docker address, so its X-Forwarded-For is believed

  def limit(name) = limits.fetch(name)[:limit]
  def period(name) = limits.fetch(name)[:period].to_i

  # Start of the fixed window `period` seconds long that contains now, plus a few seconds of margin.
  def freeze_into_window(seconds_period, offset: 5)
    travel_to(Time.zone.at(Time.now.to_i / seconds_period * seconds_period + offset))
  end

  # A request that arrives through kamal-proxy for `ip`.
  def from(ip) = { env: { "REMOTE_ADDR" => proxy_addr }, headers: { "X-Forwarded-For" => ip } }

  def login(email: "nobody@example.com", ip: "203.0.113.10", as_json: false)
    params = { email:, password: "wrong-password" }
    if as_json
      post "/api/auth/login", params: params.to_json, headers: { "CONTENT_TYPE" => "application/json" }, env: from(ip)[:env].merge("HTTP_X_FORWARDED_FOR" => ip)
    else
      post "/api/auth/login", params:, **from(ip)
    end
  end

  def signup(email:, ip: "203.0.113.10")
    post "/api/auth/signup", params: { name: "Mei", email:, password: AuthHelpers::DEFAULT_PASSWORD }, **from(ip)
  end

  def lookup(code = "ZZZZ", ip: "203.0.113.10") = get("/api/join/#{code}", **from(ip))

  shared_examples "a 429 with Retry-After" do |window_name|
    it "answers JSON with the seconds left in the window" do
      expect(response).to have_http_status(:too_many_requests)
      expect(response.media_type).to eq("application/json")
      expect(json["error"]).to eq(Rack::Attack::RETRY_MESSAGE)
      expect(response.headers["Retry-After"]).to eq((period(window_name) - 5).to_s)
      expect(json["retry_after"]).to eq(period(window_name) - 5)
    end
  end

  describe "POST /api/auth/login" do
    describe "per IP" do
      before { freeze_into_window(period("login/ip")) }

      it "allows exactly the limit and rejects the next request" do
        limit("login/ip").times { |i| login(email: "user#{i}@example.com"); expect(response).to have_http_status(:unauthorized) }

        login(email: "one-more@example.com")

        expect(response).to have_http_status(:too_many_requests)
      end

      it "does not touch another IP" do
        (limit("login/ip") + 1).times { |i| login(email: "user#{i}@example.com") }

        login(email: "other@example.com", ip: "198.51.100.7")

        expect(response).to have_http_status(:unauthorized)
      end

      it "starts over in the next window" do
        (limit("login/ip") + 1).times { |i| login(email: "user#{i}@example.com") }
        expect(response).to have_http_status(:too_many_requests)

        travel_to(period("login/ip").seconds.from_now)
        login(email: "again@example.com")

        expect(response).to have_http_status(:unauthorized)
      end

      context "when over the limit" do
        before { (limit("login/ip") + 1).times { |i| login(email: "user#{i}@example.com") } }

        include_examples "a 429 with Retry-After", "login/ip"

        it "does not reach the controller" do
          expect(Account).not_to receive(:find_by)
          login(email: "late@example.com")
        end
      end
    end

    describe "per email" do
      before { freeze_into_window(period("login/email")) }

      it "allows exactly the limit and rejects the next attempt, whichever IP it comes from" do
        limit("login/email").times { |i| login(email: "victim@example.com", ip: "203.0.113.#{i + 1}"); expect(response).to have_http_status(:unauthorized) }

        login(email: "victim@example.com", ip: "198.51.100.99")

        expect(response).to have_http_status(:too_many_requests)
      end

      it "treats case and surrounding spaces as the same email" do
        limit("login/email").times { |i| login(email: i.even? ? "Victim@Example.com" : "  victim@example.com ", ip: "203.0.113.#{i + 1}") }

        login(email: "VICTIM@EXAMPLE.COM ", ip: "198.51.100.99")

        expect(response).to have_http_status(:too_many_requests)
      end

      it "reads the email from a JSON body too, which is what the web app sends" do
        limit("login/email").times { |i| login(email: "victim@example.com", ip: "203.0.113.#{i + 1}", as_json: true) }

        login(email: "victim@example.com", ip: "198.51.100.99", as_json: true)

        expect(response).to have_http_status(:too_many_requests)
      end

      it "leaves other emails alone" do
        (limit("login/email") + 1).times { |i| login(email: "victim@example.com", ip: "203.0.113.#{i + 1}") }

        login(email: "someone-else@example.com", ip: "198.51.100.99")

        expect(response).to have_http_status(:unauthorized)
      end

      it "also counts successful logins" do
        account = create(:account)
        limit("login/email").times { |i| post "/api/auth/login", params: { email: account.email, password: AuthHelpers::DEFAULT_PASSWORD }, **from("203.0.113.#{i + 1}") }
        expect(response).to have_http_status(:ok)

        post "/api/auth/login", params: { email: account.email, password: AuthHelpers::DEFAULT_PASSWORD }, **from("198.51.100.99")

        expect(response).to have_http_status(:too_many_requests)
      end

      it "does not count a request without an email under the email rule" do
        # Only the IP rule applies, so it takes a whole IP window of blank requests to be throttled.
        (limit("login/email") + 1).times { post "/api/auth/login", params: { password: "x" }, **from("203.0.113.10") }

        expect(response).to have_http_status(:unauthorized)
      end

      it "survives malformed, non-object or oversized JSON bodies (no email, so only the IP rule applies)" do
        bodies = [ "{not json", "[1,2]", "null", { email: "a@example.com", pad: "x" * Rack::Attack::MAX_BODY_BYTES }.to_json ]

        bodies.each do |body|
          env = Rack::MockRequest.env_for("/api/auth/login", method: "POST", input: body, "CONTENT_TYPE" => "application/json")
          expect(Rack::Attack.email_key(Rack::Attack::Request.new(env))).to be_nil
        end
      end

      context "when over the limit" do
        before { (limit("login/email") + 1).times { |i| login(email: "victim@example.com", ip: "203.0.113.#{i + 1}") } }

        include_examples "a 429 with Retry-After", "login/email"
      end
    end

    it "only throttles POST /api/auth/login (me and logout are not counted)" do
      freeze_into_window(period("login/ip"))
      (limit("login/ip") + 5).times { get "/api/auth/me", **from("203.0.113.10") }

      expect(response).to have_http_status(:ok)
    end
  end

  describe "POST /api/auth/signup" do
    describe "per IP" do
      before { freeze_into_window(period("signup/ip")) }

      it "allows exactly the limit and rejects the next signup" do
        limit("signup/ip").times { |i| signup(email: "new#{i}@example.com"); expect(response).to have_http_status(:created) }

        signup(email: "one-more@example.com")

        expect(response).to have_http_status(:too_many_requests)
        expect(Account.where(email: "one-more@example.com")).to be_empty
      end

      it "starts over in the next window" do
        (limit("signup/ip") + 1).times { |i| signup(email: "new#{i}@example.com") }

        travel_to(period("signup/ip").seconds.from_now)
        signup(email: "later@example.com")

        expect(response).to have_http_status(:created)
      end

      context "when over the limit" do
        before { (limit("signup/ip") + 1).times { |i| signup(email: "new#{i}@example.com") } }

        include_examples "a 429 with Retry-After", "signup/ip"
      end
    end

    describe "per email" do
      before { freeze_into_window(period("signup/email")) }

      it "allows exactly the limit and rejects the next try for the same email from any IP" do
        limit("signup/email").times { |i| signup(email: "same@example.com", ip: "203.0.113.#{i + 1}") }
        expect(response).to have_http_status(:unprocessable_content) # taken after the first, still reaches the controller

        signup(email: "Same@Example.com", ip: "198.51.100.99")

        expect(response).to have_http_status(:too_many_requests)
      end
    end

    it "keeps login and signup counters apart for the same IP" do
      freeze_into_window(period("login/ip"))
      limit("login/ip").times { |i| login(email: "user#{i}@example.com") }

      signup(email: "fresh@example.com")

      expect(response).to have_http_status(:created)
    end
  end

  describe "join" do
    before do
      freeze_into_window(period("join/ip"))
      # These examples are about the per-IP volume limit; the wrong-code ban has its own examples below.
      stub_const("Rack::Attack::ROOM_MISSES", Rack::Attack::ROOM_MISSES.merge(maxretry: 10_000))
    end

    it "allows exactly the limit of lookups and rejects the next one" do
      limit("join/ip").times { lookup; expect(response).to have_http_status(:not_found) }

      lookup

      expect(response).to have_http_status(:too_many_requests)
    end

    it "counts lookups (GET) and joins (POST) together" do
      live_session = create(:live_session, :live)
      (limit("join/ip") / 2).times { lookup(live_session.room_code) }
      (limit("join/ip") / 2).times { post "/api/join/#{live_session.room_code}", params: { nickname: "Otter", avatar: Participant::AVATARS.first }, **from("203.0.113.10") }

      lookup(live_session.room_code)

      expect(response).to have_http_status(:too_many_requests)
    end

    it "is 429 for a real room as well as a wrong code (no hint which codes exist)" do
      live_session = create(:live_session, :live)
      limit("join/ip").times { lookup }

      lookup(live_session.room_code)

      expect(response).to have_http_status(:too_many_requests)
    end

    it "does not touch another IP, so a second venue can still join" do
      (limit("join/ip") + 1).times { lookup }

      lookup("ZZZZ", ip: "198.51.100.7")

      expect(response).to have_http_status(:not_found)
    end

    it "leaves the participant-token endpoints (me, update) alone" do
      live_session = create(:live_session, :live)
      _participant, token = join_as_participant(live_session)
      (limit("join/ip") + 1).times { lookup }

      get "/api/join/#{live_session.room_code}/me", headers: participant_headers(live_session, token)

      expect(response).to have_http_status(:ok)
    end

    it "starts over in the next minute" do
      (limit("join/ip") + 1).times { lookup }

      travel_to(period("join/ip").seconds.from_now)
      lookup

      expect(response).to have_http_status(:not_found)
    end

    it "does not throttle the other API endpoints for an IP that used up its joins" do
      (limit("join/ip") + 1).times { lookup }

      get "/api/auth/me", **from("203.0.113.10")

      expect(response).to have_http_status(:ok)
    end

    context "when over the limit" do
      before { (limit("join/ip") + 1).times { lookup } }

      include_examples "a 429 with Retry-After", "join/ip"
    end
  end

  describe "room-code guessing" do
    let(:misses) { Rack::Attack::ROOM_MISSES }
    let(:room) { create(:live_session, :live) }

    before { freeze_into_window(misses[:findtime].to_i) }

    it "answers wrong codes normally up to the limit, then refuses every lookup from that IP, real rooms included" do
      misses[:maxretry].times { |i| lookup(format("ZZ%02d", i % 100)); expect(response).to have_http_status(:not_found) }

      lookup(room.room_code)

      expect(response).to have_http_status(:too_many_requests)
      expect(json["error"]).to eq(Rack::Attack::RETRY_MESSAGE)
      expect(response.headers["Retry-After"]).to eq(misses[:bantime].to_i.to_s)
    end

    it "refuses joins (POST) too once banned, and counts wrong-code joins as misses" do
      misses[:maxretry].times { post "/api/join/ZZZZ", params: { nickname: "Otter" }, **from("203.0.113.10") }

      post "/api/join/#{room.room_code}", params: { nickname: "Otter", avatar: Participant::AVATARS.first }, **from("203.0.113.10")

      expect(response).to have_http_status(:too_many_requests)
      expect(room.participants.count).to eq(0)
    end

    it "does not count lookups of a real room (lower or upper case)" do
      (misses[:maxretry] + 5).times { lookup(room.room_code.downcase) }

      expect(response).to have_http_status(:ok)
    end

    it "leaves other IPs alone" do
      (misses[:maxretry] + 1).times { lookup }

      lookup(room.room_code, ip: "198.51.100.7")

      expect(response).to have_http_status(:ok)
    end

    it "bans for the ban time (Redis expires the ban key; the frozen clock can't move it)" do
      (misses[:maxretry] + 1).times { lookup }

      ban_keys = LiveStore.redis.keys("*allow2ban:ban:*")
      expect(ban_keys.size).to eq(1)
      expect(LiveStore.redis.ttl(ban_keys.first)).to be_within(5).of(misses[:bantime].to_i)
    end

    it "fails open when Redis is unreachable" do
      broken = ActiveSupport::Cache::RedisCacheStore.new(url: "redis://127.0.0.1:1/0", reconnect_attempts: 0, connect_timeout: 0.2,
                                                         error_handler: ->(**) { })
      allow(Rack::Attack.cache).to receive(:store).and_return(broken)

      (misses[:maxretry] + 1).times { lookup }
      lookup(room.room_code)

      expect(response).to have_http_status(:ok)
    end
  end

  describe "client IP behind kamal-proxy" do
    before { freeze_into_window(period("login/ip")) }

    it "uses the visitor's address from X-Forwarded-For when the proxy is on a private address" do
      limit("login/ip").times { |i| login(email: "u#{i}@example.com", ip: "203.0.113.10") }

      login(email: "x@example.com", ip: "203.0.113.10")
      expect(response).to have_http_status(:too_many_requests)

      login(email: "y@example.com", ip: "203.0.113.11")
      expect(response).to have_http_status(:unauthorized)
    end

    it "ignores a forged X-Forwarded-For prefix: the address the proxy appended is the one that counts" do
      limit("login/ip").times do |i|
        post "/api/auth/login", params: { email: "u#{i}@example.com", password: "x" },
                                env: { "REMOTE_ADDR" => proxy_addr }, headers: { "X-Forwarded-For" => "1.1.1.#{i}, 203.0.113.10" }
      end

      post "/api/auth/login", params: { email: "z@example.com", password: "x" },
                              env: { "REMOTE_ADDR" => proxy_addr }, headers: { "X-Forwarded-For" => "9.9.9.9, 203.0.113.10" }

      expect(response).to have_http_status(:too_many_requests)
    end

    it "ignores X-Forwarded-For from a client that did not come through a trusted proxy" do
      limit("login/ip").times do |i|
        post "/api/auth/login", params: { email: "u#{i}@example.com", password: "x" },
                                env: { "REMOTE_ADDR" => "203.0.113.10" }, headers: { "X-Forwarded-For" => "10.0.0.#{i}" }
      end

      post "/api/auth/login", params: { email: "z@example.com", password: "x" },
                              env: { "REMOTE_ADDR" => "203.0.113.10" }, headers: { "X-Forwarded-For" => "10.0.0.250" }

      expect(response).to have_http_status(:too_many_requests)
    end

    it "keys on the proxy's own address only if no forwarded header is sent (direct hit)" do
      limit("login/ip").times { |i| post "/api/auth/login", params: { email: "u#{i}@example.com", password: "x" }, env: { "REMOTE_ADDR" => "203.0.113.10" } }

      post "/api/auth/login", params: { email: "z@example.com", password: "x" }, env: { "REMOTE_ADDR" => "203.0.113.10" }

      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "next to the channel limits" do
    it "keeps Rack::Attack counters out of the keys LiveStore uses" do
      freeze_into_window(period("login/ip"))
      login

      expect(LiveStore.redis.keys("om:throttle:*")).to be_empty
      expect(LiveStore.redis.keys("om:attack:*")).not_to be_empty
    end

    it "does not use up the channel's per-second allowance, nor the other way round" do
      freeze_into_window(period("login/ip"))
      (limit("login/ip") + 1).times { |i| login(email: "user#{i}@example.com") }

      expect(LiveStore.allow?("respond:participant-1", limit: 1)).to be(true)
      expect(LiveStore.allow?("respond:participant-1", limit: 1)).to be(false) # the channel limiter still works on its own

      login(email: "fresh@example.com", ip: "198.51.100.7")
      expect(response).to have_http_status(:unauthorized)
    end

    it "flushing LiveStore throttles does not reset HTTP throttles" do
      freeze_into_window(period("login/ip"))
      (limit("login/ip") + 1).times { |i| login(email: "user#{i}@example.com") }
      LiveStore.redis.scan_each(match: "om:throttle:*") { |k| LiveStore.redis.del(k) }

      login(email: "next@example.com")

      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "failure and switches" do
    it "lets requests through when Redis is unreachable instead of failing the login" do
      broken = ActiveSupport::Cache::RedisCacheStore.new(url: "redis://127.0.0.1:1/0", reconnect_attempts: 0, connect_timeout: 0.2,
                                                         error_handler: ->(**) { })
      allow(Rack::Attack.cache).to receive(:store).and_return(broken)

      login

      expect(response).to have_http_status(:unauthorized)
    end

    it "does nothing when switched off (RACK_ATTACK_DISABLED, for load tests)" do
      freeze_into_window(period("login/ip"))
      Rack::Attack.enabled = false
      (limit("login/ip") + 3).times { |i| login(email: "user#{i}@example.com") }

      expect(response).to have_http_status(:unauthorized)
    ensure
      Rack::Attack.enabled = true
    end
  end
end
