// Loss / reorder / latency / duplication: the reliable channel must deliver
// every payload exactly once, in submission order, under seeded impairment.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { VirtualClock } from '../src/sim.mjs';
import { createChannelPair } from '../src/channel.mjs';

function runScenario({ seed = 42, count = 300, linkAB = {}, linkBA = {}, endpoint = {}, budgetMs = 300_000 }) {
  const clock = new VirtualClock();
  const { a, b, linkAB: ab, linkBA: ba } = createChannelPair({
    clock, seed, linkAB, linkBA, endpoint,
  });
  const sent = Array.from({ length: count }, (_, i) => `msg-${i}`);
  for (const m of sent) a.send(m);
  const done = clock.runUntil(() => b.delivered.length === count && a.pendingCount === 0,
    { budgetMs });
  const result = { clock, a, b, ab, ba, sent, done, virtualMs: clock.now };
  a.close(); b.close();
  return result;
}

function assertExactlyOnceInOrder(r) {
  assert.equal(r.done, true, `did not finish within budget (delivered ${r.b.delivered.length})`);
  assert.deepEqual(r.b.delivered, r.sent, 'delivery must be exactly-once and in order');
}

test('baseline: clean link, 1000 messages, zero retransmissions', () => {
  const r = runScenario({ count: 1000, linkAB: { baseDelayMs: 10 }, linkBA: { baseDelayMs: 10 } });
  assertExactlyOnceInOrder(r);
  assert.equal(r.a.stats.retransmissions, 0);
  assert.equal(r.b.stats.duplicatesSuppressed, 0);
  assert.equal(r.ab.stats.droppedLoss, 0);
});

test('loss 10% both directions: all delivered, retransmission engaged', () => {
  const r = runScenario({
    count: 500,
    linkAB: { loss: 0.10, baseDelayMs: 20, jitterMs: 10 },
    linkBA: { loss: 0.10, baseDelayMs: 20, jitterMs: 10 },
  });
  assertExactlyOnceInOrder(r);
  assert.ok(r.ab.stats.droppedLoss > 0, 'scenario must actually drop packets');
  assert.ok(r.a.stats.retransmissions > 0, 'loss must trigger retransmission');
});

test('loss 30% (severe): still exactly-once, bounded virtual time', () => {
  const r = runScenario({
    seed: 7, count: 300,
    linkAB: { loss: 0.30, baseDelayMs: 30, jitterMs: 20 },
    linkBA: { loss: 0.30, baseDelayMs: 30, jitterMs: 20 },
  });
  assertExactlyOnceInOrder(r);
  assert.ok(r.virtualMs < 120_000, `took ${r.virtualMs} virtual ms`);
});

test('reorder: 0-200ms jitter creates out-of-order arrivals, app sees order', () => {
  const r = runScenario({
    count: 400,
    linkAB: { baseDelayMs: 5, jitterMs: 200 },
    linkBA: { baseDelayMs: 5, jitterMs: 20 },
    endpoint: { rtoMs: 600 }, // RTO above max RTT: reorder alone must not retransmit-storm
  });
  assertExactlyOnceInOrder(r);
  assert.ok(r.b.stats.outOfOrderArrivals > 50,
    `expected heavy reordering, got ${r.b.stats.outOfOrderArrivals}`);
});

test('fixed high latency 400ms each way: no spurious retransmission when RTO > RTT', () => {
  const r = runScenario({
    count: 100,
    linkAB: { baseDelayMs: 400 }, linkBA: { baseDelayMs: 400 },
    endpoint: { rtoMs: 1000 },
  });
  assertExactlyOnceInOrder(r);
  assert.equal(r.a.stats.retransmissions, 0);
  assert.ok(r.virtualMs >= 800, 'delivery cannot beat the path latency');
});

test('latency spike above RTO: retransmits happen, duplicates suppressed', () => {
  const r = runScenario({
    seed: 99, count: 200,
    linkAB: { baseDelayMs: 50, jitterMs: 900 },
    linkBA: { baseDelayMs: 50, jitterMs: 900 },
    endpoint: { rtoMs: 250 },
  });
  assertExactlyOnceInOrder(r);
  assert.ok(r.a.stats.retransmissions > 0);
  assert.ok(r.b.stats.duplicatesSuppressed > 0,
    'late originals + retransmits must be deduped at the receiver');
});

