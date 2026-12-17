// Deterministic simulation primitives: seeded PRNG, virtual clock, impaired link.
// Clean-room reference model for testing only — not production transport code.

/** mulberry32: small, fast, seedable PRNG. Same seed => same stream, everywhere. */
export function mulberry32(seed) {
  let a = seed >>> 0;
  return function next() {
    a |= 0; a = (a + 0x6d2b79f5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/**
 * Virtual clock backed by a binary heap keyed by (time, insertion order).
 * All simulation time is virtual: a 30 s outage replays in microseconds of
 * wall time and always in the same order for a given seed.
 */
export class VirtualClock {
  constructor() {
    this.now = 0;
    this._heap = [];
    this._seq = 0;
    this._cancelled = new Set();
    this.eventsProcessed = 0;
  }
  schedule(delayMs, fn) {
    if (!(delayMs >= 0)) throw new Error(`negative delay: ${delayMs}`);
    const id = ++this._seq;
    const ev = { id, time: this.now + delayMs, fn };
    const h = this._heap;
    h.push(ev);
    let i = h.length - 1;
    while (i > 0) {
      const p = (i - 1) >> 1;
      if (h[p].time < h[i].time || (h[p].time === h[i].time && h[p].id < h[i].id)) break;
      [h[p], h[i]] = [h[i], h[p]]; i = p;
    }
    return id;
  }
  cancel(id) { if (id != null) this._cancelled.add(id); }
  get pending() { return this._heap.length; }
  _pop() {
    const h = this._heap;
    const top = h[0];
    const last = h.pop();
    if (h.length) {
      h[0] = last;
      let i = 0;
      for (;;) {
        const l = 2 * i + 1, r = l + 1;
        let m = i;
        if (l < h.length && (h[l].time < h[m].time || (h[l].time === h[m].time && h[l].id < h[m].id))) m = l;
        if (r < h.length && (h[r].time < h[m].time || (h[r].time === h[m].time && h[r].id < h[m].id))) m = r;
        if (m === i) break;
        [h[m], h[i]] = [h[i], h[m]]; i = m;
      }
    }
    return top;
  }
  /** Advance virtual time by ms, firing every event due in that window. */
  advanceBy(ms) {
    const target = this.now + ms;
    while (this._heap.length && this._heap[0].time <= target) {
      const ev = this._pop();
      if (this._cancelled.delete(ev.id)) continue;
      this.now = ev.time;
      this.eventsProcessed++;
      ev.fn();
    }
    this.now = target;
  }
  /**
   * Advance in steps until predicate() is true or the virtual budget is spent.
   * Returns true if the predicate was met. Step granularity only affects how
   * often the predicate is checked, never event order.
   */
  runUntil(predicate, { budgetMs = 600_000, stepMs = 50 } = {}) {
    let spent = 0;
    while (!predicate()) {
      if (spent >= budgetMs) return false;
      const step = Math.min(stepMs, budgetMs - spent);
      this.advanceBy(step);
      spent += step;
      if (this._heap.length === 0 && !predicate()) return false;
    }
    return true;
  }
}

/**
 * One direction of an impaired network path.
 * Impairments, all driven by the seeded RNG:
 *  - loss:       probability a packet is dropped
 *  - baseDelayMs + uniform jitterMs: variable delay => reordering emerges
 *                naturally when jitter exceeds inter-packet spacing
 *  - duplicate:  probability an extra copy is delivered
 *  - down:       hard outage; packets sent while down, or still in flight
 *                when the link drops, are lost (checked again at delivery)
 */
export class ImpairedLink {
  constructor({ clock, rng, loss = 0, baseDelayMs = 10, jitterMs = 0, duplicate = 0, down = false }) {
    if (!clock || !rng) throw new Error('ImpairedLink needs { clock, rng }');
    for (const [k, v] of [['loss', loss], ['duplicate', duplicate]]) {
      if (v < 0 || v > 1) throw new Error(`${k} must be in [0,1], got ${v}`);
    }
    this.clock = clock; this.rng = rng;
    this.loss = loss; this.baseDelayMs = baseDelayMs;
    this.jitterMs = jitterMs; this.duplicate = duplicate;
    this.down = down;
    this.stats = {
      sent: 0, droppedLoss: 0, droppedDown: 0,
      delivered: 0, duplicated: 0, delaySumMs: 0, maxDelayMs: 0,
    };
  }
  setDown(down) { this.down = down; }
  setProfile({ loss, baseDelayMs, jitterMs, duplicate } = {}) {
    if (loss !== undefined) this.loss = loss;
    if (baseDelayMs !== undefined) this.baseDelayMs = baseDelayMs;
    if (jitterMs !== undefined) this.jitterMs = jitterMs;
    if (duplicate !== undefined) this.duplicate = duplicate;
  }
  send(packet, deliver) {
    this.stats.sent++;
    if (this.down) { this.stats.droppedDown++; return; }
    if (this.rng() < this.loss) { this.stats.droppedLoss++; return; }
    const copies = this.rng() < this.duplicate ? 2 : 1;
    if (copies === 2) this.stats.duplicated++;
    for (let i = 0; i < copies; i++) {
      const delay = this.baseDelayMs + this.rng() * this.jitterMs + (i ? 1 + this.rng() * 5 : 0);
      const snapshot = structuredClone(packet);
      this.clock.schedule(delay, () => {
        if (this.down) { this.stats.droppedDown++; return; }
        this.stats.delivered++;
        this.stats.delaySumMs += delay;
        if (delay > this.stats.maxDelayMs) this.stats.maxDelayMs = delay;
        deliver(snapshot);
      });
    }
  }
  get meanDelayMs() {
    return this.stats.delivered ? this.stats.delaySumMs / this.stats.delivered : 0;
  }
}

export function percentile(sortedAsc, p) {
  if (!sortedAsc.length) return 0;
  const idx = Math.min(sortedAsc.length - 1, Math.ceil((p / 100) * sortedAsc.length) - 1);
  return sortedAsc[Math.max(0, idx)];
}

export function summarizeLatencies(samplesMs) {
  const s = [...samplesMs].sort((a, b) => a - b);
  const sum = s.reduce((a, b) => a + b, 0);
  return {
    count: s.length,
    meanMs: s.length ? +(sum / s.length).toFixed(3) : 0,
    p50Ms: +percentile(s, 50).toFixed(3),
    p95Ms: +percentile(s, 95).toFixed(3),
    p99Ms: +percentile(s, 99).toFixed(3),
    maxMs: s.length ? +s[s.length - 1].toFixed(3) : 0,
  };
}
