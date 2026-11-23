require "rails_helper"

RSpec.describe "Live sessions", type: :request do
  let!(:host) { login_as_host }

  describe "authentication and ownership" do
    it "401s every host endpoint when logged out" do
      post "/api/auth/logout"
      mine = create(:live_session, account: host)

      [
        [ :get, "/api/live_sessions" ], [ :post, "/api/live_sessions" ], [ :get, "/api/live_sessions/#{mine.id}" ],
        [ :patch, "/api/live_sessions/#{mine.id}" ], [ :delete, "/api/live_sessions/#{mine.id}" ],
        [ :put, "/api/live_sessions/#{mine.id}/blocks" ], [ :post, "/api/live_sessions/#{mine.id}/go_live" ],
        [ :post, "/api/live_sessions/#{mine.id}/finish" ], [ :get, "/api/live_sessions/#{mine.id}/live" ],
        [ :get, "/api/live_sessions/question_bank" ], [ :get, "/api/live_sessions/word_packs" ]
      ].each do |verb, path|
        public_send(verb, path)
        expect(response).to have_http_status(:unauthorized), "#{verb.upcase} #{path} returned #{response.status}"
      end
    end

    it "404s (not 403) for another host's live session, on every member route" do
      theirs = create(:live_session)
      create(:timeline_block, live_session: theirs, position: 0)

      get "/api/live_sessions/#{theirs.id}"
      expect(response).to have_http_status(:not_found)
      patch "/api/live_sessions/#{theirs.id}", params: { title: "Mine now" }
      expect(response).to have_http_status(:not_found)
      delete "/api/live_sessions/#{theirs.id}"
      expect(response).to have_http_status(:not_found)
      put "/api/live_sessions/#{theirs.id}/blocks", params: { blocks: [] }
      expect(response).to have_http_status(:not_found)
      post "/api/live_sessions/#{theirs.id}/go_live"
      expect(response).to have_http_status(:not_found)
      post "/api/live_sessions/#{theirs.id}/finish"
      expect(response).to have_http_status(:not_found)
      get "/api/live_sessions/#{theirs.id}/live"
      expect(response).to have_http_status(:not_found)

      expect(theirs.reload).to have_attributes(title: theirs.title, status: "DRAFT")
    end
  end

  describe "GET /api/live_sessions" do
    it "lists only my live sessions, most recently updated first, with their blocks" do
      older = create(:live_session, account: host, title: "Older")
      newer = create(:live_session, account: host, title: "Newer")
      create(:timeline_block, live_session: newer, position: 0)
      create(:live_session, title: "Not mine")
      older.update_columns(updated_at: 2.days.ago)

      get "/api/live_sessions"

      expect(json["live_sessions"].map { |s| s["title"] }).to eq(%w[Newer Older])
      expect(json["live_sessions"].first["blocks"].size).to eq(1)
      expect(json["live_sessions"].first.keys).to match_array(%w[id title room_code status active_block_index settings created_at updated_at blocks])
    end
  end

  describe "POST /api/live_sessions" do
    it "creates a draft with a 4-letter room code and the default 4-block timeline" do
      post "/api/live_sessions", params: { title: "  Q4 Offsite " }

      expect(response).to have_http_status(:created)
      live_session = json["live_session"]
      expect(live_session).to include("title" => "Q4 Offsite", "status" => "DRAFT", "active_block_index" => 0,
                             "settings" => { "allow_emoji_shower" => true, "collect_game_feedback" => true, "max_participants" => 150 })
      expect(live_session["room_code"]).to match(/\A[A-HJ-NP-Z2-9]{6}\z/)
      expect(live_session["blocks"].map { |b| b["block_type"] }).to eq(%w[LOBBY THIS_OR_THAT QNA FEEDBACK])
      expect(live_session["blocks"].map { |b| b["position"] }).to eq([ 0, 1, 2, 3 ])
      expect(live_session["blocks"].map { |b| b["duration_estimate_sec"] }).to eq([ 600, 300, 900, 300 ])
      expect(LiveSession.find(live_session["id"]).account).to eq(host)
    end

    it "fills each default block's config from the activity defaults" do
      post "/api/live_sessions", params: { title: "X" }

      this_or_that = json["live_session"]["blocks"].find { |b| b["block_type"] == "THIS_OR_THAT" }
      expect(this_or_that["config"]["questions"].size).to eq(3)
      expect(this_or_that["config"]["majority_rule"]).to be(true)
      feedback = json["live_session"]["blocks"].find { |b| b["block_type"] == "FEEDBACK" }
      expect(feedback["config"]["questions"].map { |q| q["id"] }).to eq(%w[overall best improve])
      expect(json["live_session"]["blocks"].first["config"]).to eq({})
    end

    it "requires a title" do
      post "/api/live_sessions", params: { title: " " }

      expect(response).to have_http_status(:unprocessable_content)
      expect(LiveSession.count).to eq(0)
    end

    it "rejects titles over 120 characters" do
      post "/api/live_sessions", params: { title: "a" * 121 }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "treats a missing title like a blank one (422, not 400)" do
      post "/api/live_sessions"

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "generates distinct room codes" do
      3.times { post "/api/live_sessions", params: { title: "S" } }

      expect(LiveSession.pluck(:room_code).uniq.size).to eq(3)
    end
  end

  describe "GET /api/live_sessions/:id" do
    it "returns the live session with ordered blocks" do
      live_session = create(:live_session, account: host)
      create(:timeline_block, live_session:, position: 1, title: "Second")
      create(:timeline_block, live_session:, position: 0, title: "First")

      get "/api/live_sessions/#{live_session.id}"

      expect(json["live_session"]["blocks"].map { |b| b["title"] }).to eq(%w[First Second])
    end

    it "404s with the friendly error for an unknown id" do
      get "/api/live_sessions/#{SecureRandom.uuid}"

      expect(response).to have_http_status(:not_found)
      expect(json["error"]).to eq("We couldn’t find that one. It may have drifted off.")
    end
  end

  describe "PATCH /api/live_sessions/:id" do
    let(:live_session) { create(:live_session, account: host) }

    it "renames" do
      patch "/api/live_sessions/#{live_session.id}", params: { title: " Renamed " }

      expect(json["live_session"]["title"]).to eq("Renamed")
    end

    it "rejects a blank title" do
      patch "/api/live_sessions/#{live_session.id}", params: { title: "" }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "merges only the permitted settings keys" do
      patch "/api/live_sessions/#{live_session.id}",
            params: { settings: { allow_emoji_shower: false, collect_game_feedback: false, max_participants: 40, evil: "x" } }, as: :json

      expect(live_session.reload.settings).to eq("allow_emoji_shower" => false, "collect_game_feedback" => false, "max_participants" => 40)
    end

    it "keeps existing settings when another key is patched" do
      live_session.update!(settings: { "max_participants" => 10 })

      patch "/api/live_sessions/#{live_session.id}", params: { settings: { allow_emoji_shower: false } }, as: :json

      expect(live_session.reload.settings).to eq("max_participants" => 10, "allow_emoji_shower" => false)
    end

    it "cleans groups: trims, caps code at 20 and name at 60, names default to Table <code>, drops blanks and case-insensitive duplicates" do
      groups = [ { code: " 1 ", name: "  Alpha " }, { code: "A" * 30 }, { code: "" }, { code: "x", name: "First x" }, { code: "X", name: "Dup" } ]

      patch "/api/live_sessions/#{live_session.id}", params: { settings: { groups: } }, as: :json

      expect(live_session.reload.groups).to eq([
        { "code" => "1", "name" => "Alpha" },
        { "code" => "A" * 20, "name" => "Table #{"A" * 20}" },
        { "code" => "x", "name" => "First x" }
      ])
    end

    it "caps groups at 60" do
      groups = Array.new(70) { |i| { code: "g#{i}" } }

      patch "/api/live_sessions/#{live_session.id}", params: { settings: { groups: } }, as: :json

      expect(live_session.reload.groups.size).to eq(60)
    end

    it "broadcasts STATE only when the live session is live and groups were sent" do
      patch "/api/live_sessions/#{live_session.id}", params: { settings: { groups: [ { code: "1" } ] } }, as: :json
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session))).to be_empty

      live_session.update!(status: "LIVE")
      patch "/api/live_sessions/#{live_session.id}", params: { settings: { allow_emoji_shower: false } }, as: :json
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session))).to be_empty

      patch "/api/live_sessions/#{live_session.id}", params: { settings: { groups: [ { code: "1" } ] } }, as: :json
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session)).map { |b| b[:event] }).to eq([ "STATE" ])
    end

    it "400s when settings is present but blank" do
      patch "/api/live_sessions/#{live_session.id}", params: { settings: "" }

      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "DELETE /api/live_sessions/:id" do
    it "destroys the live session and everything under it" do
      live_session = create(:live_session, account: host)
      block = create(:timeline_block, live_session:, position: 0)
      participant = create(:participant, live_session:)
      create(:response, timeline_block: block, participant:)
      create(:qna_question, live_session:, participant:)

      expect { delete "/api/live_sessions/#{live_session.id}" }
        .to change(LiveSession, :count).by(-1).and change(TimelineBlock, :count).by(-1)
        .and change(Participant, :count).by(-1).and change(Response, :count).by(-1).and change(QnaQuestion, :count).by(-1)
      expect(response).to have_http_status(:no_content)
    end

    it "refuses to delete a live session (409); the host ends it first" do
      live_session = create(:live_session, :live, account: host)

      delete "/api/live_sessions/#{live_session.id}"

      expect(response).to have_http_status(:conflict)
      expect(json["error"]).to eq("This session is live. End it before you delete it.")
      expect(LiveSession.exists?(live_session.id)).to be(true)
    end

    it "deletes a completed live session" do
      live_session = create(:live_session, :completed, account: host)

      delete "/api/live_sessions/#{live_session.id}"

      expect(response).to have_http_status(:no_content)
    end
  end

  describe "PUT /api/live_sessions/:id/blocks (update_blocks)" do
    let(:live_session) { create(:live_session, account: host) }
    let!(:a) { create(:timeline_block, :lobby, live_session:, position: 0, title: "A") }
    let!(:b) { create(:timeline_block, :qna, live_session:, position: 1, title: "B") }

    def put_blocks(blocks) = put("/api/live_sessions/#{live_session.id}/blocks", params: { blocks: }, as: :json)

    it "reorders blocks, keeping their ids" do
      put_blocks([ { id: b.id, block_type: "QNA", title: "B" }, { id: a.id, block_type: "LOBBY", title: "A" } ])

      expect(response).to have_http_status(:ok)
      expect(json["live_session"]["blocks"].map { |x| x["id"] }).to eq([ b.id, a.id ])
      expect(b.reload.position).to eq(0)
      expect(a.reload.position).to eq(1)
    end

    it "keeps responses on blocks that stay" do
      participant = create(:participant, live_session:)
      create(:response, timeline_block: a, participant:)

      put_blocks([ { id: a.id, block_type: "LOBBY", title: "A renamed" } ])

      expect(Response.where(timeline_block: a).count).to eq(1)
      expect(a.reload.title).to eq("A renamed")
    end

    it "deletes blocks that were left out, and their responses" do
      participant = create(:participant, live_session:)
      create(:response, timeline_block: b, participant:)

      expect { put_blocks([ { id: a.id, block_type: "LOBBY", title: "A" } ]) }
        .to change(TimelineBlock, :count).by(-1).and change(Response, :count).by(-1)
      expect(TimelineBlock.exists?(b.id)).to be(false)
    end

    it "creates new blocks (no id), defaulting duration to 300 and config to the activity defaults" do
      put_blocks([ { id: a.id, block_type: "LOBBY", title: "A" }, { block_type: "FEEDBACK", title: "Wrap" } ])

      created = json["live_session"]["blocks"].last
      expect(created).to include("block_type" => "FEEDBACK", "title" => "Wrap", "duration_estimate_sec" => 300, "position" => 1)
      expect(created["config"]["questions"].size).to eq(3)
    end

    it "keeps a custom config and duration when sent" do
      put_blocks([ { id: a.id, block_type: "WORD_CLOUD", title: "Cloud", duration_estimate_sec: 120, config: { mode: "poll", options: %w[x y] } } ])

      expect(json["live_session"]["blocks"].first).to include("duration_estimate_sec" => 120, "config" => { "mode" => "poll", "options" => %w[x y] })
    end

    it "falls back to the defaults when config is empty or not an object" do
      put_blocks([ { id: a.id, block_type: "WORD_CLOUD", title: "Cloud", config: {} }, { id: b.id, block_type: "SPEED_QUIZ", title: "Quiz", config: "junk" } ])

      expect(json["live_session"]["blocks"].first["config"]["mode"]).to eq("cloud")
      expect(json["live_session"]["blocks"].last["config"]["questions"].size).to eq(3)
    end

    it "can change a block's type in place, keeping the id" do
      put_blocks([ { id: a.id, block_type: "BREAK", title: "Coffee" } ])

      expect(a.reload.block_type).to eq("BREAK")
    end

    it "is all-or-nothing: one invalid block rolls everything back" do
      expect { put_blocks([ { id: a.id, block_type: "LOBBY", title: "Changed" }, { block_type: "NOPE", title: "Bad" } ]) }
        .not_to change { [ TimelineBlock.count, a.reload.title, b.reload.position ] }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "rejects a blank title and an out-of-range duration" do
      put_blocks([ { id: a.id, block_type: "LOBBY", title: " " } ])
      expect(response).to have_http_status(:unprocessable_content)

      put_blocks([ { id: a.id, block_type: "LOBBY", title: "A", duration_estimate_sec: 99_999 } ])
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "400s when blocks is missing" do
      put "/api/live_sessions/#{live_session.id}/blocks", params: {}, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(json["error"]).to eq("Something’s missing from that request (blocks).")
    end

    it "ignores ids that belong to another live session (creates a fresh block instead)" do
      foreign = create(:timeline_block, position: 0, title: "Foreign")

      put_blocks([ { id: foreign.id, block_type: "LOBBY", title: "Hijack" } ])

      expect(foreign.reload.title).to eq("Foreign")
      expect(live_session.timeline_blocks.reload.map(&:title)).to eq([ "Hijack" ])
    end

    it "clamps active_block_index into the new range" do
      live_session.update!(active_block_index: 1)

      put_blocks([ { id: a.id, block_type: "LOBBY", title: "A" } ])

      expect(live_session.reload.active_block_index).to eq(0)
    end

    it "keeps active_block_index when still in range" do
      live_session.update!(active_block_index: 1)

      put_blocks([ { id: a.id, block_type: "LOBBY", title: "A" }, { id: b.id, block_type: "QNA", title: "B" } ])

      expect(live_session.reload.active_block_index).to eq(1)
    end

    it "broadcasts STATE only while live" do
      put_blocks([ { id: a.id, block_type: "LOBBY", title: "A" } ])
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session))).to be_empty

      live_session.update!(status: "LIVE")
      put_blocks([ { id: a.id, block_type: "LOBBY", title: "A" } ])
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session)).map { |x| x[:event] }).to eq([ "STATE" ])
    end

    it "clears the timeline when the list is empty" do
      live_session.update!(active_block_index: 1)

      put_blocks([])

      expect(response).to have_http_status(:ok)
      expect(json["live_session"]["blocks"]).to eq([])
      expect(live_session.reload).to have_attributes(active_block_index: 0)
    end

    it "400s, changing nothing, when blocks is not a list of objects" do
      [ [ "x" ], [ { id: a.id, block_type: "LOBBY", title: "A" }, 7 ], { block_type: "LOBBY" }, "junk" ].each do |blocks|
        expect { put_blocks(blocks) }.not_to change { [ TimelineBlock.count, a.reload.title ] }
        expect(response).to have_http_status(:bad_request)
        expect(json["error"]).to eq("That timeline didn’t come through right. Refresh the page and try again.")
      end
    end

    it "422s when a plain field is sent as an object (dropped, then fails validation)" do
      put_blocks([ { id: a.id, block_type: { evil: 1 }, title: "A" } ])

      expect(response).to have_http_status(:unprocessable_content)
      expect(a.reload.block_type).to eq("LOBBY")
    end

    it "400s on a malformed JSON body" do
      put "/api/live_sessions/#{live_session.id}/blocks", params: "{not json", headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:bad_request)
      expect(json["error"]).to eq(ApplicationController::BAD_REQUEST_MESSAGE)
    end
  end

  describe "POST /api/live_sessions/:id/go_live" do
    let(:live_session) { create(:live_session, account: host) }

    before { create(:timeline_block, :lobby, live_session:, position: 0) }

    it "goes LIVE at block 0, step 0, no blackout, and broadcasts STATE with a fresh rev" do
      LiveStore.set_step(live_session, 5)
      LiveStore.set_blackout(live_session, true)

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(json["live_session"]).to include("status" => "LIVE", "active_block_index" => 0)
      expect(LiveStore.step(live_session)).to eq(0)
      expect(LiveStore.blackout?(live_session)).to be(false)
      state = broadcasts_to(LiveBroadcast.room_stream(live_session)).last
      expect(state).to include(event: "STATE", status: "LIVE", rev: 1, step: 0, blackout: false)
    end

    it "clears ended_at when a finished room goes live again" do
      live_session.update!(status: "COMPLETED", ended_at: 1.hour.ago)

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(live_session.reload.ended_at).to be_nil
    end

    it "resets a previously advanced live session back to block 0" do
      live_session.update!(active_block_index: 2)

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(live_session.reload.active_block_index).to eq(0)
    end

    it "refuses a second live session for the same host" do
      create(:live_session, :live, account: host)

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(response).to have_http_status(:unprocessable_content)
      expect(json["error"]).to eq("You’ve already got a session live. End that one before you launch another.")
      expect(live_session.reload.status).to eq("DRAFT")
    end

    it "allows another host to be live at the same time" do
      create(:live_session, :live)

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(response).to have_http_status(:ok)
    end

    it "leaves a running room alone when it is already live (no reset to block 0, no broadcast)" do
      create(:timeline_block, :qna, live_session:, position: 1)
      post "/api/live_sessions/#{live_session.id}/go_live"
      live_session.update!(active_block_index: 1)
      LiveStore.set_step(live_session, 2)
      sent = broadcasts_to(LiveBroadcast.room_stream(live_session)).size

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(response).to have_http_status(:ok)
      expect(json["live_session"]).to include("status" => "LIVE", "active_block_index" => 1)
      expect(LiveStore.step(live_session)).to eq(2)
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session)).size).to eq(sent)
    end

    it "can relaunch a completed live session" do
      live_session.update!(status: "COMPLETED")

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(live_session.reload.status).to eq("LIVE")
    end

    it "runs the first block's on_enter (deals Split Words when it is the opening block)" do
      live_session.timeline_blocks.destroy_all
      block = create(:timeline_block, :split_words, live_session:, position: 0)
      create_list(:participant, 4, live_session:)

      post "/api/live_sessions/#{live_session.id}/go_live"

      expect(Squad.where(timeline_block: block).count).to eq(1)
    end
  end

  describe "POST /api/live_sessions/:id/finish" do
    it "marks the live session COMPLETED and broadcasts STATE" do
      live_session = create(:live_session, :live, account: host)

      post "/api/live_sessions/#{live_session.id}/finish"

      expect(json["live_session"]["status"]).to eq("COMPLETED")
      expect(broadcasts_to(LiveBroadcast.room_stream(live_session)).last).to include(event: "STATE", status: "COMPLETED")
    end

    it "records when it ended (starts the attendee grace period, WIP B3)" do
      live_session = create(:live_session, :live, account: host)

      freeze_time do
        post "/api/live_sessions/#{live_session.id}/finish"

        expect(live_session.reload.ended_at).to eq(Time.current)
      end
    end

    it "does not require the live session to be live" do
      live_session = create(:live_session, account: host)

      post "/api/live_sessions/#{live_session.id}/finish"

      expect(live_session.reload.status).to eq("COMPLETED")
    end

    it "frees the host to go live with another live session" do
      first = create(:live_session, :live, account: host)
      second = create(:live_session, account: host)
      post "/api/live_sessions/#{first.id}/finish"

      post "/api/live_sessions/#{second.id}/go_live"

      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /api/live_sessions/:id/live" do
    it "returns the cockpit snapshot: live session, live state, roster, Q&A feed and queue" do
      live_session = create(:live_session, :live, account: host)
      create(:timeline_block, :lobby, live_session:, position: 0)
      p1 = create(:participant, live_session:, nickname: "On")
      create(:participant, :disconnected, live_session:, nickname: "Off")
      create(:qna_question, live_session:, participant: p1, content: "Approved one")
      create(:qna_question, :pending, live_session:, participant: p1, content: "Pending one")

      get "/api/live_sessions/#{live_session.id}/live"

      expect(json.keys).to match_array(%w[live_session live roster qna qna_queue])
      expect(json["live"]).to include("code" => live_session.room_code, "status" => "LIVE", "block_count" => 1)
      expect(json["roster"]).to include("count" => 1, "total" => 2)
      expect(json["qna"]["questions"].map { |q| q["content"] }).to eq([ "Approved one" ])
      expect(json["qna_queue"]["questions"].map { |q| q["content"] }).to eq([ "Pending one" ])
    end
  end

  describe "GET /api/live_sessions/:id/blocks/:block_id/results" do
    let(:live_session) { create(:live_session, account: host) }

    it "returns the tally for a normal block (step 0)" do
      block = create(:timeline_block, :this_or_that, live_session:, position: 0)
      create(:response, timeline_block: block, key: "q0", value: "A")

      get "/api/live_sessions/#{live_session.id}/blocks/#{block.id}/results"

      expect(json["block"]["id"]).to eq(block.id)
      expect(json["results"]).to include("question" => 0, "votes_a" => 1, "total_votes" => 1)
    end

    it "returns the full survey answers for FEEDBACK (cockpit-only view)" do
      block = create(:timeline_block, :feedback, live_session:, position: 0)
      create(:response, timeline_block: block, key: "survey", value: { "overall" => 5, "improve" => "More snacks" })

      get "/api/live_sessions/#{live_session.id}/blocks/#{block.id}/results"

      overall = json["results"].find { |q| q["id"] == "overall" }
      expect(overall).to include("average" => 5.0, "count" => 1)
      expect(json["results"].find { |q| q["id"] == "improve" }["answers"]).to eq([ "More snacks" ])
    end

    it "is null for a block with no tally (Q&A, lobby)" do
      block = create(:timeline_block, :qna, live_session:, position: 0)

      get "/api/live_sessions/#{live_session.id}/blocks/#{block.id}/results"

      expect(json["results"]).to be_nil
    end

    it "404s for a block of another live session" do
      block = create(:timeline_block, position: 0)

      get "/api/live_sessions/#{live_session.id}/blocks/#{block.id}/results"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/live_sessions/question_bank and /word_packs" do
    it "returns the This or That bank" do
      get "/api/live_sessions/question_bank"

      expect(json["questions"]).to be_present
      expect(json["questions"].first.keys).to include("topic", "a", "b")
    end

    it "returns word pack summaries without the full word lists" do
      get "/api/live_sessions/word_packs"

      pack = json["packs"].first
      expect(pack.keys).to match_array(%w[id name tribes sample])
      expect(pack["id"]).to eq("pack1")
      expect(pack["tribes"]).to be_a(Integer)
      expect(pack["sample"].size).to eq(3)
    end

    it "is not shadowed by the :id member routes" do
      get "/api/live_sessions/question_bank"

      expect(response).to have_http_status(:ok)
    end
  end
end
