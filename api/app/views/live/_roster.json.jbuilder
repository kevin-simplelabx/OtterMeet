# Host cockpit roster, also the source of the stage's CROWD avatars.
json.count participants.count(&:is_connected)
json.total participants.size
json.participants participants, partial: "participants/participant", as: :participant
