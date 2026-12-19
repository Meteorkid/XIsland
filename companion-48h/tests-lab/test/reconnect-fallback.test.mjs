// Disconnect / reconnect / resume, and NAT hole-punch failure fallback:
// direct -> relay -> degraded signaling-only queue -> recovery.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { VirtualClock } from '../src/sim.mjs';
import { createChannelPair, FallbackManager } from '../src/channel.mjs';

test('mid-stream outage 5s: queued approval events survive, resume is exactly-once', () => {
  const clock = new VirtualClock();
  const { a, b, linkAB, linkBA } = createChannelPair({
    clock, seed: 555,
    linkAB: { baseDelayMs: 20, jitterMs: 10 },
    linkBA: { baseDelayMs: 20, jitterMs: 10 },
  });
  const states = [];
  a.onStateChange = (s, at) => states.push([s, at]);

  const first = Array.from({ length: 50 }, (_, i) => `pre-${i}`);
  first.forEach((m) => a.send(m));
  clock.advanceBy(500);
  assert.equal(b.delivered.length, 50);

  // Path dies. Events submitted during the outage must queue, not vanish.
  linkAB.setDown(true); linkBA.setDown(true);
  const during = Array.from({ length: 30 }, (_, i) => `approval-${i}`);
  during.forEach((m) => a.send(m));
  clock.advanceBy(5000);
  assert.equal(b.delivered.length, 50, 'nothing may be delivered while down');
  assert.equal(a.state === 'disconnected' || a.state === 'reconnecting', true,
    `sender must surface the outage, state=${a.state}`);
  assert.ok(a.stats.disconnectDetectedAtMs !== null);
  assert.ok(a.stats.disconnectDetectedAtMs - 500 < 3000,
    'disconnect must be detected promptly (bounded by RTO ladder)');
  assert.ok(a.stats.reconnectAttempts >= 2, 'must keep retrying with backoff');
  // Backoff grows (allowing ±25% jitter): last delay > first delay.
  const delays = a.stats.backoffDelaysMs;
  assert.ok(delays.length >= 2 && delays[delays.length - 1] > delays[0],
    `backoff must grow, got ${delays}`);

  linkAB.setDown(false); linkBA.setDown(false);
  const done = clock.runUntil(
    () => b.delivered.length === 80 && a.pendingCount === 0, { budgetMs: 60_000 });
  assert.equal(done, true);
  assert.deepEqual(b.delivered, [...first, ...during],
    'resume must deliver queued events once, in order, no replay of pre-outage events');
  assert.equal(a.state, 'connected');
  assert.ok(a.stats.reconnects >= 1);
  assert.ok(states.some(([s]) => s === 'disconnected'));
  assert.equal(states[states.length - 1][0], 'connected');
  a.close(); b.close();
});

test('flapping link: repeated 1s up / 1s down still converges exactly-once', () => {
  const clock = new VirtualClock();
  const { a, b, linkAB, linkBA } = createChannelPair({
    clock, seed: 777,
    linkAB: { loss: 0.05, baseDelayMs: 30, jitterMs: 30 },
    linkBA: { loss: 0.05, baseDelayMs: 30, jitterMs: 30 },
  });
  const sent = Array.from({ length: 200 }, (_, i) => `flap-${i}`);
  sent.forEach((m) => a.send(m));
  for (let cycle = 0; cycle < 8 && b.delivered.length < 200; cycle++) {
    clock.advanceBy(1000);
    linkAB.setDown(true); linkBA.setDown(true);
    clock.advanceBy(1000);
    linkAB.setDown(false); linkBA.setDown(false);
  }
  const done = clock.runUntil(
    () => b.delivered.length === 200 && a.pendingCount === 0, { budgetMs: 120_000 });
  assert.equal(done, true);
  assert.deepEqual(b.delivered, sent);
  a.close(); b.close();
});

test('idle disconnect detection via heartbeat (no traffic in flight)', () => {
  const clock = new VirtualClock();
  const { a, b, linkAB, linkBA } = createChannelPair({
    clock, seed: 31,
    linkAB: { baseDelayMs: 20 }, linkBA: { baseDelayMs: 20 },
    endpoint: { heartbeatMs: 1000 },
  });
  clock.advanceBy(3000);
  assert.equal(a.state, 'connected');
  linkAB.setDown(true); linkBA.setDown(true);
  clock.advanceBy(6000);
  assert.notEqual(a.state, 'connected', 'heartbeat must detect a silent outage');
  linkAB.setDown(false); linkBA.setDown(false);
  const back = clock.runUntil(() => a.state === 'connected', { budgetMs: 30_000 });
  assert.equal(back, true, 'must recover when the path heals');
  a.close(); b.close();
});

