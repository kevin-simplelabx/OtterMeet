require "rails_helper"

RSpec.describe ApplicationCable::RateLimiting do
  let(:channel_class) do
    Class.new do
      include ApplicationCable::RateLimiting

      rate_limit :tap, limit: 2, per: :second
      rate_limit :ask, limit: 1, per: :minute

      def allowed?(name, who) = within_rate_limit?(name, who)
    end
  end
  let(:channel) { channel_class.new }
  let(:me) { create(:participant) }
  let(:other) { create(:participant) }

  around { |example| freeze_time { example.run } }

  it "allows up to the limit per second, then refuses until the next second" do
    expect(3.times.map { channel.allowed?(:tap, me) }).to eq([ true, true, false ])

    travel 1.second

    expect(channel.allowed?(:tap, me)).to be(true)
  end

  it "counts per minute when declared so" do
    expect(2.times.map { channel.allowed?(:ask, me) }).to eq([ true, false ])

    travel 1.minute

    expect(channel.allowed?(:ask, me)).to be(true)
  end

  it "keeps each person's and each action's allowance apart" do
    2.times { channel.allowed?(:tap, me) }

    expect(channel.allowed?(:tap, other)).to be(true)
    expect(channel.allowed?(:ask, me)).to be(true)
  end

  it "keeps one Redis key per name and person (om:throttle:name:participant_id)" do
    channel.allowed?(:tap, me)

    expect(LiveStore.redis.zcard(LiveStore.key("throttle", "tap:#{me.id}"))).to eq(1)
  end

  it "does not let a burst across a second boundary through at double the limit" do
    travel_to(Time.zone.at(1_800_000_000) + 0.99, with_usec: true)
    first = 2.times.count { channel.allowed?(:tap, me) }
    travel_to(Time.now + 0.02, with_usec: true)

    expect([ first, 2.times.count { channel.allowed?(:tap, me) } ]).to eq([ 2, 0 ])
  end

  it "rejects an unknown window and an undeclared name" do
    expect { channel_class.rate_limit(:x, limit: 1, per: :hour) }.to raise_error(ArgumentError, /per must be/)
    expect { channel.allowed?(:nope, me) }.to raise_error(KeyError)
  end

  it "does not leak a subclass's limits into its parent" do
    child = Class.new(channel_class) { rate_limit :extra, limit: 9, per: :second }

    expect(child.rate_limits.keys).to contain_exactly(:tap, :ask, :extra)
    expect(channel_class.rate_limits.keys).to contain_exactly(:tap, :ask)
  end

  it "declares the live channel's limits from its constants" do
    expect(LiveSessionChannel.rate_limits).to eq(
      reaction: { limit: LiveSessionChannel::REACTIONS_PER_SECOND, per: :second },
      answer: { limit: LiveSessionChannel::ANSWERS_PER_SECOND, per: :second },
      ask: { limit: LiveSessionChannel::QUESTIONS_PER_MINUTE, per: :minute }
    )
  end
end
