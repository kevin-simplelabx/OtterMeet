# syntax=docker/dockerfile:1
# check=error=true

# Production image for the Next.js site and live app (output: "standalone"). Kamal builds and ships it from web/:
#   kamal deploy                  (config/deploy.yml, runbook in .notes/deploy.md)
# Local build only:  docker build -t ottermeet-web .

ARG NODE_VERSION=22
FROM docker.io/library/node:$NODE_VERSION-slim AS base

WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1

FROM base AS deps

COPY package.json package-lock.json ./
RUN npm ci

FROM base AS build

COPY --from=deps /app/node_modules ./node_modules
COPY . .

# NEXT_PUBLIC_* are inlined here. NEXT_PUBLIC_CABLE_URL stays unset so the app uses a relative /cable and one
# image works on any host (WIP B1). .env* files are kept out by .dockerignore for the same reason.
# Optional: browser Sentry DSN, inlined at build (empty = browser reporting off). Pass with `builder.args` in config/deploy.yml.
ARG NEXT_PUBLIC_SENTRY_DSN=""
ARG NEXT_PUBLIC_SENTRY_ENVIRONMENT=""
RUN npm run build

FROM base

ENV NODE_ENV=production \
    PORT=3000 \
    HOSTNAME=0.0.0.0

COPY --from=build --chown=node:node /app/public ./public
COPY --from=build --chown=node:node /app/.next/standalone ./
COPY --from=build --chown=node:node /app/.next/static ./.next/static

USER node

EXPOSE 3000
CMD ["node", "server.js"]
