# Somebody joined while a group game is under way: deal them in straight away instead of leaving them watching.
# Split Words slots them into a pair (or trio); Imposter seats them at their own table while cards are being read.
# Other games need nothing: anyone can answer from the moment they arrive.
module LiveSeating
  module_function

  def seat_latecomer(live_session)
    block = live_session.active_block
    return unless live_session.live? && block
    return unless Activities.seat_latecomer!(live_session, block, LiveStore.step(live_session))
    # Partners and tablemates see the newcomer too.
    LiveBroadcast.mine_all(live_session)
    Activities.mark_dirty(live_session, block)
  rescue ArgumentError
    nil
  end
end
