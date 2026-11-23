require "rails_helper"

RSpec.describe "Unknown API routes", type: :request do
  it "answers 404 JSON for any verb under /api" do
    %i[get post put patch delete].each do |verb|
      public_send(verb, "/api/nothing/here")

      expect(response).to have_http_status(:not_found), "#{verb} returned #{response.status}"
      expect(response.media_type).to eq("application/json")
      expect(json).to eq("error" => "We couldn’t find that one. It may have drifted off.")
    end
  end

  it "does not need a login" do
    get "/api/live_sessions/whatever/else/entirely"

    expect(response).to have_http_status(:not_found)
  end

  it "has no compatibility route for the old /api/sessions paths (renamed to live_sessions, WIP A3)" do
    host = login_as_host
    live_session = create(:live_session, account: host)

    [ "/api/sessions", "/api/sessions/#{live_session.id}", "/api/sessions/question_bank" ].each do |path|
      get path

      expect(response).to have_http_status(:not_found), "GET #{path} returned #{response.status}"
      expect(json).to eq("error" => "We couldn’t find that one. It may have drifted off.")
    end
    post "/api/sessions", params: { title: "Old client" }
    expect(response).to have_http_status(:not_found)
    expect(LiveSession.count).to eq(1)
  end

  it "keeps the health check at /up" do
    get "/up"

    expect(response).to have_http_status(:ok)
  end

  it "does not catch paths outside /api (the web proxy owns those)" do
    get "/anything"

    expect(response).to have_http_status(:not_found)
    expect(response.media_type).not_to eq("application/json")
  end
end
