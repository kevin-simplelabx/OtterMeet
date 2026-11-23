# OtterMeet

> Taking this to production? Start with [HANDOVER.md](HANDOVER.md).

Live audience engagement for workshops, town halls and offsites of 100+ people: one QR code, attendees play
from their phones, the host runs the room from a laptop while a clean stage screen runs on the projector.

| Folder | What | Stack |
| --- | --- | --- |
| `api/` | API, live channel, reaction batching | Rails 8.1 (API mode, Action Cable), PostgreSQL (16 locally, 17 on staging), Redis 7, Ruby 3.4 |
| `web/` | Landing page, host portal, cockpit, stage, attendee pages | Next.js 15, React 19, TypeScript, Tailwind 4, OtterMeet design system |
| `scripts/` | One-time WSL setup and a Ruby runner | bash |
| `loadtest/` | k6 load test for a 150-person room | k6 |
| `.notes/`, `.api-documents/` | Decisions, runbooks, measurements; API docs and OpenAPI for the web client | markdown |

## Running it (Windows + WSL2 Ubuntu 24.04)

One-time setup, from PowerShell in this folder:

```bash
wsl -d Ubuntu-24.04 -- bash scripts/setup-wsl-system.sh   # build tools, PostgreSQL, Redis (asks for your Ubuntu password)
wsl -d Ubuntu-24.04 -- bash scripts/setup-wsl-ruby.sh     # rbenv, Ruby 3.4.9, Rails 8
wsl -d Ubuntu-24.04 --cd api -- bash ../scripts/wsl-ruby.sh bash -c "bundle install && bin/rails db:prepare"
npm install --prefix web
```

Then two terminals:

```bash
wsl -d Ubuntu-24.04 --cd api -- bash ../scripts/wsl-ruby.sh bin/rails server -b 0.0.0.0 -p 3001
npm run dev --prefix web
```

Open http://localhost:3000. Next.js proxies `/api/*` and the `/cable` socket to Rails on :3001 (`API_ORIGIN`). On
staging and production there is one origin and Rails is reached by path (`/api/*`, `/cable`) through kamal-proxy, so
the socket is a relative `/cable` everywhere. Local test host: `host@ottermeet.test` / `otter-test-2026`.

## Deploy

Kamal 2 to one AWS EC2 instance (Singapore): Rails and Next.js as two Kamal apps behind kamal-proxy on one origin,
with Postgres and Redis as accessories. Only staging exists. Runbook: `.notes/deploy.md`; architecture as built:
`docs/ottermeet-tech-spec.md` (Part A) and `.notes/architecture.md`.

## Pages

| Who | Path |
| --- | --- |
| Everyone | `/` landing, `/join` enter a room code |
| Hosts | `/start` (sign up), `/login`, `/portal` sessions, `/portal/sessions/:id` timeline builder, `/portal/account` |
| Host laptop | `/host/:id` cockpit (clicker keys: Space/→/PageDown next, ←/PageUp back, B or . blackout) |
| Projector | `/stage/:id` stage canvas (F for full screen) |
| Attendees | `/join/:code` nickname, avatar, reactions; rejoins automatically after a lock or drop |

## Live protocol

Channel `LiveSessionChannel`, `{ room_code, role }`. Hosts are identified by their Devise login session (`om_session` cookie), attendees by
the HttpOnly `om_pt_<CODE>` cookie set when they joined (the phone connects to `/cable?room=<CODE>`; the token is never in a URL).

- Room stream `ottermeet:live_session:<CODE>`: `STATE` (current block, step within it, the activity on screen,
  blackout; versioned by `rev`), `QNA_FEED`, `FEEDBACK_PROMPT` (the 👍/👎 toast after each game).
- Stage stream `ottermeet:stage:<CODE>`: `EMOJI_BURST` (batched every 100 ms), `TALLY` (live results, at most
  ~3 a second), `CROWD`.
- Host stream `ottermeet:host:<id>`: `ROSTER` (with the stage's `CROWD`, at most every 300 ms per room however many
  people join or drop), `QNA_QUEUE`.
