// OtterMeet load test (WIP D6): one live room, up to 150 phones, every activity, run against staging.
//
//   k6 run -e BASE_URL=https://staging.ottermeet.io -e HOST_EMAIL=... -e HOST_PASSWORD=... loadtest/room.js
//
// Runbook, what to watch and the pass criteria: loadtest/README.md.
//
// How it works: ONE k6 VU plays the whole room. A host socket (cockpit: room + stage + host streams) and N phone
// sockets all live in this VU, so every latency is measured against the same clock. Phones are HTTP-joined with
// their own cookie (never the VU's cookie jar, which would give all of them the same identity).
//
//   setup      host logs in (or signs up), creates a live session, saves a timeline with all 7 activities, goes live
//   lobby      phones join over HTTP spread over JOIN_SPREAD_SEC, subscribe, idle SOAK_SEC, optional reconnect storm
//   activities the host walks every block with the clicker (goto_block / next_block); phones react to STATE / MINE
//              the way the real client does and answer inside ANSWER_WINDOW_MS
//   teardown   finish the session, delete it (KEEP_SESSION=1 keeps it)
import http from 'k6/http';
import { WebSocket } from 'k6/websockets';
import { Counter, Trend } from 'k6/metrics';

// ---------------------------------------------------------------- configuration

const env = (name, fallback) => (__ENV[name] !== undefined && __ENV[name] !== '' ? __ENV[name] : fallback);
const num = (name, fallback) => Number(env(name, fallback));

const BASE_URL = env('BASE_URL', 'http://localhost:3001').replace(/\/$/, '');
const WS_URL = BASE_URL.replace(/^http/, 'ws') + '/cable';
const ORIGIN = BASE_URL;
const HOST_EMAIL = env('HOST_EMAIL', '');
const HOST_PASSWORD = env('HOST_PASSWORD', '');
const SIGNUP = env('SIGNUP', '0') === '1';
const PARTICIPANTS = num('PARTICIPANTS', 150);
const JOIN_SPREAD_SEC = num('JOIN_SPREAD_SEC', 30); // a QR code on a big screen: most people join within half a minute
const ANSWER_WINDOW_MS = num('ANSWER_WINDOW_MS', 4000); // answers land at random times inside this window; 500 = stampede
const STEP_PAUSE_MS = num('STEP_PAUSE_MS', 1500); // the host reads the room before the next click
const SOAK_SEC = num('SOAK_SEC', 30);
const RECONNECT_STORM = env('RECONNECT_STORM', '1') === '1';
const EMOJI_PER_MIN = num('EMOJI_PER_MIN', 6); // per phone, all session long
const KEEP_SESSION = env('KEEP_SESSION', '0') === '1';
const PROFILE = env('PROFILE', PARTICIPANTS > 100 ? '150' : '100'); // picks the thresholds below

// ---------------------------------------------------------------- metrics and pass criteria

const broadcastLatency = new Trend('broadcast_latency_ms', true); // host click -> a phone holds the new STATE
const hostBroadcastLatency = new Trend('host_broadcast_latency_ms', true); // host click -> the cockpit holds it
const answerAck = new Trend('answer_ack_ms', true); // phone sends respond -> its own MINE (or ERROR) comes back
const tallyLag = new Trend('tally_lag_ms', true); // last answer sent -> the cockpit's TALLY counts every answer
const joinHttp = new Trend('join_http_ms', true);
const subscribeTime = new Trend('subscribe_ms', true); // socket opened -> confirm_subscription (the subscribe SQL)
const reconnectTime = new Trend('reconnect_ms', true); // reconnect storm: new socket -> subscribed
const probeHttp = new Trend('http_probe_ms', true); // GET /api/auth/me every 5 s: plain HTTP latency while the room is busy
const joinFailed = new Counter('join_failed');
const join429 = new Counter('join_rate_limited');
const wsRejected = new Counter('ws_rejected');
const wsDropped = new Counter('ws_unexpected_close'); // closed by the server or the network while we did not ask
const answersSent = new Counter('answers_sent');
const answersAcked = new Counter('answers_acked');
const answersUnacked = new Counter('answers_unacked'); // no MINE/ERROR within ACK_TIMEOUT_MS
const answersRefused = new Counter('answers_refused'); // the server said ERROR (not counted as a failure: games close, PINs miss)
const tallyMismatch = new Counter('tally_mismatch'); // the cockpit's tally never reached the number of acked answers
const missedBroadcasts = new Counter('missed_broadcasts'); // a phone never saw a host click's STATE

