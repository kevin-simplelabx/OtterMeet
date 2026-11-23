require "rails_helper"

RSpec.describe Response do
  let(:block) { create(:timeline_block, :this_or_that) }
  let(:me) { create(:participant, live_session: block.live_session) }

  describe ".record_replacing!" do
    it "stores the answer and returns nil the first time" do
      expect(described_class.record_replacing!(block, me, "q0", "A")).to be_nil
      expect(described_class.find_by(timeline_block: block, participant: me, key: "q0").value).to eq("A")
    end

    it "replaces the answer (one row) and returns the one it replaced" do
      described_class.record_replacing!(block, me, "q0", "A")

      expect(described_class.record_replacing!(block, me, "q0", "B")).to eq("A")
      expect(described_class.where(timeline_block: block, participant: me).pluck(:value)).to eq([ "B" ])
      expect(described_class.record_replacing!(block, me, "q0", "B")).to eq("B")
    end

    it "keeps keys and people apart" do
      other = create(:participant, live_session: block.live_session)
      described_class.record_replacing!(block, me, "q0", "A")

      expect(described_class.record_replacing!(block, me, "q1", "B")).to be_nil
      expect(described_class.record_replacing!(block, other, "q0", "B")).to be_nil
    end

    it "round-trips JSON values and quotes safely" do
      described_class.record_replacing!(block, me, "q0", "it's \"quoted\"; DROP TABLE responses")

      expect(described_class.record_replacing!(block, me, "q0", "x")).to eq("it's \"quoted\"; DROP TABLE responses")
    end

    it "sets timestamps like record!" do
      described_class.record_replacing!(block, me, "q0", "A")

      expect(described_class.last).to have_attributes(created_at: be_present, updated_at: be_present)
    end

    it "is one statement" do
      block && me
      expect(sql_queries { described_class.record_replacing!(block, me, "q0", "A") }.size).to eq(1)
    end
  end
end