- Participant stream `ottermeet:participant:<id>` (one phone only): `MINE` (its own answers, score and, for
  Split Words / Imposter / Speed Quiz, its own word, PIN, role or result), `ERROR`.
- Every (re)connect gets the current `STATE`, so a phone or laptop that dropped off catches up.
- Attendee actions: `send_reaction` (6/s), `respond` (vote, word, poll pick, survey), `ask_qna` (3/min),
  `upvote_qna`, `submit_feedback`. Host actions: `goto_block`, `next_block`, `prev_block` (these walk through a
  block's steps first, e.g. vote → reveal → next question), `toggle_blackout`, `moderate_qna`, `rescue_stragglers` (S key).
- A stage window on the same laptop also gets the cockpit's block changes instantly through `BroadcastChannel`.

Game logic lives in `api/app/services/activities/`: one `Activities::Base` subclass per activity, looked up by
block type in `Activities::REGISTRY` (`api/app/services/activities.rb`; how to add one: `.notes/activities.md`).
The channel only checks who is calling and replies; the clicker is `LiveClicker`, Q&A is `LiveQna`, channel rate
limits are `ApplicationCable::RateLimiting`. Answers are one row per attendee, block and key in `responses`; Split Words
pairs and Imposter tables use `squads` / `squad_memberships`. Content: the 100 This or That dilemmas in
`api/config/content/this_or_that.yml`, and the 5 word packs (400 pairs plus trio words) in
`api/config/content/word_packs.yml`.

## Status against the spec

Built: accounts, live sessions (model `LiveSession`, API `/api/live_sessions`) with one room code, the timeline builder with per-block setup, the single-live-session
rule, the cockpit (clicker steps, live results, Q&A queue with A/R keys), the stage canvas, attendee join and
rejoin, the emoji shower, and all 7 activities:
- This or That (hidden results, spring reveal, Majority Rule +100), Word Cloud and polls (with a word filter),
  Town Hall Q&A (vetting, upvotes, spotlight; attendees ask in the Q&A and holding blocks, upvote in the Q&A block)
  and the private feedback survey.
- Speed Quiz: server-side timer, 1000→500 points for speed (banked at the reveal), top-5 leaderboard.
- Split Words & Tribes: half-words and personal PINs, pairs → quads → tribes of 8, trios for odd numbers,
  straggler rescue for latecomers.
- Imposter: tables from the Split Words tribes (or about 6), hold-to-reveal cards, blank or chameleon imposter,
  votes, and a 15-second Last Breath steal.
Plus the 👍/👎 toast after each game.

Tables & groups: hosts can set up numbered or named tables for a session (e.g. teams assigned before the day).
Attendees pick theirs when they join (`group` on `POST /api/join/:code`) and can change it later
(`PATCH /api/join/:code/me`). Imposter plays at these tables (groups under 3 people here join another table).
Latecomers are dealt in automatically: Split Words slots them into a pair, Imposter seats them at their own
table while cards are read (`LiveSeating`); every other game takes answers from the moment someone arrives.

Not built yet: the end-of-event summary report with CSV export, email (SendGrid, later), file uploads (Carrierwave,
S3 later), and the rest of Part B of the tech spec. Host login is Devise on the encrypted cookie session
(`.api-documents/auth.md`).

## Voice

Every line people read sounds like OtterMeet: warm, playful, a little otter (rafts, paws, floating, rivers).

- Attendee screens get the most personality: "Float on your back and enjoy the talk."
- Host controls stay clear first: buttons keep plain Title Case labels ("Reveal Results"), while their helper
  text, empty states and errors stay friendly.
- Errors say what to do next, kindly, with no blame and no exclamation marks. API errors are shown to people
  as-is, so write them in this voice too, including the validation messages in `api/config/locales/en.yml`.
- Don't promise what the app doesn't do.

## Design system

`web/src/ds/vendor/` holds the OtterMeet Design System artifact's files unchanged. `web/scripts/build-ds.mjs`
(run before `dev` and `build`) wraps `bundle.js` so it renders with the app's React on the server and in the
browser. The DS tokens back the Tailwind theme (`bg-surface`, `text-ink`, `rounded-lg`, `shadow-card`, ...).
To update, replace the files in `vendor/` with the artifact's latest.
