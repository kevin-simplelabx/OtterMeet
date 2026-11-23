require "rails_helper"
require "open3"

# Boots the real production environment in a subprocess (production.rb cannot be loaded inside the test
# process). Slow (~seconds each), so only the wiring that matters: the boot check and what it configures.
RSpec.describe "production boot" do
  def boot(env, code)
    clean = { "RAILS_ENV" => "production", "SECRET_KEY_BASE_DUMMY" => nil, "APP_HOST" => nil, "EXTRA_HOSTS" => nil,
              "REDIS_URL" => nil, "RAILS_MASTER_KEY" => nil, "SECRET_KEY_BASE" => nil, "DATABASE_URL" => nil,
              "OTTERMEET_DATABASE_PASSWORD" => nil, "DB_POOL" => nil, "RAILS_MAX_THREADS" => nil }
    Open3.capture3(clean.merge(env), RbConfig.ruby, "bin/rails", "runner", code, chdir: Rails.root.to_s)
  end

  let(:env) do
    { "APP_HOST" => "staging.ottermeet.io", "EXTRA_HOSTS" => "ottermeet.io", "REDIS_URL" => "redis://localhost:6379/1",
      "SECRET_KEY_BASE" => "x" * 64, "DATABASE_URL" => "postgres://localhost/none" }
  end

  it "refuses to boot without the required ENV, naming each variable" do
    _out, err, status = boot({}, "puts :booted")
    expect(status).not_to be_success
    expect(err).to include("Missing required environment variables", "APP_HOST", "REDIS_URL")
  end

  it "configures hosts, SSL, cable origins, mailer and cookies from ENV" do
    code = <<~RUBY
      c = Rails.application.config
      puts [c.hosts, c.force_ssl, c.assume_ssl, c.action_cable.allowed_request_origins,
            c.action_mailer.default_url_options, c.x.secure_cookies && c.session_options[:secure]].to_json
    RUBY
    out, err, status = boot(env, code)
    expect(status).to be_success, err
    hosts, force_ssl, assume_ssl, origins, mailer, secure = JSON.parse(out.lines.last)
    expect(hosts).to eq(%w[staging.ottermeet.io ottermeet.io])
    expect([ force_ssl, assume_ssl, secure ]).to eq([ true, true, true ])
    expect(origins).to eq(%w[https://staging.ottermeet.io https://ottermeet.io])
    expect(mailer).to eq("host" => "staging.ottermeet.io", "protocol" => "https")
  end

  it "answers a foreign Host with 403 but still serves /up and our own host" do
    code = <<~RUBY
      app = Rails.application
      call = ->(host, path) { app.call(Rack::MockRequest.env_for("https://\#{host}\#{path}", "HTTP_HOST" => host)).first }
      puts [call.("evil.example", "/api/auth/me"), call.("evil.example", "/up"), call.("ottermeet.io", "/api/auth/me")].to_json
    RUBY
    out, err, status = boot(env, code)
    expect(status).to be_success, err
    expect(JSON.parse(out.lines.last)).to eq([ 403, 200, 200 ]) # /api/auth/me answers 200 with a null host when logged out
  end

  it "sizes the DB pool from DB_POOL, falling back to RAILS_MAX_THREADS and then 5" do
    code = "puts ActiveRecord::Base.connection_db_config.configuration_hash[:max_connections]"
    pools = [ { "DB_POOL" => "10", "RAILS_MAX_THREADS" => "3" }, { "RAILS_MAX_THREADS" => "3" }, {} ].map do |extra|
      out, err, status = boot(env.merge(extra), code)
      expect(status).to be_success, err
      out.lines.last.to_i
    end
    expect(pools).to eq([ 10, 3, 5 ])
  end
end
