require "rails_helper"

# The facade every channel/controller call goes through. Per-activity behaviour is in spec/services/activities/.
RSpec.describe Activities do
  let(:live_session) { create(:live_session, :live) }
  let(:me) { create(:participant, live_session: live_session) }

  def block_of(type, **attrs) = create(:timeline_block, type, live_session: live_session, position: live_session.timeline_blocks.size, **attrs)

  describe "registry" do
    it "registers the 7 interactive block types, each a Base subclass" do
      expect(described_class::REGISTRY.keys).to contain_exactly("THIS_OR_THAT", "WORD_CLOUD", "QNA", "FEEDBACK", "SPEED_QUIZ", "SPLIT_WORDS", "IMPOSTER")
      expect(described_class::REGISTRY.values).to all(be < described_class::Base)
    end

    it "builds one instance per call for the block, with the caller's live session when given" do
      block = block_of(:speed_quiz)
      other = LiveSession.find(live_session.id)

      expect(described_class.for(block)).to be_a(described_class::REGISTRY["SPEED_QUIZ"]).and have_attributes(block:, live_session:)
      expect(described_class.for(block, live_session: other).live_session).to equal(other)
      expect(described_class.for(block)).not_to equal(described_class.for(block))
    end

    it "gives passive blocks (lobby, break, blackout, holding) and unknown types Passive, and nil no activity" do
      %i[lobby break blackout holding].each { |t| expect(described_class.for(block_of(t))).to be_a(described_class::Passive) }
      expect(described_class.class_for("NOPE")).to eq(described_class::Passive)
      expect(described_class.for(nil)).to be_nil
    end
  end

  describe ".game?" do
    it "is true for the five games and false for everything else" do
      games = %i[split_words imposter this_or_that word_cloud speed_quiz]
      expect(games.map { |t| described_class.game?(block_of(t)) }).to all(be(true))
      expect(%i[lobby qna feedback break].map { |t| described_class.game?(block_of(t)) }).to all(be(false))
      expect(described_class.game?(nil)).to be(false)
    end
  end

  describe ".defaults_for" do
    it "returns each activity's defaults, {} for unknown or passive types" do
      expect(described_class.defaults_for("SPEED_QUIZ")[:questions].size).to eq(3)
      expect(described_class.defaults_for("IMPOSTER")).to eq(pack: "pack1", mode: "blank", rounds: 2)
      expect(described_class.defaults_for("QNA")).to eq({})
      expect(described_class.defaults_for("LOBBY")).to eq({})
      expect(described_class.defaults_for("NOPE")).to eq({})
    end
  end

  describe ".config / .steps / .view / .tally" do
    it "delegates to the activity" do
      block = block_of(:speed_quiz)

      expect(described_class.steps(block)).to eq(9)
      expect(described_class.config(block)[:questions].size).to eq(3)
      expect(described_class.view(block, 0)).to include(kind: "SPEED_QUIZ", phase: "question")
      expect(described_class.tally(block, 0)).to include(question: 0, counts: [ 0, 0, 0, 0 ])
    end

    it "falls back to the raw block config for passive blocks, and to {} for nil" do
      lobby = block_of(:lobby, config: { "welcome" => "hi" })

      expect(described_class.config(lobby)).to eq("welcome" => "hi")
      expect(described_class.config(nil)).to eq({})
      expect(described_class.view(lobby, 0)).to be_nil
      expect(described_class.tally(lobby, 0)).to be_nil
    end

    it "never reports fewer than one step" do
      expect(described_class.steps(nil)).to eq(1)
      expect(described_class.steps(block_of(:lobby))).to eq(1)
      expect(described_class.steps(block_of(:qna))).to eq(1)
    end
  end

  describe ".respond!" do
    it "passes to the activity and marks the block dirty for the ticker" do
      block = block_of(:this_or_that)

      described_class.respond!(live_session, block, 0, me, { "choice" => "A" })

      expect(Response.find_by(timeline_block: block, participant: me).value).to eq("A")
      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to eq([ "#{live_session.id}:#{block.id}" ])
    end

    it "does not mark dirty when the activity raises" do
      block = block_of(:this_or_that)

      expect { described_class.respond!(live_session, block, 0, me, { "choice" => "Z" }) }.to raise_error(ArgumentError)
      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to be_empty
    end

    it "raises a friendly ArgumentError for blocks that take no answers" do
      [ block_of(:qna), block_of(:lobby) ].each do |block|
        expect { described_class.respond!(live_session, block, 0, me, {}) }
          .to raise_error(ArgumentError, "Nothing to answer here. Just enjoy the ride.")
      end
    end

    it "returns the other participants the activity says are affected, never the sender, ignoring non-participants" do
      block = block_of(:this_or_that)
      other = create(:participant, live_session: live_session)
      activity = instance_double(described_class::ThisOrThat, respond!: [ me, other, nil, "junk" ])
      allow(described_class::ThisOrThat).to receive(:new).and_return(activity)

      expect(described_class.respond!(live_session, block, 0, me, {})).to eq([ other ])
    end

    it "returns [] when the activity returns nil or a row count" do
      block = block_of(:this_or_that)

      expect(described_class.respond!(live_session, block, 0, me, { "choice" => "A" })).to eq([])
    end
  end

  describe ".on_enter / .on_leave" do
    it "are false for activities without the hook, and for passive blocks" do
      expect(described_class.on_enter(live_session, block_of(:word_cloud), 0)).to be(false)
      expect(described_class.on_leave(live_session, block_of(:this_or_that), 0)).to be(false)
      expect(described_class.on_enter(live_session, block_of(:lobby), 0)).to be(false)
      expect(described_class.on_enter(live_session, nil, 0)).to be(false)
    end

    it "are true only when the hook returns exactly true" do
      block = block_of(:speed_quiz)
      create(:response, timeline_block: block, participant: me, key: "q0", value: { "choice" => 1, "ms" => 1, "points" => 900 })

      expect(described_class.on_enter(live_session, block, 1)).to be(true) # reveal banks points
      expect(described_class.on_enter(live_session, block, 1)).to be(false) # already banked
    end

    it "SpeedQuiz opening a question starts the clock but reports no points changed" do
      block = block_of(:speed_quiz)

      expect(described_class.on_enter(live_session, block, 0)).to be(false)
      expect(described_class.on_enter(live_session, block, 0)).to be(false)
      expect(described_class::SpeedQuiz.new(block).started_at(0).present?).to be(true)
      expect(Participant.sum(:total_score)).to eq(0)
    end
  end

  describe ".results" do
    it "is the private survey summary for Feedback, the step-0 tally for others, nil for passive blocks" do
      expect(described_class.results(block_of(:feedback)).map { |q| q[:id] }).to eq(%w[overall best improve])
      expect(described_class.results(block_of(:this_or_that))).to include(question: 0, total_votes: 0)
      expect(described_class.results(block_of(:lobby))).to be_nil
    end
  end

  describe ".rescue! / .seat_latecomer!" do
    it "are nil for blocks without seats and for no block" do
      [ :this_or_that, :qna, :lobby ].each do |t|
        expect(described_class.rescue!(live_session, block_of(t), 0)).to be_nil
        expect(described_class.seat_latecomer!(live_session, block_of(t), 0)).to be_nil
      end
      expect(described_class.rescue!(live_session, nil, 0)).to be_nil
    end

    it "Split Words: rescue deals a fresh block; a joiner is only seated once words are out, during pairs" do
      block = block_of(:split_words)
      create_list(:participant, 3, live_session:)

      expect(described_class.seat_latecomer!(live_session, block, 0)).to be_nil
      expect(described_class.rescue!(live_session, block, 0).size).to eq(3)
      late = create(:participant, live_session:)
      expect(described_class.seat_latecomer!(live_session, block, 1)).to be_nil
      expect(described_class.seat_latecomer!(live_session, block, 0)).to eq([ late ])
    end

    it "Imposter: a joiner is seated only while cards are read in a dealt round" do
      block = block_of(:imposter)
      create_list(:participant, 3, live_session:)
      described_class.on_enter(live_session, block, 0)
      late = create(:participant, live_session:)

      expect(described_class.seat_latecomer!(live_session, block, 1)).to be_nil
      expect(described_class.seat_latecomer!(live_session, block, 3)).to be_nil # round 2 not dealt yet
      expect(described_class.seat_latecomer!(live_session, block, 0)).to eq([ late ])
    end
  end

  describe ".personal? / .mine" do
    it "is personal only for activities that define mine" do
      expect(%i[speed_quiz split_words imposter].map { |t| described_class.personal?(block_of(t)) }).to all(be(true))
      expect(%i[this_or_that word_cloud qna feedback lobby].map { |t| described_class.personal?(block_of(t)) }).to all(be(false))
      expect(described_class.personal?(nil)).to be(false)
    end

    it "defaults to the participant's own responses keyed by response key" do
      block = block_of(:this_or_that)
      create(:response, timeline_block: block, participant: me, key: "q0", value: "B")
      create(:response, timeline_block: block, key: "q0", value: "A") # someone else's

      expect(described_class.mine(block, 0, me)).to eq(answers: { "q0" => "B" })
    end

    it "is empty without a block or participant" do
      expect(described_class.mine(nil, 0, me)).to eq(answers: {})
      expect(described_class.mine(block_of(:lobby), 0, nil)).to eq(answers: {})
    end

    it "delegates to the activity when it has its own" do
      expect(described_class.mine(block_of(:speed_quiz), 0, me)).to eq(answers: {}, personal: { answered: nil })
    end
  end

  describe ".mark_dirty" do
    it "adds live_session:block once however many times it is called" do
      block = block_of(:this_or_that)

      2.times { described_class.mark_dirty(live_session, block) }

      expect(LiveStore.redis.smembers(LiveStore.key("dirty"))).to eq([ "#{live_session.id}:#{block.id}" ])
    end
  end

  describe Activities::Qna do
    it "is a one-step, no-answer activity with a bare view and no tally" do
      activity = described_class.new(block_of(:qna))

      expect(activity.steps).to eq(1)
      expect(activity.view(0)).to eq(kind: "QNA")
      expect(activity.tally(0)).to be_nil
      expect(described_class.defaults).to eq({})
      expect { activity.respond!(0, me, {}) }.to raise_error(ArgumentError, "Nothing to answer here. Just enjoy the ride.")
    end
  end
end