test('hole-punch failure: direct times out, relay carries traffic at higher latency', () => {
  const clock = new VirtualClock();
  const { a, b, linkAB, linkBA } = createChannelPair({
    clock, seed: 88,
    linkAB: { baseDelayMs: 25, jitterMs: 10 },
    linkBA: { baseDelayMs: 25, jitterMs: 10 },
  });
  const modes = [];
  const fm = new FallbackManager({
    clock,
    probe: (cand) => (cand.name === 'direct' ? 'timeout' : { ok: true, delayMs: 300 }),
    onMode: (mode) => {
      modes.push(mode);
      if (mode === 'relay') { // relay path: slower, slight loss
        linkAB.setProfile({ baseDelayMs: 140, jitterMs: 40, loss: 0.02 });
        linkBA.setProfile({ baseDelayMs: 140, jitterMs: 40, loss: 0.02 });
        linkAB.setDown(false); linkBA.setDown(false);
      }
    },
  });
  // Until a path exists the links are down; submissions queue in the channel.
  linkAB.setDown(true); linkBA.setDown(true);
  const sent = Array.from({ length: 100 }, (_, i) => `relay-${i}`);
  sent.forEach((m) => a.send(m));
  fm.start();
  const done = clock.runUntil(
    () => b.delivered.length === 100 && a.pendingCount === 0, { budgetMs: 120_000 });
  assert.equal(done, true);
  assert.deepEqual(b.delivered, sent);
  assert.equal(fm.mode, 'relay');
  assert.deepEqual(fm.attempts.map((x) => [x.candidate, x.outcome]),
    [['direct', 'timeout'], ['relay', 'ok']],
    'ladder order must be direct first, then relay');
  assert.equal(fm.attempts[0].waitedMs, 800, 'direct attempt must be time-bounded');
  assert.ok(modes.includes('trying') && modes[modes.length - 1] === 'relay');
  fm.stop(); a.close(); b.close();
});

test('direct and relay both fail: degraded queue, no silent loss, recovery flushes in order', () => {
  const clock = new VirtualClock();
  const { a, b, linkAB, linkBA } = createChannelPair({
    clock, seed: 4242,
    linkAB: { baseDelayMs: 30, jitterMs: 10 },
    linkBA: { baseDelayMs: 30, jitterMs: 10 },
  });
  linkAB.setDown(true); linkBA.setDown(true);
  let relayWorks = false;
  const fm = new FallbackManager({
    clock, retryMs: 4000,
    probe: (cand) => {
      if (cand.name === 'direct') return { ok: false, delayMs: 200 }; // symmetric NAT
      return relayWorks ? { ok: true, delayMs: 250 } : 'timeout';
    },
    onMode: (mode) => {
      const up = mode === 'direct' || mode === 'relay';
      linkAB.setDown(!up); linkBA.setDown(!up);
    },
  });
  const sent = Array.from({ length: 40 }, (_, i) => `queued-${i}`);
  sent.forEach((m) => a.send(m));
  fm.start();
  clock.advanceBy(3000); // direct fails fast, relay times out at 1500ms
  assert.equal(fm.mode, 'degraded', 'must surface degraded, not pretend to be connected');
  assert.equal(b.delivered.length, 0);
  assert.equal(a.pendingCount, 40, 'degraded mode queues; it never drops');

  relayWorks = true; // relay comes back; degraded retry must find it
  const done = clock.runUntil(
    () => b.delivered.length === 40 && a.pendingCount === 0, { budgetMs: 60_000 });
  assert.equal(done, true);
  assert.deepEqual(b.delivered, sent);
  assert.equal(fm.mode, 'relay');
  const seq = fm.transitions.map((t) => t.to);
  assert.ok(seq.indexOf('degraded') < seq.lastIndexOf('relay'),
    `expected degraded before relay recovery, got ${seq}`);
  fm.stop(); a.close(); b.close();
});

test('established direct path dies mid-session: re-ladder to relay without losing order', () => {
  const clock = new VirtualClock();
  const { a, b, linkAB, linkBA } = createChannelPair({
    clock, seed: 2027,
    linkAB: { baseDelayMs: 20, jitterMs: 10 },
    linkBA: { baseDelayMs: 20, jitterMs: 10 },
  });
  let directWorks = true;
  const fm = new FallbackManager({
    clock,
    probe: (cand) => (cand.name === 'direct'
      ? (directWorks ? { ok: true, delayMs: 150 } : 'timeout')
      : { ok: true, delayMs: 300 }),
    onMode: (mode) => {
      const up = mode === 'direct' || mode === 'relay';
      linkAB.setDown(!up); linkBA.setDown(!up);
      if (mode === 'relay') {
        linkAB.setProfile({ baseDelayMs: 130, jitterMs: 30 });
        linkBA.setProfile({ baseDelayMs: 130, jitterMs: 30 });
      }
    },
  });
  linkAB.setDown(true); linkBA.setDown(true);
  fm.start();
  clock.advanceBy(500);
  assert.equal(fm.mode, 'direct');

  const first = Array.from({ length: 60 }, (_, i) => `direct-${i}`);
  first.forEach((m) => a.send(m));
  clock.advanceBy(1000);
  assert.equal(b.delivered.length, 60);

  directWorks = false;
  fm.pathLost('ice-disconnected');
  const rest = Array.from({ length: 60 }, (_, i) => `after-${i}`);
  rest.forEach((m) => a.send(m));
  const done = clock.runUntil(
    () => b.delivered.length === 120 && a.pendingCount === 0, { budgetMs: 120_000 });
  assert.equal(done, true);
  assert.deepEqual(b.delivered, [...first, ...rest],
    'transport switch must preserve exactly-once in-order delivery');
  assert.equal(fm.mode, 'relay');
  fm.stop(); a.close(); b.close();
});
