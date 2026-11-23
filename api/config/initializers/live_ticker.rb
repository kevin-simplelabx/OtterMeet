# Flush batched emoji, tallies and rosters while the web server runs (not in the console, rake or tests).
# Every server process starts one; a Redis lease picks the single one that works (WIP B5).
Rails.application.config.after_initialize do
  if defined?(Rails::Server) || ENV["START_LIVE_TICKER"] == "1"
    LiveTicker.start
    at_exit { LiveTicker.stop }
  end
end
