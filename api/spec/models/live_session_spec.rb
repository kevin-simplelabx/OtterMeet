require "rails_helper"

RSpec.describe LiveSession do
  describe "#build_default_timeline" do
    it "builds the starter blocks in order with the activity defaults, without saving" do
      live_session = build(:live_session)

      live_session.build_default_timeline

      blocks = live_session.timeline_blocks.to_a
      expect(blocks.map(&:block_type)).to eq(%w[LOBBY THIS_OR_THAT QNA FEEDBACK])
      expect(blocks.map(&:position)).to eq([ 0, 1, 2, 3 ])
      expect(blocks.map(&:duration_estimate_sec)).to eq([ 600, 300, 900, 300 ])
      expect(blocks.last.config["questions"].size).to eq(3)
      expect(blocks).to all(be_new_record)
    end
  end

  describe "room code" do
    it "gives new rooms 6 unambiguous characters" do
      expect(create(:live_session).room_code).to match(/\A[A-HJ-NP-Z2-9]{6}\z/)
    end

    it "still accepts the 4-character codes of older rooms" do
      expect(build(:live_session, room_code: "RAFT")).to be_valid
    end
  end

  describe "#open_to_attendees? (WIP B3)" do
    it "is open while live" do
      expect(build(:live_session, :live)).to be_open_to_attendees
    end

    it "is closed while a draft" do
      expect(build(:live_session)).not_to be_open_to_attendees
    end

    it "stays open for ATTENDEE_GRACE after it ended, then closes" do
      freeze_time do
        expect(build(:live_session, :completed, ended_at: (LiveSession::ATTENDEE_GRACE - 1.second).ago)).to be_open_to_attendees
        expect(build(:live_session, :completed, ended_at: LiveSession::ATTENDEE_GRACE.ago)).not_to be_open_to_attendees
      end
    end

    it "is closed when completed without an end time (rooms finished before ended_at existed)" do
      expect(build(:live_session, :completed, ended_at: nil)).not_to be_open_to_attendees
    end
  end

  describe "room version (WIP C4)" do
    let(:live_session) { create(:live_session, :live) }
    let(:code) { live_session.room_code }

    it "moves when the session is created, updated or destroyed" do
      version = LiveStore.room_version(code)
      expect(version).to be >= 1

      live_session.update!(title: "New title")
      expect(LiveStore.room_version(code)).to eq(version + 1)

      live_session.destroy!
      expect(LiveStore.room_version(code)).to be > version + 1
    end

    it "moves when a block is added, edited or removed" do
      version = LiveStore.room_version(code)
      block = create(:timeline_block, :lobby, live_session:)
      expect(LiveStore.room_version(code)).to eq(version + 1)

      block.update!(title: "Renamed")
      expect(LiveStore.room_version(code)).to eq(version + 2)

      block.destroy!
      expect(LiveStore.room_version(code)).to eq(version + 3)
    end

    it "does not move for another room" do
      live_session
      other = create(:live_session)
      before = LiveStore.room_version(code)

      other.update!(title: "Elsewhere")

      expect(LiveStore.room_version(code)).to eq(before)
    end

    it "does not fail a save when Redis is down (channels reload on a timer instead)" do
      live_session
      allow(LiveStore.redis).to receive(:incr).and_raise(Redis::CannotConnectError)

      expect { live_session.update!(title: "Still saved") }.not_to raise_error
      expect(live_session.reload.title).to eq("Still saved")
    end
  end
end
