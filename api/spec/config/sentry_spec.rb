require "rails_helper"

# WIP C6: error tracking exists only when SENTRY_DSN is set. The initializer is loaded again here with a fake DSN;
# nothing is sent (Sentry gets a dummy transport and the DSN host never resolves).
RSpec.describe "config/initializers/sentry.rb" do
  let(:initializer) { Rails.root.join("config/initializers/sentry.rb") }
  let(:dsn) { "https://publickey@o0.ingest.sentry.io/1" }

  def load_with(env)
    stub_const("ENV", ENV.to_h.merge(env))
    load initializer
  end

  after { Sentry.close if Sentry.initialized? }

  it "is off in the test environment (no DSN), so specs never talk to Sentry" do
    expect(Sentry).not_to be_initialized
  end

  it "stays off for a blank DSN" do
    load_with("SENTRY_DSN" => "  ")
    expect(Sentry).not_to be_initialized
  end

  it "turns on with a DSN, defaulting the environment and keeping performance traces off" do
    load_with("SENTRY_DSN" => dsn)
    config = Sentry.configuration

    expect(Sentry).to be_initialized
    expect(config.dsn.to_s).to eq(dsn)
    expect(config.environment).to eq("test")
    expect(config.traces_sample_rate).to eq(0.0)
    expect(config.release).to be_nil
  end

  it "takes environment, release and trace rate from ENV" do
    load_with("SENTRY_DSN" => dsn, "SENTRY_ENVIRONMENT" => "staging", "SENTRY_RELEASE" => "abc123", "SENTRY_TRACES_SAMPLE_RATE" => "0.25")
    config = Sentry.configuration

    expect([ config.environment, config.release, config.traces_sample_rate ]).to eq([ "staging", "abc123", 0.25 ])
  end

  it "never sends default PII (cookies, IPs): the host and attendee cookies stay home" do
    load_with("SENTRY_DSN" => dsn)

    expect(Sentry.configuration.send_default_pii).to be(false)
  end
end