const BLOCK_TYPES = ['THIS_OR_THAT', 'WORD_CLOUD', 'SPEED_QUIZ', 'SPLIT_WORDS', 'IMPOSTER', 'QNA', 'FEEDBACK'];
const LATENCY_P95 = PROFILE === '100' ? 1000 : 1500;
const LATENCY_P99 = PROFILE === '100' ? 2000 : 3000;

export const options = {
  scenarios: { room: { executor: 'shared-iterations', vus: 1, iterations: 1, maxDuration: '40m' } },
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(90)', 'p(95)', 'p(99)', 'count'],
  setupTimeout: '2m',
  teardownTimeout: '1m',
  thresholds: {
    // The pass criteria (README: "Pass criteria"). Latency is measured at the client: add your RTT to the server.
    // answers_acked count>0 below: a run that crashed half way must not read as a pass
    broadcast_latency_ms: [`p(95)<${LATENCY_P95}`, `p(99)<${LATENCY_P99}`],
    answer_ack_ms: [`p(95)<${LATENCY_P95}`, `p(99)<${LATENCY_P99}`],
    tally_lag_ms: [`p(95)<${LATENCY_P95 + 1000}`],
    subscribe_ms: [`p(95)<${LATENCY_P95}`],
    reconnect_ms: [`p(95)<${LATENCY_P95 * 2}`],
    join_http_ms: ['p(95)<1500'],
    http_probe_ms: ['p(95)<800'],
    answers_acked: ['count>0'],
    join_failed: ['count==0'],
    ws_rejected: ['count==0'],
    ws_unexpected_close: ['count==0'],
    missed_broadcasts: ['count==0'],
    tally_mismatch: ['count==0'],
    answers_unacked: [`count<=${Math.ceil(PARTICIPANTS * 0.01)}`],
    // Per-activity views (they only show in the summary when a threshold names them, so these are report-only).
    ...Object.fromEntries(BLOCK_TYPES.flatMap((t) => [
      [`broadcast_latency_ms{block:${t}}`, ['max>=0']],
      [`answer_ack_ms{block:${t}}`, ['max>=0']],
    ])),
  },
};

// ---------------------------------------------------------------- tiny helpers

const now = () => Date.now();
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const rand = (n) => Math.floor(Math.random() * n);
const pick = (list) => list[rand(list.length)];
const stamp = (msg) => console.log(`[${new Date().toISOString()}] ${msg}`);

async function waitUntil(cond, timeoutMs, pollMs = 50) {
  const until = now() + timeoutMs;
  while (now() < until) {
    if (cond()) return true;
    await sleep(pollMs);
  }
  return cond();
}

// Every request carries an explicit empty jar so the VU's shared jar never adds someone else's cookie.
function api(method, path, body, cookie) {
  const headers = { 'Content-Type': 'application/json', Origin: ORIGIN };
  if (cookie) headers.Cookie = cookie;
  return http.request(method, BASE_URL + path, body === undefined ? null : JSON.stringify(body),
    { headers, jar: new http.CookieJar(), tags: { name: `${method} ${path.replace(/[0-9a-f-]{36}/g, ':id').replace(/\/join\/[A-Z0-9]+/, '/join/:code')}` } });
}

function cookieValue(res, name) {
  const found = res.cookies[name];
  return found && found.length ? `${name}=${found[0].value}` : null;
}

// ---------------------------------------------------------------- setup: host, session, timeline

