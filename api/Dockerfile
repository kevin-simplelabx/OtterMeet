# syntax=docker/dockerfile:1
# check=error=true

# Production image for the Rails API (Puma + Action Cable). Kamal builds and ships it from api/:
#   kamal deploy                  (config/deploy.yml, runbook in .notes/deploy.md)
# Local build only:  docker build -t ottermeet-api .

ARG RUBY_VERSION=3.4.9
FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

WORKDIR /rails

# Runtime packages: libpq for pg, jemalloc to keep Puma's memory flat on a 2 GB box.
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y libjemalloc2 libpq5 && \
    ln -s /usr/lib/$(uname -m)-linux-gnu/libjemalloc.so.2 /usr/local/lib/libjemalloc.so && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# PORT keeps `rails server` and config/puma.rb on the same port (kamal-proxy app_port).
ENV RAILS_ENV="production" \
    PORT="3001" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development:test" \
    LD_PRELOAD="/usr/local/lib/libjemalloc.so"

FROM base AS build

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential git libpq-dev libyaml-dev pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

COPY Gemfile Gemfile.lock ./
RUN bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    bundle exec bootsnap precompile -j 1 --gemfile

COPY . .

# bin/* are committed without the executable bit (WIP B4 note).
RUN chmod +x bin/* && \
    bundle exec bootsnap precompile -j 1 app/ lib/

FROM base

RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /bin/bash
USER 1000:1000

COPY --chown=rails:rails --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --chown=rails:rails --from=build /rails /rails

ENTRYPOINT ["/rails/bin/docker-entrypoint"]

EXPOSE 3001
# `rails server`, not bare `puma`: config/initializers/live_ticker.rb only starts the ticker under Rails::Server.
CMD ["./bin/rails", "server"]
