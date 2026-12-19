// Reference model of the companion channel semantics under test:
//  - ReliableEndpoint: sequenced, cumulative-ACK + SACK, retransmit with backoff,
//    in-order exactly-once delivery to the app, dedup, resume after outage.
//  - LatestStateSync: versioned full snapshots; stale versions ignored,
//    updates coalesce while offline (only the newest is sent on reconnect).
//  - FallbackManager: direct (hole-punched) -> relay -> degraded
//    signaling-only queue, with bounded attempt timeouts and retry.
// This is a clean-room behavioral model used to pin down acceptance
// criteria; production code must satisfy the same observable behavior.
import { ImpairedLink, mulberry32 } from './sim.mjs';

export class ReliableEndpoint {
  constructor({
    name, clock, link, rng,
    rtoMs = 250, rtoCapMs = 4000, window = 64,
    disconnectAfterMs = 1500,
    reconnectBaseMs = 250, reconnectCapMs = 4000,
    heartbeatMs = 0,
  }) {
    this.name = name; this.clock = clock; this.link = link; this.rng = rng;
    this.rtoMs = rtoMs; this.rtoCapMs = rtoCapMs; this.window = window;
    this.disconnectAfterMs = disconnectAfterMs;
    this.reconnectBaseMs = reconnectBaseMs; this.reconnectCapMs = reconnectCapMs;
    this.heartbeatMs = heartbeatMs;

    this.peer = null;
    this.onDeliver = null;      // (payload, seq) => void
    this.onStateChange = null;  // (state, atMs) => void
    this.state = 'connected';   // connected | disconnected | reconnecting
    this.closed = false;

    this._nextSeq = 1;
    this._queue = [];           // entries waiting for window space
    this._unacked = new Map();  // seq -> entry (in flight)
    this._expected = 1;         // next seq the receiver wants
    this._buffer = new Map();   // out-of-order arrivals held for ordering
    this.delivered = [];        // payloads in delivery order (test evidence)

    this._lastProgressAt = this.clock.now;
    this._reconnectAttempts = 0;
    this._reconnectTimer = null;
    this._heartbeatTimer = null;
    this._lastPongAt = clock.now;
    this._timers = new Set();

    this.stats = {
      submitted: 0, transmissions: 0, retransmissions: 0, acksSent: 0,
      duplicatesSuppressed: 0, outOfOrderArrivals: 0, sacked: 0,
      reconnectAttempts: 0, reconnects: 0, disconnects: 0,
      disconnectDetectedAtMs: null, reconnectedAtMs: null,
      backoffDelaysMs: [],
    };
    if (heartbeatMs > 0) this._armHeartbeat();
  }

  attach(peer) { this.peer = peer; }
  get pendingCount() { return this._queue.length + this._unacked.size; }
  get lastDeliveredSeq() { return this._expected - 1; }

  _later(delayMs, fn) {
    const id = this.clock.schedule(delayMs, () => { this._timers.delete(id); fn(); });
    this._timers.add(id);
    return id;
  }
  _cancel(id) { if (id != null) { this.clock.cancel(id); this._timers.delete(id); } }

  _setState(state) {
    if (this.state === state) return;
    this.state = state;
    this.onStateChange?.(state, this.clock.now);
  }

  /** Queue a payload for reliable, in-order, exactly-once delivery. */
  send(payload) {
    if (this.closed) throw new Error(`${this.name}: send after close`);
    const entry = { seq: this._nextSeq++, payload, attempts: 0, timer: null };
    this._queue.push(entry);
    this.stats.submitted++;
    this._pump();
    return entry.seq;
  }

  _inFlight() {
    let n = 0;
    for (const e of this._unacked.values()) if (!e.sacked) n++;
    return n;
  }
  _pump() {
    while (!this.closed && this._inFlight() < this.window && this._queue.length) {
      const entry = this._queue.shift();
      this._unacked.set(entry.seq, entry);
      this._transmit(entry);
    }
  }

