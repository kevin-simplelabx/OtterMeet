# Deploy-time settings read from ENV (WIP B1/B4). Plain Ruby on purpose: config/environments/production.rb
# loads it before the app (and Zeitwerk) exist, and specs can exercise it without booting production.
#
#   APP_HOST       canonical host, e.g. ottermeet.io or staging.ottermeet.io (mailer links, cable origin)
#   EXTRA_HOSTS    optional, comma separated, also accepted as Host/Origin (e.g. www.ottermeet.io)
module DeployEnv
  # name => why it is needed. Checked at boot in production (staging runs as production too).
  REQUIRED = {
    "APP_HOST" => "the public host name, e.g. ottermeet.io (allowed Host, cable origin, mailer links)",
    "REDIS_URL" => "Redis for Action Cable and live counters, e.g. redis://:password@ottermeet-api-redis:6379/1"
  }.freeze

  class MissingError < StandardError; end

  module_function

  # Raises one MissingError listing everything absent, so a deploy fails once with the full list.
  def check!(env = ENV, master_key_file: nil)
    missing = REQUIRED.reject { |name, _| present?(env, name) }.map { |name, why| "  #{name}: #{why}" }
    unless present?(env, "RAILS_MASTER_KEY") || present?(env, "SECRET_KEY_BASE") || (master_key_file && File.exist?(master_key_file))
      missing << "  RAILS_MASTER_KEY (or SECRET_KEY_BASE): decrypts config/credentials.yml.enc"
    end
    unless present?(env, "DATABASE_URL") || present?(env, "OTTERMEET_DATABASE_PASSWORD")
      missing << "  DATABASE_URL or OTTERMEET_DATABASE_PASSWORD: Postgres credentials"
    end
    return if missing.empty?

    raise MissingError, "Missing required environment variables:\n#{missing.join("\n")}\n" \
                        "Set them in config/deploy.yml (env) or .kamal/secrets before booting."
  end

  def present?(env, name) = !env[name].to_s.strip.empty?

  def app_host(env = ENV) = env.fetch("APP_HOST").strip.downcase

  # Every host this deployment answers to: canonical first.
  def hosts(env = ENV)
    extra = env.fetch("EXTRA_HOSTS", "").split(",").map { |h| h.strip.downcase }.reject(&:empty?)
    [ app_host(env), *extra ].uniq
  end

  # Exact origins an Action Cable handshake may come from (browsers send the scheme, always https here).
  def cable_origins(env = ENV) = hosts(env).map { |h| "https://#{h}" }
end
