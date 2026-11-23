# LiveStore state (step, blackout, throttles, timers) lives in Redis, so it survives the transaction rollback.
# Flush the test database (spec/rails_helper.rb pins it to db 15) before every example.
RSpec.configure do |config|
  config.before do
    LiveStore.redis.flushdb
  rescue Redis::CannotConnectError
    raise "Redis isn't running. Start it (redis-server) before running the specs."
  end
end