  _transmit(entry) {
    entry.attempts++;
    this.stats.transmissions++;
    if (entry.attempts > 1) this.stats.retransmissions++;
    this.link.send(
      { kind: 'data', seq: entry.seq, payload: entry.payload },
      (pkt) => this.peer?.receive(pkt),
    );
    this._cancel(entry.timer);
    const backoff = Math.min(this.rtoMs * 1.5 ** (entry.attempts - 1), this.rtoCapMs);
    entry.timer = this._later(backoff, () => this._onTimeout(entry));
  }

  _onTimeout(entry) {
    if (this.closed || !this._unacked.has(entry.seq) || entry.sacked) return;
    // Disconnect detection is time-since-last-progress, NOT a timeout count:
    // with a 64-wide window, several independent losses fire timers in the
    // same tick and a count-based detector false-triggers, causing a
    // reconnect + full-retransmit storm on a merely lossy path.
    if (this.clock.now - this._lastProgressAt > this.disconnectAfterMs
        && this.state === 'connected') {
      this._enterDisconnected();
    }
    // Keep retransmitting even while disconnected: the first packet through
    // after the path heals doubles as the resume probe, and dedup on the
    // far side makes this safe.
    this._transmit(entry);
  }

  _enterDisconnected() {
    this.stats.disconnects++;
    this.stats.disconnectDetectedAtMs = this.clock.now;
    this._setState('disconnected');
    this._scheduleReconnect();
  }

  _scheduleReconnect() {
    if (this.closed || this._reconnectTimer != null) return;
    const exp = Math.min(
      this.reconnectBaseMs * 2 ** this._reconnectAttempts, this.reconnectCapMs);
    const delay = exp * (0.75 + this.rng() * 0.5); // ±25% jitter, seeded
    this.stats.backoffDelaysMs.push(Math.round(delay));
    this._reconnectTimer = this._later(delay, () => {
      this._reconnectTimer = null;
      this._attemptReconnect();
    });
  }

  _attemptReconnect() {
    if (this.closed || this.state === 'connected') return;
    this._setState('reconnecting');
    this._reconnectAttempts++;
    this.stats.reconnectAttempts++;
    this.link.send(
      { kind: 'hello', lastDelivered: this.lastDeliveredSeq },
      (pkt) => this.peer?.receive(pkt),
    );
    this._scheduleReconnect(); // next attempt if this hello is lost
  }

  _onResumed(peerLastDelivered) {
    // Prune everything the peer already has, resend the rest immediately.
    for (const [seq, entry] of [...this._unacked]) {
      if (seq <= peerLastDelivered) { this._cancel(entry.timer); this._unacked.delete(seq); }
    }
    this._queue = this._queue.filter((e) => e.seq > peerLastDelivered);
    const wasDown = this.state !== 'connected';
    this._lastProgressAt = this.clock.now;
    this._reconnectAttempts = 0;
    this._cancel(this._reconnectTimer); this._reconnectTimer = null;
    this._setState('connected');
    if (wasDown) {
      this.stats.reconnects++;
      this.stats.reconnectedAtMs = this.clock.now;
    }
    for (const entry of [...this._unacked.values()]) {
      entry.sacked = false; // peer reorder buffer may not survive a reconnect
      this._transmit(entry);
    }
    this._pump();
  }

  _armHeartbeat() {
    const tick = () => {
      if (this.closed) return;
      this.link.send({ kind: 'ping', at: this.clock.now },
        (pkt) => this.peer?.receive(pkt));
      if (this.clock.now - this._lastPongAt > this.heartbeatMs * 3
          && this.state === 'connected') {
        this._enterDisconnected();
      }
      this._heartbeatTimer = this._later(this.heartbeatMs, tick);
    };
    this._heartbeatTimer = this._later(this.heartbeatMs, tick);
  }

