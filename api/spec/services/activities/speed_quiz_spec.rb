require "rails_helper"

RSpec.describe Activities::SpeedQuiz do
  let(:live_session) { create(:live_session, :live) }
  let(:questions) do
    [ { "prompt" => "Q1", "options" => %w[a b c d], "correct" => 1, "seconds" => 20 },
      { "prompt" => "Q2", "options" => %w[e f g h], "correct" => 3, "seconds" => 10 } ]
  end
  let(:block) { create(:timeline_block, :speed_quiz, live_session: live_session, position: 0, config: { "questions" => questions }) }
  let(:me) { create(:participant, live_session: live_session) }
  let(:other) { create(:participant, live_session: live_session) }

  before { freeze_time }

  def activity = described_class.new(block)
  def open_question(step = 0) = activity.on_enter(step)
  def answer(choice, participant = me, step: 0) = activity.respond!(step, participant, { "choice" => choice })
  def stored(participant = me, key = "q0") = Response.find_by(timeline_block: block, participant:, key:).value

  describe ".config" do
    it "keeps only questions with a prompt and exactly 4 non-blank options" do
      block.update!(config: { "questions" => [
        { "prompt" => "ok", "options" => %w[a b c d] },
        { "prompt" => "three", "options" => %w[a b c] },
        { "prompt" => "blank option", "options" => [ "a", "b", "c", " " ] },
        { "options" => %w[a b c d] }
      ] })

      expect(activity.config[:questions].map { |q| q[:prompt] }).to eq([ "ok" ])
    end

    it "clamps correct to 0..3 and seconds to 5..120" do
      block.update!(config: { "questions" => [
        { "prompt" => "a", "options" => %w[a b c d], "correct" => 9, "seconds" => 1 },
        { "prompt" => "b", "options" => %w[a b c d], "correct" => -2, "seconds" => 999 },
        { "prompt" => "c", "options" => %w[a b c d], "seconds" => 30 }
      ] })

      expect(activity.config[:questions].map { |q| q.values_at(:correct, :seconds) }).to eq([ [ 3, 5 ], [ 0, 120 ], [ 0, 30 ] ])
    end

    it "falls back to the default 20 seconds when seconds is missing or 0" do
      block.update!(config: { "questions" => [
        { "prompt" => "a", "options" => %w[a b c d] },
        { "prompt" => "b", "options" => %w[a b c d], "seconds" => 0 }
      ] })

      expect(activity.config[:questions].map { |q| q[:seconds] }).to eq([ 20, 20 ])
    end

    it "falls back to the 3 stock questions" do
      block.update!(config: {})

      expect(activity.config[:questions].size).to eq(3)
    end
  end

  describe ".steps / .current" do
    it "takes three presses per question: question, reveal, leaderboard" do
      expect(activity.steps).to eq(6)
      expect((0..5).map { |s| activity.current(s).then { |i, _q, phase| [ i, phase ] } })
        .to eq([ [ 0, "question" ], [ 0, "reveal" ], [ 0, "leaderboard" ], [ 1, "question" ], [ 1, "reveal" ], [ 1, "leaderboard" ] ])
    end
  end

  describe ".on_enter / timer" do
    it "starts the server clock the first time the room reaches a question, and going back does not restart it" do
      open_question
      first = activity.started_at(0)
      travel 5.seconds
      open_question

      expect(first).to eq((Time.now.to_f * 1000).to_i - 5000)
      expect(activity.started_at(0)).to eq(first)
    end

    it "keeps a separate clock per question" do
      open_question(0)
      travel 30.seconds
      open_question(3)

      expect(activity.started_at(1) - activity.started_at(0)).to eq(30_000)
    end

    it "gives the full time before the clock has started" do
      q = activity.config[:questions].first

      expect(activity.remaining_ms(0, q)).to eq(20_000)
    end

    it "counts remaining time down to zero and no lower" do
      open_question
      q = activity.config[:questions].first
      travel 8.seconds
      expect(activity.remaining_ms(0, q)).to eq(12_000)
      travel 60.seconds
      expect(activity.remaining_ms(0, q)).to eq(0)
    end
  end

  describe ".respond!" do
    before { open_question }

    it "scores 1000 for an instant correct answer" do
      answer(1)

      expect(stored).to eq("choice" => 1, "ms" => 0, "points" => 1000)
    end

    it "scales linearly from 1000 down to 500 over the question time (20s: 10s in = 750, at the buzzer = 500)" do
      travel 10.seconds
      answer(1)
      travel 10.seconds
      answer(1, other)

      expect(stored["points"]).to eq(750)
      expect(stored(other)["points"]).to eq(500)
    end

    it "accepts answers within the 750ms grace after the buzzer, scored as 500" do
      travel_to(Time.now + 20.7, with_usec: true)
      answer(1)

      expect(stored["points"]).to eq(500)
    end

    it "refuses answers after the grace" do
      travel_to(Time.now + 20.751, with_usec: true)

      expect { answer(1) }.to raise_error(ArgumentError, "Time’s up on this one. Speedier paws next round.")
      expect(Response.count).to eq(0)
    end

    it "uses each question's own time limit" do
      open_question(3)
      travel_to(Time.now + 10.751, with_usec: true)

      expect { answer(3, step: 3) }.to raise_error(ArgumentError, /Time’s up/)
    end

    it "scores 0 for a wrong answer but still records the choice" do
      answer(0)

      expect(stored).to eq("choice" => 0, "ms" => 0, "points" => 0)
    end

    it "locks in the first answer: no changing your mind" do
      answer(0)

      expect { answer(1) }.to raise_error(ArgumentError, "You’ve already locked in an answer.")
      expect(stored["choice"]).to eq(0)
    end

    it "accepts the choice as a numeric string" do
      answer("1")

      expect(stored["choice"]).to eq(1)
    end

    it "refuses anything but 0-3" do
      [ 4, -1, "x", nil, "" ].each { |c| expect { answer(c) }.to raise_error(ArgumentError, "Tap one of the four shapes.") }
    end

    it "refuses answers outside the question phase" do
      expect { answer(1, step: 1) }.to raise_error(ArgumentError, "Answers are locked for this one. Get ready for the next.")
      expect { answer(1, step: 2) }.to raise_error(ArgumentError, /locked/)
    end

    it "treats a missing clock as elapsed 0 (never penalizes the answer)" do
      LiveStore.redis.flushdb

      answer(1)

      expect(stored["ms"]).to eq(0)
    end

    it "returns nil (no other phones need a refresh)" do
      expect(answer(1)).to be_nil
    end
  end

  describe "banking points" do
    before do
      open_question
      answer(1)
      travel 10.seconds
      answer(1, other)
      answer(0, create(:participant, live_session: live_session))
    end

    it "adds points to total_score only at the reveal, so totals don't give the answer away early" do
      expect(Participant.where(id: [ me.id, other.id ]).pluck(:total_score)).to eq([ 0, 0 ])

      expect(open_question(1)).to be(true)

      expect([ me, other ].map { |p| p.reload.total_score }).to eq([ 1000, 750 ])
    end

    it "banks once per question, whichever of reveal, leaderboard or leaving comes first" do
      open_question(1)
      open_question(2)
      activity.on_leave(2)
      open_question(1)

      expect(me.reload.total_score).to eq(1000)
    end

    it "banks answers already given when the host leaves mid-question" do
      expect(activity.on_leave(0)).to be(true)

      expect(me.reload.total_score).to eq(1000)
    end

    it "adds up across questions" do
      open_question(1)
      open_question(3)
      travel 5.seconds
      answer(3, step: 3)
      open_question(4)

      expect(Participant.find(me.id).total_score).to eq(1000 + 750)
    end
  end

  describe ".view" do
    before { open_question }

    it "question phase: prompt, options, shapes, and the time left" do
      travel 5.seconds

      expect(activity.view(0)).to eq(kind: "SPEED_QUIZ", index: 0, total: 2, phase: "question", prompt: "Q1", options: %w[a b c d],
                                                   shapes: %w[▲ ◆ ● ■], seconds: 20, remaining_ms: 15_000)
    end

    it "reveal phase: the right answer and how the room split, without remaining_ms" do
      answer(1)
      answer(2, other)

      view = activity.view(1)

      expect(view).to include(phase: "reveal", correct: 1, results: { question: 0, answered: 2, counts: [ 0, 1, 1, 0 ] })
      expect(view).not_to have_key(:remaining_ms)
    end

    it "leaderboard phase: the top 5 with the answer" do
      view = activity.view(2)

      expect(view).to include(phase: "leaderboard", correct: 1, leaderboard: [])
    end
  end

  describe ".leaderboard" do
    it "ranks by score descending, ties broken by who joined first, hides zero scores, caps at 5" do
      people = Array.new(7) { |i| create(:participant, live_session: live_session, nickname: "P#{i}", total_score: [ 300, 500, 500, 0, 100, 200, 400 ][i], created_at: i.minutes.ago) }

      board = activity.leaderboard

      expect(board.map { |r| r[:nickname] }).to eq(%w[P2 P1 P6 P0 P5])
      expect(board.first).to eq(rank: 1, nickname: "P2", avatar: people[2].avatar_icon, score: 500)
      expect(board.map { |r| r[:rank] }).to eq([ 1, 2, 3, 4, 5 ])
    end
  end

  describe ".mine" do
    before { open_question }

    it "hides correctness while the question is open" do
      answer(1)

      expect(activity.mine(0, me)).to eq(answers: {}, personal: { answered: 1 })
    end

    it "is answered: nil before answering" do
      expect(activity.mine(0, me)[:personal]).to eq(answered: nil)
    end

    it "reveals correctness and points on the reveal step" do
      answer(1)
      answer(0, other)

      expect(activity.mine(1, me)[:personal]).to eq(answered: 1, correct: true, points: 1000)
      expect(activity.mine(1, other)[:personal]).to eq(answered: 0, correct: false, points: 0)
    end

    it "gives nil correct and 0 points to someone who did not answer" do
      expect(activity.mine(1, me)[:personal]).to eq(answered: nil, correct: nil, points: 0)
    end

    it "adds rank and field size on the leaderboard step" do
      answer(1)
      answer(1, other)
      open_question(1)
      me.reload.update!(total_score: 1200)

      expect(activity.mine(2, me)[:personal]).to include(rank: 1, of: 2)
      expect(activity.mine(2, other)[:personal]).to include(rank: 2, of: 2)
    end
  end

  describe ".tally" do
    it "counts answers per option for the current question" do
      open_question
      answer(1)
      answer(1, other)
      open_question(3)
      answer(0, me, step: 3)

      expect(activity.tally(0)).to eq(question: 0, answered: 2, counts: [ 0, 2, 0, 0 ])
      expect(activity.tally(4)).to eq(question: 1, answered: 1, counts: [ 1, 0, 0, 0 ])
    end
  end

  describe "live counters (WIP C3)" do
    let(:crowd) { create_list(:participant, 4, live_session: live_session) }

    before { open_question }

    it "serves the split from Redis once built: answering and reading run no SQL on responses" do
      activity.tally(0)
      answer(1)
      answer(1, other)
      queries = sql_queries { expect(activity.tally(0)).to eq(question: 0, answered: 2, counts: [ 0, 2, 0, 0 ]) }

      expect(queries).to be_empty
    end

    it "does not count a refused second answer" do
      activity.tally(0)
      answer(1)
      expect { answer(2) }.to raise_error(ArgumentError, /already locked in/)

      expect(activity.tally(0)).to include(answered: 1, counts: [ 0, 1, 0, 0 ])
    end

    it "builds from answers that already exist, and counts questions apart" do
      answer(3)
      activity.on_enter(3)
      answer(0, me, step: 3)

      expect(activity.tally(0)).to include(question: 0, counts: [ 0, 0, 0, 1 ])
      expect(activity.tally(3)).to include(question: 1, counts: [ 1, 0, 0, 0 ])
    end

    it "recounts at the reveal, so the split on screen and the points come from the database" do
      activity.tally(0)
      crowd.each_with_index { |p, i| answer(i % 2 == 0 ? 1 : 0, p) }
      TallyCounter.add(block, "q0", "1" => 7) # drift

      activity.on_enter(1)

      expect(activity.tally(1)).to include(answered: 4, counts: [ 2, 2, 0, 0 ])
      expect(crowd.first.reload.total_score).to eq(1000)
    end
  end

  describe "#mine_all (WIP C2)" do
    let(:crowd) { create_list(:participant, 6, live_session: live_session) }

    before do
      open_question
      crowd.each_with_index { |p, i| answer(i % 4, p) }
      crowd.each_with_index { |p, i| p.update_columns(total_score: [ 300, 300, 100, 0, 900, 50 ][i]) }
    end

    it "gives everyone the same personal view as asking about them alone, at every phase" do
      (0..2).each do |step|
        together = activity.mine_all(step, crowd)

        expect(crowd.map { |p| together[p.id] }).to eq(crowd.map { |p| activity.mine(step, p) })
      end
    end

    it "ranks by the scores in the database, with ties sharing a rank, whatever the participant objects say" do
      stale = crowd.map { |p| Participant.find(p.id).tap { |s| s.total_score = 0 } }

      ranks = activity.mine_all(2, stale).transform_values { |v| v[:personal].values_at(:rank, :of) }

      expect(crowd.map { |p| ranks[p.id] }).to eq([ [ 2, 6 ], [ 2, 6 ], [ 4, 6 ], [ 6, 6 ], [ 1, 6 ], [ 5, 6 ] ])
    end

    it "is two queries for the whole room on the leaderboard (answers, scores), one before it" do
      expect(sql_queries { activity.mine_all(2, crowd) }.size).to eq(2)
      expect(sql_queries { activity.mine_all(0, crowd) }.size).to eq(1)
    end

    it "keeps the answer secret until the reveal" do
      expect(activity.mine_all(0, crowd).values.map { |v| v[:personal].keys }).to all(eq([ :answered ]))
    end
  end
end
