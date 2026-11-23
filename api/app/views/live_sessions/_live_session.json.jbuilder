# Host view of a live session: settings and timeline included. Phones and the stage never get this; they get LiveBroadcast.public_state.
json.(live_session, :id, :title, :room_code, :status, :active_block_index, :settings, :created_at, :updated_at)
json.blocks live_session.timeline_blocks, partial: "timeline_blocks/timeline_block", as: :block
