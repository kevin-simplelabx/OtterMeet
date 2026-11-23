# Zero-app participation: attendees join a room by code with a nickname and avatar, no login.
class JoinController < ApplicationController
  before_action :load_live_session
  before_action :load_participant, only: %i[me update]

  def show
    @room = room_json
  end

  def create
    unless @live_session.live?
      return render json: { error: "The river isn’t open yet. Hang tight until your host says go." }, status: :conflict
    end
    # Count and insert under a row lock on the room, so a burst of joins can't overshoot the cap together.
    participant, token = @live_session.with_lock do
      next if @live_session.participants.count >= @live_session.settings.fetch("max_participants", 150).to_i

      Participant.issue!(live_session: @live_session, nickname: params[:nickname], avatar_icon: params[:avatar],
                         group_code: params[:group].presence)
    end
    return render json: { error: "This raft is full, sorry. Have a word with your host." }, status: :conflict unless participant

    remember_participant(token)
    LiveSeating.seat_latecomer(@live_session)
    LiveBroadcast.mark_roster_dirty(@live_session)
    @participant = participant
    @room = room_json
    render :participant, status: :created
  end

  # Lets a phone that locked or dropped off rejoin with the cookie it got when joining.
  def me
    @room = room_json
    render :participant
  end

  # Attendees can change their table (say they sat down somewhere else). Games pick it up from the next deal.
  def update
    @participant.update!(group_code: params[:group].presence)
    LiveBroadcast.mark_roster_dirty(@live_session)
    render :update
  end

  private

  def load_live_session
    @live_session = LiveSession.includes(:timeline_blocks).find_by!(room_code: params[:code].to_s.upcase)
  end

  def load_participant
    cookie = Participant.cookie_name(@live_session.room_code)
    @participant = Participant.authenticate(@live_session, cookies[cookie])
    return if @participant

    cookies.delete(cookie, path: "/") if cookies[cookie]
    render json: { error: "You haven’t joined this room yet." }, status: :not_found
  end

  # HttpOnly, so page scripts never see the token; path "/" so the /cable handshake gets it too (WIP B3).
  def remember_participant(token)
    cookies[Participant.cookie_name(@live_session.room_code)] = {
      value: token, httponly: true, same_site: :lax,
      path: "/", secure: Rails.configuration.x.secure_cookies, expires: Participant::COOKIE_TTL.from_now
    }
  end

  def room_json = LiveBroadcast.public_state(@live_session)
end
