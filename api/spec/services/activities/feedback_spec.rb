require "rails_helper"

RSpec.describe Activities::Feedback do
  let(:live_session) { create(:live_session, :live) }
  let(:block) { create(:timeline_block, :feedback, live_session: live_session, position: 0) }
  let(:me) { create(:participant, live_session: live_session) }

  def activity = described_class.new(block)
  def answer(data, participant = me) = activity.respond!(0, participant, { "answers" => data })

  describe ".config" do
    it "falls back to the 3 default questions when none are valid" do
      block.update!(config: { "questions" => [ { "kind" => "nope", "prompt" => "x" }, { "kind" => "text" } ] })

      expect(activity.config[:questions].map { |q| q[:id] }).to eq(%w[overall best improve])
    end

    it "keeps valid questions, generating an id from the index when missing, trimming prompt/options" do
      block.update!(config: { "questions" => [
        { "kind" => "rating", "prompt" => " Rate us " },
        { "id" => "x" * 50, "kind" => "chips", "prompt" => "Pick", "options" => [ " a ", "", "b" * 50, "c", "d", "e", "f", "g", "h", "i" ] },
        { "id" => "t", "kind" => "text", "prompt" => "Say", "options" => [ "ignored" ] }
      ] })

      rating, chips, text = activity.config[:questions]
      expect(rating).to eq(id: "q0", kind: "rating", prompt: "Rate us")
      expect(chips[:id].size).to eq(40)
      expect(chips[:options].size).to eq(8)
      expect(chips[:options].first(2)).to eq([ "a", "b" * 40 ])
      expect(text).to eq(id: "t", kind: "text", prompt: "Say")
    end
  end

  describe ".steps / .view" do
    it "is one step and exposes the questions to phones" do
      expect(activity.steps).to eq(1)
      expect(activity.view(0)).to include(kind: "FEEDBACK", questions: have_attributes(size: 3))
    end
  end

describe ".respond!" do
  it "stores one 'survey' row holding the cleaned answers" do
    answer("overall" => "4", "best" => [ "The talks", "Not an option" ], "improve" => "  More   snacks ")

    expect(Response.find_by(participant: me, key: "survey").value).to eq("overall" => 4, "best" => [ "The talks" ], "improve" => "More snacks")
  end

  it "lets people resubmit (replaces the earlier survey)" do
    answer("overall" => 5, "best" => [ "The talks" ])
    answer("overall" => 2)

    expect(Response.where(participant: me, key: "survey").pluck(:value)).to eq([ { "overall" => 2 } ])
  end

  it "drops ratings outside 1-5 and blank text, and truncates text to 500" do
    answer("overall" => "9", "improve" => "x" * 600)

    expect(Response.last.value).to include("improve" => "x" * 500)
    expect(Response.last.value).not_to have_key("overall")
  end

  it "ignores unknown question ids" do
    answer("overall" => 5, "hack" => "x")

    expect(Response.last.value.keys).not_to include("hack")
  end

  context "with a config that has no chips question" do
    before { block.update!(config: { "questions" => [ { "id" => "overall", "kind" => "rating", "prompt" => "Rate" }, { "id" => "improve", "kind" => "text", "prompt" => "Say" } ] }) }

    it "needs at least one answered question" do
      [ {}, { "x" => 1 }, { "overall" => 0, "improve" => "  " } ].each do |data|
        expect { answer(data) }.to raise_error(ArgumentError, "Answer at least one question and we’ll send it off.")
      end
      expect { activity.respond!(0, me, {}) }.to raise_error(ArgumentError)
      expect { activity.respond!(0, me, { "answers" => "junk" }) }.to raise_error(ArgumentError)
    end
  end

  context "with the default questions (rating, chips, text)" do
    it "refuses an empty survey, and one whose only answer is an empty chip selection" do
      [ {}, { "best" => [] }, { "best" => [ "Not an option" ] } ].each do |data|
        expect { answer(data) }.to raise_error(ArgumentError, "Answer at least one question and we’ll send it off.")
      end
      expect(Response.count).to eq(0)
    end

    it "stores only the questions that were answered (no empty chips entry)" do
      answer("overall" => 5)

      expect(Response.last.value).to eq("overall" => 5)
    end
  end
end

  describe ".tally" do
    it "shows only the number of submissions to the stage" do
      answer({ "overall" => 5 })
      answer({ "overall" => 3 }, create(:participant, live_session: live_session))

      expect(activity.tally(0)).to eq(responses: 2)
    end
  end

  describe ".results (cockpit only)" do
    it "summarizes ratings (average rounded to 1 dp, distribution 1..5), chips and free text per question" do
      people = create_list(:participant, 3, live_session: live_session)
      answer({ "overall" => 5, "best" => [ "The talks", "The games" ], "improve" => "Snacks" }, people[0])
      answer({ "overall" => 4, "best" => [ "The talks" ] }, people[1])
      answer({ "overall" => 4, "improve" => "Wifi" }, people[2])

      overall, best, improve = activity.results

      expect(overall).to include(id: "overall", average: 4.3, count: 3, distribution: [ 0, 0, 0, 2, 1 ])
      expect(best).to include(id: "best", counts: [ 2, 1, 0, 0 ], count: 2)
      expect(improve).to include(id: "improve", answers: contain_exactly("Snacks", "Wifi"), count: 2)
    end

    # record! timestamps with the database clock (one value per transaction, so equal inside a spec): set them here.
    it "lists free-text answers in the order they came in" do
      people = create_list(:participant, 3, live_session: live_session)
      { "Third" => 1, "First" => 3, "Second" => 2 }.each_with_index do |(text, minutes_ago), i|
        answer({ "improve" => text }, people[i])
        Response.where(participant: people[i]).update_all(created_at: minutes_ago.minutes.ago)
      end

      expect(activity.results.last[:answers]).to eq(%w[First Second Third])
    end

    it "has a nil average and zero counts with no answers" do
      overall = activity.results.first

      expect(overall).to include(average: nil, count: 0, distribution: [ 0, 0, 0, 0, 0 ])
    end
  end
end