function timeline() {
  return [
    { block_type: 'LOBBY', title: 'Lobby', duration_estimate_sec: 300, config: {} },
    { block_type: 'THIS_OR_THAT', title: 'Crowd debate', duration_estimate_sec: 300,
      config: { majority_rule: true, questions: [
        { prompt: 'Coffee or tea?', a: 'Coffee', b: 'Tea' },
        { prompt: 'Beach or mountains?', a: 'Beach', b: 'Mountains' },
      ] } },
    { block_type: 'WORD_CLOUD', title: 'One word', duration_estimate_sec: 300,
      config: { mode: 'cloud', prompt: 'One word for today?', options: [] } },
    { block_type: 'WORD_CLOUD', title: 'Quick poll', duration_estimate_sec: 300,
      config: { mode: 'poll', prompt: 'Lunch?', options: ['Noodles', 'Rice', 'Salad', 'Pizza'] } },
    { block_type: 'SPEED_QUIZ', title: 'Speed quiz', duration_estimate_sec: 300,
      config: { questions: [
        { prompt: 'Capital of Singapore?', options: ['Singapore', 'Jakarta', 'Hanoi', 'Manila'], correct: 0, seconds: 10 },
        { prompt: '2 + 2?', options: ['3', '4', '5', '22'], correct: 1, seconds: 10 },
      ] } },
    { block_type: 'SPLIT_WORDS', title: 'Find your tribe', duration_estimate_sec: 300, config: {} },
    { block_type: 'IMPOSTER', title: 'Imposter', duration_estimate_sec: 300, config: { pack: 'pack1', mode: 'blank', rounds: 1 } },
    { block_type: 'QNA', title: 'Town hall', duration_estimate_sec: 300, config: {} },
    { block_type: 'FEEDBACK', title: 'Survey', duration_estimate_sec: 300, config: {} },
  ];
}

export function setup() {
  if (!HOST_EMAIL || !HOST_PASSWORD) throw new Error('Set HOST_EMAIL and HOST_PASSWORD (and SIGNUP=1 to create the account).');
  let res;
  if (SIGNUP) {
    res = api('POST', '/api/auth/signup', { name: 'Load test host', email: HOST_EMAIL, password: HOST_PASSWORD });
    if (res.status !== 201 && res.status !== 422) throw new Error(`signup -> ${res.status} ${res.body}`);
  }
  res = api('POST', '/api/auth/login', { email: HOST_EMAIL, password: HOST_PASSWORD });
  if (res.status !== 200) throw new Error(`login -> ${res.status} ${res.body}`);
  const cookie = cookieValue(res, 'om_session');
  if (!cookie) throw new Error('login set no om_session cookie');

  res = api('POST', '/api/live_sessions', { title: `Load test ${new Date().toISOString()}` }, cookie);
  if (res.status !== 201) throw new Error(`create -> ${res.status} ${res.body}`);
  const created = res.json();
  const id = created.live_session ? created.live_session.id : created.id;
  const code = created.live_session ? created.live_session.room_code : created.room_code;

  res = api('PATCH', `/api/live_sessions/${id}`, { settings: { max_participants: PARTICIPANTS + 10, allow_emoji_shower: true, collect_game_feedback: true } }, cookie);
  if (res.status !== 200) throw new Error(`settings -> ${res.status} ${res.body}`);
  res = api('PUT', `/api/live_sessions/${id}/blocks`, { blocks: timeline() }, cookie);
  if (res.status !== 200) throw new Error(`blocks -> ${res.status} ${res.body}`);
  res = api('POST', `/api/live_sessions/${id}/go_live`, undefined, cookie);
  if (res.status !== 200) throw new Error(`go_live -> ${res.status} ${res.body}`);
  stamp(`SETUP room ${code} (${id}) is LIVE with ${timeline().length} blocks`);
  return { id, code, cookie };
}

export function teardown(data) {
  if (!data) return;
  api('POST', `/api/live_sessions/${data.id}/finish`, undefined, data.cookie);
  if (!KEEP_SESSION) api('DELETE', `/api/live_sessions/${data.id}`, undefined, data.cookie);
  stamp(`TEARDOWN room ${data.code} finished${KEEP_SESSION ? '' : ' and deleted'}`);
}

// ---------------------------------------------------------------- Action Cable client

// One Action Cable connection with one LiveSessionChannel subscription. `onEvent` gets every application message.
class Cable {
  constructor(name, cookie, params, onEvent) {
    this.name = name;
    this.identifier = JSON.stringify({ channel: 'LiveSessionChannel', ...params });
    this.onEvent = onEvent;
    this.subscribed = false;
    this.closing = false;
    this.closed = false;
    this.rejected = false;
    this.ws = null;
    this.cookie = cookie;
    this.url = WS_URL + (params.role === 'participant' ? `?room=${params.room_code}` : '');
  }

