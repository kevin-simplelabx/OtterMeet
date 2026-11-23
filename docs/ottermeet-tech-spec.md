# OtterMeet technical spec: Rails API and Next.js

Reconciled with the code on 22 Nov 2026 (WIP D3). Originally written 9 Nov 2026, before the build.

The spec has two parts:

- **Part A: as built.** Stack, hosting, routes, data model, realtime and security, as they exist in the repo today. If Part A and the code disagree, the code wins: fix this file.
- **Part B: not built yet.** Target design for everything the product spec describes that has no code yet (events, slides, reports, plans, and so on). Names there are proposals, not commitments, and will be adapted to the Part A conventions when built.

Day-to-day references: `.notes/` (decisions, runbooks, measurements; start with `.notes/README.md` and `.notes/architecture.md`), `README.md` (running locally, the live protocol), `HANDOVER.md` (state of the project), `.api-documents/` (API for the web client).

What each screen does: the prototype (`docs/prototype/OtterMeet.html`) and the product spec (`docs/slide-customisation-spec.md`).

---

# Part A: as built

## A1. The stack

| Part | Choice | Notes |
| --- | --- | --- |
| Every screen | **Next.js 15** (App Router, React 19, TypeScript, Tailwind 4) | Website, host portal, cockpit, stage and phone app in one Next.js app, split by route. Built as `output: "standalone"` and run as a container. |
| API | **Rails 8.1**, API mode, Ruby 3.4 | JSON over HTTPS, plus Action Cable. UUID primary keys. |
| Realtime | **Action Cable on Redis 7.4** | Redis also holds the live counters (`TallyCounter`), the channel throttles (`LiveStore.allow?`), room versions, the ticker lease and the Rack::Attack counters. Redis is a decision (WIP A5), not a leftover: there is no Solid Cable, Solid Queue or Solid Cache. |
| Database | **PostgreSQL 17** (staging accessory) | Local setup script installs 16; keep both working. |
| Background jobs | None yet | `app/jobs` is empty. The in-process `LiveTicker` does the periodic work. If jobs are needed (emails, reports), the plan is Solid Queue on Postgres, which needs your approval first. |
| Serialisation | **Jbuilder** views in `api/app/views` | Models have no `as_json` (WIP A2). One view per role where payloads differ. |
| Rate limiting | **rack-attack** for HTTP, a Lua sliding window for channel actions | `.notes/rate-limiting.md` |
| Error tracking | **Sentry** (`sentry-ruby`, `sentry-rails`, `@sentry/nextjs`) | Off unless a DSN is set. No PII. |
| Tests | **RSpec** (+ factory_bot, shoulda-matchers), **vitest** + Testing Library, **Playwright** | Counts change; see WIP for the latest run. |
| Load test | **k6** | `loadtest/`, `.notes/load-test.md` |
| Deploy | **Kamal 2** to one **AWS EC2** instance, Singapore (`ap-southeast-1`) | See A2. Only staging exists; there is no production yet. |
| Email | Not built | **SendGrid**, later (SPF/DKIM/DMARC on the Namecheap DNS, Action Mailer). Nothing installed. |
| File uploads | Not built | **Carrierwave** (project convention), with S3 configured later. Active Storage is not loaded. |
| Payments | Not built | Not in the alpha. |

## A2. Hosting and routing

One EC2 instance (staging: `t2.small`, 2 GB RAM + 2 GB swap) runs everything as Docker containers under Kamal:

```
                 <host>  (Namecheap A record -> Elastic IP)
                               |
          kamal-proxy :80/:443 (Let's Encrypt, HTTP->HTTPS)
            |                                   |
  /api/*, /cable (prefix kept)          everything else
            |                                   |
  ottermeet-api  Rails/Puma :3001        ottermeet-web  Next.js :3000
     |                 |
  postgres:17-alpine   redis:7.4-alpine   (Kamal accessories, no published ports)
```

- **One origin per environment**, routed by path. Staging is `staging.ottermeet.io`; production will be `ottermeet.io`. There is **no `api.` subdomain, no CORS and no CDN subdomain** yet. Cookies work because the browser sees one origin, and the WebSocket is a relative `/cable`.
- **`strip_path_prefix: false` in `api/config/deploy.yml` is load-bearing.** With the default, the login cookie could be scoped to `/api` and never reach `/cable`. Evidence: `.notes/deploy.md` section 2.
- Two Kamal apps, each run from its own directory (`api/`, `web/`). Kamal builds from the last commit, not the working tree.
- Rails refuses to boot in production without `APP_HOST`, `REDIS_URL`, `RAILS_MASTER_KEY` and a database URL (`DeployEnv.check!`). `config.hosts`, `allowed_request_origins`, the mailer host and `force_ssl`/`assume_ssl` derive from `APP_HOST`.
- Every API deploy drops all WebSockets once (clients reconnect and get the state again). Do not deploy during a live room.
- Staging runs as `RAILS_ENV=production`. Per-environment credentials are split when a real production exists.
- Environments: **local** (`next dev` on :3000 proxies `/api/*` and the `/cable` socket to Rails on :3001 through `rewrites`) and **staging**. Runbook: `.notes/deploy.md`.

