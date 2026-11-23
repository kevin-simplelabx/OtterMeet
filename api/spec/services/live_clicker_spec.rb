require "rails_helper"

# Walking the timeline. The channel spec covers the same moves end to end (STATE/TALLY/MINE broadcasts).
RSpec.describe LiveClicker do
  let(:live_session) { create(:live_session, :live) }
  let!(:lobby) { create(:timeline_block, :lobby, live_session:, position: 0) }
  let!(:debate) do
    create(:timeline_block, :this_or_that, live_session:, position: 1,
                                           config: { "questions" => [ { "prompt" => "P", "a" => "A", "b" => "B" } ], "majority_rule" => true })
  end
  let!(:qna) { create(:timeline_block, :qna, live_session:, position: 2) }
  let(:clicker) { described_class.new(live_session.reload) }
  let(:room) { LiveBroadcast.room_stream(live_session) }

  def at = [ live_session.active_block_index, LiveStore.step(live_session) ]
  def prompts = broadcasts_to(room).select { |b| b[:event] == "FEEDBACK_PROMPT" }

  describe "#next! / #back!" do
    it "walks a block's steps before moving on, and back again" do
      moves = [ :next!, :next!, :next!, :next!, :back!, :back!, :back! ].map { |move| clicker.public_send(move).then { at } }

      expect(moves).to eq([ [ 1, 0 ], [ 1, 1 ], [ 2, 0 ], [ 2, 0 ], [ 1, 0 ], [ 0, 0 ], [ 0, 0 ] ])
    end

    it "lands on step 0 of the previous block (not its last step) when backing out" do
      live_session.update!(active_block_index: 2)

      clicker.back!

      expect(at).to eq([ 1, 0 ])
    end
  end

  describe "#go_to!" do
    it "clamps the index to the timeline and turns blackout off" do
      LiveStore.set_blackout(live_session, true)

      clicker.go_to!(99)

      expect(at).to eq([ 2, 0 ])
      expect(LiveStore.blackout?(live_session)).to be(false)
    end
  end

  describe "#scores_changed?" do
    it "is true once a hook changed points (This or That reveal with a majority)" do
      people = create_list(:participant, 3, live_session:)
      clicker.go_to!(1)
      [ "A", "A", "B" ].zip(people).each { |c, p| create(:response, timeline_block: debate, participant: p, key: "q0", value: c) }
      expect(clicker.scores_changed?).to be(false)

      clicker.next!

      expect(clicker.scores_changed?).to be(true)
      expect(people.map { |p| p.reload.total_score }).to eq([ 100, 100, 0 ])
    end
  end

  describe "feedback prompt" do
    it "asks phones about a game when the room leaves it, unless the host turned it off" do
      clicker.go_to!(1)
      clicker.go_to!(2)
      expect(prompts.map { |p| p[:block_id] }).to eq([ debate.id ])

      live_session.update!(settings: { "collect_game_feedback" => false })
      described_class.new(live_session).go_to!(1)
      described_class.new(live_session).go_to!(2)
      expect(prompts.size).to eq(1)
    end

    it "is not sent when leaving a non-game or staying on the same block" do
      clicker.go_to!(0)
      clicker.go_to!(2)

      expect(prompts).to be_empty
    end
  end

  describe "#start!" do
    it "resets step and blackout and enters the active block" do
      LiveStore.set_step(live_session, 3)
      LiveStore.set_blackout(live_session, true)
      live_session.update!(active_block_index: 1)
      create(:participant, live_session:)

      clicker.start!

      expect(at).to eq([ 1, 0 ])
      expect(LiveStore.blackout?(live_session)).to be(false)
      expect(clicker.scores_changed?).to be(false)
    end
  end
end
