# OtterMeet handover

For the developer taking OtterMeet to production. Written 9 Nov 2026.

OtterMeet brings people back into the same room: a big screen, every guest playing along on their phone (no app, no
account), and the host running it all from one cockpit. Start with [docs/product-overview.md](docs/product-overview.md).

## What to read

| Document | What it's for |
| --- | --- |
| [README.md](README.md) | How to run it locally, the pages, and the live protocol as built |
| [docs/ottermeet-tech-spec.md](docs/ottermeet-tech-spec.md) | Part A: the architecture as built (stack, hosting, routes, data model). Part B: what is not built yet |
| [.notes/README.md](.notes/README.md) | Index of the working notes: decisions, runbooks, measurements (`WIP.md` lists every work item) |
| [.api-documents/](.api-documents/) | API docs and `openapi.json` for the web client |
| [docs/slide-customisation-spec.md](docs/slide-customisation-spec.md) | Product decisions and why, plus the build log |
| [docs/prototype/OtterMeet.html](docs/prototype/OtterMeet.html) | The clickable prototype: what every screen does. Open it in a browser |
| [web/.env.example](web/.env.example) | Settings the web app reads |

The design links in the specs (claude.ai artifacts) are private to the previous owner's account. Use the prototype file and
what's built as the design reference.

## Where things stand

### Built and working

- **The live product**, on Rails 8.1 + Next.js 15 (see README): host accounts, the sessions portal and timeline
  builder, the cockpit, the big screen (`/stage/:id`), and the phone app (`/join/:code`). There are 7 live
  activities: Lobby with emoji shower, This or That, Word Cloud and Polls, Speed Quiz, Split Words, Imposter, Q&A,
  and private feedback. Tables, groups and latecomer seating are built.
- **The marketing website**, matching the website design: Home, The room, Events, About, Contact, the Help Centre
  (`/help` and an SSG page per article), Privacy and Terms (drafts), Start Free (`/start`), Log In, Join, the 404 page,
  and Pricing behind `NEXT_PUBLIC_SHOW_PRICING`. It includes the share image (`web/public/og.png`), the favicon and
  app icons, `sitemap.ts`, `robots.ts` and page metadata. Code is in `web/src/app/` and `web/src/components/site/`.
  Every page was checked at 1440 px and 390 px.

Sign-up, log-in and Join were tested end to end against the local API on 9 Nov 2026.

### Decisions that shape the architecture

The tech spec (Part A) now describes what is built. These were decided on the way, with the reason in `.notes/WIP.md`:

| Area | Decision |
| --- | --- |
| Realtime, counters | **Redis** for Action Cable, live counters, throttles and the ticker lease (A5). No Solid Cable/Queue/Cache. The live ticker runs in every process; a Redis lease picks one flusher (B5, `.notes/live-ticker.md`). |
| Frontend | **Next.js stays** (C6), deployed with Kamal next to Rails. No Vercel. |
| Hosting | **Kamal on one AWS EC2 instance** in Singapore, domain on Namecheap. Only **staging** exists (`t2.small`); production size follows the load test (D6). |
| Origin | Rails and Next.js share **one origin** routed by path (`/api/*`, `/cable` to Rails). No `api.` subdomain, no CORS. |
| Naming | The model is **`LiveSession`**, with no `/sessions` route (A3). |
| Sign-in | **Devise** (`database_authenticatable`) on Rails' encrypted cookie session (`om_session`, 30 days, sliding). Same endpoints and JSON as before. See `.api-documents/auth.md`. |
| Uploads, email | Uploads will use **Carrierwave** (S3 configured later); email will use **SendGrid**, later. Nothing is installed for either. |
| Tests | RSpec, vitest and Playwright exist and are run locally. There is no CI. |
| Repo layout | `api/`, `web/` (not `apps/`). No shared `live-protocol` package. |

### Not built yet

From the website:

- `POST /api/contact_messages`: the Contact form already posts here. Until it exists, the form shows "write to hello@ottermeet.io".
- Password reset: "Forgot password?" opens an email to hello@ottermeet.io for now.
- Continue with Google.
- Email verification and the onboarding questions after sign-up (organisation, what they'll run, group size).
- Explore (`/explore`): designed, hidden at launch, needs a public-events API.

From Part B of the tech spec: the slide editor and uploads, events (pages, RSVPs, guest list, check-in), reports and
follow-up emails, the passport and host levels, emails, and later paid plans.

## Before launch

- **Proof on Home**: the stats and quotes are labelled placeholders ("Sample · replace before launch",
  `web/src/app/page.tsx`). Replace them with real ones, with permission, or remove the section.
- **Privacy and Terms** (`web/src/app/privacy`, `web/src/app/terms`): drafts. They need the company name, date, DPO
  contact and a lawyer's review.
- **Email provider**: SendGrid (decided, after the alpha launch). Authenticate the domain with SPF, DKIM and DMARC in
  the Namecheap DNS. Contact, password reset and verification depend on it.
- **Analytics**: a cookie-free tool, so no consent banner is needed under PDPA.
- **Hosting and domains**: one origin, `ottermeet.io` (staging: `staging.ottermeet.io`): A record to an Elastic IP,
  Let's Encrypt from kamal-proxy. No `api.` subdomain. Production has not been created; see `.notes/deploy.md`.
- **Production settings in Rails**: `APP_HOST`, `REDIS_URL`, `RAILS_MASTER_KEY` and a database URL are required (the
  app refuses to boot without them); `config.hosts`, allowed origins and the mailer host derive from `APP_HOST`.
- **Web settings**: see `web/.env.example`. Leave `NEXT_PUBLIC_CABLE_URL` unset in staging and production so the
  socket is a relative `/cable` (it is inlined at build time). Set it only locally.

## Secrets

Rails credentials were recreated on 2026-11-19 (the old key is retired). `api/config/credentials.yml.enc` is in git;
`api/config/master.key` is not and must never be. Set `RAILS_MASTER_KEY` yourself:

- Local: `api/config/master.key` (generated, gitignored).
- Staging/production: the `RAILS_MASTER_KEY` environment variable, passed through Kamal's `.kamal/secrets` (gitignored).
- Keep a copy of the key in a password manager. Lose it and the credentials must be recreated.

Never commit `.env` files.

## Running it locally

Follow the README. One thing to know on Windows: if `http://localhost:3001/up` doesn't answer from Windows while
Rails is running in WSL, localhost forwarding is off. Set `networkingMode=mirrored` in `%UserProfile%\.wslconfig`
and run `wsl --shutdown`. Or point `API_ORIGIN` (it also carries `/cable`) at the WSL address, which is what the
`web-wsl-ip` entry in `.claude/launch.json` does. Local test host: `host@ottermeet.test` / `otter-test-2026`
(local seed data only).

## Rules that apply to all of it

From the product overview: the prototype is the source of truth for what a screen does. Keep live traffic cheap (batch
and debounce, see `.notes/live-ticker.md` and `.notes/hot-paths.md`) and phones light. Write every word in the OtterMeet voice (British spelling, short sentences,
title-case buttons). Use Plus Jakarta Sans and Inter, and keep phones light: no slides, backgrounds or custom fonts
on phones.
