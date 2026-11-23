require "rails_helper"

# Proves the whole test toolchain is wired up: app boots, database and Redis answer, every factory is valid.
RSpec.describe "Test setup" do
  it "boots the app against the test database" do
    expect(Rails.env).to eq("test")
    expect(ActiveRecord::Base.connection.select_value("SELECT 1")).to eq(1)
  end

  it "uses an isolated Redis database" do
    expect(LiveStore.redis.connection[:db]).to eq(15)
    LiveStore.redis.set("om:smoke", "1")
    expect(LiveStore.redis.get("om:smoke")).to eq("1")
  end

  it "has valid factories for every model" do
    FactoryBot.lint(traits: true)
  end

  it "keeps broadcasts on the test adapter" do
    expect(ActionCable.server.pubsub).to be_a(ActionCable::SubscriptionAdapter::Test)
  end

  describe "broadcast helpers" do
    let(:room) { create(:live_session, :live) }

    it "records what LiveBroadcast sends" do
      LiveBroadcast.state(room)
      events = broadcasts_to(LiveBroadcast.room_stream(room))
      expect(events.map { |e| e[:event] }).to eq([ "STATE" ])
      expect(events.first[:code]).to eq(room.room_code)
    end

    # These two share a stream name on purpose: the second only passes if the first one's broadcast was cleared.
    it "leaves a message on a fixed stream" do
      ActionCable.server.broadcast("ottermeet:smoke", { event: "PING" })
      expect(broadcasts_to("ottermeet:smoke").size).to eq(1)
    end

    it "starts the next example with no recorded broadcasts" do
      expect(broadcasts_to("ottermeet:smoke")).to be_empty
    end
  end

  describe "GET /up", type: :request do
    it "answers the health check" do
      get "/up"
      expect(response).to have_http_status(:ok)
    end
  end

  describe "login helper", type: :request do
    it "logs a host in and joins a participant to a live room" do
      host = login_as_host
      get "/api/auth/me"
      expect(json["host"]["id"]).to eq(host.id)

      room = create(:live_session, :live, account: host)
      participant, token = join_as_participant(room, nickname: "Pip")
      expect(participant.nickname).to eq("Pip")
      get "/api/join/#{room.room_code}/me", headers: participant_headers(room, token)
      expect(json["participant"]["id"]).to eq(participant.id)
    end
  end
end