  open() {
    return new Promise((resolve) => {
      const opened = now();
      const ws = new WebSocket(this.url, null, { headers: { Cookie: this.cookie, Origin: ORIGIN }, jar: new http.CookieJar() });
      this.ws = ws;
      let settled = false;
      const done = (ok) => { if (!settled) { settled = true; resolve(ok); } };
      ws.onmessage = (e) => {
        let msg;
        try { msg = JSON.parse(e.data); } catch (_) { return; }
        if (msg.type === 'ping') return;
        if (msg.type === 'welcome') {
          ws.send(JSON.stringify({ command: 'subscribe', identifier: this.identifier }));
        } else if (msg.type === 'confirm_subscription') {
          this.subscribed = true;
          this.subscribeMs = now() - opened;
          done(true);
        } else if (msg.type === 'reject_subscription') {
          this.rejected = true;
          wsRejected.add(1);
          done(false);
        } else if (msg.type === 'disconnect') {
          if (msg.reason === 'unauthorized') { this.rejected = true; wsRejected.add(1); }
          done(false);
        } else if (msg.message) {
          this.onEvent(msg.message);
        }
      };
      ws.onclose = () => {
        this.closed = true;
        this.subscribed = false;
        if (!this.closing && !this.rejected) wsDropped.add(1);
        done(false);
      };
      ws.onerror = () => done(false);
    });
  }

  perform(action, data = {}) {
    if (!this.subscribed || this.closing || this.closed) return false;
    try {
      this.ws.send(JSON.stringify({ command: 'message', identifier: this.identifier, data: JSON.stringify({ action, ...data }) }));
    } catch (_) {
      return false; // the socket went away between the check and the send
    }
    return true;
  }

  close() {
    this.closing = true;
    try { this.ws.close(); } catch (_) { /* already gone */ }
  }
}

// ---------------------------------------------------------------- phones

const ACK_TIMEOUT_MS = 10000;
const seenRefusals = new Set(); // log each distinct server refusal once
const WORDS = ['river', 'otter', 'calm', 'ready', 'curious', 'sleepy', 'bold', 'fresh', 'lively', 'warm', 'bright', 'quick'];

class Phone {
  constructor(index, room, shared) {
    this.index = index;
    this.room = room;
    this.shared = shared; // { clickSeq, clickAt, phones }
    this.cookie = null;
    this.id = null;
    this.cable = null;
    this.state = null;
    this.mine = null;
    this.qna = [];
    this.seq = 0; // the last host click whose STATE this phone has seen
    this.acted = new Set(); // "<block id>:<step>" keys already handled
    this.inflight = []; // [{ t, expect: [events], block }]
    this.lastSentAt = 0;
    this.retries = {};
    this.reactionTimer = null;
  }

  async join() {
    const nickname = `lt${String(this.index).padStart(3, '0')}${rand(9999)}`;
    for (let attempt = 0; attempt < 5; attempt++) {
      const res = api('POST', `/api/join/${this.room}`, { nickname, avatar: pick(['🦦', '🦊', '🐻', '🐼', '🐨', '🐯', '🦁', '🐸']) });
      if (res.status === 429) { join429.add(1); await sleep(1000 * (attempt + 1)); continue; }
      joinHttp.add(res.timings.duration);
      if (res.status !== 201) { joinFailed.add(1); return false; }
      this.cookie = cookieValue(res, `om_pt_${this.room}`);
      this.id = res.json().participant.id;
      return !!this.cookie;
    }
    joinFailed.add(1);
    return false;
  }

  async connect({ storm = false } = {}) {
    this.cable = new Cable(`phone${this.index}`, this.cookie, { room_code: this.room, role: 'participant' }, (m) => this.onEvent(m));
    const ok = await this.cable.open();
    (storm ? reconnectTime : subscribeTime).add(this.cable.subscribeMs || 0);
    if (ok && EMOJI_PER_MIN > 0 && !storm) this.startReactions();
    return ok;
  }

  startReactions() {
    const everyMs = 60000 / EMOJI_PER_MIN;
    const tick = () => {
      if (this.cable && this.cable.subscribed && this.state && this.state.status === 'LIVE') {
        this.cable.perform('send_reaction', { emoji: pick(['🔥', '👏', '😂', '❤️', '🎉']) });
      }
      this.reactionTimer = setTimeout(tick, everyMs * (0.5 + Math.random()));
    };
    this.reactionTimer = setTimeout(tick, rand(everyMs));
  }

