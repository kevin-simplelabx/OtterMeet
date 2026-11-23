# Per-block game logic for the live room: one Activities::Base subclass per block type (see base.rb for the
# interface), looked up in REGISTRY. Blocks with nothing to play (lobby, break, ...) get Activities::Passive.
# The rest of the app goes through these one-liners, which also cover "no block yet" (nil).
module Activities
  module_function

  def class_for(block_type) = REGISTRY.fetch(block_type, Passive)
  def for(block, live_session: block&.live_session) = block && class_for(block.block_type).new(block, live_session:)

  def defaults_for(block_type) = class_for(block_type).defaults
  def config(block) = self.for(block)&.config || {}
  def steps(block) = self.for(block)&.step_count || 1
  def view(block, step) = self.for(block)&.view(step)
  def tally(block, step) = self.for(block)&.tally(step)
  def results(block) = self.for(block)&.results
  def game?(block) = !!block && class_for(block.block_type).game?

  # Does this block show each phone something different (so step changes need a MINE per phone)?
  def personal?(block) = !!block && class_for(block.block_type).personal?

  # Returns other participants whose phones should get a fresh MINE (e.g. your partner after a PIN match).
  def respond!(live_session, block, step, participant, data)
    affected = self.for(block, live_session:).respond!(step, participant, data)
    mark_dirty(live_session, block)
    Array(affected).grep(Participant) - [ participant ]
  end

  # True when they changed anyone's points, so phones get their new totals straight away.
  def on_enter(live_session, block, step) = !!block && self.for(block, live_session:).on_enter(step) == true
  def on_leave(live_session, block, step) = !!block && self.for(block, live_session:).on_leave(step) == true

  def mine(block, step, participant)
    return { answers: {} } unless block && participant
    self.for(block).mine(step, participant)
  end

  # Seat latecomers: the host's S key (rescue!) or someone joining mid-game (seat_latecomer!). Both return the
  # people given a seat, or nil when this block has no seats to give.
  def rescue!(live_session, block, step) = block && self.for(block, live_session:).rescue!(step)
  def seat_latecomer!(live_session, block, step) = block && self.for(block, live_session:).seat_latecomer!(step)

  def mark_dirty(live_session, block)
    LiveStore.redis.sadd(LiveStore.key("dirty"), "#{live_session.id}:#{block.id}")
  end

  # Explicit, not self-registering: Zeitwerk loads classes lazily, so a subclass nobody referenced yet
  # would be missing from a registry filled by `inherited`.
  REGISTRY = {
    "THIS_OR_THAT" => ThisOrThat, "WORD_CLOUD" => WordCloud,
    "QNA" => Qna, "FEEDBACK" => Feedback,
    "SPEED_QUIZ" => SpeedQuiz, "SPLIT_WORDS" => SplitWords,
    "IMPOSTER" => Imposter
  }.freeze
end
