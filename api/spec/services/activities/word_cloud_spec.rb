require "rails_helper"

RSpec.describe Activities::WordCloud do
  let(:live_session) { create(:live_session, :live) }
  let(:config) { { "mode" => "cloud", "prompt" => "How do you feel?", "options" => [] } }
  let(:block) { create(:timeline_block, :word_cloud, live_session: live_session, position: 0, config:) }
  let(:me) { create(:participant, live_session: live_session) }
  let(:poll) { { "mode" => "poll", "prompt" => "Best snack?", "options" => %w[Kaya Chips Fruit] } }

  def activity = described_class.new(block)
  def say(word, participant = me) = activity.respond!(0, participant, { "word" => word })

  describe ".config" do
    it "defaults to cloud mode with the stock prompt" do
      block.update!(config: {})

      expect(activity.config).to eq(mode: "cloud", prompt: "One word for how you're feeling right now?", options: [])
    end

    it "only accepts cloud or poll, trims the prompt to 140, keeps at most 6 non-blank options of 60 characters" do
      block.update!(config: { "mode" => "weird", "prompt" => "p" * 200, "options" => [ " a ", "", "b" * 70, "c", "d", "e", "f", "g" ] })

      c = activity.config
      expect(c[:mode]).to eq("cloud")
      expect(c[:prompt].size).to eq(140)
      expect(c[:options].size).to eq(6)
      expect(c[:options][0..1]).to eq([ "a", "b" * 60 ])
    end
  end

  describe ".steps / .view" do
    it "is one step and tells phones the word limit" do
      expect(activity.steps).to eq(1)
      expect(activity.view(0)).to eq(kind: "WORD_CLOUD", mode: "cloud", prompt: "How do you feel?", options: [], max_words: 3)
    end
  end

  describe "cloud mode" do
    describe ".respond!" do
      it "stores up to 3 words per person as word0..word2, cleaned" do
        say("  Happy!! ")
        say("SO   tired")
        say("café-au-lait")

        expect(Response.where(participant: me).order(:key).pluck(:key, :value)).to eq([ [ "word0", "happy" ], [ "word1", "so tired" ], [ "word2", "café-au-lait" ] ])
      end

      it "refuses a fourth word" do
        3.times { |i| say("w#{i}") }

        expect { say("fourth") }.to raise_error(ArgumentError, "That’s all 3 of your words. Look up and watch them float.")
      end

      it "counts each person's words separately" do
        3.times { |i| say("w#{i}") }

        expect { say("mine", create(:participant, live_session: live_session)) }.not_to raise_error
      end

      it "refuses empty, over-long (31 chars) and 4-word entries" do
        [ "", "   ", "!!!", "a" * 31, "one two three four", nil ].each do |word|
          expect { say(word) }.to raise_error(ArgumentError, "Keep it to a word or two, up to 30 letters.")
        end
      end

      it "accepts exactly 30 characters and exactly 3 words" do
        expect { say("a" * 30) }.not_to raise_error
        expect { say("one two three") }.not_to raise_error
      end

      it "blocks rude words with a friendly message and stores nothing" do
        expect { say("fuck") }.to raise_error(ArgumentError, "Let’s keep the river friendly. Try another word.")
        expect(Response.count).to eq(0)
      end
    end

    describe ".tally" do
      it "counts identical words, most popular first, and the number of people who answered" do
        other = create(:participant, live_session: live_session)
        say("happy")
        say("tired")
        say("happy", other)

        t = activity.tally(0)

        expect(t).to eq(mode: "cloud", words: [ { text: "happy", count: 2 }, { text: "tired", count: 1 } ], total: 2)
      end

      it "caps the cloud at the 40 most common words" do
        45.times { |i| say("w#{i}", create(:participant, live_session: live_session)) }

        expect(activity.tally(0)[:words].size).to eq(40)
      end

      it "is empty with no answers" do
        expect(activity.tally(0)).to eq(mode: "cloud", words: [], total: 0)
      end
    end

    describe ".clean" do
      it "normalizes (NFKC), lowercases, strips punctuation but keeps apostrophes and hyphens, squishes spaces" do
        expect(described_class.clean("ＨＥＬＬＯ   World!")).to eq("hello world")
        expect(described_class.clean("rock 'n' roll")).to eq("rock 'n' roll")
        expect(described_class.clean("🔥🔥")).to be_nil
        expect(described_class.clean("你好")).to eq("你好")
      end
    end

    describe ".rude?" do
      def rude?(text) = described_class.rude?(described_class.raw_for_filter(text))

      it "blocks listed roots anywhere in a word, including stretched and leet spellings" do
        %w[fuck fuuuck motherfucker sh1t $hit b1tch assh0le].each { |w| expect(rude?(w)).to be(true), w }
      end

      it "blocks whole-word terms and their plurals, but lets innocent words through" do
        %w[ass asss dick cocks tits piss].each { |w| expect(rude?(w)).to be(true), w }
        %w[class cocktail Dickens assess assistant hello as classic pass Scunthorpe therapist].each { |w| expect(rude?(w)).to be(false), w }
      end

      it "checks every word of a phrase and strips dot/dash/underscore separators first" do
        expect(rude?("nice f.u.c.k")).to be(true)
        expect(rude?("so shit")).to be(true)
        expect(rude?("lovely day")).to be(false)
      end

      it "reads asterisks as masked letters" do
        %w[sh*t f**k f*ck bullsh*t b*tch a** d*ck c*nt f*u*c*k].each { |w| expect(rude?(w)).to be(true), w }
        %w[*** *it a*b st*r c*t 5*].each { |w| expect(rude?(w)).to be(false), w }
      end
    end
  end

  describe "poll mode" do
    let(:config) { poll }

    it "stores the option index as the single 'choice' answer and lets people change it" do
      activity.respond!(0, me, { "choice" => "1" })
      activity.respond!(0, me, { "choice" => 2 })

      expect(Response.where(participant: me).pluck(:key, :value)).to eq([ [ "choice", "2" ] ])
    end

    it "refuses out-of-range and non-numeric choices" do
      [ "3", "-1", "x", nil, "" ].each do |choice|
        expect { activity.respond!(0, me, { "choice" => choice }) }.to raise_error(ArgumentError, "Tap one of the options to vote.")
      end
    end

    it "tallies votes per option in option order, including zeros" do
      other = create(:participant, live_session: live_session)
      activity.respond!(0, me, { "choice" => "0" })
      activity.respond!(0, other, { "choice" => "0" })

      expect(activity.tally(0)).to eq(mode: "poll", votes: [ 2, 0, 0 ], total: 2)
    end
  end

  describe "live counters (WIP C3)" do
    let(:others) { create_list(:participant, 3, live_session: live_session) }

    def db_words = Response.where(timeline_block: block).where("key LIKE 'word%'").group(Arel.sql("value #>> '{}'")).count

    context "cloud mode" do
      it "serves the tally from Redis once built, and counts words and people as they arrive" do
        activity.tally(0)
        say("kaya")
        say("toast")
        say("kaya", others[0])
        queries = sql_queries { expect(activity.tally(0)).to eq(mode: "cloud", words: [ { text: "kaya", count: 2 }, { text: "toast", count: 1 } ], total: 2) }

        expect(queries).to be_empty
      end

      it "orders ties by word, and shows 40 words at most" do
        activity.tally(0)
        say("pear")
        say("apple", others[0])
        50.times { |i| Response.record!(block, others[1], "word#{i}", "w#{i}") }
        TallyCounter.reset(block, "words")

        words = activity.tally(0)[:words]
        expect(words.size).to eq(40)
        expect(words.first(2)).to eq([ { text: "apple", count: 1 }, { text: "pear", count: 1 } ])
      end

      it "agrees with a database recount" do
        activity.tally(0)
        ([ me ] + others).each { |p| 2.times { |i| say(%w[kaya toast egg].sample(random: Random.new(p.id.hash + i)), p) } }
        counts = activity.tally(0)[:words].to_h { |w| [ w[:text], w[:count] ] }

        expect(counts).to eq(db_words)
        expect(activity.tally(0)[:total]).to eq(4)
      end

      it "builds from words that already exist" do
        Response.record!(block, me, "word0", "kaya")

        expect(activity.tally(0)).to include(words: [ { text: "kaya", count: 1 } ], total: 1)
      end
    end

    context "poll mode" do
      let(:config) { poll }

      def vote(choice, participant = me) = activity.respond!(0, participant, { "choice" => choice })

      it "serves votes from Redis, and moves a vote when someone changes their mind" do
        activity.tally(0)
        vote(0)
        vote(1, others[0])
        vote(2)
        queries = sql_queries { expect(activity.tally(0)).to eq(mode: "poll", votes: [ 0, 1, 1 ], total: 2) }

        expect(queries).to be_empty
      end

      it "builds from votes that already exist" do
        Response.record!(block, me, "choice", "1")

        expect(activity.tally(0)).to eq(mode: "poll", votes: [ 0, 1, 0 ], total: 1)
      end
    end
  end
end
