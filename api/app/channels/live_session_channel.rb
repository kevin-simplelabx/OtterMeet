# One channel per room. Phones subscribe as participants; the cockpit and stage subscribe as the host
# (role: "host" or "stage"). Host-only actions check the subscriber owns the live session.
# The channel only checks who's calling and what to send back; game logic is in Activities, the clicker in
# LiveClicker, Q&A in LiveQna.
class LiveSessionChannel < ApplicationCable::Channel
  include ApplicationCable::RateLimiting

  REACTIONS_PER_SECOND = 6
  ANSWERS_PER_SECOND = 4
  QUESTIONS_PER_MINUTE = 3
  # Safety net only: normally a room is reloaded when LiveStore.room_version moves (every save of the session or
  # one of its blocks bumps it), so this just covers a missed bump, e.g. a Redis blip during a save.
  ROOM_MAX_AGE = 30.seconds

  rate_limit :reaction, limit: REACTIONS_PER_SECOND, per: :second
  rate_limit :answer, limit: ANSWERS_PER_SECOND, per: :second
  rate_limit :ask, limit: QUESTIONS_PER_MINUTE, per: :minute

  def subscribed
    code = params[:room_code].to_s.upcase
    # The version is read before the load, so a save in between only makes the next answer reload once more.
    version = LiveStore.room_version(code)
    # One JOIN query. The association's order(:position) is not applied to a JOIN, so order explicitly: without
    # it blocks come back in heap order, which a timeline reorder scrambles (blocks[active_block_index] wrong).
    # No find_by/LIMIT here: that would add a second query to pick the row.
    @live_session = LiveSession.eager_load(:timeline_blocks).where(room_code: code).order("timeline_blocks.position").to_a.first
    return reject unless @live_session
    @room_version = version
    @room_loaded_at = Time.current

    if participant && participant.live_session_id == @live_session.id
      stream_from LiveBroadcast.room_stream(@live_session)
      stream_from LiveBroadcast.participant_stream(participant)
      participant.update_columns(is_connected: true, last_seen_at: Time.current)
      LiveBroadcast.mark_roster_dirty(@live_session)
      transmit_mine
      transmit({ event: "QNA_FEED", **LiveBroadcast.qna_feed_json(@live_session), upvoted: qna.upvoted_ids(participant) })
    elsif account && @live_session.account_id == account.id
      stream_from LiveBroadcast.room_stream(@live_session)
      stream_from LiveBroadcast.stage_stream(@live_session)
      transmit({ event: "QNA_FEED", **LiveBroadcast.qna_feed_json(@live_session) })
      if params[:role] == "host"
        stream_from LiveBroadcast.host_stream(@live_session)
        transmit({ event: "QNA_QUEUE", **LiveBroadcast.qna_queue_json(@live_session) })
      end
      LiveBroadcast.tally(@live_session, @live_session.active_block)
    else
      return reject
    end
    # Every (re)connect gets the room as it is now, so a dropped phone or a sleeping laptop can't miss a step.
    transmit({ event: "STATE", **LiveBroadcast.public_state(@live_session) })
  end

  def unsubscribed
    return unless @live_session && participant
    participant.update_columns(is_connected: false, last_seen_at: Time.current)
    LiveBroadcast.mark_roster_dirty(@live_session)
  end

  # --- attendee actions ---

  def send_reaction(data)
    return unless attendee? && @live_session.settings.fetch("allow_emoji_shower", true)
    return unless within_rate_limit?(:reaction, participant)
    ReactionAggregator.push(@live_session.room_code, data["emoji"])
  end

  # An answer for the block on screen: { block_id, choice | word | answers }.
  def respond(data)
    return unless attendee? && within_rate_limit?(:answer, participant)
    block = @live_session.active_block
    return error("That one has floated downstream. Look up for what’s next.") unless block && block.id == data["block_id"]
    affected = Activities.respond!(@live_session, block, LiveStore.step(@live_session), participant, data)
    transmit_mine
    LiveBroadcast.mine_many(@live_session, affected)
  rescue ArgumentError, ActiveRecord::RecordInvalid => e
    error(e.message)
  end

  def ask_qna(data)
    return unless attendee?
    return error("Questions open during the Q&A. Hold that thought.") unless qna.asking_open?
    return error("Speedy paws. You can ask three questions a minute.") unless within_rate_limit?(:ask, participant)
    qna.ask!(participant, content: data["content"], anonymous: data["anonymous"])
    transmit({ event: "QNA_ASKED" })
  rescue ActiveRecord::RecordInvalid => e
    error(e.record.errors.full_messages.first)
  end

  def upvote_qna(data)
    return unless attendee? && qna.toggle_upvote!(participant, data["question_id"])
    transmit({ event: "QNA_UPVOTED", upvoted: qna.upvoted_ids(participant) })
  end

  # The 👍/👎 toast after a game.
  def submit_feedback(data)
    return unless attendee?
    block = @live_session.timeline_blocks.find { |b| b.id == data["block_id"] }
    return unless block && Activities.game?(block)
    feedback = GameFeedback.find_or_initialize_by(timeline_block: block, participant:)
    feedback.update!(rating: data["rating"], tag: data["tag"].presence)
  rescue ActiveRecord::RecordInvalid
    nil
  end

  # --- host actions (presentation clicker, moderation) ---

  def goto_block(data) = host_only { |clicker| clicker.go_to!(data["index"].to_i) }
  def next_block = host_only(&:next!)
  def prev_block = host_only(&:back!)

  def toggle_blackout(data)
    host_only { LiveStore.set_blackout(@live_session, data.key?("on") ? data["on"] : !LiveStore.blackout?(@live_session)) }
  end

  # Straggler rescue (S key): Split Words slots latecomers and stranded people into pairs; Imposter adds
  # latecomers to a table while cards are read. Other blocks have no seats, so nothing happens.
  def rescue_stragglers
    return unless host?
    @live_session.reload
    block = @live_session.active_block
    return unless Activities.rescue!(@live_session, block, LiveStore.step(@live_session))
    LiveBroadcast.mine_all(@live_session)
    LiveBroadcast.tally(@live_session, block)
  rescue ArgumentError => e
    error(e.message)
  end

  def moderate_qna(data)
    return unless host?
    qna.moderate!(data["question_id"], data["decision"])
  end

  private

  # Reloads the live session (and its blocks) only when it was saved since we last read it, so a busy room's
  # taps cost one Redis GET each instead of two queries (WIP C4).
  def refresh_room!
    version = LiveStore.room_version(@live_session.room_code)
    return if version == @room_version && @room_loaded_at > ROOM_MAX_AGE.ago
    @live_session.reload.timeline_blocks.load
    @room_version = version
    @room_loaded_at = Time.current
  end

  def attendee?
    return false unless participant
    refresh_room!
    @live_session.live?
  end
  def host? = account && @live_session.account_id == account.id

  def host_only
    return unless host?
    @live_session.reload
    clicker = LiveClicker.new(@live_session)
    yield clicker
    LiveBroadcast.state(@live_session)
    LiveBroadcast.tally(@live_session, @live_session.active_block)
    # Phones get their own view again when the game deals per-person data, or when points just changed
    # (e.g. a This or That reveal), so totals only move at the reveal.
    LiveBroadcast.mine_all(@live_session) if clicker.scores_changed? || Activities.personal?(@live_session.active_block)
  end

  def qna = @qna ||= LiveQna.new(@live_session)

  # The room was loaded or refreshed by the caller; only the participant's own row (score) is read fresh.
  def transmit_mine = transmit(LiveBroadcast.mine_json(@live_session, participant))

  def error(message) = transmit({ event: "ERROR", message: })
end
