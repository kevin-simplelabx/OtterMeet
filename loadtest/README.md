# Load test: one live room, 100 and 150 phones (WIP D6)

`room.js` is a [k6](https://k6.io) script that plays a whole event against staging: a host logs in, creates and starts a
live session, up to 150 phones join and subscribe over Action Cable, and the host walks all 7 activities while every phone
answers like the real client does. `monitor.sh` samples the EC2 box while it runs. Nothing else is installed.

## What the script does

| Phase | What happens | What it tells you |
| --- | --- | --- |
| setup | login (or `SIGNUP=1`), create a live session, `PATCH` max participants, `PUT` a 9-block timeline, `go_live` | the room exists and is LIVE |
| join | N phones `POST /api/join/:code` spread over `JOIN_SPREAD_SEC` (default 30 s), each opens `/cable?room=` with its own cookie and subscribes | join + subscribe cost (`join_http_ms`, `subscribe_ms`) |
| soak | idle room, Action Cable pings, ~6 emoji per phone per minute | idle memory and CPU, emoji aggregation |
| reconnect storm | every phone drops and redials at once (what a deploy does) | worst case for `subscribed` (about 10 queries each) |
| activities | host: `goto_block`, then `next_block` through every step. Phones react to `STATE` / `MINE`, answer at a random moment inside `ANSWER_WINDOW_MS` | broadcast and answer latency per activity |
| teardown | `finish`, then `DELETE` the session (`KEEP_SESSION=1` keeps it) | |

Activities, in order: This or That (2 questions, 4 steps), Word Cloud (cloud, up to 3 words each), Word Cloud (poll),
Speed Quiz (2 questions, 6 steps), Split Words (phones type their partner's PIN), Imposter (1 round, votes, Last Breath),
Town Hall Q&A (1 phone in 5 asks, the rest upvote, the host approves), Feedback survey (+ the game 👍/👎 toast).

One k6 VU plays the host and all phones, so every latency uses one clock. Phones use their own cookies (the VU's shared jar is
never used), so each one is a distinct attendee. The script never talks to Next.js: it loads only the Rails API and Cable.

What is measured, all at the client:

| Metric | Meaning |
| --- | --- |
| `broadcast_latency_ms` | host sends the click, a phone holds the new `STATE` (one sample per phone per click) |
| `host_broadcast_latency_ms` | same, measured at the host's own socket |
| `answer_ack_ms` | phone sends `respond`, its own `MINE` (or `ERROR`) comes back |
| `tally_lag_ms` | last answer sent, the cockpit's `TALLY` counts every acknowledged answer (This or That, poll, cloud, quiz). A tally that never gets there is `tally_mismatch` (a counter bug, not a slow box) |
| `subscribe_ms`, `reconnect_ms` | socket open to `confirm_subscription`, normal and during the storm |
| `join_http_ms`, `http_probe_ms` | join POST, and a `GET /api/auth/me` every 5 s (is plain HTTP slow too, or only the socket path?) |
| counters | `join_failed`, `ws_rejected`, `ws_unexpected_close`, `missed_broadcasts`, `answers_unacked`, `answers_refused`, `join_rate_limited` |

`answers_refused` (the server replied `ERROR`) is not a failure by itself: a game can close, a PIN can miss. Each distinct
message is logged once as `REFUSED (...)`; an unexpected one is worth a look.

## Before you run it

1. `brew install k6` (tested with k6 v2.4.0).
2. A host account on staging. The seed host `host@ottermeet.test` works (staging seeds it on first boot, `SEED_DEMO=1`); its password is in Keychain: `security find-generic-password -s ottermeet-staging-seed-host -w`; otherwise
   add `-e SIGNUP=1` once to create it (signup is limited to 3 per hour per email).
3. Smoke-check the realtime path first: `ruby api/script/cable_check.rb https://staging.ottermeet.io --email ... --room <CODE>`.
4. **Rate limits stay on, on purpose.** 150 joins from one IP is 150 requests a minute against the 600 limit, login is one request.
   You only need `RACK_ATTACK_DISABLED=1` on staging if you run several tests within a minute from the same IP.
5. **Where k6 runs matters.** From your laptop, latency includes your RTT to Singapore and your Wi-Fi. For clean numbers run k6
   on a second small EC2 instance in `ap-southeast-1` (same VPC is fine, but use the public hostname so the path is the real one).
   If you run from the laptop, note `ping staging.ottermeet.io` and read `http_probe_ms` p50 as the floor.
6. **CloudWatch:** enable *detailed monitoring* (1-minute) on the instance for the day (EC2 console, Monitoring, Manage detailed
   monitoring). Note `CPUCreditBalance` before the first run. Check the credit mode:
   `aws ec2 describe-instance-credit-specifications --instance-ids <id> --region ap-southeast-1` (a `t2` defaults to `standard`).
7. Nobody should deploy to staging during a run (it would drop every socket).

## Run it

Terminal 1, on the box (leave it running for the whole session of tests, Ctrl-C at the end):

```bash
ssh ubuntu@staging.ottermeet.io 'bash -s -- 5' < loadtest/monitor.sh
```

Terminal 2, from the repo root. Wait about 10 minutes between runs so the credit balance and memory settle, and note the balance.

```bash
mkdir -p loadtest/results
export BASE_URL=https://staging.ottermeet.io HOST_EMAIL=host@ottermeet.test HOST_PASSWORD="$(security find-generic-password -s ottermeet-staging-seed-host -w)"

# 0. smoke (2 min): proves the script and the staging path work
k6 run -e PARTICIPANTS=20 -e SOAK_SEC=5 loadtest/room.js 2>&1 | tee loadtest/results/run-20.log

# 1. the 100-person room (about 6 min)
k6 run -e PARTICIPANTS=100 loadtest/room.js 2>&1 | tee loadtest/results/run-100.log

# 2. the 150-person room (about 7 min)
k6 run -e PARTICIPANTS=150 loadtest/room.js 2>&1 | tee loadtest/results/run-150.log

# 3. stress: everyone answers inside half a second (the rate limit still allows 4 answers/s per phone)
k6 run -e PARTICIPANTS=150 -e ANSWER_WINDOW_MS=500 -e JOIN_SPREAD_SEC=10 loadtest/room.js 2>&1 | tee loadtest/results/run-150-stampede.log
```

`tee` keeps the console, whose `[PHASE ...]` lines carry UTC timestamps that line up with the monitor CSVs. k6 also writes
`loadtest/results/summary-<N>-<time>.json`. The exit code is non-zero when a threshold fails.

Knobs (`-e NAME=value`):

| Variable | Default | |
| --- | --- | --- |
| `BASE_URL` | `http://localhost:3001` | staging URL |
| `HOST_EMAIL`, `HOST_PASSWORD`, `SIGNUP` | | host account, `SIGNUP=1` creates it |
| `PARTICIPANTS` | 150 | phones |
| `JOIN_SPREAD_SEC` | 30 | how long the QR-code rush lasts (10 = a rush, 120 = a trickle) |
| `ANSWER_WINDOW_MS` | 4000 | answers land at random times inside it (500 = stampede) |
| `STEP_PAUSE_MS` | 1500 | host pause between clicks |
| `SOAK_SEC` | 30 | idle time in the lobby |
| `RECONNECT_STORM` | 1 | 0 skips the drop-and-redial |
| `EMOJI_PER_MIN` | 6 | reactions per phone per minute (0 = none) |
| `PROFILE` | 100 or 150 from `PARTICIPANTS` | which thresholds apply |
| `KEEP_SESSION` | 0 | 1 keeps the room instead of deleting it |

After the runs: `scp -r ubuntu@staging.ottermeet.io:ottermeet-monitor-* loadtest/results/`.
Also on the box after the last run: `docker inspect -f '{{.Name}} oom={{.State.OOMKilled}} restarts={{.RestartCount}}' $(docker ps -q)`,
`sudo dmesg | grep -i -E "oom|killed process"`, and `cd api && kamal app logs --since 30m | grep -c -i -E "error|could not obtain"`.

## What to watch

| What | Where | Healthy | Worry |
| --- | --- | --- | --- |
| **CPU** (user+system), **steal**, iowait | `host.csv` (5 s samples) | busy < 60-70 % | steal above a few % on a `t2` means credits ran out and AWS is capping you at the 20 % baseline |
| **Memory** | `host.csv` `mem_available_mb`, `containers.csv` | available > 200 MB; api < 540 MiB of 640, web < 330 of 384, db < 330 of 384 | api climbing run after run (leak), any container at its limit (OOM-killed and restarted) |
| **Swap** | `host.csv` `swap_used_mb`, `swap_in/out_pages_s` | in/out about 0 | in/out above 0 for more than a few seconds: the box is paging, every latency number is polluted |
| **Redis memory** | `redis.csv` `used_mb` (maxmemory 96 MB, `noeviction`) | < 40 MB | above 77 MB: writes start failing at 96 MB. `evicted_keys` must stay 0 (it will with `noeviction`), `rejected_connections` 0 |
| **p95 broadcast latency** | k6 summary, per activity | see criteria | one activity much worse than the others points at its `mine_all` / tally path |
| **Postgres queries/s** | `postgres.csv`: delta of `xact_total` / seconds. Each autocommit statement is a transaction, so this is a floor for statements/s (multi-statement transactions count once). `pg_stat_statements` is not enabled; enabling it needs a restart, so skip it unless a number looks wrong | record the peak and the average | `connections` near the pool (10) with `active_queries` above 3 means requests wait for a connection (grep the logs for `could not obtain a connection`) |
| **CPU credits** | CloudWatch `CPUCreditBalance`, `CPUCreditUsage` (1-min with detailed monitoring), `CPUSurplusCreditBalance` (unlimited mode only) | balance never near 0 during the run | a falling balance is a sizing signal even when latency passes (see below) |

### Reading the CPU credits

A `t2.small` earns 12 credits an hour (one credit is one vCPU-minute at 100 %), so its sustainable CPU is **20 % of one vCPU**.
The balance is capped at 288. Running at an average of `X` % busy costs `X × 0.6` credits an hour, so:

```
hours until the balance is empty = balance / (X × 0.6 − 12)
```

At 40 % average CPU a full balance (288) lasts 24 hours, a 3-hour event costs 36 credits net. At 80 % it lasts 7 hours. The
real risk is a **low balance on the day**: a box that has been busy for days starts the event close to empty and drops to
the 20 % baseline mid-session. Record `CPUCreditBalance` before each run, and use `CPUCreditUsage` per minute during the
activity phases for `X`.

## Pass criteria

Client side, thresholds baked into the script (`PROFILE` picks the column). A person pressing a button sees the result in
about a second as "instant"; two seconds feels broken in a quiz.

| Check | 100 people | 150 people |
| --- | --- | --- |
| `broadcast_latency_ms` p95 / p99 | < 1.0 s / < 2.0 s | < 1.5 s / < 3.0 s |
| `answer_ack_ms` p95 / p99 | < 1.0 s / < 2.0 s | < 1.5 s / < 3.0 s |
| `tally_lag_ms` p95 | < 2.0 s | < 2.5 s |
| `subscribe_ms` p95 | < 1.0 s | < 1.5 s |
| `reconnect_ms` p95 (storm) | < 2.0 s | < 3.0 s |
| `join_http_ms` p95, `http_probe_ms` p95 | < 1.5 s, < 0.8 s | < 1.5 s, < 0.8 s |
| `join_failed`, `ws_rejected`, `ws_unexpected_close`, `missed_broadcasts`, `tally_mismatch` | 0 | 0 |
| `answers_unacked` | at most 1 % | at most 1 % |

Server side, judged by hand from the CSVs (5-second samples over the activity phases):

| Check | 100 people | 150 people |
| --- | --- | --- |
| CPU busy, average / peak | < 60 % / < 90 % | < 70 % / < 90 % |
| CPU steal | < 2 % | < 5 % |
| Memory available (lowest sample) | > 300 MB | > 200 MB |
| Swap in/out | 0 sustained, swap used grows < 100 MB | same |
| Container memory | every container below 85 % of its limit, no OOM kill, no restart | same |
| Redis | `used_mb` < 77, `evicted_keys` 0, `rejected_connections` 0 | same |
| Postgres | no `could not obtain a connection`, `active_queries` rarely above 3 | same |
| CPU credits | balance never reaches 0 during the run | and a 3-hour event at the measured average CPU stays above 0 from a half-full balance (144 credits) |
| Logs | no 5xx, no restarts of any container | same |

**100 = comfortable**: every check passes, with margin. **150 = the ceiling**: every check passes, but the latency bars
are looser because that is the advertised maximum. A run that passes the client thresholds but fails any server check
is a fail: it means "works today, falls over with a bigger room or a second concurrent event".
Also run the stampede (step 3): it is expected to be worse than the normal run; it passes when nothing drops and
p95 stays under 3 s.

## What to send back

The three `run-*.log` files, `loadtest/results/ottermeet-monitor-*/`, the CloudWatch `CPUCreditBalance`/`CPUUtilization`
graphs (or the numbers), the balance before the first run, the credit mode, where k6 ran, and the `docker inspect` /
`dmesg` / log-count output above.

## Limits of this test

- **Next.js is not exercised.** Phones also fetch the `/join/<code>` page and its JS from the `web` container; 150 phones
  scanning at once is a burst on a 384 MB Node process that this script does not make. Cheap follow-up: a k6 `http.get` loop
  on `/join/CODE` and its `_next/static` files.
- One source IP, so the join rate limit is the only per-IP guard exercised.
- Phones answer through the script's rules, not human timing; tap spam is covered only by the stampede run.
- Not a soak: the room lasts about 6 minutes. For a leak, run 3 times in a row and compare the api container's memory at idle.
- Messages from the host's cockpit UI (Q&A queue, roster) are received but not rendered, so client-side rendering cost is not in the numbers.
