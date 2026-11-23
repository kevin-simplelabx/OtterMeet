require "rails_helper"

# A latecomer joining mid-game is dealt in straight away (JoinController#create calls this).
RSpec.describe LiveSeating do
  let(:live_session) { create(:live_session, :live) }

  def start(type, count: 8)
    block = create(:timeline_block, type, live_session: live_session, position: 0)
    create_list(:participant, count, live_session: live_session)
    live_session.timeline_blocks.reset
    Activities.on_enter(live_session, block, 0)
    block
  end

  describe "Split Words" do
    it "slots a latecomer into the dealt game and refreshes everyone's phone" do
      block = start(:split_words)
      late = create(:participant, live_session: live_session)
      ActionCable.server.pubsub.clear

      described_class.seat_latecomer(live_session)

      expect(SquadMembership.joins(:squad).where(squads: { timeline_block_id: block.id }, participant: late)).to exist
      expect(broadcasts_to(LiveBroadcast.participant_stream(late)).last.dig(:personal, :dealt)).to be(true)
      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to include("#{live_session.id}:#{block.id}")
    end

    it "waits for the deal if the game has not been dealt yet" do
      create(:timeline_block, :split_words, live_session: live_session, position: 0)
      live_session.timeline_blocks.reset
      create(:participant, live_session: live_session)

      described_class.seat_latecomer(live_session)

      expect(SquadMembership.count).to eq(0)
    end

    it "leaves latecomers alone after the pairing step (rescue is manual then)" do
      start(:split_words)
      LiveStore.set_step(live_session, 1)
      late = create(:participant, live_session: live_session)

      described_class.seat_latecomer(live_session)

      expect(SquadMembership.where(participant: late)).not_to exist
    end
  end

  describe "Imposter" do
    it "seats a latecomer at a table while cards are being read" do
      block = start(:imposter, count: 6)
      late = create(:participant, live_session: live_session)

      described_class.seat_latecomer(live_session)

      expect(SquadMembership.joins(:squad).where(squads: { timeline_block_id: block.id }, participant: late)).to exist
    end

    it "does not seat anyone during voting" do
      start(:imposter, count: 6)
      LiveStore.set_step(live_session, 1)
      late = create(:participant, live_session: live_session)

      described_class.seat_latecomer(live_session)

      expect(SquadMembership.where(participant: late)).not_to exist
    end
  end

  it "does nothing for other games, when the live session is not live, or with no active block" do
    start(:this_or_that)
    expect { described_class.seat_latecomer(live_session) }.not_to raise_error

    empty = create(:live_session, :live)
    expect(described_class.seat_latecomer(empty)).to be_nil

    live_session.update!(status: "COMPLETED")
    expect(described_class.seat_latecomer(live_session)).to be_nil
  end

  it "swallows the rescue error when seating is not possible (e.g. too few people)" do
    block = create(:timeline_block, :imposter, live_session: live_session, position: 0)
    live_session.timeline_blocks.reset
    create(:squad, timeline_block: block, round: 0)

    expect { described_class.seat_latecomer(live_session) }.not_to raise_error
  end
end