  stop() {
    if (this.reactionTimer) clearTimeout(this.reactionTimer);
    if (this.cable) this.cable.close();
  }

  onEvent(m) {
    switch (m.event) {
      case 'STATE':
        if (!this.state || m.rev >= this.state.rev) {
          this.state = m;
          if (this.shared.clickSeq > this.seq) {
            this.seq = this.shared.clickSeq;
            broadcastLatency.add(now() - this.shared.clickAt, { block: m.block ? m.block.block_type : 'NONE' });
          }
          this.consider();
        }
        break;
      case 'MINE':
        this.mine = m;
        this.ack('MINE');
        this.consider();
        break;
      case 'ERROR':
        this.ack('ERROR', m.message);
        break;
      case 'QNA_FEED':
        this.qna = m.questions || [];
        break;
      case 'QNA_ASKED':
      case 'QNA_UPVOTED':
        this.ack(m.event);
        break;
      case 'FEEDBACK_PROMPT':
        setTimeout(() => this.cable.perform('submit_feedback', { block_id: m.block_id, rating: pick(['UP', 'DOWN']) }), rand(3000));
        break;
      default:
    }
  }

  // The first in-flight action waiting for this event is answered by it.
  ack(event, message) {
    const i = this.inflight.findIndex((a) => a.expect.includes(event));
    if (i < 0) return;
    const [action] = this.inflight.splice(i, 1);
    const ms = now() - action.t;
    if (action.counts) {
      answerAck.add(ms, { block: action.block });
      if (event === 'ERROR') {
        answersRefused.add(1);
        if (!seenRefusals.has(message) && seenRefusals.size < 20) { seenRefusals.add(message); stamp(`REFUSED (${action.block}): ${message}`); }
      }
      else { answersAcked.add(1); this.shared.stepAcked += 1; this.shared.stepPeople.add(this.id); }
    }
  }

  send(action, data, { expect, counts = true, block }) {
    if (!this.cable.perform(action, data)) return;
    const entry = { t: now(), expect: [...expect, 'ERROR'], counts, block };
    this.inflight.push(entry);
    this.lastSentAt = entry.t;
    this.shared.lastSentAt = entry.t;
    if (counts) answersSent.add(1);
    setTimeout(() => {
      const i = this.inflight.indexOf(entry);
      if (i >= 0) { this.inflight.splice(i, 1); if (counts) answersUnacked.add(1); }
    }, ACK_TIMEOUT_MS);
  }

  // Decide whether this phone has something to do for the step on screen, the way the real page reacts to STATE and MINE.
  consider() {
    const s = this.state;
    if (!s || s.status !== 'LIVE' || !s.block || !this.cable || !this.cable.subscribed) return;
    const key = `${s.block.id}:${s.step}`;
    if (this.acted.has(key)) return;
    const a = s.activity || {};
    const type = s.block.block_type;
    const mineHere = this.mine && this.mine.block_id === s.block.id && this.mine.step === s.step ? this.mine : null;
    const later = (fn, windowMs = ANSWER_WINDOW_MS) => { this.acted.add(key); this.shared.pendingActors += 1; setTimeout(() => { try { fn(); } finally { this.shared.pendingActors -= 1; } }, rand(windowMs)); };
    const bid = s.block.id;

    switch (type) {
      case 'THIS_OR_THAT':
        if (!a.revealed) later(() => this.send('respond', { block_id: bid, choice: pick(['A', 'B']) }, { expect: ['MINE'], block: type }));
        break;
      case 'WORD_CLOUD':
        if (a.mode === 'poll') {
          later(() => this.send('respond', { block_id: bid, choice: rand(a.options.length) }, { expect: ['MINE'], block: type }));
        } else {
          later(() => {
            const words = 1 + rand(3);
            for (let w = 0; w < words; w++) setTimeout(() => this.send('respond', { block_id: bid, word: pick(WORDS) }, { expect: ['MINE'], block: type }), w * 400);
          });
        }
        break;
      case 'SPEED_QUIZ':
        if (a.phase === 'question') later(() => this.send('respond', { block_id: bid, choice: rand(4) }, { expect: ['MINE'], block: type }), Math.min(ANSWER_WINDOW_MS, (a.seconds || 10) * 1000 - 1000));
        break;
      case 'SPLIT_WORDS':
        if (a.phase === 'pairs' && mineHere && mineHere.personal && mineHere.personal.dealt) {
          later(() => this.tryPin(key, bid, type), Math.max(ANSWER_WINDOW_MS, 2000));
        }
        break;
      case 'IMPOSTER':
        if (a.phase === 'vote' && mineHere && mineHere.personal && mineHere.personal.seated) {
          const others = (mineHere.personal.players || []).filter((p) => p.id !== this.id);
          if (others.length) later(() => this.send('respond', { block_id: bid, suspect_id: pick(others).id }, { expect: ['MINE'], block: type }));
        } else if (a.phase === 'reveal' && mineHere && mineHere.personal && mineHere.personal.result
          && mineHere.personal.you_were_imposter && mineHere.personal.result.caught) {
          later(() => this.send('respond', { block_id: bid, guess: pick(WORDS) }, { expect: ['MINE'], block: type }), 1500);
        }
        break;
      case 'QNA':
        // About one phone in five asks (the channel allows 3 a minute); the rest upvote whatever the host approved.
        later(() => {
          if (this.index % 5 === 0) {
            this.send('ask_qna', { content: `Question from phone ${this.index}: how does this scale?`, anonymous: this.index % 2 === 0 }, { expect: ['QNA_ASKED'], counts: false, block: type });
          } else {
            const approved = this.qna.filter((q) => q.status === 'APPROVED');
            if (approved.length) this.send('upvote_qna', { question_id: pick(approved).id }, { expect: ['QNA_UPVOTED'], counts: false, block: type });
          }
        }, Math.max(ANSWER_WINDOW_MS, 3000));
        break;
      case 'FEEDBACK':
        later(() => this.send('respond', { block_id: bid, answers: { overall: 1 + rand(5), best: [pick(['The talks', 'The games', 'Q&A'])], improve: 'More otters' } }, { expect: ['MINE'], block: type }));
        break;
      default:
    }
  }

