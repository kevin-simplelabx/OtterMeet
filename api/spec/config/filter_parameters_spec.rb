require "rails_helper"

# WIP B3: the attendee token must not reach the Rails log. Action Cable logs `request.filtered_path`
# ("Started GET "/cable?pt=[FILTERED]" [WebSocket]"), and so does the Rails request logger.
RSpec.describe "config.filter_parameters" do
  let(:filter) { ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters) }

  it "filters the pt param" do
    expect(filter.filter("pt" => "raw-token")).to eq("pt" => "[FILTERED]")
  end

  it "only matches pt exactly, so params that merely contain it stay readable" do
    params = { "prompt" => "Which otter?", "options" => %w[a b], "script" => "x", "opt" => "y" }

    expect(filter.filter(params)).to eq(params)
  end

  it "keeps filtering the older keys" do
    expect(filter.filter("password" => "p", "token" => "t")).to eq("password" => "[FILTERED]", "token" => "[FILTERED]")
  end

  it "removes the token from the path Action Cable logs" do
    # Built the way ActionCable::Connection::Base#request builds it: app env_config (holds the filter) + rack env.
    request = ActionDispatch::Request.new(Rails.application.env_config.merge(Rack::MockRequest.env_for("/cable?pt=raw-token")))

    expect(request.filtered_path).to eq("/cable?pt=[FILTERED]")
  end
end
