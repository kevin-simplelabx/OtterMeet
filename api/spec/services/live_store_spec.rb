require "rails_helper"

RSpec.describe LiveStore do
  let(:live_session) { create(:live_session, :live) }

  describe "room state" do
    it "defaults to step 0, no blackout, rev 0, no spotlight" do
      expect([ described_class.step(live_session), described_class.blackout?(live_session), described_class.rev(live_session), described_class.spotlight(live_session) ])
        .to eq([ 0, false, 0, nil ])
    end

    it "stores step, blackout and spotlight per live session" do
      other = create(:live_session, :live)
      described_class.set_step(live_session, 4)
      described_class.set_blackout(live_session, true)
      described_class.set_spotlight(live_session, "abc")

      expect([ described_class.step(live_session), described_class.blackout?(live_session), described_class.spotlight(live_session) ]).to eq([ 4, true, "abc" ])
      expect([ described_class.step(other), described_class.blackout?(other), described_class.spotlight(other) ]).to eq([ 0, false, nil ])
    end

    it "clears the spotlight with nil and the blackout with false" do
      described_class.set_spotlight(live_session, "abc")
      described_class.set_blackout(live_session, true)

      described_class.set_spotlight(live_session, nil)
      described_class.set_blackout(live_session, false)

      expect([ described_class.spotlight(live_session), described_class.blackout?(live_session) ]).to eq([ nil, false ])
    end

    it "bumps rev monotonically per live session" do
      expect(3.times.map { described_class.next_rev(live_session) }).to eq([ 1, 2, 3 ])
      expect(described_class.rev(live_session)).to eq(3)
      expect(described_class.next_rev(create(:live_session))).to eq(1)
    end

    it "namespaces every key under om:" do
      described_class.set_step(live_session, 1)

      expect(described_class.redis.keys).to all(start_with("om:"))
    end

    it "uses the spec Redis database, never the development one" do
      expect(described_class.redis.connection[:db]).to eq(15)
    end
  end

  describe ".allow? (sliding window, WIP C5)" do
    before { travel_to Time.zone.at(1_800_000_000) }

    it "lets `limit` hits through per second per name, then refuses" do
      results = 5.times.map { described_class.allow?("a", limit: 3) }

      expect(results).to eq([ true, true, true, false, false ])
    end

    it "counts names independently" do
      3.times { described_class.allow?("a", limit: 3) }

      expect(described_class.allow?("b", limit: 3)).to be(true)
    end

    it "frees the allowance once the oldest hit is a full window old" do
      3.times { described_class.allow?("a", limit: 3) }
      travel_to(Time.zone.at(1_800_000_000) + 0.99, with_usec: true)
      expect(described_class.allow?("a", limit: 3)).to be(false)
      travel_to(Time.zone.at(1_800_000_000) + 1.01, with_usec: true)

      expect(described_class.allow?("a", limit: 3)).to be(true)
    end

    it "takes the window as a duration: 3 a minute" do
      expect(4.times.map { described_class.allow?("q", limit: 3, per: 1.minute) }).to eq([ true, true, true, false ])
      travel_to(Time.zone.at(1_800_000_000) + 59.99, with_usec: true)
      expect(described_class.allow?("q", limit: 3, per: 1.minute)).to be(false)
      travel_to(Time.zone.at(1_800_000_000) + 60.01, with_usec: true)
      expect(described_class.allow?("q", limit: 3, per: 1.minute)).to be(true)
    end

    # The fixed window let a burst straddling a boundary through at twice the limit (3 + 3 here). Hits are now
    # counted over the last `per` seconds from each hit, so no boundary exists to straddle.
    it "does not double up across a second boundary" do
      travel_to(Time.zone.at(1_800_000_000) + 0.99, with_usec: true) # last 10 ms of a second
      first = 3.times.count { described_class.allow?("burst", limit: 3) }
      travel_to(Time.now + 0.02, with_usec: true) # first 10 ms of the next one
      second = 3.times.count { described_class.allow?("burst", limit: 3) }

      expect([ first, second ]).to eq([ 3, 0 ])
    end

    it "does not double up across a minute boundary either" do
      travel_to(Time.zone.at(1_800_000_000) + 59.99, with_usec: true)
      first = 3.times.count { described_class.allow?("burst", limit: 3, per: 1.minute) }
      travel_to(Time.now + 0.02, with_usec: true)
      second = 3.times.count { described_class.allow?("burst", limit: 3, per: 1.minute) }

      expect([ first, second ]).to eq([ 3, 0 ])
    end

    it "never lets more than `limit` hits into any window, however they are spread" do
      accepted = []
      (0..4000).step(50) do |ms| # a hit every 50 ms for 4 s, against 5 per second
        travel_to(Time.zone.at(1_800_000_000) + ms / 1000.0, with_usec: true)
        accepted << ms if described_class.allow?("steady", limit: 5)
      end

      expect(accepted.each_cons(6).map { |hits| hits.last - hits.first }).to all(be >= 1000)
      expect(accepted.size).to be >= 20 # and still lets the allowance through: 5 a second, not zero
    end

    it "does not count refused hits against the caller" do
      3.times { described_class.allow?("a", limit: 3) }
      10.times { described_class.allow?("a", limit: 3) }
      travel_to(Time.zone.at(1_800_000_000) + 1.01, with_usec: true)

      expect(described_class.allow?("a", limit: 3)).to be(true)
    end

    it "expires its key with the window so Redis does not fill up" do
      described_class.allow?("a", limit: 3)

      expect(described_class.redis.pttl("om:throttle:a")).to be_between(1, 1000)
    end

    it "keeps at most `limit` entries per name" do
      20.times { described_class.allow?("a", limit: 3) }

      expect(described_class.redis.zcard("om:throttle:a")).to eq(3)
    end
  end

  describe ".room_version / .touch_room" do
    it "starts at 0 and counts up per room code, whatever the case" do
      expect(described_class.room_version("r1")).to eq(0)
      2.times { described_class.touch_room("r1") }

      expect(described_class.room_version("R1")).to eq(2)
      expect(described_class.room_version("r2")).to eq(0)
    end
  end
end
