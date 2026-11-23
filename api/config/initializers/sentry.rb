# Error tracking (WIP C6). Off unless SENTRY_DSN is set: with no DSN nothing is initialised, nothing is sent.
#   SENTRY_DSN                  project DSN (a secret in config/deploy.yml, see .kamal/secrets.example)
#   SENTRY_ENVIRONMENT          defaults to Rails.env (staging runs as "production", so set it to "staging")
#   SENTRY_RELEASE              optional, e.g. the git SHA Kamal deployed
#   SENTRY_TRACES_SAMPLE_RATE   0.0 to 1.0, default 0 (errors only, no performance traces)
#
# send_default_pii stays false: no cookies, no IPs, so the host session and attendee cookies never leave.
# sentry-rails also runs request params through config.filter_parameters (passwords, emails, tokens).
# Action Cable actions and anything sent to Rails.error (the ticker uses it) are captured as well.
if ENV["SENTRY_DSN"].present?
  Sentry.init do |config|
    config.dsn = ENV["SENTRY_DSN"]
    config.environment = ENV.fetch("SENTRY_ENVIRONMENT") { Rails.env }
    config.release = ENV["SENTRY_RELEASE"].presence
    config.traces_sample_rate = ENV.fetch("SENTRY_TRACES_SAMPLE_RATE", "0").to_f
    config.send_default_pii = false
    config.breadcrumbs_logger = [ :active_support_logger ]
  end
end
