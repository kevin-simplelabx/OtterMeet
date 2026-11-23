require_relative "../../spec/rails_helper"

# Benchmark for WIP C2-C4, not part of the suite: bundle exec rspec script/bench/live_hot_paths_spec.rb
# 150 seeded phones in one room. Prints SQL and broadcast counts for:
#   mine_all    the host presses Next in a personal game (one MINE per phone)
#   answers     150 phones answer, with the ticker's flush_dirty every 10 answers (~3 answers per 300 ms tick would
#               be a calm room; 10 is a lively one)
# Set BENCH_DUMP=<dir> to also write every MINE payload (uuids replaced by nicknames, clocks zeroed), so a
# before/after run can be diffed to prove the protocol did not change. See .notes/hot-paths.md.
RSpec.describe LiveSessionChannel, "hot paths (bench)", type: :channel do
  N = 150
  ANSWERS_PER_TICK = 10

  let(:host) { create(:account) }
  let(:live_session) { create(:live_session, :live, account: host, settings: { "max_participants" => 500 }) }
  let!(:people) { Array.new(N) { |i| create(:participant, live_session:, nickname: format("P%03d", i + 1), avatar_icon: "🦦") } }

  def timeline(*types)
    types.each_with_index { |type, i| create(:timeline_block, type, live_session:, position: i) }
    live_session.timeline_blocks.reset
  end

  def measure
    queries = Hash.new(0)
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      sql = payload[:sql]
      next if %w[SCHEMA TRANSACTION].include?(payload[:name]) || sql.start_with?("SAVEPOINT", "RELEASE", "BEGIN", "COMMIT")
      queries[:total] += 1
      queries[:select] += 1 if sql.start_with?("SELECT")
      queries[:write] += 1 if sql.start_with?("INSERT", "UPDATE", "DELETE")
      queries[:group_by_responses] += 1 if sql.include?('FROM "responses"') && sql.include?("GROUP BY")
      queries[:participant_reload] += 1 if sql.include?('FROM "participants" WHERE "participants"."id" =')
    end
    ActionCable.server.pubsub.clear
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000).round
    ActiveSupport::Notifications.unsubscribe(sub)
    { **queries, ms: }
  end

  def broadcast_count(prefix) = ActionCable.server.pubsub.send(:channels_data).sum { |stream, raws| stream.start_with?(prefix) ? raws.size : 0 }

  def dump(name)
    dir = ENV["BENCH_DUMP"] or return
    FileUtils.mkdir_p(dir)
    ids = people.to_h { |p| [ p.id, p.nickname ] }
    lines = people.map do |p|
      raw = ActionCable.server.pubsub.broadcasts(LiveBroadcast.participant_stream(p)).last.to_s
      raw = ids.reduce(raw) { |s, (id, nick)| s.gsub(id, nick) }.gsub(/"(remaining_ms|last_breath_ms)":\d+/, '"\1":0')
                    .gsub(/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/, "UUID")
      "#{p.nickname} #{raw}"
    end
    File.write(File.join(dir, "#{name}.txt"), lines.join("\n"))
  end

  describe "mine_all" do
    {
      "SPLIT_WORDS (pairs)" => [ :split_words, 0 ],
      "SPEED_QUIZ (leaderboard)" => [ :speed_quiz, 2 ],
      "IMPOSTER (reveal)" => [ :imposter, 2 ],
      "THIS_OR_THAT (reveal, majority scored)" => [ :this_or_that, 1 ]
    }.each do |label, (type, step)|
      it label do
        srand(7)
        timeline(type)
        block = live_session.timeline_blocks.first
        (0..step).each { |s| Activities.on_enter(live_session, block, s) }
        # Everyone answers, so personal views have something to show.
        people.each_with_index do |p, i|
          case type
          when :speed_quiz then Response.insert({ timeline_block_id: block.id, participant_id: p.id, key: "q0", value: { choice: i % 4, ms: 1000, points: i * 5 } })
          when :this_or_that then Response.record!(block, p, "q0", i.even? ? "A" : "B")
          when :imposter then (m = SquadMembership.find_by(participant: p)) && Response.record!(block, p, "vote0", SquadMembership.where(squad_id: m.squad_id).where.not(id: m.id).order(:speaking_order).first&.participant_id)
          end
        end
        people.each_with_index { |p, i| p.update_columns(total_score: i * 10) }
        LiveStore.set_step(live_session, step)
        live_session.reload

        stats = measure { LiveBroadcast.mine_all(live_session) }
        puts "\n#{label}: N=#{N} #{stats} MINE broadcasts=#{broadcast_count('ottermeet:participant:')}"
        dump("mine_all_#{type}")
      end
    end
  end

  describe "answers" do
    {
      "WORD_CLOUD poll" => [ :word_cloud, ->(i) { { "block_id" => nil, "choice" => i % 3 } }, { "mode" => "poll", "options" => %w[a b c] } ],
      "THIS_OR_THAT vote" => [ :this_or_that, ->(i) { { "choice" => i.even? ? "A" : "B" } }, nil ],
      "SPEED_QUIZ answer" => [ :speed_quiz, ->(i) { { "choice" => i % 4 } }, nil ]
    }.each do |label, (type, payload, config)|
      it label do
        timeline(type)
        block = live_session.timeline_blocks.first
        block.update!(config:) if config
        live_session.timeline_blocks.reset
        Activities.on_enter(live_session, block, 0)
        LiveStore.set_step(live_session, 0)
        subs = people.map do |p|
          stub_connection(account: nil, participant: p)
          subscribe(room_code: live_session.room_code)
          subscription
        end
        ActionCable.server.pubsub.clear

        total = measure do
          people.each_with_index do |_, i|
            subs[i].respond(payload.call(i).merge("block_id" => block.id))
            LiveTicker.flush_dirty if ((i + 1) % ANSWERS_PER_TICK).zero?
          end
          LiveTicker.flush_dirty
        end
        stage = ActionCable.server.pubsub.broadcasts(LiveBroadcast.stage_stream(live_session)).map { |r| JSON.parse(r) }.select { |b| b["event"] == "TALLY" }
        idle = measure { 5.times { LiveTicker.flush_dirty } }
        tallies = stage.size
        final = stage.last
        puts "\n#{label}: N=#{N} answers, flush every #{ANSWERS_PER_TICK}\n  total  #{total}\n  idle(5 ticks) #{idle}\n  TALLY broadcasts=#{tallies} final=#{final&.except('block_id', 'step')}"
      end
    end
  end
end
