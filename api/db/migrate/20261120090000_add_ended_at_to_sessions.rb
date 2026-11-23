# When the host finished the room. Attendee cookies stop working ATTENDEE_GRACE after this (WIP B3).
# No backfill: rooms completed before this have no end time, so their attendee cookies are already expired.
class AddEndedAtToSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :sessions, :ended_at, :datetime
  end
end
