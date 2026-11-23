require "rails_helper"

# Hosts authenticate with their Devise login session (om_session cookie, read by Warden in front of Action Cable),
# phones with ?room=<CODE> + the om_pt_<CODE> cookie. Anyone else is rejected. Session details are in AuthHelpers;
# the cookie itself end to end is in spec/requests/auth_spec.rb and api/script/cable_check.rb.
RSpec.describe ApplicationCable::Connection, type: :connection do
  let(:account) { create(:account) }
  let(:live_session) { create(:live_session, :live, account:) }

  describe "host session auth" do
    it "identifies the account from the login session" do
      connect "/cable", env: host_warden_env(account)

      expect(connection.account).to eq(account)
      expect(connection.participant).to be_nil
    end

    it "rejects a session without a login (logged out, or never logged in)" do
      expect { connect "/cable", env: host_warden_env(session: {}) }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "rejects a login from before a password change" do
      env = host_warden_env(account)
      account.update!(password: "a-brand-new-pass")

      expect { connect "/cable", env: }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "rejects a login for an account that no longer exists" do
      env = host_warden_env(account)
      account.destroy!

      expect { connect "/cable", env: }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "ignores a raw om_session cookie or query param without the session middleware's say-so" do
      cookies["om_session"] = "garbage"

      expect { connect "/cable?om_session=garbage" }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end
  end

  # WIP B3: the phone sends ?room=<CODE> (public) and the HttpOnly om_pt_<CODE> cookie (the secret).
  describe "participant room cookie auth" do
    let(:code) { live_session.room_code }
    let(:participant_and_token) { issue_participant(live_session) }
    let(:token) { participant_and_token.last }

    def connect_as_phone(room: code, cookie_room: code, value: token)
      cookies[participant_cookie_name(cookie_room)] = value
      connect "/cable?room=#{room}"
    end

    it "identifies the participant from the room's cookie" do
      connect_as_phone

      expect(connection.participant).to eq(participant_and_token.first)
      expect(connection.account).to be_nil
    end

    it "accepts the room code in any case" do
      connect_as_phone(room: code.downcase)

      expect(connection.participant).to eq(participant_and_token.first)
    end

    it "rejects an unknown token" do
      expect { connect_as_phone(value: "nope") }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "rejects a blank cookie" do
      expect { connect_as_phone(value: "") }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "rejects a cookie without ?room= (it can't know which room's cookie to read)" do
      cookies[participant_cookie_name(code)] = token

      expect { connect "/cable" }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "rejects an unknown room" do
      expect { connect_as_phone(room: "ZZZZ", cookie_room: "ZZZZ") }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "rejects a cookie for another room, or a valid token claimed for another room" do
      other = create(:live_session, :live)

      expect { connect_as_phone(room: other.room_code, cookie_room: code) }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
      expect { connect_as_phone(room: other.room_code, cookie_room: other.room_code) }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    it "picks the right identity when the phone has joined two rooms" do
      other = create(:live_session, :live)
      other_participant, other_token = issue_participant(other)
      cookies[participant_cookie_name(code)] = token
      cookies[participant_cookie_name(other)] = other_token

      connect "/cable?room=#{other.room_code}"

      expect(connection.participant).to eq(other_participant)
    end

    it "no longer accepts the old transports: ?pt= or the X-Participant-Token header" do
      expect { connect "/cable?pt=#{token}" }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
      expect { connect "/cable?room=#{code}&pt=#{token}" }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
      expect { connect "/cable?room=#{code}", headers: { "X-Participant-Token" => token } }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end

    describe "expiry tied to the live session" do
      it "keeps working within the grace period after the host finishes (end screen)" do
        live_session.update!(status: "COMPLETED", ended_at: Time.current)

        travel(LiveSession::ATTENDEE_GRACE - 1.minute) { expect { connect_as_phone }.not_to raise_error }
      end

      it "rejects once the grace period is over" do
        live_session.update!(status: "COMPLETED", ended_at: Time.current)

        travel(LiveSession::ATTENDEE_GRACE + 1.minute) do
          expect { connect_as_phone }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
        end
      end

      it "rejects a draft room" do
        live_session.update!(status: "DRAFT")

        expect { connect_as_phone }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
      end
    end
  end

  describe "neither credential" do
    it "rejects a bare connection" do
      expect { connect "/cable" }.to raise_error(ActionCable::Connection::Authorization::UnauthorizedError)
    end
  end

  describe "both credentials" do
    it "identifies both (a host browsing as a phone in the same browser)" do
      _, token = issue_participant(live_session)
      cookies[participant_cookie_name(live_session)] = token

      connect "/cable?room=#{live_session.room_code}", env: host_warden_env(account)

      expect(connection.account).to eq(account)
      expect(connection.participant).to be_present
    end

    it "lets a valid host cookie through even when the room cookie is bad" do
      cookies[participant_cookie_name(live_session)] = "stale-token"

      connect "/cable?room=#{live_session.room_code}", env: host_warden_env(account)

      expect(connection.account).to eq(account)
      expect(connection.participant).to be_nil
    end
  end
end
