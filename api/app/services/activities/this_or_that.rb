# This or That (spec module 3): two-sided dilemmas, two presses per question: open voting, then reveal.
# With Majority Rule on, everyone who picked the room's majority gets +100 at the reveal.
module Activities
  class ThisOrThat < Base
    self.game = true

    def self.defaults(random: Random.new)
      { questions: Content.question_bank.sample(3, random:).map { |q| { prompt: q[:topic], a: q[:a], b: q[:b] } }, majority_rule: true }
    end

    def steps = config[:questions].size * 2

    def current(step)
      qs = config[:questions]
      index = (step / 2).clamp(0, qs.size - 1)
      [ index, qs[index], step.odd? ]
    end

    def view(step)
      index, q, revealed = current(step)
      base = { kind: "THIS_OR_THAT", index:, total: config[:questions].size, prompt: q[:prompt], a: q[:a], b: q[:b],
               revealed:, majority_rule: config[:majority_rule] }
      revealed ? base.merge(results: tally(step)) : base
    end

    def tally(step)
      index, = current(step)
      counts = TallyCounter.counts(block, "q#{index}") { Response.where(timeline_block: block, key: "q#{index}").group(Arel.sql("value #>> '{}'")).count }
      a = counts["A"].to_i
      b = counts["B"].to_i
      total = a + b
      pa = total.zero? ? 50 : (a * 100.0 / total).round
      { question: index, votes_a: a, votes_b: b, total_votes: total, percent_a: pa, percent_b: 100 - pa }
    end

    def respond!(step, participant, data)
      index, _, revealed = current(step)
      raise ArgumentError, "The votes are already in. Catch the next one." if revealed
      choice = data["choice"].to_s.upcase
      raise ArgumentError, "Pick a riverbank: This or That." unless %w[A B].include?(choice)
      previous = Response.record_replacing!(block, participant, "q#{index}", choice)
      TallyCounter.add(block, "q#{index}", Hash.new(0).tap { |deltas| deltas[previous] -= 1 if previous; deltas[choice] += 1 })
      nil
    end

    # The reveal shows (and scores) the final count, so it is recounted from the database, not the live counters.
    def on_enter(step)
      return false unless step.odd?
      TallyCounter.reset(block, "q#{current(step).first}")
      score_reveal!(step)
    end

    # Majority Rule: +100 to everyone who picked the room's majority. Runs once per question, on reveal.
    def score_reveal!(step)
      index, = current(step)
      return false unless config[:majority_rule]
      return false unless LiveStore.redis.set(LiveStore.key("scored", block.id, index), "1", nx: true, ex: 7.days.to_i)
      t = tally(step)
      return false if t[:votes_a] == t[:votes_b]
      winner = t[:votes_a] > t[:votes_b] ? "A" : "B"
      ids = Response.where(timeline_block: block, key: "q#{index}").where("value #>> '{}' = ?", winner).pluck(:participant_id)
      Participant.where(id: ids).update_all("total_score = total_score + 100")
      true
    end

    private

    def parse_config(c)
      questions = Array(c[:questions]).filter_map do |q|
        q = q.to_h.symbolize_keys
        { prompt: q[:prompt].to_s.strip.first(140), a: q[:a].to_s.strip.first(60), b: q[:b].to_s.strip.first(60) } if q[:a].present? && q[:b].present?
      end
      # A block saved without questions gets a fixed pick (seeded by its id), so it can't change mid-vote.
      fallback = -> { self.class.defaults(random: Random.new(Digest::MD5.hexdigest(block.id.to_s).to_i(16)))[:questions] }
      { questions: questions.presence || fallback.call, majority_rule: c.fetch(:majority_rule, true) }
    end
  end
end
