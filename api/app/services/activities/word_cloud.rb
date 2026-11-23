# Word Cloud and polls (spec module 4): in "cloud" mode everyone sends up to three words that float on the stage;
# in "poll" mode they tap one of the host's options. One step either way.
module Activities
  class WordCloud < Base
    self.game = true

    MAX_WORDS = 3
    # Words that never reach the projector. ROOTS are blocked anywhere inside a word (they don't hide inside
    # normal English words); WHOLE_WORDS only when they stand alone, so "class", "cocktail" and "Dickens" pass.
    ROOTS = %w[fuck fck shit bitch bastard faggot retard whore twat motherf cocksuck dickhead
               asshole arsehole slut porn bollock].freeze
    WHOLE_WORDS = %w[ass arse dick cock prick pussy tits tit boobs fag piss cum jizz spunk douche hoe hoes thot
                     nazi kys stfu wtf cunt wank wanker rapist pedo nigger nigga].freeze
    LEET = { "0" => "o", "1" => "i", "3" => "e", "4" => "a", "5" => "s", "7" => "t", "8" => "b", "@" => "a", "$" => "s", "!" => "i" }.freeze

    def self.defaults = { mode: "cloud", prompt: "One word for how you're feeling right now?", options: [] }

    def self.clean(raw)
      word = raw.to_s.unicode_normalize(:nfkc).downcase.gsub(/[^\p{L}\p{N}\s'-]/, "").squish
      word if word.length.between?(1, 30) && word.split.size <= 3
    end

    # Undo look-alike swaps (sh1t, @ss, $hit) before cleaning, since cleaning strips the symbols.
    def self.raw_for_filter(raw) = raw.to_s.unicode_normalize(:nfkc).downcase.gsub(/[01345780@$!]/, LEET)

    # Checked word by word. Stretched letters still count ("fuuuck", "asss"), but never make a word shorter
    # than the bad one, so "as" isn't mistaken for "ass". Asterisks are read as masked letters first ("sh*t").
    def self.rude?(text)
      text.gsub(/[._-]/, "").gsub(/[^\p{L}\s*]/, " ").split.any? do |raw|
        next true if masked?(raw)

        w = raw.delete("*")
        s = w.squeeze
        WHOLE_WORDS.any? { |bad| [ bad, "#{bad}s" ].include?(w) || (s == bad.squeeze && w.length >= bad.length) } ||
          ROOTS.any? { |root| w.include?(root) || s.include?(root.squeeze) }
      end
    end

    # "sh*t", "f**k", "a**": each * hides one letter of a listed word. The first letter has to show, so a bare "***"
    # or "*it" passes.
    def self.masked?(word)
      return false unless word.include?("*")

      MASKED_ROOTS.any? { |re| re.match?(word) } || MASKED_WHOLE_WORDS.any? { |re| re.match?(word) }
    end

    def self.mask_pattern(bad) = bad.chars.each_with_index.map { |c, i| i.zero? ? Regexp.escape(c) : "[#{Regexp.escape(c)}*]" }.join
    MASKED_ROOTS = ROOTS.map { |bad| Regexp.new(mask_pattern(bad)) }.freeze
    MASKED_WHOLE_WORDS = WHOLE_WORDS.map { |bad| Regexp.new("\\A#{mask_pattern(bad)}s?\\z") }.freeze

    def view(_step) = { kind: "WORD_CLOUD", mode: config[:mode], prompt: config[:prompt], options: config[:options], max_words: MAX_WORDS }

    def tally(_step)
      if poll?
        counts = TallyCounter.counts(block, "choice") { Response.where(timeline_block: block, key: "choice").group(Arel.sql("value #>> '{}'")).count }
        votes = config[:options].each_index.map { |i| counts[i.to_s].to_i }
        { mode: "poll", votes:, total: votes.sum }
      else
        counts = TallyCounter.counts(block, "words") { word_counts }
        words = counts.filter_map { |field, count| [ field.delete_prefix("w:"), count ] if field.start_with?("w:") && count.positive? }
                      .sort_by { |text, count| [ -count, text ] }.first(40)
        { mode: "cloud", words: words.map { |text, count| { text:, count: } }, total: counts["people"].to_i }
      end
    end

    def respond!(_step, participant, data)
      if poll?
        i = Integer(data["choice"], exception: false)
        raise ArgumentError, "Tap one of the options to vote." unless i && i >= 0 && i < config[:options].size
        previous = Response.record_replacing!(block, participant, "choice", i.to_s)
        TallyCounter.add(block, "choice", Hash.new(0).tap { |deltas| deltas[previous] -= 1 if previous; deltas[i.to_s] += 1 })
      else
        word = self.class.clean(data["word"])
        raise ArgumentError, "Keep it to a word or two, up to 30 letters." unless word
        raise ArgumentError, "Let’s keep the river friendly. Try another word." if self.class.rude?(self.class.raw_for_filter(data["word"]))
        used = Response.where(timeline_block: block, participant:).where("key LIKE 'word%'").count
        raise ArgumentError, "That’s all #{MAX_WORDS} of your words. Look up and watch them float." if used >= MAX_WORDS
        Response.record!(block, participant, "word#{used}", word)
        TallyCounter.add(block, "words", { "w:#{word}" => 1, "people" => used.zero? ? 1 : 0 })
      end
      nil
    end

    private

    def poll? = config[:mode] == "poll"

    # Cloud counts as TallyCounter fields: "w:<word>" per word, "people" for how many sent at least one.
    def word_counts
      responses = Response.where(timeline_block: block).where("key LIKE 'word%'")
      responses.group(Arel.sql("value #>> '{}'")).count.transform_keys { |text| "w:#{text}" }
               .merge("people" => responses.distinct.count(:participant_id))
    end

    def parse_config(c)
      mode = c[:mode] == "poll" ? "poll" : "cloud"
      options = Array(c[:options]).map { |o| o.to_s.strip.first(60) }.reject(&:blank?).first(6)
      { mode:, prompt: c[:prompt].to_s.strip.first(140).presence || self.class.defaults[:prompt], options: }
    end
  end
end
