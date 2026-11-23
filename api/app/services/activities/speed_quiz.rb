# Speed Quiz (spec module 5): four-option trivia scored on correctness and speed, three presses per question:
#   step 3n     question open, the clock runs on every screen
#   step 3n+1   answer revealed with how the room split
#   step 3n+2   top-5 leaderboard
# One answer per question, no changing your mind. Points: 1000 for an instant right answer, down to 500 at the
# buzzer, 0 if wrong. The clock starts on the server when the room first arrives at the question.
module Activities
  class SpeedQuiz < Base
    self.game = true

    SHAPES = %w[▲ ◆ ● ■].freeze
    GRACE_MS = 750 # network slack after the buzzer

    def self.defaults
      { questions: [
        { prompt: "What do you call a group of otters floating together?", options: [ "A pod", "A raft", "A gaggle", "A crew" ], correct: 1, seconds: 20 },
        { prompt: "Why do sea otters hold paws while they sleep?", options: [ "To keep warm", "To share snacks", "So they don't drift apart", "To practise dancing" ], correct: 2, seconds: 20 },
        { prompt: "Where does a sea otter keep its favourite rock?", options: [ "Behind its ear", "In a pouch under its arm", "Buried in its den", "It doesn't have one" ], correct: 1, seconds: 20 }
      ] }
    end

    def steps = config[:questions].size * 3

    def current(step)
      qs = config[:questions]
      index = (step / 3).clamp(0, qs.size - 1)
      phase = %w[question reveal leaderboard][step % 3]
      [ index, qs[index], phase ]
    end

    def started_at(index) = LiveStore.redis.get(timer_key(index))&.to_i

    def remaining_ms(index, q)
      start = started_at(index)
      return q[:seconds] * 1000 unless start
      [ start + q[:seconds] * 1000 - now_ms, 0 ].max
    end

    # Starts the clock the first time the room reaches a question (going back doesn't restart it), and banks
    # everyone's points at the reveal, so nobody's total gives the answer away early.
    def on_enter(step)
      index, _, phase = current(step)
      case phase
      when "question"
        LiveStore.redis.set(timer_key(index), now_ms, nx: true, ex: 2.days.to_i)
        false
      else
        TallyCounter.reset(block, tally_scope(index)) # the reveal shows the final split, recounted from the database
        bank_points!(index)
      end
    end

    # Leaving the block mid-question still counts the answers already given.
    def on_leave(step)
      index, = current(step)
      bank_points!(index)
    end

    def bank_points!(index)
      return false unless LiveStore.redis.set(LiveStore.key("quiz", block.id, index, "banked"), "1", nx: true, ex: 7.days.to_i)
      Response.where(timeline_block: block, key: "q#{index}").pluck(:participant_id, Arel.sql("(value->>'points')::int")).each do |id, points|
        Participant.where(id:).update_all([ "total_score = total_score + ?", points ]) if points.to_i.positive?
      end
      true
    end

    def view(step)
      index, q, phase = current(step)
      base = { kind: "SPEED_QUIZ", index:, total: config[:questions].size, phase:, prompt: q[:prompt],
               options: q[:options], shapes: SHAPES, seconds: q[:seconds] }
      case phase
      when "question" then base.merge(remaining_ms: remaining_ms(index, q))
      when "reveal" then base.merge(correct: q[:correct], results: tally(step))
      else base.merge(correct: q[:correct], leaderboard:)
      end
    end

    def tally(step)
      index, = current(step)
      stored = TallyCounter.counts(block, tally_scope(index)) { Response.where(timeline_block: block, key: "q#{index}").group(Arel.sql("value->>'choice'")).count }
      counts = (0..3).map { |i| stored[i.to_s].to_i }
      { question: index, answered: counts.sum, counts: }
    end

    def leaderboard(limit: 5)
      live_session.participants.where("total_score > 0").order(total_score: :desc, created_at: :asc).limit(limit)
                  .map.with_index(1) { |p, rank| { rank:, nickname: p.nickname, avatar: p.avatar_icon, score: p.total_score } }
    end

    def respond!(step, participant, data)
      index, q, phase = current(step)
      raise ArgumentError, "Answers are locked for this one. Get ready for the next." unless phase == "question"
      elapsed = now_ms - (started_at(index) || now_ms)
      raise ArgumentError, "Time’s up on this one. Speedier paws next round." if elapsed > q[:seconds] * 1000 + GRACE_MS
      choice = Integer(data["choice"], exception: false)
      raise ArgumentError, "Tap one of the four shapes." unless choice&.between?(0, 3)

      correct = choice == q[:correct]
      points = correct ? (1000 - 500.0 * elapsed.clamp(0, q[:seconds] * 1000) / (q[:seconds] * 1000)).round : 0
      inserted = Response.insert({ timeline_block_id: block.id, participant_id: participant.id, key: "q#{index}",
                                   value: { choice:, ms: elapsed, points: } },
                                 unique_by: :idx_responses_unique, record_timestamps: true)
      raise ArgumentError, "You’ve already locked in an answer." if inserted.rows.empty?
      TallyCounter.add(block, tally_scope(index), { choice.to_s => 1 })
      nil
    end

    # Your own answer, without giving away whether it's right until the reveal.
    def mine_all(step, participants)
      index, q, phase = current(step)
      answers = Response.where(timeline_block: block, participant_id: participants.map(&:id), key: "q#{index}").pluck(:participant_id, :value).to_h
      ranks = standings(participants) if phase == "leaderboard"
      participants.to_h do |participant|
        answer = answers[participant.id]
        personal = { answered: answer ? answer["choice"] : nil }
        if phase != "question"
          personal[:correct] = answer ? answer["choice"] == q[:correct] : nil
          personal[:points] = answer ? answer["points"] : 0
        end
        personal.merge!(ranks[participant.id]) if ranks
        [ participant.id, { answers: {}, personal: } ]
      end
    end

    private

    # Everyone's rank and the room size from one read of the scores (so the totals are current, whatever the
    # participant objects say): you are 1 + the number of people with more points.
    def standings(participants)
      scores = live_session.participants.pluck(:id, :total_score).to_h
      sorted = scores.values.sort
      participants.to_h do |participant|
        ahead = sorted.size - (sorted.bsearch_index { |score| score > scores[participant.id].to_i } || sorted.size)
        [ participant.id, { rank: ahead + 1, of: sorted.size } ]
      end
    end

    def timer_key(index) = LiveStore.key("quiz", block.id, index)
    def tally_scope(index) = "q#{index}"

    def parse_config(c)
      qs = Array(c[:questions]).filter_map do |q|
        q = q.to_h.symbolize_keys
        options = Array(q[:options]).map { |o| o.to_s.strip.first(80) }
        next unless q[:prompt].present? && options.size == 4 && options.all?(&:present?)
        { prompt: q[:prompt].to_s.strip.first(160), options:, correct: q[:correct].to_i.clamp(0, 3), seconds: q[:seconds].to_i.zero? ? 20 : q[:seconds].to_i.clamp(5, 120) }
      end
      { questions: qs.presence || self.class.defaults[:questions] }
    end
  end
end