  receive(pkt) {
    if (this.closed) return;
    switch (pkt.kind) {
      case 'data': {
        if (pkt.seq < this._expected || this._buffer.has(pkt.seq)) {
          this.stats.duplicatesSuppressed++;
        } else if (pkt.seq > this._expected) {
          this.stats.outOfOrderArrivals++;
          this._buffer.set(pkt.seq, pkt.payload);
        } else {
          this._deliver(pkt.seq, pkt.payload);
          while (this._buffer.has(this._expected)) {
            const payload = this._buffer.get(this._expected);
            this._buffer.delete(this._expected);
            this._deliver(this._expected, payload);
          }
        }
        this.stats.acksSent++;
        this.link.send(
          { kind: 'ack', ack: this.lastDeliveredSeq, sack: [...this._buffer.keys()] },
          (p) => this.peer?.receive(p));
        break;
      }
      case 'ack': {
        // SACK: successors the peer already buffers must not be retransmitted
        // just because one earlier packet is missing (retransmit storm).
        for (const seq of pkt.sack ?? []) {
          const entry = this._unacked.get(seq);
          if (entry && !entry.sacked) {
            entry.sacked = true;
            this._cancel(entry.timer);
            this.stats.sacked++;
          }
        }
        let progressed = false;
        for (const [seq, entry] of [...this._unacked]) {
          if (seq <= pkt.ack) {
            this._cancel(entry.timer);
            this._unacked.delete(seq);
            progressed = true;
          }
        }
        if (progressed) {
          this._lastProgressAt = this.clock.now;
          if (this.state !== 'connected') this._onResumed(pkt.ack);
          else this._pump();
        } else {
          this._pump(); // SACK may have freed window space
        }
        break;
      }
      case 'hello': {
        // Peer is resuming: tell it exactly where we are so it can prune.
        this.link.send({ kind: 'hello-ack', lastDelivered: this.lastDeliveredSeq },
          (p) => this.peer?.receive(p));
        break;
      }
      case 'hello-ack': this._onResumed(pkt.lastDelivered); break;
      case 'ping':
        this.link.send({ kind: 'pong', at: pkt.at }, (p) => this.peer?.receive(p));
        break;
      case 'pong':
        this._lastPongAt = this.clock.now;
        this._lastProgressAt = this.clock.now;
        if (this.state !== 'connected') this._onResumed(this._nextSeq - 1 - this.pendingCount);
        break;
      default: throw new Error(`unknown packet kind: ${pkt.kind}`);
    }
  }

  _deliver(seq, payload) {
    this._expected = seq + 1;
    this.delivered.push(payload);
    this.onDeliver?.(payload, seq);
  }

  close() {
    this.closed = true;
    for (const id of [...this._timers]) this.clock.cancel(id);
    this._timers.clear();
  }
}

/** Build a connected endpoint pair over two independently impaired links. */
export function createChannelPair({
  clock, seed = 1,
  linkAB = {}, linkBA = {},
  endpoint = {},
} = {}) {
  const rngAB = mulberry32(seed);
  const rngBA = mulberry32(seed ^ 0x9e3779b9);
  const rngA = mulberry32(seed ^ 0x85ebca6b);
  const rngB = mulberry32(seed ^ 0xc2b2ae35);
  const ab = new ImpairedLink({ clock, rng: rngAB, ...linkAB });
  const ba = new ImpairedLink({ clock, rng: rngBA, ...linkBA });
  const a = new ReliableEndpoint({ name: 'A', clock, link: ab, rng: rngA, ...endpoint });
  const b = new ReliableEndpoint({ name: 'B', clock, link: ba, rng: rngB, ...endpoint });
  a.attach(b); b.attach(a);
  return { a, b, linkAB: ab, linkBA: ba };
}

/**
 * Versioned full-snapshot state sync (session status, presence, ...).
 * Unlike approval events, snapshots are latest-wins: while offline only the
 * newest pending snapshot is kept, and stale arrivals never roll state back.
 */
