# Used by create and me: who you are, plus the room you are in.
json.participant do
  json.partial! "participants/participant", participant: @participant
end
json.room @room
json.groups @live_session.groups
