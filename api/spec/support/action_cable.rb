# config/cable.yml uses the `test` adapter, which records broadcasts instead of sending them.
# ActionCable::TestHelper adds assert_broadcasts / assert_broadcast_on to every example.
# Channel and connection specs get their own helpers from rspec-rails (type: :channel).
RSpec.configure do |config|
  config.include ActionCable::TestHelper

  # The adapter lives for the whole run, so start each example with no recorded broadcasts.
  config.before { ActionCable.server.pubsub.clear }
end

module BroadcastHelpers
  # Decoded payloads broadcast to a stream so far, e.g. broadcasts_to(LiveBroadcast.room_stream(live_session)).
  def broadcasts_to(stream) = ActionCable.server.pubsub.broadcasts(stream).map { |raw| JSON.parse(raw).deep_symbolize_keys }
end

RSpec.configure { |config| config.include BroadcastHelpers }
