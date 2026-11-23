module ApplicationCable
  # Hosts are identified by their login session (Devise, through Warden: /cable runs through the same middleware as
  # /api, so the session cookie is read there); attendees by their room's HttpOnly cookie (om_pt_<CODE>).
  class Connection < ActionCable::Connection::Base
    identified_by :account, :participant

    def connect
      self.account = env["warden"]&.user(:account)
      self.participant = find_participant
      reject_unauthorized_connection unless account || participant
    end

    private

    # Phones name their room (?room=, public: it's on the big screen) so we know which cookie to read. The token
    # itself stays out of the URL, so kamal-proxy, which logs every query string, never sees it (WIP B3).
    def find_participant
      code = request.params[:room].to_s.upcase
      return if code.blank?
      Participant.authenticate(LiveSession.find_by(room_code: code), cookies[Participant.cookie_name(code)])
    end
  end
end