## A3. Repository layout

```
api/            Rails 8.1 API (app, config, db, spec, script, Dockerfile, config/deploy.yml)
web/            Next.js 15 (src/app, src/components, src/ds design system, tests, e2e, config/deploy.yml)
loadtest/       k6 script, monitor.sh, runbook
scripts/        WSL setup for Windows developers
docs/           This spec, product overview, product spec, prototype
design-export/  Design system export
.notes/         Working notes: decisions, runbooks, measurements (WIP.md is the index of work)
.api-documents/ API docs and openapi.json for the web client
README.md, HANDOVER.md
```

There is no `apps/` folder and no `packages/live-protocol`: the protocol is documented in `README.md` and pinned by the channel specs.

## A4. Web routes

| Route | Who | Notes |
| --- | --- | --- |
| `/`, `/room`, `/events`, `/about`, `/contact`, `/help`, `/help/[slug]`, `/privacy`, `/terms` | Everyone | Marketing site. Privacy and Terms are drafts. |
| `/pricing` | Hidden | Behind `NEXT_PUBLIC_SHOW_PRICING` |
| `/join` | Attendees | Enter a room code |
| `/join/[code]` | Attendees | Phone app: nickname, table, reactions, activities. `/j/[code]` redirects here (the QR target). |
| `/start`, `/login` | Hosts | Sign up (`/signup` redirects to `/start`), log in |
| `/portal`, `/portal/sessions/[id]`, `/portal/account` | Hosts | Live sessions list, timeline builder, account. The URL says "sessions" because that is product wording; the model is `LiveSession`. |
| `/host/[id]` | Host | Cockpit (clicker, live results, Q&A queue, roster) |
| `/stage/[id]` | Projector | Stage canvas |
| `/up` | Kamal | Health check |

`/explore` is not built (`NEXT_PUBLIC_SHOW_EXPLORE` exists but has no page behind it yet). Feature flags, fonts, colours and SEO rules from the design (`sitemap.ts`, `robots.ts`, metadata, share image, icons) are implemented as described in the earlier spec and in `HANDOVER.md`; the visual rules are in the website design, not repeated here.

How the web client talks to Rails: `fetch` with same-origin cookies (`web/src/lib/api.ts`), `@rails/actioncable` via `web/src/lib/live.ts` (one consumer per screen), full `STATE` on every (re)connect, timers counted down on the device. Phones stay light: the activity screens are lazy chunks and the `/join/[code]` first load has a 120 kB gzip budget (`npm run size`, `.notes/web-bundle.md`).

## A5. Rails API

All under `/api`, JSON, with a JSON 404 catch-all (`ErrorsController`).

| Area | Endpoints |
| --- | --- |
| Host auth | `POST /auth/signup`, `POST /auth/login`, `POST /auth/logout`, `GET /auth/me` (200 `{ host: null }` when logged out), `PATCH /account` |
| Live sessions (host) | `GET/POST /live_sessions`, `GET/PATCH/DELETE /live_sessions/:id`, `PUT /live_sessions/:id/blocks`, `POST /live_sessions/:id/go_live`, `POST /live_sessions/:id/finish`, `GET /live_sessions/:id/live` (cockpit and stage snapshot), `GET /live_sessions/:id/blocks/:block_id/results`, `GET /live_sessions/question_bank`, `GET /live_sessions/word_packs` |
| Attendees | `GET /join/:code`, `POST /join/:code`, `GET /join/:code/me`, `PATCH /join/:code/me` |
| Health | `GET /up` (not reachable from outside: the public `/up` is Next.js) |

There is no `/api/sessions` route (WIP A3, no compatibility). Full request and response shapes: `.api-documents/`.

### Sign-in

- **Hosts:** Devise (`database_authenticatable` only) on Rails' encrypted cookie session, the HttpOnly `om_session` cookie (`Path=/`, no Domain, SameSite=Lax, Secure in production, 30 days sliding). Sign-up, login, logout and me are our own JSON endpoints (`.api-documents/auth.md`). `ApplicationCable::Connection` reads the host from Warden, which runs in front of `/cable`. A password change logs out other browsers; logout has no server-side revoke list.
- **Not built:** Google sign-in, email verification, password reset, team invites. They need email (SendGrid, later).
- **Attendees** have no account: `POST /join/:code` sets an HttpOnly `om_pt_<CODE>` cookie per room (7-day browser lifetime, tied to the live session: 2 hours after it ends it stops working). Phones connect to `/cable?room=<CODE>`. The token is never in a URL or response body, and is stored only as a digest.

