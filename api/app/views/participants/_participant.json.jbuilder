# The same fields for the attendee's own phone and the host's roster.
json.(participant, :id, :nickname)
json.avatar participant.avatar_icon
json.(participant, :total_score, :is_connected)
json.group participant.group_code
