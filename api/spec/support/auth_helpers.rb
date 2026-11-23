# Logging in as a host and joining as a participant, the way a browser does it: through the real endpoints.
# Authentication details (cookie names, Devise/Warden session) stay in this file.
module AuthHelpers
  DEFAULT_PASSWORD = "ottermeet-pass".freeze

  # Request specs: logs `account` in (default: a fresh one) and keeps the cookie in the session. Returns the account.
  def login_as_host(account = create(:account))
    post "/api/auth/login", params: { email: account.email, password: DEFAULT_PASSWORD }
    raise "Login failed (#{response.status}): #{response.body}" unless response.successful?
    account
  end

  # Request specs: joins `live_session` as a new attendee. Returns [participant, raw_token].
  # The token comes from the join cookie, which is then dropped from the cookie jar so every later request says
  # explicitly who it is (participant_headers), as the X-Participant-Token header used to.
  def join_as_participant(live_session, nickname: "Otter #{SecureRandom.hex(3)}", avatar: Participant::AVATARS.first, group: nil)
    post "/api/join/#{live_session.room_code}", params: { nickname:, avatar:, group: }.compact
    raise "Join failed (#{response.status}): #{response.body}" unless response.successful?
    name = participant_cookie_name(live_session)
    token = response.cookies[name]
    cookies.delete(name)
    [ Participant.find(response.parsed_body.dig("participant", "id")), token ]
  end

  # Name of the attendee cookie for a room (a live session or a room code).
  def participant_cookie_name(room) = Participant.cookie_name(room.respond_to?(:room_code) ? room.room_code : room)

  # Request specs: what the phone's browser sends for `room` after joining it.
  def participant_headers(room, token) = { "Cookie" => "#{participant_cookie_name(room)}=#{token}" }

  # Connection specs: what the /cable handshake carries once the session middleware and Warden have run in front of
  # Action Cable (connection specs skip the middleware). `session` is the decrypted om_session cookie: by default
  # what Devise stores when `account` logs in.
  def host_warden_env(account = nil, session: { "warden.user.account.key" => Account.serialize_into_session(account) })
    # In a real request the middleware stack is built first (Warden::Manager hands Devise its config), then the
    # routes load (Devise registers its session serializer). Specs may get here before either happened.
    Rails.application.app
    Rails.application.reload_routes_unless_loaded
    env = Rack::MockRequest.env_for("/cable", "rack.session" => session)
    # A copy: Warden::Manager.new deletes :default_strategies from the options it is given.
    { "warden" => Warden::Proxy.new(env, Warden::Manager.new(nil, Devise.warden_config.dup)) }
  end

  # Channel/connection specs: a participant and the raw token their phone keeps in its room cookie.
  def issue_participant(live_session, **attrs)
    Participant.issue!({ live_session: live_session, nickname: "Otter #{SecureRandom.hex(3)}", avatar_icon: Participant::AVATARS.first }.merge(attrs))
  end

  def json = response.parsed_body
end

RSpec.configure do |config|
  config.include AuthHelpers
  config.include AuthHelpers, type: :channel
end
