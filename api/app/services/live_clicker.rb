# The host's presentation clicker for a live session. Next/Back walk through a block's steps (e.g. vote, reveal,
# next question) before changing block; Go jumps straight to a block. Runs the activities' on_enter/on_leave
# hooks and remembers whether any of them changed someone's points, so the caller knows phones need new totals.
class LiveClicker
  attr_reader :live_session

  def initialize(live_session)
    @live_session = live_session
    @scores_changed = false
  end

  def scores_changed? = @scores_changed

  # The session just went live: first block, first step, lights on.
  def start!
    LiveStore.set_step(live_session, 0)
    LiveStore.set_blackout(live_session, false)
    @scores_changed |= Activities.on_enter(live_session, live_session.active_block, 0)
  end

  def next!
    step = LiveStore.step(live_session)
    if step + 1 < Activities.steps(live_session.active_block)
      set_step(step + 1)
    else
      move_to(live_session.active_block_index + 1)
    end
  end

  def back!
    step = LiveStore.step(live_session)
    step.positive? ? set_step(step - 1) : move_to(live_session.active_block_index - 1)
  end

  def go_to!(index) = move_to(index)

  private

  def move_to(index)
    index = index.clamp(0, [ live_session.timeline_blocks.size - 1, 0 ].max)
    leaving = live_session.active_block
    if leaving && leaving.id != live_session.timeline_blocks[index]&.id
      @scores_changed |= Activities.on_leave(live_session, leaving, LiveStore.step(live_session))
    end
    live_session.update!(active_block_index: index)
    LiveStore.set_step(live_session, 0)
    LiveStore.set_blackout(live_session, false)
    @scores_changed |= Activities.on_enter(live_session, live_session.active_block, 0)
    if leaving && leaving.id != live_session.active_block&.id && Activities.game?(leaving) && live_session.settings.fetch("collect_game_feedback", true)
      LiveBroadcast.feedback_prompt(live_session, leaving)
    end
  end

  def set_step(step)
    LiveStore.set_step(live_session, step)
    @scores_changed |= Activities.on_enter(live_session, live_session.active_block, step)
  end
end