test('duplication 20%: receiver suppresses every extra copy', () => {
  const r = runScenario({
    count: 300,
    linkAB: { baseDelayMs: 15, jitterMs: 10, duplicate: 0.20 },
    linkBA: { baseDelayMs: 15, jitterMs: 10 },
  });
  assertExactlyOnceInOrder(r);
  assert.ok(r.ab.stats.duplicated > 0, 'scenario must actually duplicate');
  assert.ok(r.b.stats.duplicatesSuppressed >= r.ab.stats.duplicated - r.b.stats.outOfOrderArrivals);
});

test('bidirectional traffic under loss: both directions exactly-once', () => {
  const clock = new VirtualClock();
  const { a, b } = createChannelPair({
    clock, seed: 1234,
    linkAB: { loss: 0.15, baseDelayMs: 25, jitterMs: 40 },
    linkBA: { loss: 0.15, baseDelayMs: 25, jitterMs: 40 },
  });
  const aSent = Array.from({ length: 250 }, (_, i) => `a-${i}`);
  const bSent = Array.from({ length: 250 }, (_, i) => `b-${i}`);
  aSent.forEach((m) => a.send(m));
  bSent.forEach((m) => b.send(m));
  const done = clock.runUntil(
    () => b.delivered.length === 250 && a.delivered.length === 250
      && a.pendingCount === 0 && b.pendingCount === 0,
    { budgetMs: 300_000 });
  assert.equal(done, true);
  assert.deepEqual(b.delivered, aSent);
  assert.deepEqual(a.delivered, bSent);
  a.close(); b.close();
});

test('determinism: same seed replays bit-for-bit', () => {
  const opts = {
    seed: 2026, count: 300,
    linkAB: { loss: 0.12, baseDelayMs: 20, jitterMs: 80, duplicate: 0.05 },
    linkBA: { loss: 0.12, baseDelayMs: 20, jitterMs: 80 },
  };
  const r1 = runScenario(opts);
  const r2 = runScenario(opts);
  assertExactlyOnceInOrder(r1);
  assert.equal(r1.virtualMs, r2.virtualMs);
  assert.equal(r1.a.stats.transmissions, r2.a.stats.transmissions);
  assert.equal(r1.ab.stats.droppedLoss, r2.ab.stats.droppedLoss);
  assert.equal(r1.b.stats.duplicatesSuppressed, r2.b.stats.duplicatesSuppressed);
});

test('property sweep: 20 seeds x random impairment mixes all deliver exactly-once', () => {
  // Deterministic pseudo-random scenario generation (fixed table via LCG).
  let s = 0x12345678;
  const rnd = () => (s = (Math.imul(s, 1103515245) + 12345) & 0x7fffffff) / 0x7fffffff;
  for (let i = 0; i < 20; i++) {
    const loss = +(rnd() * 0.35).toFixed(3);
    const jitter = Math.floor(rnd() * 300);
    const base = 5 + Math.floor(rnd() * 120);
    const dup = +(rnd() * 0.1).toFixed(3);
    const r = runScenario({
      seed: 1000 + i, count: 200,
      linkAB: { loss, baseDelayMs: base, jitterMs: jitter, duplicate: dup },
      linkBA: { loss, baseDelayMs: base, jitterMs: jitter },
      endpoint: { rtoMs: 300 },
    });
    assert.deepEqual(r.b.delivered, r.sent,
      `seed ${1000 + i} loss=${loss} base=${base} jitter=${jitter} dup=${dup}`);
  }
});

test('SACK: one missing packet must not retransmit its buffered successors', () => {
  // Without selective ACK, cumulative-ACK head-of-line blocking makes every
  // buffered successor time out and retransmit (measured 21k retransmits for
  // 20k messages in stress before SACK). With SACK, retransmissions stay
  // proportional to actual loss.
  const r = runScenario({
    seed: 314, count: 500,
    linkAB: { loss: 0.10, baseDelayMs: 25, jitterMs: 50 },
    linkBA: { loss: 0.10, baseDelayMs: 25, jitterMs: 50 },
  });
  assertExactlyOnceInOrder(r);
  assert.ok(r.a.stats.sacked > 0, 'SACK must engage under reorder/loss');
  assert.ok(r.a.stats.retransmissions < r.sent.length,
    `retransmissions ${r.a.stats.retransmissions} must stay below message count ${r.sent.length}`);
});