  // Split Words: type your other half's PIN. Partners are the phones that hold the same pair phrase in the same tribe;
  // their MINE may land a moment after ours, so look again for a few seconds before giving up.
  tryPin(key, bid, type) {
    const mine = this.mine && this.mine.block_id === bid ? this.mine.personal : null;
    const partner = mine && this.shared.phones.find((p) => p !== this && p.mine && p.mine.block_id === bid && p.mine.personal
      && p.mine.personal.dealt && p.mine.personal.tribe === mine.tribe && p.mine.personal.pair_phrase === mine.pair_phrase);
    if (partner) return this.send('respond', { block_id: bid, pin: partner.mine.personal.pin }, { expect: ['MINE'], block: type });
    this.retries[key] = (this.retries[key] || 0) + 1;
    if (this.retries[key] < 5) {
      this.shared.pendingActors += 1;
      setTimeout(() => { try { this.tryPin(key, bid, type); } finally { this.shared.pendingActors -= 1; } }, 1000);
    }
  }
}

// ---------------------------------------------------------------- the host

class Host {
  constructor(room, cookie, shared) {
    this.room = room;
    this.shared = shared;
    this.state = null;
    this.tally = null;
    this.queue = [];
    this.approved = new Set();
    this.cable = new Cable('host', cookie, { room_code: room, role: 'host' }, (m) => this.onEvent(m));
  }

  async connect() { return this.cable.open(); }

  onEvent(m) {
    if (m.event === 'STATE') {
      if (!this.state || m.rev >= this.state.rev) {
        this.state = m;
        if (this.shared.clickSeq > this.seq) {
          this.seq = this.shared.clickSeq;
          hostBroadcastLatency.add(now() - this.shared.clickAt, { block: m.block ? m.block.block_type : 'NONE' });
        }
      }
    } else if (m.event === 'TALLY') {
      this.tally = m;
      this.tallySeenAt = now();
    } else if (m.event === 'QNA_QUEUE') {
      this.queue = m.questions || [];
      this.moderate();
    }
  }

  // Approve every pending question, a couple per second, like a host working through the queue.
  moderate() {
    this.queue.filter((q) => !this.approved.has(q.id)).slice(0, 8).forEach((q, i) => {
      this.approved.add(q.id);
      setTimeout(() => this.cable.perform('moderate_qna', { question_id: q.id, decision: 'approve' }), 400 * (i + 1));
    });
  }

