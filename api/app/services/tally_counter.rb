# Live answer counts for a block, kept in a Redis hash per (block, scope) so the 300 ms tick reads one HGETALL
# instead of running a GROUP BY on responses for every room that changed (WIP C3).
#
# Postgres stays the source of truth. A hash is (re)built from it the first time anyone reads it, and the
# answer path only does HINCRBY on a hash that already exists, after the row is committed:
#   - key missing (first read, expired, Redis flushed): the read recounts from the database, so a skipped
#     increment loses nothing;
#   - key present: increments keep it exact, except for rare races (two taps from one phone in the same
#     millisecond, a Redis blip between the commit and the increment). Those drift by a vote or two, and the
#     TTL, set once at build time and never refreshed, makes the next read recount, so drift lasts at most TTL;
#   - activities that score (reveals) call `reset` first, so points are always computed from a fresh recount.
# Every hash has a "_" field so an empty tally still counts as built (and is not recounted on every tick).
module TallyCounter
  module_function

  TTL = 60 # seconds

  # Adds `deltas` ({ field => amount }) to a built hash and does nothing when there isn't one.
  ADD = <<~LUA
    if redis.call("exists", KEYS[1]) == 0 then return 0 end
    for i = 1, #ARGV, 2 do redis.call("hincrby", KEYS[1], ARGV[i], ARGV[i + 1]) end
    return 1
  LUA

  def key(block, scope) = LiveStore.key("tally", block.id, scope)

  # { "field" => count }. The block recounts from the database (and must return the same shape) when there's
  # no hash yet.
  def counts(block, scope)
    redis = LiveStore.redis
    stored = redis.hgetall(key(block, scope))
    return stored.except("_").transform_values(&:to_i) unless stored.empty?

    fresh = yield.transform_keys(&:to_s).transform_values(&:to_i)
    redis.multi do |tx|
      tx.del(key(block, scope))
      tx.hset(key(block, scope), fresh.merge("_" => 0))
      tx.expire(key(block, scope), TTL)
    end
    fresh
  end

  def add(block, scope, deltas)
    deltas = deltas.reject { |_, amount| amount.zero? }
    return if deltas.empty?
    LiveStore.redis.eval(ADD, keys: [ key(block, scope) ], argv: deltas.flat_map { |field, amount| [ field.to_s, amount ] })
  end

  # Forget a scope so the next read recounts from the database.
  def reset(block, scope) = LiveStore.redis.del(key(block, scope))
end
