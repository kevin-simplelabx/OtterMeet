# Idempotent: safe to run on every deploy and again on a populated database.
#
# Demo data (a host, one live room with every activity, 150 attendees and their answers) is loaded in development,
# test and any environment that sets SEED_DEMO=1 (staging runs as production). In production it also needs
# SEED_HOST_PASSWORD, so a known password never ships by accident.
#   Host login:    SEED_HOST_EMAIL (default host@ottermeet.test) / SEED_HOST_PASSWORD (default ottermeet-demo)
#   Room code:     RAFT
#   Attendees:     "seed-participant-001" .. "seed-participant-150" work as the om_pt_RAFT cookie
if !Rails.env.production? || ENV["SEED_DEMO"] == "1"
  require Rails.root.join("db/seeds/demo")
  DemoSeed.run
end
