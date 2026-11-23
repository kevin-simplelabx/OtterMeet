require "rails_helper"

# The ticker's timer is not started in specs (it would run in every example); flush_dirty is the work it does.
RSpec.describe LiveTicker do
  let(:live_session) { create(:live_session, :live) }
  let!(:block) { create(:timeline_block, :this_or_that, live_session: live_session, position: 0) }
  let(:stage) { LiveBroadcast.stage_stream(live_session) }

  def mark(member) = LiveStore.redis.sadd(LiveStore.key("dirty"), member)

  it "does not start its timer in the test environment" do
    expect(described_class.instance_variable_get(:@instance)).to be_nil
  end

  describe "the leader lease (one working ticker across processes, WIP B5)" do
    let(:a) { described_class.new(owner: "web-1") }
    let(:b) { described_class.new(owner: "web-2") }
    let(:lease) { described_class.lease_key }

    it "gives the lease to the first ticker that asks and keeps it with that one" do
      expect(a.leader?).to be(true)
      expect(b.leader?).to be(false)
      expect(a.leader?).to be(true)
      expect(LiveStore.redis.get(lease)).to eq("web-1")
    end

    it "renews the lease on every claim" do
      a.leader?
      LiveStore.redis.pexpire(lease, 50)

      a.leader?

      expect(LiveStore.redis.pttl(lease)).to be > 1_000
    end

    it "lets another ticker take over once the leader stops renewing (crash)" do
      stub_const("LiveTicker::LEASE_MS", 50)
      a.leader?

      sleep 0.1

      expect(b.leader?).to be(true)
      expect(a.leader?).to be(false)
    end

    it "hands the lease over on stop, and a stopping follower can't release the leader's lease" do
      a.leader?
      b.stop
      expect(LiveStore.redis.get(lease)).to eq("web-1")

      a.stop

      expect(LiveStore.redis.get(lease)).to be_nil
      expect(b.leader?).to be(true)
    end

    it "two tickers ticking side by side: only the leader flushes emoji and tallies" do
      ReactionAggregator.push(live_session.room_code, "🔥")
      create(:response, timeline_block: block, key: "q0", value: "A")
      did_work = { a: 0, b: 0 }

      described_class::TALLY_EVERY.times do
        did_work[:a] += 1 if a.tick
        did_work[:b] += 1 if b.tick
        mark("#{live_session.id}:#{block.id}")
      end

      expect(did_work).to eq(a: described_class::TALLY_EVERY, b: 0)
      expect(broadcasts_to(stage).map { |m| m[:event] }).to eq(%w[EMOJI_BURST TALLY])
    end

    it "never has two leaders when both claim at the same time from different threads" do
      leads = { "web-1" => 0, "web-2" => 0 }
      [ a, b ].map { |t| Thread.new { 200.times { leads[t.owner] += 1 if t.leader? } } }.each(&:join)

      expect(leads.values.sort).to eq([ 0, 200 ])
    end

    it "does no work and raises nothing when Redis is down" do
      allow(LiveStore.redis).to receive(:eval).and_raise(Redis::CannotConnectError)

      expect(a.tick).to be(false)
      expect { a.stop }.not_to raise_error
    end
  end

  describe "a failing beat" do
    let(:ticker) { described_class.new(owner: "web-1") }

    it "is logged and reported (so error tracking sees it) but never raises, and the next beat still runs" do
      beats = 0
      allow(ReactionAggregator).to receive(:flush) { raise "boom" if (beats += 1) == 1 }
      allow(Rails.error).to receive(:report)

      expect(ticker.tick).to be(false)
      expect(Rails.error).to have_received(:report).with(an_instance_of(RuntimeError), handled: true, severity: :error, context: { source: "live_ticker" })
      expect(ticker.tick).to be(true)
    end
  end

  describe ".flush_dirty" do
    it "does nothing when nothing changed" do
      described_class.flush_dirty

      expect(broadcasts_to(stage)).to be_empty
    end

    it "broadcasts a TALLY for each dirty block and clears the set" do
      create(:response, timeline_block: block, key: "q0", value: "A")
      mark("#{live_session.id}:#{block.id}")

      described_class.flush_dirty

      expect(broadcasts_to(stage).last).to include(event: "TALLY", block_id: block.id, votes_a: 1)
      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to be_empty
    end

    it "collapses many answers into one TALLY per tick (the point of the ticker)" do
      3.times { mark("#{live_session.id}:#{block.id}") }

      described_class.flush_dirty

      expect(broadcasts_to(stage).size).to eq(1)
    end

    it "broadcasts the Q&A feed and queue for a dirty qna marker" do
      mark("#{live_session.id}:qna")

      described_class.flush_dirty

      expect(broadcasts_to(LiveBroadcast.room_stream(live_session)).map { |b| b[:event] }).to eq([ "QNA_FEED" ])
      expect(broadcasts_to(LiveBroadcast.host_stream(live_session)).map { |b| b[:event] }).to eq([ "QNA_QUEUE" ])
    end

    it "skips live sessions that were deleted, and blocks that are gone" do
      mark("#{SecureRandom.uuid}:#{block.id}")
      mark("#{live_session.id}:#{SecureRandom.uuid}")

      expect { described_class.flush_dirty }.not_to raise_error
      expect(broadcasts_to(stage)).to be_empty
    end

    it "sends ROSTER and CROWD once for a room's roster marker, however many people came and went" do
      create(:participant, live_session: live_session)
      3.times { LiveBroadcast.mark_roster_dirty(live_session) }

      described_class.flush_dirty

      expect(broadcasts_to(LiveBroadcast.host_stream(live_session)).map { |m| m[:event] }).to eq([ "ROSTER" ])
      expect(broadcasts_to(stage).map { |m| m[:event] }).to include("CROWD")
    end

    it "refreshes the active block with the roster (seating screens depend on who is here)" do
      create(:response, timeline_block: block, key: "q0", value: "A")
      LiveBroadcast.mark_roster_dirty(live_session)

      described_class.flush_dirty

      expect(broadcasts_to(stage).map { |m| m[:event] }).to eq(%w[CROWD TALLY])
    end

    it "tallies the active block once when both the roster and the block changed" do
      LiveBroadcast.mark_roster_dirty(live_session)
      mark("#{live_session.id}:#{block.id}")

      described_class.flush_dirty

      expect(broadcasts_to(stage).count { |m| m[:event] == "TALLY" }).to eq(1)
    end

    it "loads each room once however many of its things changed" do
      LiveBroadcast.mark_roster_dirty(live_session)
      LiveBroadcast.mark_qna_dirty(live_session)
      mark("#{live_session.id}:#{block.id}")
      loads = 0
      counter = ->(*, payload) { loads += 1 if payload[:sql].match?(/FROM "live_sessions"/) }

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.flush_dirty }

      expect(loads).to eq(1)
    end

    it "tallies a block that is not the active one at step 0" do
      second = create(:timeline_block, :this_or_that, live_session: live_session, position: 1)
      mark("#{live_session.id}:#{second.id}")

      described_class.flush_dirty

      expect(broadcasts_to(stage).last).to include(block_id: second.id, step: 0)
    end
  end

  describe "the 300 ms tick when nothing changed, and when answers came in (WIP C3)" do
    it "runs no SQL and no broadcast when nothing is dirty, however often it ticks" do
      queries = sql_queries { 10.times { described_class.flush_dirty } }

      expect(queries).to be_empty
      expect(broadcasts_to(stage)).to be_empty
    end

    it "reads a changed block's tally from the live counters: no GROUP BY once they exist" do
      people = create_list(:participant, 3, live_session: live_session)
      Activities.tally(block, 0) # the first reader builds the counters
      people.each { |p| Activities.respond!(live_session, block, 0, p, { "choice" => "A" }) }

      queries = sql_queries { described_class.flush_dirty }

      expect(queries.grep(/GROUP BY/)).to be_empty
      expect(broadcasts_to(stage).last).to include(event: "TALLY", votes_a: 3, total_votes: 3)
    end

    it "does not recompute again for a block nobody answered since" do
      Activities.respond!(live_session, block, 0, create(:participant, live_session:), { "choice" => "A" })
      described_class.flush_dirty
      ActionCable.server.pubsub.clear

      queries = sql_queries { 5.times { described_class.flush_dirty } }

      expect(queries).to be_empty
      expect(broadcasts_to(stage)).to be_empty
    end
  end
end