  async click(action, data = {}) {
    this.shared.clickSeq += 1;
    const seq = this.shared.clickSeq;
    this.shared.clickAt = now();
    this.shared.stepAcked = 0; // answers acknowledged since this click, to compare with the cockpit tally
    this.shared.stepPeople = new Set();
    this.cable.perform(action, data);
    const everyoneSaw = await waitUntil(() => this.shared.phones.every((p) => p.seq >= seq || !p.cable || !p.cable.subscribed), 15000);
    if (!everyoneSaw) missedBroadcasts.add(this.shared.phones.filter((p) => p.seq < seq && p.cable && p.cable.subscribed).length);
  }

  // Wait for the step's answers to be sent and acknowledged, then check the cockpit tally caught up with them.
  // `compare` is null for steps whose tally is not a plain answer count.
  async settle(compare) {
    await sleep(200);
    await waitUntil(() => this.shared.pendingActors === 0 && this.shared.phones.every((p) => p.inflight.every((a) => !a.counts)), ANSWER_WINDOW_MS + 15000);
    if (!compare) return;
    const expected = compare === 'people' ? this.shared.stepPeople.size : this.shared.stepAcked;
    if (expected === 0) return;
    const reached = await waitUntil(() => this.tallyTotal() === expected, 6000, 25);
    const block = this.state.block.block_type;
    if (reached) tallyLag.add(now() - this.shared.lastSentAt, { block });
    else { tallyMismatch.add(1); stamp(`TALLY MISMATCH ${block} step ${this.state.step}: cockpit shows ${this.tallyTotal()}, phones acked ${expected}`); }
  }

  tallyTotal() {
    const t = this.tally;
    if (!t || !this.state || !this.state.block || t.block_id !== this.state.block.id || t.step !== this.state.step) return -1;
    if (t.total_votes !== undefined) return t.total_votes; // THIS_OR_THAT
    if (t.answered !== undefined) return t.answered; // SPEED_QUIZ
    if (t.mode === 'poll') return t.total; // poll
    if (t.mode === 'cloud') return t.total; // cloud: people who sent at least one word
    return -1;
  }
}

// ---------------------------------------------------------------- the show

export default async function (data) {
  const shared = { clickSeq: 0, clickAt: 0, lastSentAt: 0, pendingActors: 0, stepAcked: 0, stepPeople: new Set(), phones: [] };
  const host = new Host(data.code, data.cookie, shared);
  host.seq = 0;
  if (!(await host.connect())) throw new Error('host could not subscribe (cookie / origin / room?)');
  stamp('HOST connected');

  // Plain HTTP probe while the room is busy: tells apart "the box is slow" from "the websocket path is slow".
  const probe = setInterval(() => { const r = api('GET', '/api/auth/me', undefined, data.cookie); probeHttp.add(r.timings.duration); }, 5000);

  const phones = Array.from({ length: PARTICIPANTS }, (_, i) => new Phone(i + 1, data.code, shared));

  // --- lobby: everyone scans the QR code
  stamp(`PHASE join: ${PARTICIPANTS} phones over ${JOIN_SPREAD_SEC}s`);
  await Promise.all(phones.map(async (p, i) => {
    await sleep((JOIN_SPREAD_SEC * 1000 * i) / PARTICIPANTS + rand(250));
    if (!(await p.join())) return;
    if (await p.connect()) shared.phones.push(p);
  }));
  stamp(`PHASE joined: ${shared.phones.length}/${PARTICIPANTS} subscribed`);
  await sleep(1500);

  if (SOAK_SEC > 0) { stamp(`PHASE soak ${SOAK_SEC}s (idle room, pings, emoji)`); await sleep(SOAK_SEC * 1000); }

  if (RECONNECT_STORM) {
    stamp('PHASE reconnect-storm: every phone drops and redials at once (what a deploy does)');
    shared.phones.forEach((p) => p.cable.close());
    await sleep(500);
    await Promise.all(shared.phones.map(async (p) => { p.acted.clear(); await p.connect({ storm: true }); }));
    stamp(`PHASE reconnect-storm done: ${shared.phones.filter((p) => p.cable.subscribed).length}/${shared.phones.length} subscribed`);
    await sleep(2000);
  }

  // --- the activities
  const blocks = [
    ['THIS_OR_THAT', 1], ['WORD_CLOUD', 2], ['WORD_CLOUD', 3], ['SPEED_QUIZ', 4],
    ['SPLIT_WORDS', 5], ['IMPOSTER', 6], ['QNA', 7], ['FEEDBACK', 8],
  ];
  for (const [type, index] of blocks) {
    stamp(`PHASE block ${index} ${type}`);
    await host.click('goto_block', { index });
    for (let step = 0; ; step++) {
      stamp(`  ${type} step ${step + 1}/${host.state.step_count}`);
      // Only compared where every acked answer must show up as one number on the cockpit tally.
      const acts = host.state.activity || {};
      let compare = null;
      if (type === 'THIS_OR_THAT' && !acts.revealed) compare = 'answers';
      if (type === 'SPEED_QUIZ' && acts.phase === 'question') compare = 'answers';
      if (type === 'WORD_CLOUD') compare = acts.mode === 'poll' ? 'answers' : 'people';
      await host.settle(compare);
      await sleep(STEP_PAUSE_MS);
      if (step + 1 >= host.state.step_count) break;
      await host.click('next_block');
    }
  }

  stamp('PHASE finish');
  await sleep(2000);
  shared.phones.forEach((p) => p.stop());
  host.cable.close();
  clearInterval(probe);
  await sleep(500);
  stamp(`DONE joined=${shared.phones.length}`);
}