### Data model (as built)

| Table | Purpose |
| --- | --- |
| `accounts` | Host: email, `encrypted_password` (bcrypt, Devise), name, `tier` |
| `live_sessions` | A live session: title, `room_code` (6 characters for new sessions, 4 for older ones), `status` (DRAFT, LIVE, COMPLETED), `active_block_index`, `ended_at`, `settings` (`jsonb`: max participants, emoji shower, game feedback, groups) |
| `timeline_blocks` | Ordered blocks of a live session: `block_type`, title, estimated duration, `config` (`jsonb`, per type) |
| `participants` | Attendee: nickname, avatar, table (`group`), score, connection state, token digest |
| `responses` | One row per participant, block and key; `value` (`jsonb`) |
| `qna_questions`, `qna_upvotes` | Town Hall Q&A |
| `game_feedbacks` | The 👍/👎 after each game |
| `squads`, `squad_memberships` | Split Words pairs and tribes, Imposter tables |

`jsonb` is used in exactly three places (`settings`, `config`, `value`), where the shape varies per activity. New columns should be real columns. Indexes lead with `live_session_id` where rooms are queried.

### Activities and the live channel

- `LiveSessionChannel` (one channel, host and attendee roles) only checks who is calling and rate limits; it delegates. Streams: `ottermeet:live_session:<CODE>` (room), `ottermeet:stage:<CODE>`, `ottermeet:host:<id>`, `ottermeet:participant:<id>`. Events and payloads: `README.md`, "Live protocol".
- Game logic is one `Activities::Base` subclass per activity (This or That, Word Cloud and polls, Speed Quiz, Split Words, Imposter, Q&A, Feedback, plus `Passive` for lobby, holding, break and blackout), found through an explicit `Activities::REGISTRY`. `LiveClicker` (next, back, go to), `LiveQna` and `LiveSeating` are services. How to add an activity: `.notes/activities.md`.
- `LiveTicker`: every Rails process starts a 100 ms timer, but only the holder of a Redis lease (`om:ticker:leader`) flushes. It sends tallies (at most about 3 a second per room), emoji bursts and the debounced roster. It starts under `rails server` only, and Puma cluster mode is not supported yet (`.notes/live-ticker.md`).
- Live tallies are Redis counters rebuilt from the database (`TallyCounter`); the database stays the durable record. Measured hot paths: `.notes/hot-paths.md`.

### Security and privacy (as built)

- Origin check on the cable (`allowed_request_origins`), `config.hosts`, forced SSL, filtered `pt` parameter, never log the `Cookie` header in kamal-proxy.
- Rate limits: login, signup and join per IP and email (rack-attack, Redis, fail open), a 10-minute ban for an IP that looks up 60 unknown room codes, and per-action limits in the channel.
- Attendees give a nickname only. Singapore company, PDPA applies, minimum age 18 for host accounts (Terms).
- Secrets: `RAILS_MASTER_KEY` and `.kamal/secrets` are never committed.

---

# Part B: not built yet

Everything below is target design from the product spec. None of it has code. When it is built, follow the Part A conventions (UUID keys, a `LiveSession` rather than a `Session`, real columns instead of `jsonb`, Carrierwave for uploads, RSpec first) and update Part A instead of leaving it here.

## B1. Website content still to replace before launch

- **Proof on Home:** the stats and quotes are labelled placeholders ("Sample · replace before launch"). Replace with real numbers and quotes, with permission, or remove.
- **Privacy and Terms:** drafts. They need the company name, date, DPO contact and a lawyer's review.
- **Contact form:** posts to `POST /api/contact_messages`, which does not exist yet. Rails should email the team and save the message (needs SendGrid).
- **Analytics:** a cookie-free tool (Plausible or Umami, not chosen) so no consent banner is needed under PDPA.

## B2. Sign-in extras

- Google through OmniAuth; email verification and password reset links (1 hour); team invites with a signed token; event guest RSVP confirmed by a 6-digit code.

## B3. File uploads

Slides from PDF, PowerPoint and Keynote, backgrounds, videos, logos, reaction packs, answer pictures and profile photos. Use **Carrierwave**; the storage backend (S3) is configured later. Needs a converter job (proposal: LibreOffice headless to PDF, then one image per page with libvips) and therefore a job runner. Variants (1920 px and 480 px) are pre-rendered so phones never load originals. Sanitise SVGs and check file types by content.