export class LatestStateSync {
  constructor({ send }) {
    this._send = send; // (snapshot) => void, transport-provided
    this.online = true;
    this._pending = null;
    this.appliedVersion = 0;
    this.appliedState = null;
    this.stats = { published: 0, sent: 0, coalesced: 0, applied: 0, staleIgnored: 0, gaps: 0 };
  }
  publish(version, state) {
    this.stats.published++;
    if (!this.online) {
      if (this._pending) this.stats.coalesced++;
      this._pending = { version, state };
      return;
    }
    this.stats.sent++;
    this._send({ version, state });
  }
  setOnline(online) {
    this.online = online;
    if (online && this._pending) {
      const snap = this._pending;
      this._pending = null;
      this.stats.sent++;
      this._send(snap);
    }
  }
  /** Receiver side. Returns true if the snapshot was applied. */
  apply({ version, state }) {
    if (version <= this.appliedVersion) { this.stats.staleIgnored++; return false; }
    if (version > this.appliedVersion + 1) this.stats.gaps++;
    this.appliedVersion = version;
    this.appliedState = state;
    this.stats.applied++;
    return true;
  }
}

/**
 * Transport fallback ladder for NAT traversal failure:
 *   direct (hole-punched) -> relay -> degraded (signaling-only queue)
 * Each rung has a bounded attempt timeout; when every rung fails the
 * manager reports `degraded` (callers queue + show status, never silently
 * drop) and keeps retrying the ladder on an interval until a rung works.
 * probe(candidate) returns { ok, delayMs } | { ok:false, delayMs } |
 * 'timeout' (no answer within candidate.timeoutMs).
 */
export class FallbackManager {
  constructor({
    clock, probe, onMode = null,
    candidates = [
      { name: 'direct', timeoutMs: 800 },
      { name: 'relay', timeoutMs: 1500 },
    ],
    retryMs = 5000,
  }) {
    this.clock = clock; this.probe = probe; this.onMode = onMode;
    this.candidates = candidates; this.retryMs = retryMs;
    this.mode = 'idle'; // idle | trying | direct | relay | degraded
    this.transitions = []; // { atMs, from, to, reason }
    this.attempts = [];    // { atMs, candidate, outcome, waitedMs }
    this._timer = null;
    this._stopped = false;
  }
  _setMode(to, reason) {
    const from = this.mode;
    if (from === to) return;
    this.mode = to;
    this.transitions.push({ atMs: this.clock.now, from, to, reason });
    this.onMode?.(to, reason, this.clock.now);
  }
  start() { this._stopped = false; this._tryRung(0); }
  stop() { this._stopped = true; this.clock.cancel(this._timer); }
  /** Path died mid-session: re-enter the ladder from the top. */
  pathLost(reason = 'path-lost') {
    if (this._stopped) return;
    this.clock.cancel(this._timer);
    this._setMode('trying', reason);
    this._tryRung(0);
  }
  _tryRung(i) {
    if (this._stopped) return;
    if (i >= this.candidates.length) {
      this._setMode('degraded', 'all-candidates-failed');
      this._timer = this.clock.schedule(this.retryMs, () => {
        this._setMode('trying', 'degraded-retry');
        this._tryRung(0);
      });
      return;
    }
    this._setMode('trying', `attempt-${this.candidates[i].name}`);
    const cand = this.candidates[i];
    const startedAt = this.clock.now;
    const outcome = this.probe(cand);
    if (outcome === 'timeout') {
      this._timer = this.clock.schedule(cand.timeoutMs, () => {
        this.attempts.push({ atMs: startedAt, candidate: cand.name, outcome: 'timeout', waitedMs: cand.timeoutMs });
        this._tryRung(i + 1);
      });
    } else {
      const wait = Math.min(outcome.delayMs ?? 0, cand.timeoutMs);
      this._timer = this.clock.schedule(wait, () => {
        const ok = outcome.ok && (outcome.delayMs ?? 0) <= cand.timeoutMs;
        this.attempts.push({
          atMs: startedAt, candidate: cand.name,
          outcome: ok ? 'ok' : 'failed', waitedMs: wait,
        });
        if (ok) this._setMode(cand.name, `${cand.name}-established`);
        else this._tryRung(i + 1);
      });
    }
  }
}
