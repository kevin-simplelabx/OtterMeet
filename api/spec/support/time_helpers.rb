# travel_to / freeze_time. Throttles key on Time.now.to_i (per second) and Time.now.to_i / 60 (per minute),
# so specs that count hits freeze the clock to stay out of window boundaries.
RSpec.configure do |config|
  config.include ActiveSupport::Testing::TimeHelpers
  config.after { travel_back }
end
