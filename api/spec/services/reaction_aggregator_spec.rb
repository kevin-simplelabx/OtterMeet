require "rails_helper"

RSpec.describe ReactionAggregator do
  let(:code) { "ABCD" }
  let(:list) { LiveStore.key("reactions", code) }
  let(:active) { LiveStore.key("reactions", "active") }

  def queued = LiveStore.redis.lrange(list, 0, -1).map { |r| JSON.parse(r) }
  def bursts = broadcasts_to("ottermeet:stage:#{code}")

  describe ".push" do
    it "queues a particle with the emoji, a 6-94 x position and a timestamp, and marks the room active" do
      described_class.push(code, "🎉")

      expect(queued.size).to eq(1)
      expect(queued.first).to include("emoji" => "🎉")
      expect(queued.first["x_percent"]).to be_between(6, 94)
      expect(queued.first["timestamp"]).to be_within(5).of(Time.now.to_f)
      expect(LiveStore.redis.smembers(active)).to eq([ code ])
    end

    it "accepts only the five known emoji" do
      described_class::EMOJIS.each { |e| described_class.push(code, e) }
      [ "💩", "", nil, "🔥🔥" ].each { |e| described_class.push(code, e) }

      expect(queued.map { |p| p["emoji"] }).to eq(described_class::EMOJIS)
    end

    it "keeps only the newest 200 between flushes so a stalled ticker cannot grow Redis" do
      210.times { described_class.push(code, "🔥") }

      expect(queued.size).to eq(200)
    end
  end

  describe ".flush" do
    it "sends one EMOJI_BURST per active room to its stage stream, and empties the queue" do
      3.times { described_class.push(code, "🔥") }
      described_class.push("WXYZ", "👏")

      described_class.flush

      expect(bursts.size).to eq(1)
      expect(bursts.first[:event]).to eq("EMOJI_BURST")
      expect(bursts.first[:particles].size).to eq(3)
      expect(bursts.first[:particles].first.keys).to eq(%i[emoji x_percent timestamp])
      expect(broadcasts_to("ottermeet:stage:WXYZ").first[:particles].size).to eq(1)
      expect(queued).to be_empty
    end

    it "caps a frame at the latest 40 particles" do
      60.times { described_class.push(code, "🔥") }

      described_class.flush

      expect(bursts.first[:particles].size).to eq(40)
    end

    it "retires a room from the active set after one empty flush, and sends nothing for it" do
      described_class.push(code, "🔥")
      described_class.flush
      described_class.flush

      expect(bursts.size).to eq(1)
      expect(LiveStore.redis.smembers(active)).to be_empty
    end

    it "does nothing with no active rooms" do
      expect { described_class.flush }.not_to raise_error
    end
  end
end
