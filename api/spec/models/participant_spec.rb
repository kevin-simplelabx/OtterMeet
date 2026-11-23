require "rails_helper"

RSpec.describe Participant do
  describe ".cookie_name" do
    it "is one cookie per room, upper-cased" do
      expect(described_class.cookie_name("raft")).to eq("om_pt_RAFT")
    end
  end

  describe ".authenticate" do
    let(:live_session) { create(:live_session, :live) }
    let!(:participant_and_token) { issue_participant(live_session) }
    let(:participant) { participant_and_token.first }
    let(:token) { participant_and_token.last }

    it "finds the participant for a valid token in an open room" do
      expect(described_class.authenticate(live_session, token)).to eq(participant)
    end

    it "is nil for a blank or unknown token, or no live session" do
      expect(described_class.authenticate(live_session, nil)).to be_nil
      expect(described_class.authenticate(live_session, "nope")).to be_nil
      expect(described_class.authenticate(nil, token)).to be_nil
    end

    it "is nil for a token from another room" do
      expect(described_class.authenticate(create(:live_session, :live), token)).to be_nil
    end

    it "is nil once the room no longer lets attendees in" do
      live_session.update!(status: "COMPLETED", ended_at: (LiveSession::ATTENDEE_GRACE + 1.minute).ago)

      expect(described_class.authenticate(live_session, token)).to be_nil
    end
  end
end
