require "rails_helper"

RSpec.describe TallyCounter do
  let(:block) { create(:timeline_block, :this_or_that) }
  let(:redis) { LiveStore.redis }
  let(:key) { described_class.key(block, "q0") }

  def read(counts = { "A" => 2 }) = described_class.counts(block, "q0") { counts }

  it "counts from the source on the first read and serves the next reads from Redis" do
    calls = 0
    2.times { described_class.counts(block, "q0") { calls += 1; { "A" => 2, "B" => 1 } } }

    expect(calls).to eq(1)
    expect(described_class.counts(block, "q0") { raise "recounted" }).to eq("A" => 2, "B" => 1)
  end

  it "keeps its hash under om:tally:<block>:<scope>, one per scope" do
    read
    described_class.counts(block, "q1") { { "B" => 5 } }

    expect(redis.keys("om:tally:*")).to contain_exactly("om:tally:#{block.id}:q0", "om:tally:#{block.id}:q1")
  end

  it "adds to a built hash (negative amounts move a vote), without leaking its marker field" do
    read("A" => 2, "B" => 1)

    described_class.add(block, "q0", "A" => -1, "B" => 1, "C" => 1)

    expect(read).to eq("A" => 1, "B" => 2, "C" => 1)
  end

  it "does nothing when there is no hash yet: the next read recounts and already includes the answer" do
    described_class.add(block, "q0", "A" => 1)

    expect(redis.exists?(key)).to be(false)
    expect(read("A" => 1)).to eq("A" => 1)
  end

  it "treats an empty tally as built, so an empty room is not recounted on every tick" do
    calls = 0
    3.times { described_class.counts(block, "q0") { calls += 1; {} } }

    expect(calls).to eq(1)
  end

  it "expires the hash after TTL and increments do not extend it, so drift cannot outlive the TTL" do
    read
    described_class.add(block, "q0", "A" => 1)

    expect(redis.ttl(key)).to be_between(1, described_class::TTL)
    expect(redis.hget(key, "A")).to eq("3")
  end

  it "recounts after reset and after the hash expires, repairing any drift" do
    read("A" => 2)
    described_class.add(block, "q0", "A" => 40) # drift

    described_class.reset(block, "q0")
    expect(read("A" => 2)).to eq("A" => 2)

    redis.expire(key, 0)
    described_class.add(block, "q0", "A" => 40)
    expect(read("A" => 2)).to eq("A" => 2)
  end

  it "ignores zero amounts" do
    read
    expect(redis).not_to receive(:eval)

    described_class.add(block, "q0", "A" => 0)
  end

  it "is exact under concurrent increments (one Lua script per add)" do
    read("A" => 0)

    4.times.map { Thread.new { 50.times { described_class.add(block, "q0", "A" => 1) } } }.each(&:join)

    expect(read).to eq("A" => 200)
  end
end
