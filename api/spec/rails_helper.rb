ENV["RAILS_ENV"] = "test"
# LiveStore keeps live state in Redis. Never let specs touch the development database (db 2 by default).
ENV["REDIS_URL"] = ENV.fetch("TEST_REDIS_URL", "redis://localhost:6379/15")

require "spec_helper"
require_relative "../config/environment"
abort("The Rails environment is running in production mode!") if Rails.env.production?
require "rspec/rails"

Rails.root.glob("spec/support/**/*.rb").sort.each { |f| require f }

begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

RSpec.configure do |config|
  config.fixture_paths = [ Rails.root.join("spec/fixtures") ]
  # Every example runs in a transaction that is rolled back: fast, and no cleaner gem needed. Channel and request
  # specs run in the same thread/connection as the example, so they see the same rows. Redis is flushed separately
  # (spec/support/redis.rb).
  config.use_transactional_fixtures = true
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!
end