## B4. Data model targets

| Area | Tables (proposed) |
| --- | --- |
| Accounts and plans | `organisations` (plan, logo, accent, storage used, reserved room code), `memberships`, `invitations`, `host_levels`. Today `accounts` is a single host with a `tier`. |
| Events | `events`, `agenda_items`, `registration_questions`, `guests`, `organiser_pages`, `follows` |
| Slides | `slides` (the deck pages and activity slides). Today `timeline_blocks` plays this role for activities only. |
| Live runs | The spec separated a reusable session from each live run (`live_runs`). Today `live_sessions` is both, and one room code lives on it. Split only if repeat runs of the same session become a product need. |
| Live extras | `reaction_totals` (written every 5 seconds, never per tap), more `feedback` fields |
| After | `reports`, `passports`, `stamps`, `follow_up_emails`, `contact_messages` |

## B5. Plan limits

Keep every limit in one place (`app/models/plan.rb`), read by both Rails and the host app (`GET /api/plan`).

| | Free | Team | Business |
| --- | --- | --- | --- |
| Price (proposed) | $0 | $19 per host a month, billed yearly | $39 per host a month, billed yearly |
| Live sessions | 3 a month | No monthly limit | No monthly limit |
| Live at once | 1 | 4, or 2 per host if more | 10, or 5 per host if more |
| People per session | 50 | 200 | 1,000 |
| Games | 5 | 10 | All |
| Reports and attachments kept | 30 days | 12 months | 3 years |
| Storage | 100 MB | 2 GB per host, shared | 5 GB per host, shared |
| Deck upload | 10 MB | 50 MB | 100 MB |
| Background photo | 5 MB | 10 MB | 20 MB |
| Picture (answers, reactions, logo) | 2 MB | 5 MB | 10 MB |
| Background video | No | 15 MB | 40 MB |
| Other files | 5 MB | 10 MB | 25 MB |

The alpha runs everyone on one plan: everything included, up to 100 people per session (today the built cap is 150 per room, `settings.max_participants`). A live session ends itself after 4 hours, with a warning 15 minutes before and Keep Going to add an hour. At the storage limit, uploads stop with an upgrade prompt; nothing is deleted.

## B6. Endpoints not built

| Area | Endpoints (proposed) |
| --- | --- |
| Auth extras | `POST /passwords`, `PATCH /passwords/:token`, `GET /auth/google/callback`, `POST /email_verifications/:token` |
| Account | `GET/PATCH /organisation`, `GET/POST/DELETE /invitations`, `GET /plan` |
| Slides | `POST /live_sessions/:id/slides`, `PATCH /slides/:id`, reorder |
| Events | `GET/POST /events`, `PATCH /events/:id`, `POST /events/:id/post`, guests, imports, invites, check-ins |
| Public events | `GET /public/events`, `GET /public/events/:slug`, RSVPs and confirmation, organiser pages and follows |
| Reports | `GET /reports/:id`, `.pdf`, `attendees.csv`, share, follow-up |
| Website | `POST /contact_messages` |

Reports, CSVs, PDFs and contact exports should go through signed, short-lived URLs with `Cache-Control: private, no-store`.

## B7. Background jobs (once a job runner exists)

`RenderDeckJob`, `BuildReportJob` (when a live session ends), `SendInvitesJob`, `EventReminderJob`, `EventChangeJob`, `SendFollowUpJob`, `AutoEndLiveSessionJob` (15 minutes before and at the 4-hour limit), `PurgeExpiredJob` (retention by plan), `HostLevelJob`. Reaction flushing and tally broadcasts are **not** jobs: `LiveTicker` does them.

## B8. Emails

From `hello@ottermeet.io`, in the OtterMeet voice, through SendGrid. Account (verify, reset, invite, email changed), events (invite, RSVP with check-in QR, waitlist, reminder, change, follow-up), sessions (report ready, follow-up to attendees), website (contact message and a short reply).

## B9. Build order

1. Done: both apps, Kamal deploy files for staging, host sign-in (Devise), the 7 live activities, tests, load-test script.
2. Next: the staging run and load test (WIP B1, D6), production.
3. Then: end-of-event report with CSV, SendGrid email, contact form.
4. Later: slide editor and uploads, events, passport and host levels, paid plans.

## B10. Open questions

- Company name, DPO contact and the lawyer's review of Privacy and Terms.
- Monthly prices, if paid plans offer monthly billing.
- Production instance size (decided by the load test; `t3.small`, `t4g.small` or `t3.medium`).
- Real proof (numbers and quotes) for Home.
