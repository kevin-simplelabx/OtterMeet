require "rails_helper"
require Rails.root.join("config/deploy_env")

# Rails renders the ERB of the whole cable.yml before picking an environment. A production-only
# ENV.fetch("REDIS_URL") once made every /cable request 500 on a dev machine without REDIS_URL.
RSpec.describe "config/cable.yml" do
  it "renders for every environment without REDIS_URL set" do
    without_redis_url = ENV.to_h.except("REDIS_URL")

    stub_const("ENV", without_redis_url)
    config = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/cable.yml"))

    expect(config.keys).to include("development", "test", "production")
    expect(config.dig("production", "adapter")).to eq("redis")
  end

  it "still requires REDIS_URL in production (DeployEnv.check! lists it)" do
    expect { DeployEnv.check!({ "APP_HOST" => "ottermeet.io", "SECRET_KEY_BASE" => "x", "DATABASE_URL" => "postgres://db" }) }
      .to raise_error(DeployEnv::MissingError, /REDIS_URL/)
  end
end
