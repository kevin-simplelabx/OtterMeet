# Session -> LiveSession (WIP A3): frees the name `sessions` for Rails 8 authentication (A4).
# rename_table also renames the primary key, its sequence and default-named indexes; rename_column renames
# default-named indexes that contain the column. Only our custom index names need renaming by hand.
class RenameSessionsToLiveSessions < ActiveRecord::Migration[8.1]
  FK_TABLES = %i[participants qna_questions timeline_blocks].freeze

  def change
    rename_table :sessions, :live_sessions
    FK_TABLES.each { |table| rename_column table, :session_id, :live_session_id }

    rename_index :live_sessions, "idx_sessions_active", "idx_live_sessions_active"
    rename_index :participants, "idx_participants_session", "idx_participants_live_session"
    rename_index :participants, "unique_nickname_per_session", "unique_nickname_per_live_session"
  end
end
