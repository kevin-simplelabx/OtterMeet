# Snapshot of a live session for the host cockpit and stage canvas when they first load.
class LiveController < ApplicationController
  before_action :require_account!

  def show
    @live_session = current_account.live_sessions.includes(:timeline_blocks, :participants).find(params[:id])
    @state = LiveBroadcast.public_state(@live_session)
    @roster = LiveBroadcast.roster_json(@live_session)
    @qna = LiveBroadcast.qna_feed_json(@live_session)
    @qna_queue = LiveBroadcast.qna_queue_json(@live_session)
  end
end
