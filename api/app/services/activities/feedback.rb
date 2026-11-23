# Private feedback survey (spec module 7): ratings, chips and free text. The stage only ever sees how many
# answered; the answers stay in the cockpit (results).
module Activities
  class Feedback < Base
    KINDS = %w[rating chips text].freeze

    def self.defaults
      { questions: [
        { id: "overall", kind: "rating", prompt: "How was today overall?" },
        { id: "best", kind: "chips", prompt: "What worked best?", options: [ "The talks", "The games", "Meeting people", "Q&A" ] },
        { id: "improve", kind: "text", prompt: "One thing we should change next time?" }
      ] }
    end

    def view(_step) = { kind: "FEEDBACK", questions: config[:questions] }

    def tally(_step) = { responses: Response.where(timeline_block: block, key: "survey").count }

    def results
      answers = Response.where(timeline_block: block, key: "survey").order(:created_at, :id).pluck(:value)
      config[:questions].map do |q|
        values = answers.filter_map { |a| a[q[:id]] }
        q.merge(summary(q, values))
      end
    end

    def respond!(_step, participant, data)
      raw = data["answers"].respond_to?(:to_h) ? data["answers"].to_h : {}
      answers = config[:questions].each_with_object({}) do |q, out|
        v = raw[q[:id]]
        case q[:kind]
        when "rating" then out[q[:id]] = v.to_i if v.to_i.between?(1, 5)
        when "chips"
          picked = Array(v).map(&:to_s) & q[:options]
          out[q[:id]] = picked if picked.any?
        when "text" then out[q[:id]] = v.to_s.squish.first(500) if v.present?
        end
      end
      raise ArgumentError, "Answer at least one question and we’ll send it off." if answers.empty?
      Response.record!(block, participant, "survey", answers)
    end

    private

    def summary(q, values)
      case q[:kind]
      when "rating"
        nums = values.map(&:to_i).select { |n| n.between?(1, 5) }
        { average: nums.empty? ? nil : (nums.sum.to_f / nums.size).round(1), count: nums.size,
          distribution: (1..5).map { |n| nums.count(n) } }
      when "chips" then { counts: q[:options].map { |o| values.flatten.count(o) }, count: values.size }
      else { answers: values.map(&:to_s).reject(&:blank?), count: values.size }
      end
    end

    def parse_config(c)
      qs = Array(c[:questions]).each_with_index.filter_map do |q, i|
        q = q.to_h.symbolize_keys
        next unless KINDS.include?(q[:kind]) && q[:prompt].present?
        { id: q[:id].presence&.to_s&.first(40) || "q#{i}", kind: q[:kind], prompt: q[:prompt].to_s.strip.first(140),
          options: q[:kind] == "chips" ? Array(q[:options]).map { |o| o.to_s.strip.first(40) }.reject(&:blank?).first(8) : nil }.compact
      end
      { questions: qs.presence || self.class.defaults[:questions] }
    end
  end
end
