# First load of the host cockpit and stage canvas. After this, the cable keeps them current.
json.live_session do
  json.partial! "live_sessions/live_session", live_session: @live_session
end
json.live @state
json.roster @roster
json.qna @qna
json.qna_queue @qna_queue
