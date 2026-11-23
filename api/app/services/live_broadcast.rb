# Everything pushed over Action Cable for a live session.
#   room stream  ottermeet:live_session:<CODE>  every phone, the stage and the cockpit
#   stage stream ottermeet:stage:<CODE>    stage canvas and cockpit only (emoji bursts, live tallies)
#   host stream  ottermeet:host:<ID>       cockpit only (roster, Q&A vetting queue)
module LiveBroadcast
  module_function

  # A Jbuilder partial from app/views as a symbol-keyed hash, for payloads that go over the cable
  # (the controllers render the same partials as HTTP responses).
  def fragment(partial, **locals)
    JSON.parse(ApplicationController.render(partial:, locals:, formats: :json), symbolize_names: true)
  end

  def room_stream(live_session) = "ottermeet:live_session:#{live_session.room_code}"
  def stage_stream(live_session) = "ottermeet:stage:#{live_session.room_code}"
  def host_stream(live_session) = "ottermeet:host:#{live_session.id}"

  def public_state(live_session, rev: LiveStore.rev(live_session))
    block = live_session.active_block
    step = LiveStore.step(live_session)
    activity = Activities.for(block, live_session:)
    {
      code: live_session.room_code, title: live_session.title, status: live_session.status, rev:,
      blackout: LiveStore.blackout?(live_session),
      block_index: live_session.active_block_index, block_count: live_session.timeline_blocks.size,
      block: block && { id: block.id, block_type: block.block_type, title: block.title,
                        duration_sec: block.duration_estimate_sec },
      step:, step_count: activity&.step_count || 1,
      activity: activity&.view(step),
      allow_emoji_shower: live_session.settings.fetch("allow_emoji_shower", true)
    }
  end

  def state(live_session)
    ActionCable.server.broadcast(room_stream(live_session),
                                 { event: "STATE", **public_state(live_session, rev: LiveStore.next_rev(live_session)) })
  end

  def tally(live_session, block)
    return unless block
    step = block.id == live_session.active_block&.id ? LiveStore.step(live_session) : 0
    data = Activities.tally(block, step)
    ActionCable.server.broadcast(stage_stream(live_session), { event: "TALLY", block_id: block.id, step:, **data }) if data
  end

  # --- each phone's own view (their word, PIN, role, result) ---

  def participant_stream(participant) = participant_stream_for(participant.id)
  def participant_stream_for(participant_id) = "ottermeet:participant:#{participant_id}"

  # One MINE payload per participant, from participants as they are in the database now (score included). The
  # activity builds them for the whole group at once, so a room costs a handful of queries, not one set per phone
  # (WIP C2). mine_all and the channel pass one activity and step for the whole room.
  def mine_payloads(participants, activity:, step:)
    mine = activity ? activity.mine_all(step, participants) : {}
    participants.to_h do |participant|
      [ participant.id, { event: "MINE", block_id: activity&.block&.id, step:, **(mine[participant.id] || { answers: {} }),
                          score: participant.total_score } ]
    end
  end

  def mine_json(live_session, participant, activity: Activities.for(live_session.active_block, live_session:), step: LiveStore.step(live_session))
    mine_payloads(fresh_participants([ participant ]), activity:, step:).values.first
  end

  # MINE for these people only (e.g. your partner after a PIN match), on their own streams.
  def mine_many(live_session, participants, **shared)
    deliver_mine(live_session, fresh_participants(participants), **shared) unless participants.empty?
  end

  def mine(live_session, participant, **shared) = mine_many(live_session, [ participant ], **shared)

  def mine_all(live_session) = deliver_mine(live_session, live_session.participants.where(is_connected: true).to_a)

  # `participants` must have just been read from the database (mine_payloads takes their score as it is).
  def deliver_mine(live_session, participants, activity: Activities.for(live_session.active_block, live_session:), step: LiveStore.step(live_session))
    mine_payloads(participants, activity:, step:).each do |id, payload|
      ActionCable.server.broadcast(participant_stream_for(id), payload)
    end
  end

  def fresh_participants(participants) = Participant.where(id: participants.map(&:id)).to_a

  def roster_json(live_session)
    participants = live_session.participants.order(:created_at).to_a
    fragment("live/roster", participants:)
  end

  # Sent by LiveTicker only: arrivals and departures call mark_roster_dirty, so a crowd joining at once (or
  # reconnecting after a deploy) costs one roster per tick instead of one per phone (WIP C1).
  def roster(live_session)
    roster = roster_json(live_session)
    ActionCable.server.broadcast(host_stream(live_session), { event: "ROSTER", **roster })
    # The stage lobby shows the crowd's avatars; phones only need the head count.
    ActionCable.server.broadcast(stage_stream(live_session), { event: "CROWD", count: roster[:count],
                                                          avatars: roster[:participants].select { |p| p[:is_connected] }.last(60).map { |p| p[:avatar] } })
  end

  def mark_roster_dirty(live_session) = LiveStore.redis.sadd(LiveStore.key("dirty"), "#{live_session.id}:roster")

  # --- Town Hall Q&A ---

  def qna_feed_json(live_session)
    fragment("live/qna_feed", questions: live_session.qna_questions.feed.includes(:participant).limit(50).to_a,
                              spotlight: LiveStore.spotlight(live_session))
  end

  def qna_queue_json(live_session)
    fragment("live/qna_queue", questions: live_session.qna_questions.where(status: "PENDING").includes(:participant).order(:created_at).to_a)
  end

  def qna(live_session)
    ActionCable.server.broadcast(room_stream(live_session), { event: "QNA_FEED", **qna_feed_json(live_session) })
    ActionCable.server.broadcast(host_stream(live_session), { event: "QNA_QUEUE", **qna_queue_json(live_session) })
  end

  def mark_qna_dirty(live_session) = LiveStore.redis.sadd(LiveStore.key("dirty"), "#{live_session.id}:qna")

  # Phones show a 10-second 👍 Fun / 👎 Meh toast after each game.
  def feedback_prompt(live_session, block)
    ActionCable.server.broadcast(room_stream(live_session), { event: "FEEDBACK_PROMPT", block_id: block.id, title: block.title, tags: GameFeedback::TAGS })
  end

  def emoji_burst(room_code, particles)
    ActionCable.server.broadcast("ottermeet:stage:#{room_code}", { event: "EMOJI_BURST", particles: })
  end
end
