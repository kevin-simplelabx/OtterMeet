class Response < ApplicationRecord
  belongs_to :timeline_block
  belongs_to :participant

  # Upserts one answer, so changing your mind replaces the old one.
  def self.record!(block, participant, key, value)
    upsert({ timeline_block_id: block.id, participant_id: participant.id, key:, value: },
           unique_by: :idx_responses_unique, record_timestamps: true)
  end

  # record!, returning what this person had answered before (nil the first time) in the same statement, so the
  # live counters (TallyCounter) can move a vote from one option to another without another query.
  def self.record_replacing!(block, participant, key, value)
    sql = sanitize_sql_array([ <<~SQL.squish, block.id, participant.id, key, block.id, participant.id, key, value.to_json ])
      WITH previous AS (SELECT value FROM responses WHERE timeline_block_id = ? AND participant_id = ? AND key = ?)
      INSERT INTO responses (timeline_block_id, participant_id, key, value, created_at, updated_at)
      VALUES (?, ?, ?, ?::jsonb, now(), now())
      ON CONFLICT (timeline_block_id, participant_id, key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()
      RETURNING (SELECT value FROM previous)
    SQL
    raw = connection.select_value(sql)
    raw.is_a?(String) ? JSON.parse(raw) : raw
  end
end