// ---------------------------------------------------------------- report

export function handleSummary(data) {
  const m = data.metrics;
  const val = (name, stat) => (m[name] && m[name].values && m[name].values[stat] !== undefined ? m[name].values[stat] : null);
  const ms = (v) => (v === null ? '   n/a' : `${v.toFixed(0)}`.padStart(6));
  const row = (label, name) => `  ${label.padEnd(26)} p50 ${ms(val(name, 'med'))}  p95 ${ms(val(name, 'p(95)'))}  p99 ${ms(val(name, 'p(99)'))}  max ${ms(val(name, 'max'))}  (n=${val(name, 'count') ?? 0})`;
  const count = (name) => val(name, 'count') ?? 0;
  const lines = [
    '',
    `OtterMeet load test: ${PARTICIPANTS} phones, profile ${PROFILE}, ${BASE_URL}`,
    row('broadcast (click -> phone)', 'broadcast_latency_ms'),
    row('broadcast (click -> host)', 'host_broadcast_latency_ms'),
    row('answer ack', 'answer_ack_ms'),
    row('tally lag', 'tally_lag_ms'),
    row('subscribe', 'subscribe_ms'),
    row('reconnect storm', 'reconnect_ms'),
    row('join (HTTP)', 'join_http_ms'),
    row('HTTP probe', 'http_probe_ms'),
    ...BLOCK_TYPES.map((t) => {
      const sub = (n) => m[`${n}{block:${t}}`] && m[`${n}{block:${t}}`].values;
      const b = sub('broadcast_latency_ms'); const a = sub('answer_ack_ms');
      const f = (v) => (v === undefined ? '  n/a' : `${v.toFixed(0)}`.padStart(5));
      return `    ${t.padEnd(14)} broadcast p95 ${f(b && b['p(95)'])}   answer p95 ${f(a && a['p(95)'])}`;
    }),
    `  answers sent ${count('answers_sent')}  acked ${count('answers_acked')}  refused ${count('answers_refused')}  unacked ${count('answers_unacked')}`,
    `  join failed ${count('join_failed')}  rate-limited ${count('join_rate_limited')}  ws rejected ${count('ws_rejected')}  ws dropped ${count('ws_unexpected_close')}`,
    `  missed broadcasts ${count('missed_broadcasts')}  tally mismatches ${count('tally_mismatch')}`,
    '',
  ];
  const failed = Object.entries(m).flatMap(([name, metric]) => Object.entries(metric.thresholds || {})
    .filter(([, t]) => t.ok === false).map(([rule]) => `${name} ${rule}`));
  lines.push(failed.length ? `THRESHOLDS FAILED:\n  ${failed.join('\n  ')}` : 'ALL THRESHOLDS PASSED (client side; read the server graphs before calling it a pass)');
  lines.push('');
  const stamp0 = new Date().toISOString().replace(/[:.]/g, '-');
  return { stdout: lines.join('\n'), [`loadtest/results/summary-${PARTICIPANTS}-${stamp0}.json`]: JSON.stringify(data, null, 2) };
}
