# Redis for fast-changing live state that doesn't belong in Postgres: state revisions, blackout, throttles, reactions.
module LiveStore
  module_function

  def redis
    @redis ||= Redis.new(url: ENV.fetch("REDIS_URL", "redis://localhost:6379/2"))
  end

  def key(*parts) = [ "om", *parts ].join(":")

  def next_rev(live_session) = redis.incr(key("rev", live_session.id))
  def rev(live_session) = redis.get(key("rev", live_session.id)).to_i

  def blackout?(live_session) = redis.get(key("blackout", live_session.id)) == "1"
  def set_blackout(live_session, on) = redis.set(key("blackout", live_session.id), on ? "1" : "0")

  # Position inside the current block (e.g. This or That: question 2, revealed). Resets when the block changes.
  def step(live_session) = redis.get(key("step", live_session.id)).to_i
  def set_step(live_session, step) = redis.set(key("step", live_session.id), step)

  # The Q&A question the host has put up on the big screen.
  def spotlight(live_session) = redis.get(key("spotlight", live_session.id))
  def set_spotlight(live_session, id) = id ? redis.set(key("spotlight", live_session.id), id) : redis.del(key("spotlight", live_session.id))

  # Per room code, bumped whenever the live session or one of its blocks is saved (LiveSession/TimelineBlock after_commit). Channels
  # compare it to the version they last loaded at, so a busy room's answers don't each reload the session (WIP C4).
  def room_version(room_code) = redis.get(key("room_version", room_code.to_s.upcase)).to_i
  # Called from after_commit, so a Redis outage must not turn portal edits into 500s: channels fall back to
  # reloading every ROOM_MAX_AGE seconds.
  def touch_room(room_code)
    redis.incr(key("room_version", room_code.to_s.upcase))
  rescue Redis::BaseError => e
    Rails.logger.error("[LiveStore] touch_room failed: #{e.class}: #{e.message}")
  end

  # Sliding-window limiter (WIP C5): true while the caller has made fewer than `limit` accepted hits in the last
  # `per` seconds. One sorted set of hit times per name, trimmed and checked in a single script, so no window
  # edge exists to double up across. Refused hits are not recorded, so a spammer isn't locked out for longer.
  ALLOW = <<~LUA
    local key, now, window, limit = KEYS[1], tonumber(ARGV[1]), tonumber(ARGV[2]), tonumber(ARGV[3])
    redis.call("zremrangebyscore", key, "-inf", now - window)
    if redis.call("zcard", key) >= limit then return 0 end
    redis.call("zadd", key, now, ARGV[4])
    redis.call("pexpire", key, window)
    return 1
  LUA

  def allow?(name, limit:, per: 1.second)
    now = (Time.now.to_f * 1000).to_i
    redis.eval(ALLOW, keys: [ key("throttle", name) ], argv: [ now, (per.to_f * 1000).to_i, limit, "#{now}:#{SecureRandom.hex(4)}" ]) == 1
  end
end
