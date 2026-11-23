require "rails_helper"

RSpec.describe Activities::ThisOrThat do
  let(:live_session) { create(:live_session, :live) }
  let(:block) { create(:timeline_block, :this_or_that, live_session: live_session, position: 0, config: { "questions" => questions, "majority_rule" => true }) }
  let(:questions) { [ { "prompt" => "Pizza", "a" => "Pineapple", "b" => "Plain" }, { "prompt" => "Mornings", "a" => "Early", "b" => "Late" } ] }
  let(:people) { create_list(:participant, 3, live_session: live_session) }

  def activity = described_class.new(block)
  def vote(participant, choice, index: 0) = create(:response, timeline_block: block, participant:, key: "q#{index}", value: choice)

  describe ".defaults" do
    it "picks 3 questions from the bank with majority rule on, deterministically for a given random source" do
      first = described_class.defaults(random: Random.new(1))
      second = described_class.defaults(random: Random.new(1))

      expect(first).to eq(second)
      expect(first[:questions].size).to eq(3)
      expect(first[:questions]).to all(include(:prompt, :a, :b))
      expect(first[:majority_rule]).to be(true)
    end
  end

  describe ".config" do
    it "trims and caps fields at 140/60/60 characters" do
      block.update!(config: { "questions" => [ { "prompt" => "p" * 200, "a" => " #{"a" * 80} ", "b" => "b" } ] })

      q = activity.config[:questions].first
      expect([ q[:prompt].size, q[:a].size, q[:b] ]).to eq([ 140, 60, "b" ])
    end

    it "drops questions missing a side" do
      block.update!(config: { "questions" => [ { "prompt" => "x", "a" => "only a" }, { "a" => "A", "b" => "B" } ] })

      expect(activity.config[:questions]).to eq([ { prompt: "", a: "A", b: "B" } ])
    end

    it "falls back to a fixed pick of 3 seeded by the block id when no valid questions are saved" do
      block.update!(config: {})

      first = activity.config[:questions]
      expect(first.size).to eq(3)
      expect(activity.config[:questions]).to eq(first) # stable across calls, so it can't change mid-vote
    end

    it "defaults majority_rule to true and honours false" do
      expect(activity.config[:majority_rule]).to be(true)
      block.update!(config: { "questions" => questions, "majority_rule" => false })
      expect(activity.config[:majority_rule]).to be(false)
    end
  end

  describe ".steps / .current" do
    it "takes two presses per question: vote, then reveal" do
      expect(activity.steps).to eq(4)
      expect((0..3).map { |s| activity.current(s).then { |i, q, revealed| [ i, q[:prompt], revealed ] } })
        .to eq([ [ 0, "Pizza", false ], [ 0, "Pizza", true ], [ 1, "Mornings", false ], [ 1, "Mornings", true ] ])
    end

    it "clamps a step beyond the end to the last question" do
      expect(activity.current(99).first).to eq(1)
    end
  end

  describe ".view" do
    it "shows the question without results while voting" do
      expect(activity.view(0)).to eq(kind: "THIS_OR_THAT", index: 0, total: 2, prompt: "Pizza", a: "Pineapple", b: "Plain",
                                                   revealed: false, majority_rule: true)
    end

    it "adds the tally on reveal" do
      vote(people[0], "A")

      view = activity.view(1)

      expect(view).to include(revealed: true, results: include(votes_a: 1, votes_b: 0, percent_a: 100))
    end
  end

  describe ".tally" do
    it "is 50/50 with no votes" do
      expect(activity.tally(0)).to eq(question: 0, votes_a: 0, votes_b: 0, total_votes: 0, percent_a: 50, percent_b: 50)
    end

    it "counts per question and rounds percentages so they add to 100" do
      vote(people[0], "A")
      vote(people[1], "B")
      vote(people[2], "B")
      vote(people[0], "A", index: 1)

      expect(activity.tally(0)).to include(votes_a: 1, votes_b: 2, percent_a: 33, percent_b: 67)
      expect(activity.tally(2)).to include(question: 1, votes_a: 1, votes_b: 0)
    end

    it "gives the same tally for the vote and reveal steps of one question" do
      vote(people[0], "A")

      expect(activity.tally(0)).to eq(activity.tally(1))
    end
  end

  describe ".respond!" do
    it "stores the choice under the current question key" do
      activity.respond!(2, people[0], { "choice" => "b" })

      expect(Response.find_by(timeline_block: block, participant: people[0])).to have_attributes(key: "q1", value: "B")
    end

    it "lets people change their vote while voting is open" do
      activity.respond!(0, people[0], { "choice" => "A" })
      activity.respond!(0, people[0], { "choice" => "B" })

      expect(Response.where(participant: people[0]).pluck(:value)).to eq([ "B" ])
    end

    it "refuses votes once revealed" do
      expect { activity.respond!(1, people[0], { "choice" => "A" }) }
        .to raise_error(ArgumentError, "The votes are already in. Catch the next one.")
    end

    it "refuses anything but A or B" do
      [ "C", "", nil, 1 ].each do |choice|
        expect { activity.respond!(0, people[0], { "choice" => choice }) }
          .to raise_error(ArgumentError, "Pick a riverbank: This or That.")
      end
    end
  end

  describe ".on_enter (Majority Rule scoring)" do
    before do
      vote(people[0], "A")
      vote(people[1], "A")
      vote(people[2], "B")
    end

    it "does nothing while voting is open" do
      expect(activity.on_enter(0)).to be(false)
      expect(people.map { |p| p.reload.total_score }).to eq([ 0, 0, 0 ])
    end

    it "gives +100 to everyone who picked the majority on reveal, and returns true" do
      expect(activity.on_enter(1)).to be(true)

      expect(people.map { |p| p.reload.total_score }).to eq([ 100, 100, 0 ])
    end

    it "scores each question once, however often the reveal is re-entered" do
      3.times { activity.on_enter(1) }

      expect(people[0].reload.total_score).to eq(100)
    end

    it "scores later questions separately" do
      activity.on_enter(1)
      people.each { |p| vote(p, "B", index: 1) }
      activity.on_enter(3)

      expect(people.map { |p| p.reload.total_score }).to eq([ 200, 200, 100 ])
    end

    it "gives no points on a tie, and burns the once-only lock for that question" do
      vote_tie_breaker = create(:participant, live_session: live_session)
      vote(vote_tie_breaker, "B")

      expect(activity.on_enter(1)).to be(false)
      expect(Participant.sum(:total_score)).to eq(0)
      # a late vote after the tie does not re-score on a second reveal
      Response.where(timeline_block: block, participant: people[2]).update_all(value: '"A"')
      activity.on_enter(1)
      expect(Participant.sum(:total_score)).to eq(0)
    end

    it "gives no points when majority rule is off" do
      block.update!(config: { "questions" => questions, "majority_rule" => false })

      expect(activity.on_enter(1)).to be(false)
      expect(Participant.sum(:total_score)).to eq(0)
    end
  end

  describe "live counters (WIP C3)" do
    def pick(participant, choice, index: 0, step: index * 2) = activity.respond!(step, participant, { "choice" => choice })
    def db_counts(index = 0) = Response.where(timeline_block: block, key: "q#{index}").group(Arel.sql("value #>> '{}'")).count

    it "reads the tally from Redis once it is built: later reads and answers run no SQL on responses" do
      activity.tally(0)
      pick(people[0], "A")
      pick(people[1], "A")
      queries = sql_queries { expect(activity.tally(0)).to include(votes_a: 2, votes_b: 0, total_votes: 2) }

      expect(queries).to be_empty
    end

    it "moves a vote when someone changes their mind, and counts questions apart" do
      activity.tally(0)
      pick(people[0], "A")
      pick(people[0], "B")
      pick(people[1], "A", index: 1)

      expect(activity.tally(0)).to include(votes_a: 0, votes_b: 1)
      expect(activity.tally(2)).to include(question: 1, votes_a: 1, votes_b: 0)
    end

    it "does not double count a repeated identical tap" do
      activity.tally(0)
      3.times { pick(people[0], "B") }

      expect(activity.tally(0)).to include(votes_a: 0, votes_b: 1)
    end

    it "builds from votes that already exist (a restart, or a flushed Redis)" do
      vote(people[0], "A")
      vote(people[1], "B")

      expect(activity.tally(0)).to include(votes_a: 1, votes_b: 1)
    end

    it "agrees with a database recount after a mix of votes and changes of mind" do
      activity.tally(0)
      random = Random.new(3)
      people.each { |p| pick(p, %w[A B].sample(random:)) }
      12.times { pick(people.sample(random:), %w[A B].sample(random:)) }

      expect(activity.tally(0).values_at(:votes_a, :votes_b)).to eq(db_counts.values_at("A", "B").map(&:to_i))
    end

    it "recounts from the database at the reveal, so points never come from a drifted counter" do
      activity.tally(0)
      pick(people[0], "A")
      pick(people[1], "A")
      pick(people[2], "B")
      TallyCounter.add(block, "q0", "B" => 5) # drift

      expect(activity.on_enter(1)).to be(true)

      expect(activity.tally(1)).to include(votes_a: 2, votes_b: 1)
      expect(people.map { |p| p.reload.total_score }).to eq([ 100, 100, 0 ])
    end

    it "repairs drift once the counters expire" do
      activity.tally(0)
      pick(people[0], "A")
      TallyCounter.add(block, "q0", "A" => 9)
      LiveStore.redis.expire(TallyCounter.key(block, "q0"), 0)

      expect(activity.tally(0)).to include(votes_a: 1)
    end
  end
end
