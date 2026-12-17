// State-channel semantics (latest-wins snapshots vs reliable events) and
// signaling-plane semantics (room isolation, error paths, rejoin).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { LatestStateSync } from '../src/channel.mjs';
import { SignalingHub } from '../src/signaling.mjs';

test('state sync: stale snapshot never rolls state back', () => {
  const rx = new LatestStateSync({ send: () => {} });
  assert.equal(rx.apply({ version: 5, state: 'running' }), true);
  assert.equal(rx.apply({ version: 3, state: 'idle' }), false, 'stale must be ignored');
  assert.equal(rx.apply({ version: 5, state: 'running' }), false, 'duplicate must be ignored');
  assert.equal(rx.appliedState, 'running');
  assert.equal(rx.stats.staleIgnored, 2);
});

test('state sync: version gap applies full snapshot and is counted for resync metrics', () => {
  const rx = new LatestStateSync({ send: () => {} });
  rx.apply({ version: 1, state: 'a' });
  assert.equal(rx.apply({ version: 7, state: 'g' }), true);
  assert.equal(rx.appliedVersion, 7);
  assert.equal(rx.stats.gaps, 1);
});

test('state sync: 100 updates while offline coalesce to the newest one', () => {
  const wire = [];
  const tx = new LatestStateSync({ send: (snap) => wire.push(snap) });
  tx.setOnline(false);
  for (let v = 1; v <= 100; v++) tx.publish(v, `state-${v}`);
  assert.equal(wire.length, 0);
  assert.equal(tx.stats.coalesced, 99);
  tx.setOnline(true);
  assert.deepEqual(wire, [{ version: 100, state: 'state-100' }],
    'reconnect must send only the latest snapshot, not a 100-deep backlog');
});

test('signaling: offer/answer/ICE relay inside a room', () => {
  const hub = new SignalingHub();
  const inbox = { host: [], phone: [] };
  hub.join('room-1', 'host', (m) => inbox.host.push(m));
  hub.join('room-1', 'phone', (m) => inbox.phone.push(m));
  assert.equal(hub.relay('phone', 'host', 'offer', { sdp: '...' }).ok, true);
  assert.equal(hub.relay('host', 'phone', 'answer', { sdp: '...' }).ok, true);
  for (let i = 0; i < 5; i++) hub.relay('host', 'phone', 'ice', { candidate: i });
  assert.equal(inbox.host.length, 1);
  assert.equal(inbox.phone.length, 6);
  assert.deepEqual(hub.stats.byType, { offer: 1, answer: 1, ice: 5 });
});

test('signaling: cross-room relay is rejected and never delivered', () => {
  const hub = new SignalingHub();
  const leaked = [];
  hub.join('room-A', 'alice', () => {});
  hub.join('room-B', 'bob', (m) => leaked.push(m));
  const res = hub.relay('alice', 'bob', 'offer', { sdp: 'secret' });
  assert.deepEqual(res, { ok: false, error: 'cross-room' });
  assert.equal(leaked.length, 0, 'signaling must not leak across pairing sessions');
  assert.equal(hub.stats.rejectedCrossRoom, 1);
});

test('signaling: unknown peer and not-joined sender are rejected distinctly', () => {
  const hub = new SignalingHub();
  hub.join('room-1', 'host', () => {});
  assert.deepEqual(hub.relay('host', 'ghost', 'offer', {}),
    { ok: false, error: 'unknown-peer' });
  assert.deepEqual(hub.relay('stranger', 'host', 'offer', {}),
    { ok: false, error: 'sender-not-joined' });
  assert.equal(hub.stats.relayed, 0);
});

test('signaling: rejoin after disconnect is idempotent and room state is clean', () => {
  const hub = new SignalingHub();
  hub.join('room-1', 'phone', () => {});
  hub.join('room-1', 'host', () => {});
  hub.leave('phone');
  assert.deepEqual(hub.peersIn('room-1'), ['host']);
  assert.equal(hub.relay('host', 'phone', 'ice', {}).ok, false);
  hub.join('room-1', 'phone', () => {}); // reconnect, same identity
  assert.equal(hub.peerCount, 2);
  assert.equal(hub.relay('host', 'phone', 'ice', {}).ok, true);
  hub.leave('host'); hub.leave('phone');
  assert.equal(hub.roomCount, 0, 'empty rooms must be reaped');
});

test('signaling: broadcast reaches room peers except sender, not other rooms', () => {
  const hub = new SignalingHub();
  const got = [];
  hub.join('r1', 'a', () => got.push('a'));
  hub.join('r1', 'b', () => got.push('b'));
  hub.join('r1', 'c', () => got.push('c'));
  hub.join('r2', 'd', () => got.push('d'));
  const res = hub.broadcast('r1', 'a', 'presence', { online: true });
  assert.deepEqual(res, { ok: true, delivered: 2 });
  assert.deepEqual(got.sort(), ['b', 'c']);
});
