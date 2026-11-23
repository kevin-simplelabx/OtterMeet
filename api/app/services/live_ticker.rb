require "socket"

# One background timer per server process. Every 100ms it flushes batched emoji to the stage; every 300ms
# it pushes fresh tallies, Q&A feeds and rosters for anything that changed. A room of 150 voting (or joining)
# at once becomes about three updates a second instead of 150.
#
# Every process starts a timer, but only the one holding the Redis lease does the work (WIP B5), so a second
# Puma worker, container or host doesn't double the broadcasts or send a room's tallies out of order. The
# leader renews the lease every tick; if it dies, another process takes over within LEASE_MS.
class LiveTicker
  TICK = 0.1
  TALLY_EVERY = 3
  LEASE_MS = 2_000

  # Take the lease if it's free, or extend it if we already hold it. One script, so two processes can't both win.
  CLAIM = <<~LUA
    if redis.call("get", KEYS[1]) == ARGV[1] then
      return redis.call("pexpire", KEYS[1], ARGV[2])
    end
    if redis.call("set", KEYS[1], ARGV[1], "NX", "PX", ARGV[2]) then return 1 end
    return 0
  LUA
  RELEASE = <<~LUA
    if redis.call("get", KEYS[1]) == ARGV[1] then return redis.call("del", KEYS[1]) end
    return 0
  LUA

  class << self
    def start = (@instance ||= new).start
    def stop = @instance&.stop

    def lease_key = LiveStore.key("ticker", "leader")

    # Members of the dirty set are "<live session id>:<block id | qna | roster>". Each room is loaded once,
    # however many of its things changed.
    def flush_dirty
      redis = LiveStore.redis
      key = LiveStore.key("dirty")
      members, = redis.multi do |tx|
        tx.smembers(key)
        tx.del(key)
      end
      return if members.empty?

      Rails.application.executor.wrap do
        members.map { |member| member.split(":", 2) }.group_by(&:first).each do |live_session_id, pairs|
          live_session = LiveSession.includes(:timeline_blocks).find_by(id: live_session_id)
          next unless live_session
          flush_room(live_session, pairs.map(&:last))
        end
      end
    end

    private

    def flush_room(live_session, targets)
      if targets.include?("roster")
        LiveBroadcast.roster(live_session)
        # Arrivals and departures change who's waiting for a seat in Split Words / Imposter.
        targets |= [ live_session.active_block.id ] if live_session.active_block
      end
      LiveBroadcast.qna(live_session) if targets.include?("qna")
      (targets - %w[roster qna]).each do |block_id|
        LiveBroadcast.tally(live_session, live_session.timeline_blocks.find { |b| b.id == block_id })
      end
    end
  end

  attr_reader :owner

  def initialize(owner: "#{Socket.gethostname}:#{Process.pid}:#{SecureRandom.hex(4)}")
    @owner = owner
    @ticks = 0
  end

  def start
    @timer ||= Concurrent::TimerTask.new(execution_interval: TICK) { tick }.tap(&:execute)
    self
  end

  # Hands the lease over at once (on a deploy the new container would otherwise wait up to LEASE_MS).
  def stop
    @timer&.shutdown
    @timer = nil
    LiveStore.redis.eval(RELEASE, keys: [ self.class.lease_key ], argv: [ owner ])
  rescue Redis::BaseError
    nil
  end

  # One beat of the timer: true when this process holds the lease and did the work.
  def tick
    return false unless leader?
    ReactionAggregator.flush
    self.class.flush_dirty if ((@ticks += 1) % TALLY_EVERY).zero?
    true
  rescue => e
    Rails.logger.error("[LiveTicker] #{e.class}: #{e.message}")
    # The ticker must never die, so the error is handled here; reporting keeps it visible in error tracking.
    Rails.error.report(e, handled: true, severity: :error, context: { source: "live_ticker" })
    false
  end

  def leader? = LiveStore.redis.eval(CLAIM, keys: [ self.class.lease_key ], argv: [ owner, LEASE_MS ]) == 1
end
