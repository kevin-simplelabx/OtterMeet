require "rails_helper"

# Stream names and event payloads are the realtime protocol in README.md. The web app depends on every key here.
RSpec.describe LiveBroadcast do
  let(:live_session) { create(:live_session, :live) }
  let(:code) { live_session.room_code }

  describe "stream names" do
    it "follows ottermeet:<kind>:<CODE or id>" do
      participant = create(:participant, live_session: live_session)

      expect(described_class.room_stream(live_session)).to eq("ottermeet:live_session:#{code}")
      expect(described_class.stage_stream(live_session)).to eq("ottermeet:stage:#{code}")
      expect(described_class.host_stream(live_session)).to eq("ottermeet:host:#{live_session.id}")
      expect(described_class.participant_stream(participant)).to eq("ottermeet:participant:#{participant.id}")
    end
  end

  describe ".public_state" do
    it "is the full picture a screen needs, with block nil for an empty timeline" do
      state = described_class.public_state(live_session)

      expect(state).to eq(code:, title: live_session.title, status: "LIVE", rev: 0, blackout: false, block_index: 0, block_count: 0, block: nil,
                          step: 0, step_count: 1, activity: nil, allow_emoji_shower: true)
    end

    it "describes the active block, step and activity" do
      block = create(:timeline_block, :speed_quiz, live_session: live_session, position: 0, duration_estimate_sec: 240)
      LiveStore.set_step(live_session, 1)
      LiveStore.set_blackout(live_session, true)
      live_session.update!(settings: { "allow_emoji_shower" => false })

      state = described_class.public_state(live_session.reload)

      expect(state).to include(block: { id: block.id, block_type: "SPEED_QUIZ", title: block.title, duration_sec: 240 },
                               step: 1, step_count: 9, blackout: true, allow_emoji_shower: false,
                               activity: include(kind: "SPEED_QUIZ", phase: "reveal"))
    end

    it "builds the activity once for step_count and view" do
      create(:timeline_block, :speed_quiz, live_session: live_session, position: 0)
      allow(Activities).to receive(:for).and_call_original

      described_class.public_state(live_session.reload)

      expect(Activities).to have_received(:for).once
    end
  end

  describe ".state" do
    it "broadcasts STATE on the room stream with an incremented rev each time" do
      2.times { described_class.state(live_session) }

      expect(broadcasts_to(described_class.room_stream(live_session)).map { |b| [ b[:event], b[:rev] ] }).to eq([ [ "STATE", 1 ], [ "STATE", 2 ] ])
    end
  end

  describe ".tally" do
    it "does nothing without a block or when the activity has no tally" do
      described_class.tally(live_session, nil)
      described_class.tally(live_session, create(:timeline_block, :qna, live_session: live_session, position: 0))
      described_class.tally(live_session, create(:timeline_block, :lobby, live_session: live_session, position: 1))

      expect(broadcasts_to(described_class.stage_stream(live_session))).to be_empty
    end

    it "broadcasts TALLY to the stage stream with the block id, step and the activity's numbers" do
      block = create(:timeline_block, :this_or_that, live_session: live_session, position: 0)
      live_session.timeline_blocks.reset
      LiveStore.set_step(live_session, 2)

      described_class.tally(live_session, block)

      expect(broadcasts_to(described_class.stage_stream(live_session)).last).to include(event: "TALLY", block_id: block.id, step: 2, question: 1)
    end

    it "uses step 0 for a block that is not the active one (cockpit looking at another block)" do
      create(:timeline_block, :lobby, live_session: live_session, position: 0)
      other = create(:timeline_block, :this_or_that, live_session: live_session, position: 1)
      live_session.timeline_blocks.reset
      LiveStore.set_step(live_session, 3)

      described_class.tally(live_session, other)

      expect(broadcasts_to(described_class.stage_stream(live_session)).last).to include(step: 0, question: 0)
    end
  end

  describe ".mine_json / .mine / .mine_all" do
    let!(:block) { create(:timeline_block, :this_or_that, live_session: live_session, position: 0) }
    let!(:on) { create(:participant, live_session: live_session, total_score: 250) }
    let!(:off) { create(:participant, :disconnected, live_session: live_session) }

    it "is MINE with the block, step, own answers and score" do
      create(:response, timeline_block: block, participant: on, key: "q0", value: "A")
      live_session.timeline_blocks.reset

      expect(described_class.mine_json(live_session, on)).to eq(event: "MINE", block_id: block.id, step: 0, answers: { "q0" => "A" }, score: 250)
    end

    it "has block_id nil and no answers when the timeline is empty" do
      live_session.timeline_blocks.destroy_all
      live_session.reload

      expect(described_class.mine_json(live_session, on)).to eq(event: "MINE", block_id: nil, step: 0, answers: {}, score: 250)
    end

    it "mine broadcasts on that participant's own stream only" do
      live_session.timeline_blocks.reset
      described_class.mine(live_session, on)

      expect(broadcasts_to(described_class.participant_stream(on)).size).to eq(1)
      expect(broadcasts_to(described_class.room_stream(live_session))).to be_empty
    end

    it "mine_all reaches connected participants only" do
      live_session.timeline_blocks.reset
      described_class.mine_all(live_session)

      expect(broadcasts_to(described_class.participant_stream(on)).size).to eq(1)
      expect(broadcasts_to(described_class.participant_stream(off))).to be_empty
    end

    it "mine_all builds one activity for the whole room, and each phone still gets its own payload" do
      other = create(:participant, live_session: live_session)
      create(:response, timeline_block: block, participant: other, key: "q0", value: "B")
      live_session.timeline_blocks.reset
      allow(Activities).to receive(:for).and_call_original

      described_class.mine_all(live_session)

      expect(Activities).to have_received(:for).once
      expect(broadcasts_to(described_class.participant_stream(on)).first).to include(answers: {}, score: 250)
      expect(broadcasts_to(described_class.participant_stream(other)).first).to include(answers: { q0: "B" })
    end
  end

  describe ".roster_json / .roster" do
    it "counts connected vs total and lists everyone oldest first" do
      first = create(:participant, live_session: live_session, nickname: "A", created_at: 2.minutes.ago)
      create(:participant, :disconnected, live_session: live_session, nickname: "B", created_at: 1.minute.ago)

      json = described_class.roster_json(live_session)

      expect(json[:count]).to eq(1)
      expect(json[:total]).to eq(2)
      expect(json[:participants].map { |p| p[:nickname] }).to eq(%w[A B])
      expect(json[:participants].first).to eq(id: first.id, nickname: "A", avatar: first.avatar_icon, total_score: 0, is_connected: true, group: nil)
    end

    it "sends ROSTER to the host stream and CROWD (count + connected avatars) to the stage stream, nothing to the room" do
      create(:participant, live_session: live_session)
      create(:participant, :disconnected, live_session: live_session)

      described_class.roster(live_session)

      expect(broadcasts_to(described_class.host_stream(live_session)).last).to include(event: "ROSTER", count: 1, total: 2)
      crowd = broadcasts_to(described_class.stage_stream(live_session)).last
      expect(crowd).to include(event: "CROWD", count: 1)
      expect(crowd[:avatars].size).to eq(1)
      expect(broadcasts_to(described_class.room_stream(live_session))).to be_empty
    end

    it "shows at most the latest 60 avatars on the crowd screen" do
      create_list(:participant, 65, live_session: live_session)

      described_class.roster(live_session)

      expect(broadcasts_to(described_class.stage_stream(live_session)).last).to include(count: 65)
      expect(broadcasts_to(described_class.stage_stream(live_session)).last[:avatars].size).to eq(60)
    end

    it "mark_roster_dirty queues the roster for LiveTicker instead of broadcasting" do
      2.times { described_class.mark_roster_dirty(live_session) }

      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to eq([ "#{live_session.id}:roster" ])
      expect(broadcasts_to(described_class.host_stream(live_session))).to be_empty
    end
  end

  describe "Q&A" do
    it "qna_feed_json lists approved and answered questions only, capped at 50, with the spotlight" do
      create_list(:qna_question, 52, live_session: live_session)
      create(:qna_question, :pending, live_session: live_session)
      question = live_session.qna_questions.first
      LiveStore.set_spotlight(live_session, question.id)

      feed = described_class.qna_feed_json(live_session)

      expect(feed[:questions].size).to eq(50)
      expect(feed[:spotlight]).to eq(question.id)
      expect(feed[:questions].first.keys).to eq(%i[id content author upvotes status])
    end

    it "hides the author of anonymous questions, and shows nicknames otherwise" do
      named = create(:qna_question, live_session: live_session, content: "Named")
      create(:qna_question, :anonymous, live_session: live_session, content: "Anon")

      feed = described_class.qna_feed_json(live_session)[:questions]

      expect(feed.find { |q| q[:content] == "Named" }[:author]).to eq(named.participant.nickname)
      expect(feed.find { |q| q[:content] == "Anon" }[:author]).to eq("Anonymous")
    end

    it "qna_queue_json is pending questions oldest first with the host-only extras (avatar, created_at)" do
      create(:qna_question, :pending, live_session: live_session, content: "Later", created_at: 1.minute.ago)
      earlier = create(:qna_question, :pending, live_session: live_session, content: "Earlier", created_at: 5.minutes.ago)
      create(:qna_question, :pending, :anonymous, live_session: live_session, content: "Anon", created_at: 3.minutes.ago)

      queue = described_class.qna_queue_json(live_session)[:questions]

      expect(queue.map { |q| q[:content] }).to eq(%w[Earlier Anon Later])
      expect(queue.first).to include(avatar: earlier.participant.avatar_icon)
      expect(queue.find { |q| q[:content] == "Anon" }[:avatar]).to be_nil
    end

    it "qna sends the feed to the room and the queue to the host" do
      described_class.qna(live_session)

      expect(broadcasts_to(described_class.room_stream(live_session)).map { |b| b[:event] }).to eq([ "QNA_FEED" ])
      expect(broadcasts_to(described_class.host_stream(live_session)).map { |b| b[:event] }).to eq([ "QNA_QUEUE" ])
    end

    it "mark_qna_dirty flags the Q&A feed for the ticker" do
      described_class.mark_qna_dirty(live_session)

      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to eq([ "#{live_session.id}:qna" ])
    end
  end

  describe ".feedback_prompt" do
    it "tells every phone which game just ended and what tags to offer" do
      block = create(:timeline_block, :speed_quiz, live_session: live_session, position: 0, title: "Quiz")

      described_class.feedback_prompt(live_session, block)

      expect(broadcasts_to(described_class.room_stream(live_session)).last)
        .to eq(event: "FEEDBACK_PROMPT", block_id: block.id, title: "Quiz", tags: GameFeedback::TAGS)
    end
  end

  describe ".emoji_burst" do
    it "goes to the stage stream of the room code" do
      described_class.emoji_burst(code, [ { emoji: "🔥" } ])

      expect(broadcasts_to("ottermeet:stage:#{code}")).to eq([ { event: "EMOJI_BURST", particles: [ { emoji: "🔥" } ] } ])
    end
  end

  describe "MINE in bulk (WIP C2)" do
    let!(:block) { create(:timeline_block, :speed_quiz, live_session: live_session, position: 0) }
    let!(:crowd) { create_list(:participant, 12, live_session: live_session) }

    before { live_session.timeline_blocks.reset }

    it "sends the score as it is in the database, not as the object remembers it" do
      mine = crowd.first
      mine.update_columns(total_score: 700)
      stale = Participant.find(mine.id).tap { |p| p.total_score = 1 }

      expect(described_class.mine_json(live_session, stale)).to include(score: 700)
      described_class.mine(live_session, stale)
      expect(broadcasts_to(described_class.participant_stream(mine)).last).to include(score: 700)
    end

    it "mine_all runs the same queries for 2 phones as for 12" do
      Participant.where(id: crowd.drop(2).map(&:id)).update_all(is_connected: false)
      live_session.timeline_blocks.reset
      few = sql_queries { described_class.mine_all(live_session) }.size
      Participant.where(id: crowd.map(&:id)).update_all(is_connected: true)
      live_session.timeline_blocks.reset
      many = sql_queries { described_class.mine_all(live_session) }.size

      expect(many).to eq(few)
      expect(many).to be <= 4
    end

    it "mine_many reaches only the people listed, each with their own payload" do
      chosen = crowd.first(2)
      chosen.each_with_index { |p, i| p.update_columns(total_score: (i + 1) * 100) }

      described_class.mine_many(live_session, chosen)

      expect(chosen.map { |p| broadcasts_to(described_class.participant_stream(p)).last[:score] }).to eq([ 100, 200 ])
      expect(broadcasts_to(described_class.participant_stream(crowd.last))).to be_empty
    end

    it "mine_many with nobody does nothing" do
      expect(sql_queries { described_class.mine_many(live_session, []) }).to be_empty
    end

    it "gives a room with no active block a plain MINE" do
      live_session.timeline_blocks.destroy_all
      live_session.reload

      described_class.mine_all(live_session)

      expect(broadcasts_to(described_class.participant_stream(crowd.first)).last).to include(event: "MINE", block_id: nil, answers: {})
    end
  end
end
