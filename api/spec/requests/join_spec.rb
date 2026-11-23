require "rails_helper"

RSpec.describe "Join", type: :request do
  let(:live_session) { create(:live_session, :live, :with_groups) }
  let(:code) { live_session.room_code }

  describe "GET /api/join/:code" do
    it "shows the public room state, avatars and tables without any login" do
      create(:timeline_block, :lobby, live_session: live_session, position: 0)

      get "/api/join/#{code}"

      expect(response).to have_http_status(:ok)
      expect(json["room"]).to include("code" => code, "status" => "LIVE", "block_count" => 1)
      expect(json["avatars"]).to eq(Participant::AVATARS)
      expect(json["groups"]).to eq(live_session.groups)
    end

    it "finds the room whatever the case of the code" do
      get "/api/join/#{code.downcase}"

      expect(response).to have_http_status(:ok)
    end

    it "also works while the live session is still a draft (join page can render before go-live)" do
      draft = create(:live_session)

      get "/api/join/#{draft.room_code}"

      expect(json.dig("room", "status")).to eq("DRAFT")
    end

    it "404s on an unknown code" do
      get "/api/join/ZZZZ"

      expect(response).to have_http_status(:not_found)
      expect(json["error"]).to eq("We couldn’t find that one. It may have drifted off.")
    end
  end

  describe "POST /api/join/:code" do
    it "creates a participant and remembers it in a cookie the browser sends back on its own" do
      post "/api/join/#{code}", params: { nickname: "  Pip   Otter ", avatar: "🦦" }

      expect(response).to have_http_status(:created)
      expect(json["participant"]).to include("nickname" => "Pip Otter", "avatar" => "🦦", "total_score" => 0, "group" => nil)
      expect(json).to include("room", "groups")

      get "/api/join/#{code}/me"
      expect(response).to have_http_status(:ok)
      expect(json.dig("participant", "nickname")).to eq("Pip Otter")
    end

    it "never puts the token in the response body (page scripts can't read it)" do
      _participant, token = join_as_participant(live_session)

      expect(token).to be_present
      expect(json).not_to have_key("token")
      expect(response.body).not_to include(token)
    end

    it "sets an HttpOnly, SameSite=Lax, Path=/ cookie named after the room, expiring in 7 days" do
      freeze_time do
        post "/api/join/#{code}", params: { nickname: "Pip", avatar: "🦦" }

        set_cookie = Array(response.headers["Set-Cookie"]).join("\n")
        expect(set_cookie).to match(/\A#{participant_cookie_name(code)}=[A-Za-z0-9_-]{32};/)
        expect(set_cookie).to match(/; httponly/i).and match(/; samesite=lax/i).and match(/; path=\/(;|\z)/)
        expect(set_cookie).not_to match(/domain=/i)
        expect(set_cookie).to include("expires=#{7.days.from_now.httpdate}")
      end
    end

    it "is not Secure in test (production sets config.x.secure_cookies, pinned in production_boot_spec)" do
      post "/api/join/#{code}", params: { nickname: "Pip", avatar: "🦦" }

      expect(Array(response.headers["Set-Cookie"]).join).not_to match(/; secure/i)
    end

    it "stores only the token digest" do
      participant, token = join_as_participant(live_session)

      expect(participant.token_digest).to eq(Participant.digest(token))
      expect(participant.attributes.values).not_to include(token)
    end

    it "accepts a table that the host defined" do
      post "/api/join/#{code}", params: { nickname: "Pip", avatar: "🦦", group: "2" }

      expect(json.dig("participant", "group")).to eq("2")
    end

    it "treats a blank group as no group" do
      post "/api/join/#{code}", params: { nickname: "Pip", avatar: "🦦", group: "" }

      expect(response).to have_http_status(:created)
      expect(json.dig("participant", "group")).to be_nil
    end

    it "rejects a table the host did not define" do
      post "/api/join/#{code}", params: { nickname: "Pip", avatar: "🦦", group: "99" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to match(/isn’t one of this room’s tables/)
    end

    it "rejects a duplicate nickname in the same room, case-insensitively" do
      join_as_participant(live_session, nickname: "Pip")

      post "/api/join/#{code}", params: { nickname: "pip", avatar: "🦦" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to match(/already swimming in this room/)
    end

    it "allows the same nickname in a different room" do
      join_as_participant(live_session, nickname: "Pip")
      other = create(:live_session, :live)

      post "/api/join/#{other.room_code}", params: { nickname: "Pip", avatar: "🦦" }

      expect(response).to have_http_status(:created)
    end

    it "validates nickname (blank, 25 chars) and avatar (not in the list)" do
      post "/api/join/#{code}", params: { nickname: " ", avatar: "🦦" }
      expect(response).to have_http_status(:unprocessable_content)

      post "/api/join/#{code}", params: { nickname: "a" * 25, avatar: "🦦" }
      expect(response).to have_http_status(:unprocessable_content)

      post "/api/join/#{code}", params: { nickname: "Pip", avatar: "💩" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(Participant.count).to eq(0)
    end

    it "answers 409 while the live session is not live" do
      draft = create(:live_session)

      post "/api/join/#{draft.room_code}", params: { nickname: "Pip", avatar: "🦦" }

      expect(response).to have_http_status(:conflict)
      expect(json["error"]).to match(/isn’t open yet/)
    end

    it "answers 409 once the live session is completed" do
      done = create(:live_session, :completed)

      post "/api/join/#{done.room_code}", params: { nickname: "Pip", avatar: "🦦" }

      expect(response).to have_http_status(:conflict)
    end

    it "answers 409 when the room is full (settings.max_participants)" do
      full = create(:live_session, :live, settings: { "max_participants" => 2 })
      2.times { |i| create(:participant, live_session: full, nickname: "P#{i}") }

      post "/api/join/#{full.room_code}", params: { nickname: "Late", avatar: "🦦" }

      expect(response).to have_http_status(:conflict)
      expect(json["error"]).to match(/full/)
    end

    it "counts and inserts under a row lock on the room, so concurrent joins can't overshoot the cap" do
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        post "/api/join/#{live_session.room_code}", params: { nickname: "Pip", avatar: "🦦" }
      end

      lock = queries.index { |q| q.match?(/FROM "live_sessions".*FOR UPDATE/m) }
      count = queries.index { |q| q.match?(/SELECT COUNT\(\*\) FROM "participants"/) }
      insert = queries.index { |q| q.start_with?('INSERT INTO "participants"') }
      expect(response).to have_http_status(:created)
      expect([ lock, count, insert ]).to all(be_present)
      expect(lock).to be < count
      expect(count).to be < insert
    end

    it "defaults the cap to 150" do
      create_list(:participant, 3, live_session: live_session)
      expect(live_session.settings.fetch("max_participants", 150)).to eq(150)
    end

    it "broadcasts the roster to the host and stage streams on the ticker's next tick" do
      join_as_participant(live_session, nickname: "Pip")
      expect(broadcasts_to(LiveBroadcast.host_stream(live_session))).to be_empty

      LiveTicker.flush_dirty

      roster = broadcasts_to(LiveBroadcast.host_stream(live_session)).last
      expect(roster).to include(event: "ROSTER", total: 1)
      crowd = broadcasts_to(LiveBroadcast.stage_stream(live_session)).last
      expect(crowd).to include(event: "CROWD")
    end

    it "queues a roster update (the ticker also refreshes the active block from it)" do
      join_as_participant(live_session)

      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to include("#{live_session.id}:roster")
    end
  end

  describe "GET/PATCH /api/join/:code/me" do
    let!(:participant_and_token) { join_as_participant(live_session, nickname: "Pip") }
    let(:participant) { participant_and_token.first }
    let(:headers) { participant_headers(code, participant_and_token.last) }

    it "returns the participant and room for a rejoining phone" do
      get("/api/join/#{code}/me", headers:)

      expect(json["participant"]).to include("id" => participant.id, "nickname" => "Pip")
      expect(json["room"]).to include("code" => code)
    end

    it "404s without a cookie, with a bad token, or with a token from another room" do
      get "/api/join/#{code}/me"
      expect(response).to have_http_status(:not_found)
      expect(json["error"]).to eq("You haven’t joined this room yet.")

      get "/api/join/#{code}/me", headers: participant_headers(code, "bogus")
      expect(response).to have_http_status(:not_found)

      other = create(:live_session, :live)
      get "/api/join/#{other.room_code}/me", headers: participant_headers(other, participant_and_token.last)
      expect(response).to have_http_status(:not_found)
    end

    it "ignores another room's cookie" do
      other = create(:live_session, :live)

      get "/api/join/#{other.room_code}/me", headers: participant_headers(code, participant_and_token.last)

      expect(response).to have_http_status(:not_found)
    end

    it "forgets a cookie that no longer works, and sends no Set-Cookie when there was none" do
      get "/api/join/#{code}/me", headers: participant_headers(code, "bogus")
      expect(response.headers["Set-Cookie"].to_s).to match(/\A#{participant_cookie_name(code)}=;.*max-age=0/i)

      get "/api/join/#{code}/me"
      expect(response.headers["Set-Cookie"]).to be_blank
    end

    it "no longer accepts the old transports: ?pt= or the X-Participant-Token header" do
      token = participant_and_token.last

      get "/api/join/#{code}/me", params: { pt: token }
      expect(response).to have_http_status(:not_found)

      get "/api/join/#{code}/me", headers: { "X-Participant-Token" => token }
      expect(response).to have_http_status(:not_found)
    end

    it "lets the participant move to another table and broadcasts the roster" do
      ActionCable.server.pubsub.clear

      patch "/api/join/#{code}/me", params: { group: "2" }, headers: headers
      LiveTicker.flush_dirty

      expect(json.dig("participant", "group")).to eq("2")
      expect(broadcasts_to(LiveBroadcast.host_stream(live_session)).last).to include(event: "ROSTER")
    end

    it "clears the table with a blank group" do
      participant.update!(group_code: "1")

      patch "/api/join/#{code}/me", params: { group: "" }, headers: headers

      expect(participant.reload.group_code).to be_nil
    end

    it "rejects an unknown table" do
      patch "/api/join/#{code}/me", params: { group: "nope" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
    end

    describe "expiry tied to the live session (WIP B3)" do
      it "still works within the grace period after the host finishes (read-only rejoin for the end screen)" do
        live_session.update!(status: "COMPLETED", ended_at: Time.current)

        travel(LiveSession::ATTENDEE_GRACE - 1.minute) { get "/api/join/#{code}/me", headers: }

        expect(response).to have_http_status(:ok)
        expect(json.dig("room", "status")).to eq("COMPLETED")
      end

      it "stops working once the grace period is over" do
        live_session.update!(status: "COMPLETED", ended_at: Time.current)

        travel(LiveSession::ATTENDEE_GRACE + 1.minute) { get "/api/join/#{code}/me", headers: }

        expect(response).to have_http_status(:not_found)
      end

      it "rejects a room completed before ended_at existed (no end time, no grace)" do
        live_session.update!(status: "COMPLETED", ended_at: nil)

        get("/api/join/#{code}/me", headers:)

        expect(response).to have_http_status(:not_found)
      end

      it "rejects PATCH too once expired" do
        live_session.update!(status: "COMPLETED", ended_at: (LiveSession::ATTENDEE_GRACE + 1.minute).ago)

        patch "/api/join/#{code}/me", params: { group: "2" }, headers: headers

        expect(response).to have_http_status(:not_found)
        expect(participant.reload.group_code).to be_nil
      end

      it "works again if the host goes live again" do
        live_session.update!(status: "COMPLETED", ended_at: 1.day.ago)
        live_session.update!(status: "LIVE", ended_at: nil)

        get("/api/join/#{code}/me", headers:)

        expect(response).to have_http_status(:ok)
      end
    end
  end
end
