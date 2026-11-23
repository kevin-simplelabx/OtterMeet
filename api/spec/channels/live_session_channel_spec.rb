require "rails_helper"

# Characterizes the realtime protocol in README.md ("Live protocol"). Written before WIP A1 (split of
# LiveSessionChannel/Activities) and A3 (rename to LiveSession): behaviour, stream names and event payloads must
# stay the same unless a refactor says otherwise.
RSpec.describe LiveSessionChannel, type: :channel do
  let(:host) { create(:account) }
  let(:live_session) { create(:live_session, :live, account: host) }
  let(:code) { live_session.room_code }
  let(:room) { LiveBroadcast.room_stream(live_session) }
  let(:stage) { LiveBroadcast.stage_stream(live_session) }
  let(:host_stream) { LiveBroadcast.host_stream(live_session) }

  def events(stream) = broadcasts_to(stream).map { |b| b[:event] }
  def sent(event) = transmissions.select { |t| t["event"] == event }
  # `transmissions` returns a decoded copy, so clear the connection's own list.
  def clear_transmissions = connection.transmissions.clear
  def as_participant(participant) = stub_connection(account: nil, participant:)
  def as_host(account = host) = stub_connection(account:, participant: nil)

  def timeline(*types)
    types.each_with_index.map { |type, i| create(:timeline_block, type, live_session: live_session, position: i) }.tap { live_session.timeline_blocks.reset }
  end

  describe "#subscribed" do
    context "as a participant" do
      let!(:me) { create(:participant, :disconnected, live_session: live_session, nickname: "Pip") }

      before do
        timeline(:lobby)
        as_participant(me)
      end

      it "streams the room and the participant's own stream, but not stage or host" do
        subscribe(room_code: code)

        expect(subscription).to be_confirmed
        expect(subscription).to have_stream_from(room)
        expect(subscription).to have_stream_from(LiveBroadcast.participant_stream(me))
        expect(subscription).not_to have_stream_from(stage)
        expect(subscription).not_to have_stream_from(host_stream)
      end

      it "sends the block at the live position after the host reorders the timeline (blocks come back in position order)" do
        live_session.timeline_blocks.destroy_all
        first, second, third, fourth = timeline(:lobby, :this_or_that, :qna, :feedback)
        # Swap the first two the way the builder does. Updated rows move to the end of the table's heap, so a join
        # without ORDER BY returns them last (the WIP C6 e2e run caught phones landing on the wrong block).
        Timelines::UpdateBlocks.call(live_session, [ second, first, third, fourth ].map { |b| { id: b.id, block_type: b.block_type, title: b.title, config: b.config } })
        live_session.update!(status: "LIVE", active_block_index: 0)

        subscribe(room_code: code)

        expect(sent("STATE").last).to include("block_index" => 0, "block" => include("id" => second.id, "block_type" => "THIS_OR_THAT"))
      end

      it "accepts a lowercase room code" do
        subscribe(room_code: code.downcase)

        expect(subscription).to be_confirmed
      end

      it "marks the participant connected and leaves the roster to the ticker's next tick" do
        subscribe(room_code: code)

        expect(me.reload).to have_attributes(is_connected: true)
        expect(me.last_seen_at).to be_within(5.seconds).of(Time.current)
        expect(events(host_stream)).not_to include("ROSTER")

        LiveTicker.flush_dirty

        expect(broadcasts_to(host_stream).last).to include(event: "ROSTER", count: 1, total: 1)
        expect(events(stage)).to include("CROWD")
      end

      it "sends one ROSTER and one CROWD for a crowd arriving within one tick (WIP C1)" do
        others = create_list(:participant, 29, :disconnected, live_session: live_session)
        [ me, *others ].each do |participant|
          as_participant(participant)
          subscribe(room_code: code)
        end
        roster_queries = 0
        counter = ->(*, payload) { roster_queries += 1 if payload[:sql].match?(/FROM "participants".*ORDER BY "participants"."created_at"/) }

        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { LiveTicker.flush_dirty }

        expect(events(host_stream).count("ROSTER")).to eq(1)
        expect(events(stage).count("CROWD")).to eq(1)
        expect(broadcasts_to(host_stream).last).to include(count: 30, total: 30)
        expect(roster_queries).to eq(1)
      end

      it "transmits MINE, QNA_FEED (with upvoted ids) and STATE, in that order" do
        subscribe(room_code: code)

        expect(transmissions.map { |t| t["event"] }).to eq(%w[MINE QNA_FEED STATE])
        expect(sent("QNA_FEED").first).to include("questions" => [], "upvoted" => [])
        expect(sent("STATE").first).to include("code" => code, "status" => "LIVE", "rev" => 0, "step" => 0, "block_count" => 1)
      end

      it "includes the questions this participant already upvoted" do
        question = create(:qna_question, live_session: live_session)
        create(:qna_upvote, qna_question: question, participant: me)

        subscribe(room_code: code)

        expect(sent("QNA_FEED").first["upvoted"]).to eq([ question.id ])
      end

      it "hands a rejoining phone its own answers in MINE" do
        block = live_session.active_block
        create(:response, timeline_block: block, participant: me, key: "choice", value: "1")

        subscribe(room_code: code)

        expect(sent("MINE").first).to include("block_id" => block.id, "answers" => { "choice" => "1" }, "score" => 0)
      end

      it "rejects a participant from a different room" do
        other = create(:live_session, :live)

        subscribe(room_code: other.room_code)

        expect(subscription).to be_rejected
      end

      it "rejects an unknown room" do
        subscribe(room_code: "ZZZZ")

        expect(subscription).to be_rejected
      end

      it "rejects a missing room code" do
        subscribe

        expect(subscription).to be_rejected
      end

      it "still accepts the participant once the live session is completed (they see the end screen)" do
        live_session.update!(status: "COMPLETED")

        subscribe(room_code: code)

        expect(subscription).to be_confirmed
        expect(sent("STATE").first).to include("status" => "COMPLETED")
      end
    end

    context "as the host" do
      before do
        timeline(:lobby, :qna)
        as_host
      end

      it "streams room and stage, plus the host stream for role host" do
        subscribe(room_code: code, role: "host")

        expect(subscription).to be_confirmed
        expect(subscription).to have_stream_from(room)
        expect(subscription).to have_stream_from(stage)
        expect(subscription).to have_stream_from(host_stream)
      end

      it "gives the stage role no host stream and no vetting queue" do
        subscribe(room_code: code, role: "stage")

        expect(subscription).to have_stream_from(room)
        expect(subscription).to have_stream_from(stage)
        expect(subscription).not_to have_stream_from(host_stream)
        expect(sent("QNA_QUEUE")).to be_empty
      end

      it "treats an omitted role as stage" do
        subscribe(room_code: code)

        expect(subscription).not_to have_stream_from(host_stream)
      end

      it "transmits QNA_FEED, QNA_QUEUE (host only) and STATE" do
        create(:qna_question, :pending, live_session: live_session, content: "Vet me")

        subscribe(room_code: code, role: "host")

        expect(transmissions.map { |t| t["event"] }).to eq(%w[QNA_FEED QNA_QUEUE STATE])
        expect(sent("QNA_QUEUE").first["questions"].map { |q| q["content"] }).to eq([ "Vet me" ])
        expect(sent("QNA_FEED").first).not_to have_key("upvoted")
      end

      it "pushes a fresh TALLY of the active block to the stage stream (for blocks that have one)" do
        live_session.timeline_blocks.destroy_all
        create(:timeline_block, :this_or_that, live_session: live_session, position: 0)

        subscribe(room_code: code, role: "host")

        expect(broadcasts_to(stage).last).to include(event: "TALLY", step: 0, votes_a: 0, votes_b: 0)
      end

      it "does not mark anyone connected or queue a roster" do
        subscribe(room_code: code, role: "host")

        expect(events(host_stream)).not_to include("ROSTER")
        expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).not_to include("#{live_session.id}:roster")
      end

      it "rejects a host who does not own the live session" do
        as_host(create(:account))

        subscribe(room_code: code, role: "host")

        expect(subscription).to be_rejected
      end

      it "works while the live session is a draft" do
        draft = create(:live_session, account: host)

        subscribe(room_code: draft.room_code, role: "host")

        expect(subscription).to be_confirmed
        expect(sent("STATE").first).to include("status" => "DRAFT")
      end
    end

    context "with both identities on the connection" do
      it "takes the participant path when the participant belongs to this room" do
        timeline(:lobby)
        me = create(:participant, live_session: live_session)
        stub_connection(account: host, participant: me)

        subscribe(room_code: code, role: "host")

        expect(subscription).to have_stream_from(LiveBroadcast.participant_stream(me))
        expect(subscription).not_to have_stream_from(host_stream)
      end

      it "falls back to host when the participant belongs to another room" do
        stranger = create(:participant)
        stub_connection(account: host, participant: stranger)

        subscribe(room_code: code, role: "host")

        expect(subscription).to have_stream_from(host_stream)
      end
    end

    context "with neither identity" do
      it "rejects" do
        stub_connection(account: nil, participant: nil)

        subscribe(room_code: code)

        expect(subscription).to be_rejected
      end
    end
  end

  describe "#unsubscribed" do
    it "marks a participant disconnected and rebroadcasts the roster on the next tick" do
      me = create(:participant, live_session: live_session)
      as_participant(me)
      subscribe(room_code: code)
      LiveTicker.flush_dirty
      ActionCable.server.pubsub.clear

      unsubscribe
      LiveTicker.flush_dirty

      expect(me.reload.is_connected).to be(false)
      expect(broadcasts_to(host_stream).last).to include(event: "ROSTER", count: 0, total: 1)
    end

    it "does nothing for a host" do
      as_host
      subscribe(room_code: code, role: "host")
      ActionCable.server.pubsub.clear

      unsubscribe

      expect(broadcasts_to(host_stream)).to be_empty
    end
  end

  describe "attendee actions" do
    let!(:me) { create(:participant, live_session: live_session, nickname: "Pip") }

    before { as_participant(me) }

    describe "send_reaction" do
      before { subscribe(room_code: code) }

      def reactions = LiveStore.redis.lrange(LiveStore.key("reactions", code), 0, -1).map { |r| JSON.parse(r) }

      it "queues a known emoji for the next stage flush" do
        perform :send_reaction, { "emoji" => "🔥" }

        expect(reactions.map { |r| r["emoji"] }).to eq([ "🔥" ])
        expect(reactions.first["x_percent"]).to be_between(6, 94)
        expect(LiveStore.redis.sismember(LiveStore.key("reactions", "active"), code)).to be(true)
      end

      it "ignores emoji that are not on the list" do
        perform :send_reaction, { "emoji" => "💩" }
        perform :send_reaction, {}

        expect(reactions).to be_empty
      end

      it "ignores reactions when the host switched the shower off" do
        live_session.update!(settings: { "allow_emoji_shower" => false })

        perform :send_reaction, { "emoji" => "🔥" }

        expect(reactions).to be_empty
      end

      it "ignores reactions when the live session is not live" do
        live_session.update!(status: "COMPLETED")
        # attendee? re-reads at most every 2 seconds, so jump ahead of that window
        travel 3.seconds

        perform :send_reaction, { "emoji" => "🔥" }

        expect(reactions).to be_empty
      end

      it "allows 6 per second per participant and drops the rest" do
        freeze_time
        8.times { perform :send_reaction, { "emoji" => "🔥" } }

        expect(reactions.size).to eq(LiveSessionChannel::REACTIONS_PER_SECOND)
      end

      it "refills the allowance in the next second" do
        freeze_time
        7.times { perform :send_reaction, { "emoji" => "🔥" } }
        travel 1.second

        perform :send_reaction, { "emoji" => "👏" }

        expect(reactions.last["emoji"]).to eq("👏")
        expect(reactions.size).to eq(LiveSessionChannel::REACTIONS_PER_SECOND + 1)
      end

      it "throttles each participant separately" do
        freeze_time
        LiveSessionChannel::REACTIONS_PER_SECOND.times { perform :send_reaction, { "emoji" => "🔥" } }
        other = create(:participant, live_session: live_session)
        as_participant(other)
        subscribe(room_code: code)

        perform :send_reaction, { "emoji" => "🔥" }

        expect(reactions.size).to eq(LiveSessionChannel::REACTIONS_PER_SECOND + 1)
      end
    end

    describe "respond" do
      let!(:blocks) { timeline(:this_or_that, :word_cloud) }
      let(:block) { blocks.first }

      before { subscribe(room_code: code) }

      it "records the answer, transmits MINE to the sender and marks the block dirty for the ticker" do
        clear_transmissions

        perform :respond, { "block_id" => block.id, "choice" => "A" }

        expect(Response.find_by(timeline_block: block, participant: me)).to have_attributes(key: "q0", value: "A")
        expect(sent("MINE").last).to include("block_id" => block.id, "step" => 0, "answers" => { "q0" => "A" })
        expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to include("#{live_session.id}:#{block.id}")
      end

      it "lets a participant change their mind (upsert)" do
        perform :respond, { "block_id" => block.id, "choice" => "A" }
        perform :respond, { "block_id" => block.id, "choice" => "B" }

        expect(Response.where(timeline_block: block, participant: me).pluck(:value)).to eq([ "B" ])
      end

      it "answers ERROR for a block that is not on screen any more" do
        clear_transmissions

        perform :respond, { "block_id" => blocks.last.id, "choice" => "A" }

        expect(transmissions).to eq([ { "event" => "ERROR", "message" => "That one has floated downstream. Look up for what’s next." } ])
        expect(Response.count).to eq(0)
      end

      it "answers ERROR for an unknown block id and for none" do
        clear_transmissions

        perform :respond, { "block_id" => SecureRandom.uuid, "choice" => "A" }
        perform :respond, { "choice" => "A" }

        expect(sent("ERROR").size).to eq(2)
      end

      it "turns the activity's ArgumentError into an ERROR transmission" do
        clear_transmissions

        perform :respond, { "block_id" => block.id, "choice" => "C" }

        expect(sent("ERROR").last["message"]).to eq("Pick a riverbank: This or That.")
      end

      it "answers ERROR when the block cannot be answered at all (Q&A has no respond!)" do
        live_session.timeline_blocks.destroy_all
        qna = create(:timeline_block, :qna, live_session: live_session, position: 0)
        live_session.timeline_blocks.reset
        travel 3.seconds
        clear_transmissions

        perform :respond, { "block_id" => qna.id }

        expect(sent("ERROR").last["message"]).to eq("Nothing to answer here. Just enjoy the ride.")
      end

      it "reads the step from Redis, so a reveal step refuses votes" do
        LiveStore.set_step(live_session, 1)
        clear_transmissions

        perform :respond, { "block_id" => block.id, "choice" => "A" }

        expect(sent("ERROR").last["message"]).to eq("The votes are already in. Catch the next one.")
      end

      it "silently ignores answers once the live session is no longer live" do
        live_session.update!(status: "COMPLETED")
        travel 3.seconds
        clear_transmissions

        perform :respond, { "block_id" => block.id, "choice" => "A" }

        expect(transmissions).to be_empty
        expect(Response.count).to eq(0)
      end

      it "allows 4 answers per second per participant; the rest are dropped without an error" do
        freeze_time
        clear_transmissions

        6.times { |i| perform :respond, { "block_id" => block.id, "choice" => i.even? ? "A" : "B" } }

        expect(sent("MINE").size).to eq(LiveSessionChannel::ANSWERS_PER_SECOND)
        expect(sent("ERROR")).to be_empty
        expect(Response.find_by(timeline_block: block, participant: me).value).to eq("B") # 4th write won
      end

      it "also pings other phones that the answer affected (e.g. a partner)" do
        live_session.timeline_blocks.destroy_all
        split = create(:timeline_block, :split_words, live_session: live_session, position: 0)
        partner = create(:participant, live_session: live_session, nickname: "Partner")
        squad = create(:squad, timeline_block: split)
        create(:squad_membership, squad:, participant: me, verification_pin: "1111", pair_number: 0)
        create(:squad_membership, squad:, participant: partner, verification_pin: "2222", pair_number: 0)
        live_session.timeline_blocks.reset
        travel 3.seconds
        ActionCable.server.pubsub.clear

        perform :respond, { "block_id" => split.id, "pin" => "2222" }

        partner_events = broadcasts_to(LiveBroadcast.participant_stream(partner))
        expect(partner_events.size).to eq(1)
        expect(partner_events.first).to include(event: "MINE")
        expect(partner_events.first.dig(:personal, :matched)).to be(true)
      end
    end

    describe "respond and the room cache (WIP C4)" do
      let!(:blocks) { timeline(:this_or_that, :word_cloud) }
      let(:block) { blocks.first }
      let(:room_reloads) { ->(queries) { queries.grep(/FROM "live_sessions"|FROM "timeline_blocks"/) } }

      before do
        subscribe(room_code: code)
        perform :respond, { "block_id" => block.id, "choice" => "A" }
      end

      it "does not reload the live session or its blocks while nothing was saved" do
        queries = sql_queries { 3.times { perform :respond, { "block_id" => block.id, "choice" => "B" } } }

        expect(room_reloads.call(queries)).to be_empty
      end

      it "costs three queries an answer: the write, the phone's own answers and its fresh score" do
        queries = sql_queries { perform :respond, { "block_id" => block.id, "choice" => "B" } }

        expect(queries.size).to eq(3)
      end

      it "still sends the phone its current score (it can change between answers)" do
        me.update_columns(total_score: 450)
        clear_transmissions

        perform :respond, { "block_id" => block.id, "choice" => "B" }

        expect(sent("MINE").last).to include("score" => 450)
      end

      it "reloads once, at the next answer, after the host saves the session" do
        live_session.update!(active_block_index: 1)
        clear_transmissions

        queries = sql_queries { 2.times { perform :respond, { "block_id" => blocks.last.id, "word" => "kaya" } } }

        expect(queries.grep(/FROM "live_sessions"/).size).to eq(1)
        expect(sent("ERROR")).to be_empty
        expect(Response.find_by(timeline_block: blocks.last, participant: me).value).to eq("kaya")
      end

      it "reloads after a block is edited" do
        blocks.last.update!(title: "Renamed")

        queries = sql_queries { perform :respond, { "block_id" => block.id, "choice" => "B" } }

        expect(queries.grep(/FROM "live_sessions"/).size).to eq(1)
      end

      it "stops taking answers as soon as the host finishes, without waiting for a timer" do
        live_session.update!(status: "COMPLETED")
        clear_transmissions

        perform :respond, { "block_id" => block.id, "choice" => "B" }

        expect(transmissions).to be_empty
        expect(Response.find_by(timeline_block: block, participant: me).value).to eq("A")
      end

      it "reloads anyway after ROOM_MAX_AGE, which covers a save that never bumped the version" do
        LiveSession.where(id: live_session.id).update_all(status: "COMPLETED") # no callback, no bump
        clear_transmissions
        perform :respond, { "block_id" => block.id, "choice" => "B" }
        expect(sent("MINE").size).to eq(1)

        travel LiveSessionChannel::ROOM_MAX_AGE + 1.second
        clear_transmissions
        perform :respond, { "block_id" => block.id, "choice" => "A" }

        expect(transmissions).to be_empty
      end

      it "does not miss a save that lands while the room is loading (the version is read first)" do
        LiveStore.touch_room(code) # a save after our last look
        queries = sql_queries { perform :respond, { "block_id" => block.id, "choice" => "B" } }
        again = sql_queries { perform :respond, { "block_id" => block.id, "choice" => "A" } }

        expect(queries.grep(/FROM "live_sessions"/).size).to eq(1)
        expect(again.grep(/FROM "live_sessions"/)).to be_empty
      end
    end

    describe "ask_qna" do
      before do
        timeline(:qna)
        subscribe(room_code: code)
      end

      it "creates a pending question, acknowledges with QNA_ASKED and flags the Q&A feed dirty" do
        clear_transmissions

        perform :ask_qna, { "content" => "  Is   the beer free? ", "anonymous" => "false" }

        question = live_session.qna_questions.last
        expect(question).to have_attributes(content: "Is the beer free?", status: "PENDING", is_anonymous: false, participant_id: me.id)
        expect(transmissions).to eq([ { "event" => "QNA_ASKED" } ])
        expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to include("#{live_session.id}:qna")
      end

      it "casts anonymous from booleans and strings" do
        perform :ask_qna, { "content" => "One", "anonymous" => true }
        perform :ask_qna, { "content" => "Two", "anonymous" => "true" }
        perform :ask_qna, { "content" => "Three", "anonymous" => "false" }

        expect(live_session.qna_questions.order(:created_at).pluck(:is_anonymous)).to eq([ true, true, false ])
      end

      it "defaults to not anonymous when the flag is omitted" do
        perform :ask_qna, { "content" => "No flag" }

        expect(live_session.qna_questions.last).to have_attributes(content: "No flag", is_anonymous: false)
      end

      it "answers ERROR for blank and over-long questions" do
        clear_transmissions

        perform :ask_qna, { "content" => "   ", "anonymous" => false }
        perform :ask_qna, { "content" => "x" * 281, "anonymous" => false }

        expect(sent("ERROR").size).to eq(2)
        expect(live_session.qna_questions.count).to eq(0)
      end

      it "allows 3 questions a minute, then answers ERROR" do
        freeze_time
        clear_transmissions

        4.times { |i| perform :ask_qna, { "content" => "Question #{i}", "anonymous" => false } }

        expect(live_session.qna_questions.count).to eq(LiveSessionChannel::QUESTIONS_PER_MINUTE)
        expect(sent("ERROR").last["message"]).to eq("Speedy paws. You can ask three questions a minute.")
        travel 1.minute
        perform :ask_qna, { "content" => "Fresh minute", "anonymous" => false }
        expect(live_session.qna_questions.count).to eq(4)
      end

      it "is open in holding blocks too, and answers ERROR in any other block (the phone shows the same)" do
        live_session.timeline_blocks.first.update!(block_type: "HOLDING")
        perform :ask_qna, { "content" => "On hold?", "anonymous" => false }
        expect(live_session.qna_questions.pluck(:content)).to eq([ "On hold?" ])

        live_session.timeline_blocks.first.update!(block_type: "SPEED_QUIZ", config: Activities.defaults_for("SPEED_QUIZ"))
        clear_transmissions
        perform :ask_qna, { "content" => "Mid quiz?", "anonymous" => false }

        expect(live_session.qna_questions.count).to eq(1)
        expect(transmissions).to eq([ { "event" => "ERROR", "message" => "Questions open during the Q&A. Hold that thought." } ])
      end

      it "ignores questions when the live session is not live" do
        live_session.update!(status: "COMPLETED")
        travel 3.seconds

        perform :ask_qna, { "content" => "Too late?", "anonymous" => false }

        expect(live_session.qna_questions.count).to eq(0)
      end
    end

    describe "upvote_qna" do
      let!(:question) { create(:qna_question, live_session: live_session, status: "APPROVED") }

      before do
        timeline(:qna)
        subscribe(room_code: code)
      end

      it "toggles an upvote on and off, transmitting the participant's upvoted ids" do
        clear_transmissions

        perform :upvote_qna, { "question_id" => question.id }
        expect(sent("QNA_UPVOTED").last).to eq({ "event" => "QNA_UPVOTED", "upvoted" => [ question.id ] })
        expect(question.reload.upvotes_count).to eq(1)

        perform :upvote_qna, { "question_id" => question.id }
        expect(sent("QNA_UPVOTED").last["upvoted"]).to eq([])
        expect(question.reload.upvotes_count).to eq(0)
      end

      it "flags the Q&A feed dirty" do
        perform :upvote_qna, { "question_id" => question.id }

        expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to include("#{live_session.id}:qna")
      end

      it "ignores questions that are pending, rejected, unknown or in another room" do
        pending_q = create(:qna_question, :pending, live_session: live_session)
        rejected = create(:qna_question, live_session: live_session, status: "REJECTED")
        foreign = create(:qna_question)
        clear_transmissions

        [ pending_q.id, rejected.id, foreign.id, SecureRandom.uuid, nil ].each { |id| perform :upvote_qna, { "question_id" => id } }

        expect(QnaUpvote.count).to eq(0)
        expect(transmissions).to be_empty
      end

      it "ignores upvotes outside the Q&A block, holding blocks included" do
        live_session.timeline_blocks.first.update!(block_type: "HOLDING")

        perform :upvote_qna, { "question_id" => question.id }

        expect(QnaUpvote.count).to eq(0)
        expect(transmissions.select { |t| t["event"] == "QNA_UPVOTED" }).to be_empty
      end

      it "ignores upvotes once the live session is no longer live" do
        live_session.update!(status: "COMPLETED")
        travel 3.seconds

        perform :upvote_qna, { "question_id" => question.id }

        expect(QnaUpvote.count).to eq(0)
      end
    end

    describe "submit_feedback" do
      let!(:blocks) { timeline(:speed_quiz, :qna) }

      before { subscribe(room_code: code) }

      it "stores a rating (and optional tag) for a game block" do
        perform :submit_feedback, { "block_id" => blocks.first.id, "rating" => "UP", "tag" => "Loved it" }

        expect(GameFeedback.find_by(participant: me)).to have_attributes(timeline_block_id: blocks.first.id, rating: "UP", tag: "Loved it")
      end

      it "updates the same row when sent twice, and turns a blank tag into nil" do
        perform :submit_feedback, { "block_id" => blocks.first.id, "rating" => "UP", "tag" => "Loved it" }
        perform :submit_feedback, { "block_id" => blocks.first.id, "rating" => "DOWN", "tag" => "" }

        expect(GameFeedback.where(participant: me).count).to eq(1)
        expect(GameFeedback.last).to have_attributes(rating: "DOWN", tag: nil)
      end

      it "ignores non-game blocks, unknown blocks, and invalid ratings or tags" do
        perform :submit_feedback, { "block_id" => blocks.last.id, "rating" => "UP" }
        perform :submit_feedback, { "block_id" => SecureRandom.uuid, "rating" => "UP" }
        perform :submit_feedback, { "block_id" => blocks.first.id, "rating" => "MEH" }
        perform :submit_feedback, { "block_id" => blocks.first.id, "rating" => "UP", "tag" => "Terrible" }

        expect(GameFeedback.count).to eq(0)
      end

      it "sends no response on any path (fire and forget)" do
        clear_transmissions

        perform :submit_feedback, { "block_id" => blocks.first.id, "rating" => "UP" }
        perform :submit_feedback, { "block_id" => blocks.first.id, "rating" => "MEH" }

        expect(transmissions).to be_empty
      end
    end

    describe "host actions attempted by a participant" do
      before { subscribe(room_code: code) }

      it "are all ignored" do
        timeline(:lobby, :qna)
        question = create(:qna_question, :pending, live_session: live_session)
        ActionCable.server.pubsub.clear

        perform :goto_block, { "index" => 1 }
        perform :next_block
        perform :prev_block
        perform :toggle_blackout
        perform :rescue_stragglers
        perform :moderate_qna, { "question_id" => question.id, "decision" => "approve" }

        expect(live_session.reload.active_block_index).to eq(0)
        expect(LiveStore.blackout?(live_session)).to be(false)
        expect(question.reload.status).to eq("PENDING")
        expect(broadcasts_to(room)).to be_empty
      end
    end
  end

  describe "host actions" do
    let!(:blocks) { timeline(:lobby, :this_or_that, :qna) }

    before do
      as_host
      subscribe(room_code: code, role: "host")
      clear_transmissions
      ActionCable.server.pubsub.clear
    end

    def state_events = broadcasts_to(room).select { |b| b[:event] == "STATE" }

    describe "goto_block" do
      it "moves to the block, resets step and blackout, and broadcasts STATE with a bumped rev" do
        LiveStore.set_step(live_session, 3)
        LiveStore.set_blackout(live_session, true)

        perform :goto_block, { "index" => 2 }

        expect(live_session.reload.active_block_index).to eq(2)
        expect(LiveStore.step(live_session)).to eq(0)
        expect(LiveStore.blackout?(live_session)).to be(false)
        expect(state_events.last).to include(rev: 1, block_index: 2, step: 0, blackout: false,
                                            block: hash_including(id: blocks[2].id, block_type: "QNA"))
      end

      it "clamps the index into the timeline" do
        perform :goto_block, { "index" => 99 }
        expect(live_session.reload.active_block_index).to eq(2)

        perform :goto_block, { "index" => -5 }
        expect(live_session.reload.active_block_index).to eq(0)
      end

      it "treats a missing or junk index as 0" do
        live_session.update!(active_block_index: 2)

        perform :goto_block, { "index" => "abc" }

        expect(live_session.reload.active_block_index).to eq(0)
      end

      it "broadcasts a TALLY for the new block to the stage stream" do
        perform :goto_block, { "index" => 1 }

        expect(broadcasts_to(stage).last).to include(event: "TALLY", block_id: blocks[1].id, votes_a: 0)
      end

      it "increments rev on every host action" do
        perform :goto_block, { "index" => 1 }
        perform :goto_block, { "index" => 0 }

        expect(state_events.map { |s| s[:rev] }).to eq([ 1, 2 ])
      end

      it "stays put and still broadcasts when sent the current index" do
        perform :goto_block, { "index" => 0 }

        expect(live_session.reload.active_block_index).to eq(0)
        expect(state_events.size).to eq(1)
      end
    end

    describe "next_block / prev_block" do
      it "walks through a block's steps before moving on (This or That: 3 questions x 2 = 6 steps)" do
        perform :goto_block, { "index" => 1 }
        steps = 5.times.map { perform :next_block; LiveStore.step(live_session) }

        expect(steps).to eq([ 1, 2, 3, 4, 5 ])
        expect(live_session.reload.active_block_index).to eq(1)

        perform :next_block

        expect(live_session.reload.active_block_index).to eq(2)
        expect(LiveStore.step(live_session)).to eq(0)
      end

      it "moves from a single-step block straight to the next block" do
        perform :next_block

        expect(live_session.reload.active_block_index).to eq(1)
      end

      it "stays on the last block when there is nothing after it" do
        perform :goto_block, { "index" => 2 }

        perform :next_block

        expect(live_session.reload.active_block_index).to eq(2)
      end

      it "prev_block steps back, then moves to the previous block at step 0 (not its last step)" do
        perform :goto_block, { "index" => 1 }
        perform :next_block
        perform :prev_block
        expect(LiveStore.step(live_session)).to eq(0)

        perform :prev_block

        expect(live_session.reload.active_block_index).to eq(0)
        expect(LiveStore.step(live_session)).to eq(0)
      end

      it "prev_block on the first block stays on it" do
        perform :prev_block

        expect(live_session.reload.active_block_index).to eq(0)
      end

      it "broadcasts STATE and TALLY after a step change inside a block" do
        perform :goto_block, { "index" => 1 }
        ActionCable.server.pubsub.clear

        perform :next_block

        expect(state_events.last).to include(step: 1, step_count: 6)
        expect(broadcasts_to(stage).last).to include(event: "TALLY", step: 1)
      end

      it "scores a This or That reveal (+100 to the majority) and sends fresh MINE to connected phones" do
        perform :goto_block, { "index" => 1 }
        a = create(:participant, live_session: live_session)
        b = create(:participant, live_session: live_session)
        c = create(:participant, live_session: live_session)
        { a => "A", b => "A", c => "B" }.each { |p, choice| create(:response, timeline_block: blocks[1], participant: p, key: "q0", value: choice) }
        ActionCable.server.pubsub.clear

        perform :next_block # reveal

        expect(a.reload.total_score).to eq(100)
        expect(b.reload.total_score).to eq(100)
        expect(c.reload.total_score).to eq(0)
        mine = broadcasts_to(LiveBroadcast.participant_stream(a)).last
        expect(mine).to include(event: "MINE", score: 100)
      end

      it "does not score the same reveal twice when the host goes back and forward" do
        perform :goto_block, { "index" => 1 }
        a = create(:participant, live_session: live_session)
        create(:response, timeline_block: blocks[1], participant: a, key: "q0", value: "A")

        perform :next_block
        perform :prev_block
        perform :next_block

        expect(a.reload.total_score).to eq(100)
      end

      it "shows a game feedback prompt when leaving a game block, unless the host turned it off" do
        perform :goto_block, { "index" => 1 }
        ActionCable.server.pubsub.clear

        perform :goto_block, { "index" => 2 }

        prompt = broadcasts_to(room).find { |b| b[:event] == "FEEDBACK_PROMPT" }
        expect(prompt).to include(block_id: blocks[1].id, title: blocks[1].title, tags: GameFeedback::TAGS)

        perform :goto_block, { "index" => 1 }
        live_session.update!(settings: { "collect_game_feedback" => false })
        ActionCable.server.pubsub.clear
        perform :goto_block, { "index" => 2 }

        expect(events(room)).not_to include("FEEDBACK_PROMPT")
      end

      it "shows no feedback prompt when leaving a non-game block" do
        perform :next_block # lobby -> this_or_that

        expect(events(room)).not_to include("FEEDBACK_PROMPT")
      end
    end

    describe "toggle_blackout" do
      it "toggles with no argument and broadcasts STATE" do
        perform :toggle_blackout
        expect(LiveStore.blackout?(live_session)).to be(true)
        expect(state_events.last).to include(blackout: true)

        perform :toggle_blackout
        expect(LiveStore.blackout?(live_session)).to be(false)
      end

      it "honours an explicit on value (idempotent), and toggles when none is sent" do
        perform :toggle_blackout, { "on" => true }
        perform :toggle_blackout, { "on" => true }
        expect(LiveStore.blackout?(live_session)).to be(true)

        perform :toggle_blackout, { "on" => false }
        expect(LiveStore.blackout?(live_session)).to be(false)

        perform :toggle_blackout
        expect(LiveStore.blackout?(live_session)).to be(true)
      end

      it "is cleared by changing block" do
        perform :toggle_blackout, { "on" => true }

        perform :next_block

        expect(LiveStore.blackout?(live_session)).to be(false)
      end
    end

    describe "moderate_qna" do
      let!(:question) { create(:qna_question, :pending, live_session: live_session, content: "Vet me") }

      def decide(decision, q = question) = perform(:moderate_qna, { "question_id" => q.id, "decision" => decision })

      it "approves, rejects and marks answered, then broadcasts QNA_FEED to the room and QNA_QUEUE to the host" do
        decide("approve")
        expect(question.reload.status).to eq("APPROVED")
        expect(events(room)).to include("QNA_FEED")
        expect(broadcasts_to(host_stream).last).to include(event: "QNA_QUEUE", questions: [])

        decide("answered")
        expect(question.reload.status).to eq("ANSWERED")

        decide("reject")
        expect(question.reload.status).to eq("REJECTED")
      end

      it "spotlights a question and toggles it off when sent again" do
        decide("spotlight")
        expect(LiveStore.spotlight(live_session)).to eq(question.id)
        expect(broadcasts_to(room).last).to include(event: "QNA_FEED", spotlight: question.id)

        decide("spotlight")
        expect(LiveStore.spotlight(live_session)).to be_nil
      end

      it "clears the spotlight when that question is rejected or answered" do
        decide("spotlight")
        decide("answered")
        expect(LiveStore.spotlight(live_session)).to be_nil

        decide("spotlight")
        decide("reject")
        expect(LiveStore.spotlight(live_session)).to be_nil
      end

      it "keeps the spotlight on another question when this one is rejected" do
        other = create(:qna_question, live_session: live_session)
        decide("spotlight", other)

        decide("reject")

        expect(LiveStore.spotlight(live_session)).to eq(other.id)
      end

      it "ignores an unknown decision (but still rebroadcasts)" do
        decide("explode")

        expect(question.reload.status).to eq("PENDING")
        expect(events(room)).to include("QNA_FEED")
      end

      it "ignores unknown questions and questions of other rooms" do
        foreign = create(:qna_question, :pending)

        decide("approve", foreign)
        perform :moderate_qna, { "question_id" => SecureRandom.uuid, "decision" => "approve" }

        expect(foreign.reload.status).to eq("PENDING")
        expect(broadcasts_to(room)).to be_empty
      end

      it "publishes only approved and answered questions to the feed, open ones first, answered below" do
        live_session.qna_questions.destroy_all
        approved = create(:qna_question, live_session: live_session, content: "Approved", upvotes_count: 1)
        answered = create(:qna_question, live_session: live_session, status: "ANSWERED", content: "Answered", upvotes_count: 99)
        create(:qna_question, :pending, live_session: live_session)
        create(:qna_question, live_session: live_session, status: "REJECTED")

        decide("approve", approved)

        feed = broadcasts_to(room).last[:questions]
        expect(feed.map { |q| q[:id] }).to eq([ approved.id, answered.id ])
      end
    end

    describe "rescue_stragglers" do
      it "does nothing outside Split Words and Imposter (no broadcast)" do
        perform :rescue_stragglers

        expect(broadcasts_to(room)).to be_empty
      end

      it "seats a latecomer in Split Words and sends them a MINE" do
        live_session.timeline_blocks.destroy_all
        create(:timeline_block, :split_words, live_session: live_session, position: 0)
        live_session.timeline_blocks.reset
        4.times { create(:participant, live_session: live_session) }
        perform :goto_block, { "index" => 0 } # deals the room
        late = create(:participant, live_session: live_session)
        ActionCable.server.pubsub.clear

        perform :rescue_stragglers

        expect(SquadMembership.where(participant: late)).to exist
        expect(broadcasts_to(LiveBroadcast.participant_stream(late)).last.dig(:personal, :dealt)).to be(true)
        expect(broadcasts_to(stage).last).to include(event: "TALLY")
      end

      it "answers ERROR to the host when Imposter rescue is not possible yet (not in the words phase)" do
        live_session.timeline_blocks.destroy_all
        create(:timeline_block, :imposter, live_session: live_session, position: 0)
        live_session.timeline_blocks.reset
        LiveStore.set_step(live_session, 1)

        perform :rescue_stragglers

        expect(transmissions.last).to eq({ "event" => "ERROR", "message" => "Latecomers get seated when the next round starts." })
      end
    end
  end
end
