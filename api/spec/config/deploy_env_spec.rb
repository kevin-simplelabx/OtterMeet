require "rails_helper"
require Rails.root.join("config/deploy_env")

RSpec.describe DeployEnv do
  let(:full_env) do
    { "APP_HOST" => "ottermeet.io", "REDIS_URL" => "redis://r:6379/1", "RAILS_MASTER_KEY" => "k",
      "OTTERMEET_DATABASE_PASSWORD" => "pw" }
  end

  describe ".check!" do
    it "passes when everything is set" do
      expect { described_class.check!(full_env) }.not_to raise_error
    end

    it "lists every missing variable in one error" do
      expect { described_class.check!({}) }.to raise_error(DeployEnv::MissingError) { |e|
        expect(e.message).to include("APP_HOST", "REDIS_URL", "RAILS_MASTER_KEY", "DATABASE_URL or OTTERMEET_DATABASE_PASSWORD")
      }
    end

    it "treats blank values as missing" do
      expect { described_class.check!(full_env.merge("APP_HOST" => "  ")) }.to raise_error(DeployEnv::MissingError, /APP_HOST/)
    end

    it "accepts DATABASE_URL instead of the password, and SECRET_KEY_BASE instead of the master key" do
      env = full_env.except("OTTERMEET_DATABASE_PASSWORD", "RAILS_MASTER_KEY").merge("DATABASE_URL" => "postgres://x", "SECRET_KEY_BASE" => "s")
      expect { described_class.check!(env) }.not_to raise_error
    end

    it "accepts a master.key file in place of RAILS_MASTER_KEY" do
      file = Rails.root.join("tmp/deploy_env_spec.key")
      File.write(file, "k")
      expect { described_class.check!(full_env.except("RAILS_MASTER_KEY"), master_key_file: file.to_s) }.not_to raise_error
    ensure
      FileUtils.rm_f(file)
    end
  end

  describe "hosts and origins" do
    it "uses APP_HOST alone by default" do
      expect(described_class.hosts(full_env)).to eq([ "ottermeet.io" ])
      expect(described_class.cable_origins(full_env)).to eq([ "https://ottermeet.io" ])
    end

    it "adds EXTRA_HOSTS, normalised and deduplicated, canonical first" do
      env = full_env.merge("EXTRA_HOSTS" => " Staging.ottermeet.io, ,ottermeet.io ")
      expect(described_class.hosts(env)).to eq([ "ottermeet.io", "staging.ottermeet.io" ])
      expect(described_class.cable_origins(env)).to eq([ "https://ottermeet.io", "https://staging.ottermeet.io" ])
    end
  end
end
