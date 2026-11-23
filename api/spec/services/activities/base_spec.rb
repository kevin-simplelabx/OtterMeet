require "rails_helper"

# The defaults every activity inherits. Passive is Base with nothing overridden.
RSpec.describe Activities::Base do
  let(:live_session) { create(:live_session, :live) }
  let(:block) { create(:timeline_block, :lobby, live_session:, position: 0, config: { "welcome" => "hi" }) }
  let(:me) { create(:participant, live_session:) }
  let(:activity) { Activities::Passive.new(block) }

  it "has no defaults, is not a game and is not personal" do
    expect(Activities::Passive.defaults).to eq({})
    expect(Activities::Passive.game?).to be(false)
    expect(Activities::Passive.personal?).to be(false)
  end

  it "takes the block's live session unless given one" do
    other = LiveSession.find(live_session.id)

    expect(activity.live_session).to eq(live_session)
    expect(Activities::Passive.new(block, live_session: other).live_session).to equal(other)
  end

  it "is one step with no view and no tally; results are the tally at step 0" do
    expect([ activity.steps, activity.view(0), activity.tally(0), activity.results ]).to eq([ 1, nil, nil, nil ])
  end

  it "keeps the raw config" do
    expect(activity.config).to eq("welcome" => "hi")
  end

  it "takes no answers" do
    expect { activity.respond!(0, me, {}) }.to raise_error(ArgumentError, "Nothing to answer here. Just enjoy the ride.")
  end

  it "has hooks that change no points and no seats to give" do
    expect([ activity.on_enter(0), activity.on_leave(0), activity.rescue!(0), activity.seat_latecomer!(0) ]).to eq([ false, false, nil, nil ])
  end

  it "shows a phone its own answers by key" do
    create(:response, timeline_block: block, participant: me, key: "q0", value: "B")
    create(:response, timeline_block: block, key: "q0", value: "A")

    expect(activity.mine(0, me)).to eq(answers: { "q0" => "B" })
  end

  describe "config memo" do
    let(:block) { create(:timeline_block, :word_cloud, live_session:, position: 0, config: { "prompt" => "Before" }) }

    it "parses once per instance, and a new instance sees an edited block" do
      cloud = Activities::WordCloud.new(block)
      expect(cloud.config[:prompt]).to eq("Before")

      block.update!(config: { "prompt" => "After" })

      expect(cloud.config[:prompt]).to eq("Before")
      expect(Activities::WordCloud.new(block).config[:prompt]).to eq("After")
    end
  end

  describe ".personal?" do
    it "is true exactly for the activities that override mine" do
      personal = Activities::REGISTRY.select { |_, klass| klass.personal? }.keys

      expect(personal).to contain_exactly("SPEED_QUIZ", "SPLIT_WORDS", "IMPOSTER")
    end
  end

  describe ".game?" do
    it "is true for the five games only" do
      games = Activities::REGISTRY.select { |_, klass| klass.game? }.keys

      expect(games).to contain_exactly("SPLIT_WORDS", "IMPOSTER", "THIS_OR_THAT", "WORD_CLOUD", "SPEED_QUIZ")
    end
  end

  describe "#mine_all (WIP C2)" do
    let(:others) { create_list(:participant, 3, live_session:) }
    let(:cloud) { create(:timeline_block, :word_cloud, live_session:, position: 1, config: { "mode" => "cloud" }) }

    it "gives each person their own answers by key, {} for someone who has not answered, in one query" do
      ids = [ me, *others ]
      create(:response, timeline_block: block, participant: me, key: "q0", value: "B")
      create(:response, timeline_block: block, participant: me, key: "q1", value: "A")
      create(:response, timeline_block: block, participant: others[0], key: "q0", value: "A")
      ids # build before measuring

      all = nil
      queries = sql_queries { all = activity.mine_all(0, ids) }

      expect(all).to eq(me.id => { answers: { "q0" => "B", "q1" => "A" } }, others[0].id => { answers: { "q0" => "A" } },
                        others[1].id => { answers: {} }, others[2].id => { answers: {} })
      expect(queries.size).to eq(1)
    end

    it "gives everyone the same result as asking about them alone" do
      [ me, *others ].each_with_index { |p, i| create(:response, timeline_block: block, participant: p, key: "q0", value: "AB"[i % 2]) }

      together = activity.mine_all(0, [ me, *others ])

      expect([ me, *others ].map { |p| together[p.id] }).to eq([ me, *others ].map { |p| activity.mine(0, p) })
    end

    it "costs one query however many phones" do
      many = create_list(:participant, 25, live_session:)
      activity

      expect(sql_queries { activity.mine_all(0, many) }.size).to eq(1)
    end

    it "is not personal until an activity overrides it" do
      expect([ Activities::ThisOrThat, Activities::WordCloud, Activities::Passive ].map(&:personal?)).to all(be(false))
      expect([ Activities::SpeedQuiz, Activities::SplitWords, Activities::Imposter ].map(&:personal?)).to all(be(true))
    end
  end
end
