require "rails_helper"

# The web client (web/src/lib/types.ts) depends on these exact payloads: same keys, same order, same value types.
# Written against the old `as_json` overrides and kept green through the Jbuilder move (WIP A2), so any drift fails here.
RSpec.describe "JSON payload contract", type: :request do
  let(:time_format) { /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z\z/ }
  let!(:host) { login_as_host(create(:account, name: "Ocean Host", email: "ocean@example.com")) }
  let(:live_session) { create(:live_session, :live, :with_groups, account: host, title: "Offsite") }
  let!(:block) { create(:timeline_block, :lobby, live_session:, position: 0, title: "Lobby", duration_estimate_sec: 600) }

  def block_payload(block)
    { "id" => block.id, "position" => 0, "block_type" => "LOBBY", "title" => "Lobby", "duration_estimate_sec" => 600, "config" => block.config }
  end

  def live_session_payload(live_session)
    {
      "id" => live_session.id, "title" => "Offsite", "room_code" => live_session.room_code, "status" => live_session.status,
      "active_block_index" => live_session.active_block_index, "settings" => live_session.settings,
      "created_at" => live_session.created_at.as_json, "updated_at" => live_session.updated_at.as_json,
      "blocks" => [ block_payload(block) ]
    }
  end

  describe "host (account)" do
    it "login, me and update return { host: { id, name, email, tier } }" do
      post "/api/auth/login", params: { email: "ocean@example.com", password: AuthHelpers::DEFAULT_PASSWORD }
      expect(json).to eq("host" => { "id" => host.id, "name" => "Ocean Host", "email" => "ocean@example.com", "tier" => "free" })
      expect(json["host"].keys).to eq(%w[id name email tier])

      get "/api/auth/me"
      expect(json.keys).to eq([ "host" ])
      expect(json["host"].keys).to eq(%w[id name email tier])

      patch "/api/account", params: { name: "Renamed" }
      expect(json["host"]).to include("name" => "Renamed")
      expect(json["host"].keys).to eq(%w[id name email tier])
    end

    it "signup returns 201 with the same shape" do
      post "/api/auth/signup", params: { name: "New", email: "new@example.com", password: "long-enough-pass" }
      expect(response).to have_http_status(:created)
      expect(json["host"].keys).to eq(%w[id name email tier])
    end
  end

  describe "host (live sessions)" do
    it "index, show, update, go_live and finish all return { live_session } in one shape" do
      get "/api/live_sessions"
      expect(json.keys).to eq([ "live_sessions" ])
      expect(json["live_sessions"]).to eq([ live_session_payload(live_session) ])
      expect(json["live_sessions"].first.keys).to eq(%w[id title room_code status active_block_index settings created_at updated_at blocks])
      expect(json["live_sessions"].first["created_at"]).to match(time_format)

      get "/api/live_sessions/#{live_session.id}"
      expect(json).to eq("live_session" => live_session_payload(live_session))

      patch "/api/live_sessions/#{live_session.id}", params: { title: "Offsite" }
      expect(json.keys).to eq([ "live_session" ])
      expect(json["live_session"].keys).to eq(%w[id title room_code status active_block_index settings created_at updated_at blocks])

      post "/api/live_sessions/#{live_session.id}/finish"
      expect(json["live_session"]).to include("status" => "COMPLETED")
      expect(json["live_session"].keys).to eq(%w[id title room_code status active_block_index settings created_at updated_at blocks])
    end

    it "create returns 201 with the default timeline blocks" do
      post "/api/live_sessions", params: { title: "Fresh" }

      expect(response).to have_http_status(:created)
      expect(json["live_session"]["blocks"].map { |b| b["block_type"] }).to eq(%w[LOBBY THIS_OR_THAT QNA FEEDBACK])
      expect(json["live_session"]["blocks"].first.keys).to eq(%w[id position block_type title duration_estimate_sec config])
    end

    it "go_live and update_blocks keep the shape" do
      live_session.update!(status: "COMPLETED") # one live session per host
      draft = create(:live_session, account: host)
      create(:timeline_block, :lobby, live_session: draft, position: 0)

      post "/api/live_sessions/#{draft.id}/go_live"
      expect(json["live_session"].keys).to eq(%w[id title room_code status active_block_index settings created_at updated_at blocks])

      put "/api/live_sessions/#{draft.id}/blocks", params: { blocks: [ { block_type: "BREAK", title: "Coffee", duration_estimate_sec: 300, config: {} } ] }
      expect(json["live_session"]["blocks"].first.keys).to eq(%w[id position block_type title duration_estimate_sec config])
    end

    it "block_results returns { block, results }" do
      get "/api/live_sessions/#{live_session.id}/blocks/#{block.id}/results"

      expect(json.keys).to eq(%w[block results])
      expect(json["block"]).to eq(block_payload(block))
    end
  end

  describe "cockpit snapshot (host)" do
    it "returns live_session, live, roster, qna and qna_queue" do
      create(:participant, live_session:, nickname: "A", avatar_icon: "🦦", group_code: "1", total_score: 40)
      create(:qna_question, live_session:, content: "Public one?", status: "APPROVED")
      create(:qna_question, :pending, live_session:, content: "Waiting?")

      get "/api/live_sessions/#{live_session.id}/live"

      expect(json.keys).to eq(%w[live_session live roster qna qna_queue])
      expect(json["live_session"]).to eq(live_session_payload(live_session))
      expect(json["roster"].keys).to eq(%w[count total participants])
      expect(json["roster"]["participants"].first.keys).to eq(%w[id nickname avatar total_score is_connected group])
      expect(json["roster"]["participants"].first).to include("nickname" => "A", "avatar" => "🦦", "total_score" => 40, "group" => "1")
      expect(json["qna"].keys).to eq(%w[questions spotlight])
      expect(json["qna"]["questions"].first.keys).to eq(%w[id content author upvotes status])
      expect(json["qna_queue"].keys).to eq([ "questions" ])
      expect(json["qna_queue"]["questions"].first.keys).to eq(%w[id content author upvotes status avatar created_at])
      expect(json["qna_queue"]["questions"].first["created_at"]).to match(time_format)
    end
  end

  describe "phone (join)" do
    it "show, create, me and update share the participant shape" do
      get "/api/join/#{live_session.room_code}"
      expect(json.keys).to eq(%w[room avatars groups])

      post "/api/join/#{live_session.room_code}", params: { nickname: "Pip", avatar: "🦊", group: "2" }
      expect(response).to have_http_status(:created)
      expect(json.keys).to eq(%w[participant room groups])
      expect(json["participant"]).to eq("id" => Participant.last.id, "nickname" => "Pip", "avatar" => "🦊", "total_score" => 0, "is_connected" => true, "group" => "2")
      expect(json["participant"].keys).to eq(%w[id nickname avatar total_score is_connected group])

      get "/api/join/#{live_session.room_code}/me"
      expect(json.keys).to eq(%w[participant room groups])
      expect(json["participant"].keys).to eq(%w[id nickname avatar total_score is_connected group])

      patch "/api/join/#{live_session.room_code}/me", params: { group: "1" }
      expect(json.keys).to eq([ "participant" ])
      expect(json["participant"]).to include("group" => "1")
    end
  end

  describe "broadcast fragments (stage, phone, host)" do
    it "keeps the roster, Q&A feed and Q&A queue shapes" do
      participant = create(:participant, live_session:, nickname: "A", avatar_icon: "🦦")
      create(:qna_question, live_session:, participant:, content: "Open?", status: "APPROVED")
      create(:qna_question, :pending, live_session:, participant:, content: "Waiting?", is_anonymous: true)

      expect(LiveBroadcast.roster_json(live_session)).to eq(
        count: 1, total: 1,
        participants: [ { id: participant.id, nickname: "A", avatar: "🦦", total_score: 0, is_connected: true, group: nil } ]
      )
      feed = LiveBroadcast.qna_feed_json(live_session)
      expect(feed.keys).to eq(%i[questions spotlight])
      expect(feed[:questions].first.keys).to eq(%i[id content author upvotes status])
      queue = LiveBroadcast.qna_queue_json(live_session)[:questions].first
      expect(queue.keys).to eq(%i[id content author upvotes status avatar created_at])
      expect(queue).to include(author: "Anonymous", avatar: nil)
    end
  end
end
