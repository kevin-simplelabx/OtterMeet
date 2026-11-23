require "rails_helper"

RSpec.describe Activities::Content do
  describe ".same_words? / .squash" do
    it "ignores case, spaces and punctuation but keeps letters and digits in any script" do
      expect(described_class.same_words?("Kaya  Toast!", "kaya-toast")).to be(true)
      expect(described_class.same_words?("Café", "cafe")).to be(false)
      expect(described_class.same_words?("北京 2024", "北京2024")).to be(true)
      expect(described_class.squash(nil)).to eq("")
      expect(described_class.same_words?("", nil)).to be(true)
    end
  end

  describe "content" do
    it "loads word packs, and falls back to the first pack for an unknown id" do
      expect(described_class.word_packs.first[:id]).to eq("pack1")
      expect(described_class.pack("pack1")[:tribes].first[:pairs].first).to include(:a, :b, :trio)
      expect(described_class.pack("missing")).to eq(described_class.word_packs.first)
      expect(described_class.pack(nil)).to eq(described_class.word_packs.first)
    end

    it "gives every tribe in every pack 4 pairs with a trio word (a tribe is a squad of 8)" do
      described_class.word_packs.each do |pack|
        pack[:tribes].each { |tribe| expect(tribe[:pairs].size).to eq(4), "#{pack[:id]}/#{tribe[:name]}" }
        expect(pack[:tribes].flat_map { |t| t[:pairs] }).to all(include(:a, :b, :trio))
      end
    end

    it "loads the This or That bank with a topic and two sides per question" do
      expect(described_class.question_bank).to all(include(:topic, :a, :b))
    end
  end
end
