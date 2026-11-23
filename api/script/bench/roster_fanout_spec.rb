require_relative "../../spec/rails_helper"

# Benchmark for WIP B5/C1, not part of the suite: bundle exec rspec script/bench/roster_fanout_spec.rb
# 150 phones subscribe, then 150 drop, with the ticker's flush_dirty called every `k` events (k = how many
# events land in one 300 ms tally window). Prints SQL and broadcast counts; see .notes/live-ticker.md.
RSpec.describe LiveSessionChannel, type: :channel do
  N = 150
  SCENARIOS = { "steady (1 event/tick, ~150 in 45s)" => 1, "QR burst (~150 in 15s)" => 3, "reconnect storm (~150 in 1.5s)" => 30 }.freeze

  let(:host) { create(:account) }
  let(:live_session) { create(:live_session, :live, account: host, settings: { "max_participants" => 500 }) }

  def measure
    queries = 0
    roster_queries = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      next if %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].start_with?("SAVEPOINT", "RELEASE")
      queries += 1
      roster_queries += 1 if payload[:sql].include?('FROM "participants"') && payload[:sql].include?('ORDER BY "participants"."created_at"')
    end
    ActionCable.server.pubsub.clear
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000).round
    ActiveSupport::Notifications.unsubscribe(sub)
    host_b = ActionCable.server.pubsub.broadcasts(LiveBroadcast.host_stream(live_session)).map { |r| JSON.parse(r) }
    stage_b = ActionCable.server.pubsub.broadcasts(LiveBroadcast.stage_stream(live_session)).map { |r| JSON.parse(r) }
    rosters = host_b.select { |b| b["event"] == "ROSTER" }
    { queries:, roster_queries:, roster: rosters.size, crowd: stage_b.count { |b| b["event"] == "CROWD" },
      rows_serialized: rosters.sum { |b| b["total"] }, last_count: rosters.last&.dig("count"), ms: }
  end

  SCENARIOS.each do |label, k|
    it label do
      create(:timeline_block, :lobby, live_session:, position: 0)
      live_session.timeline_blocks.reset
      people = create_list(:participant, N, :disconnected, live_session:)
      subs = []
      join = measure do
        people.each_with_index do |p, i|
          stub_connection(account: nil, participant: p)
          subscribe(room_code: live_session.room_code)
          subs << subscription
          LiveTicker.flush_dirty if ((i + 1) % k).zero?
        end
        LiveTicker.flush_dirty
      end
      leave = measure do
        subs.each_with_index do |s, i|
          s.unsubscribe_from_channel
          LiveTicker.flush_dirty if ((i + 1) % k).zero?
        end
        LiveTicker.flush_dirty
      end
      puts "\n#{label}\n  join : #{join}\n  leave: #{leave}"
    end
  end
end
