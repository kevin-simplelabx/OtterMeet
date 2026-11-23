require "rails_helper"

RSpec.describe "db/seeds.rb", type: :request do
  def seed! = silence_stream { Rails.application.load_seed }

  def silence_stream
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  before { seed! }

  it "creates a host, a live room with all 7 activities and 150 attendees" do
    room = LiveSession.find_by!(room_code: "RAFT")
    expect(room).to be_live
    expect(room.timeline_blocks.pluck(:block_type)).to include(*Activities::REGISTRY.keys)
    expect(room.participants.count).to eq(150)
    expect(Response.count).to be > 1000
    expect(Squad.count).to be_positive
    expect(QnaQuestion.count).to be_positive
  end

  it "is idempotent" do
    counts = -> { [ Account, LiveSession, TimelineBlock, Participant, Response, Squad, SquadMembership, QnaQuestion, QnaUpvote, GameFeedback ].map(&:count) }
    expect { seed! }.not_to change(&counts)
  end

  it "keeps Q&A upvote counters in step with the upvotes" do
    QnaQuestion.find_each { |q| expect(q.upvotes_count).to eq(q.qna_upvotes.count) }
  end

  it "lets the seeded host log in and a seeded attendee reconnect" do
    post "/api/auth/login", params: { email: "host@ottermeet.test", password: "ottermeet-demo" }
    expect(response).to have_http_status(:ok)

    get "/api/join/RAFT/me", headers: participant_headers("RAFT", "seed-participant-001")
    expect(response).to have_http_status(:ok)
    expect(json["participant"]["nickname"]).to end_with("Otter 1")
  end
end
