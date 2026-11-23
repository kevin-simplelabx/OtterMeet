require "rails_helper"

RSpec.describe Timelines::UpdateBlocks do
  let(:live_session) { create(:live_session) }
  let!(:a) { create(:timeline_block, :lobby, live_session:, position: 0, title: "A") }
  let!(:b) { create(:timeline_block, :qna, live_session:, position: 1, title: "B") }

  def call(blocks) = described_class.call(live_session, blocks)
  def entry(block, **attrs) = { id: block.id, block_type: block.block_type, title: block.title, config: {} }.merge(attrs)

  it "reorders blocks, keeping their ids, and returns the reloaded live session" do
    result = call([ entry(b), entry(a) ])

    expect(result).to be_success
    expect(result.live_session.timeline_blocks.map(&:id)).to eq([ b.id, a.id ])
    expect(result.errors).to eq([])
  end

  it "deletes blocks that were left out, with their responses" do
    create(:response, timeline_block: b, participant: create(:participant, live_session:))

    expect { call([ entry(a) ]) }.to change(TimelineBlock, :count).by(-1).and change(Response, :count).by(-1)
  end

  it "keeps responses on blocks that stay" do
    create(:response, timeline_block: a, participant: create(:participant, live_session:))

    expect { call([ entry(a, title: "Renamed") ]) }.not_to change(Response, :count)
    expect(a.reload.title).to eq("Renamed")
  end

  it "creates blocks without an id, defaulting duration to 300 and config to the activity defaults" do
    call([ entry(a), { block_type: "FEEDBACK", title: "Wrap", config: {} } ])

    created = live_session.timeline_blocks.reload.last
    expect(created).to have_attributes(block_type: "FEEDBACK", position: 1, duration_estimate_sec: 300)
    expect(created.config["questions"].size).to eq(3)
  end

  it "keeps a custom config and duration" do
    call([ entry(a, block_type: "WORD_CLOUD", duration_estimate_sec: 120, config: { "mode" => "poll" }) ])

    expect(a.reload).to have_attributes(duration_estimate_sec: 120, config: { "mode" => "poll" })
  end

  it "ignores ids that belong to another live session" do
    foreign = create(:timeline_block, title: "Foreign")

    call([ entry(foreign, title: "Hijack") ])

    expect(foreign.reload.title).to eq("Foreign")
    expect(live_session.timeline_blocks.reload.map(&:title)).to eq([ "Hijack" ])
  end

  it "clamps active_block_index into the new range, and keeps it when still valid" do
    live_session.update!(active_block_index: 1)
    call([ entry(a), entry(b) ])
    expect(live_session.reload.active_block_index).to eq(1)

    call([ entry(a) ])
    expect(live_session.reload.active_block_index).to eq(0)
  end

  describe "validation errors" do
    it "rolls everything back and returns the messages instead of raising" do
      result = nil

      expect { result = call([ entry(a, title: "Changed"), { block_type: "NOPE", title: "Bad", config: {} } ]) }
        .not_to change { [ TimelineBlock.count, a.reload.title, b.reload.position ] }

      expect(result).not_to be_success
      expect(result.errors).to include("That block type is not included in the list")
      expect(result.live_session).to eq(live_session)
    end

    it "rejects a blank title and an out-of-range duration" do
      expect(call([ entry(a, title: " ") ]).errors).to be_present
      expect(call([ entry(a, duration_estimate_sec: 99_999) ]).errors).to be_present
    end
  end
end
