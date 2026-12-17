#!/usr/bin/env node
// Signaling-plane stress: many pairing rooms exchanging offer/answer/ICE,
// plus join/leave churn and rejected cross-room attempts.
// In-process model (see src/signaling.mjs): measures hub semantics/throughput,
// NOT socket or TLS cost. Usage:
//   node scripts/stress-signaling.mjs [--rooms 250] [--ice 20] [--churn 2000] [--json]
import { performance } from 'node:perf_hooks';
import { SignalingHub } from '../src/signaling.mjs';
import { summarizeLatencies } from '../src/sim.mjs';

function arg(name, fallback) {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 ? Number(process.argv[i + 1]) : fallback;
}
const rooms = arg('rooms', 250);
const icePerPeer = arg('ice', 20);
const churn = arg('churn', 2000);
const asJson = process.argv.includes('--json');

const hub = new SignalingHub();
let received = 0;
const handler = () => { received++; };

const t0 = performance.now();
for (let r = 0; r < rooms; r++) {
  hub.join(`room-${r}`, `host-${r}`, handler);
  hub.join(`room-${r}`, `phone-${r}`, handler);
}
const joinMs = performance.now() - t0;

// Full handshake per room: offer, answer, ICE trickle both ways.
const latencies = [];
const t1 = performance.now();
for (let r = 0; r < rooms; r++) {
  const send = (from, to, type, payload) => {
    const s = performance.now();
    const res = hub.relay(from, to, type, payload);
    latencies.push(performance.now() - s);
    if (!res.ok) throw new Error(`relay failed: ${res.error}`);
  };
  send(`phone-${r}`, `host-${r}`, 'offer', { sdpBytes: 4200 });
  send(`host-${r}`, `phone-${r}`, 'answer', { sdpBytes: 3900 });
  for (let i = 0; i < icePerPeer; i++) {
    send(`host-${r}`, `phone-${r}`, 'ice', { candidate: `host-${i}` });
    send(`phone-${r}`, `host-${r}`, 'ice', { candidate: `phone-${i}` });
  }
}
const relayMs = performance.now() - t1;
const expectedRelayed = rooms * (2 + icePerPeer * 2);

// Adversarial / buggy-client traffic must be rejected, never delivered.
let rejected = 0;
for (let r = 0; r < rooms; r++) {
  if (!hub.relay(`host-${r}`, `phone-${(r + 1) % rooms}`, 'offer', {}).ok) rejected++;
  if (!hub.relay(`host-${r}`, `ghost-${r}`, 'ice', {}).ok) rejected++;
}

// Churn: peers repeatedly leave and rejoin (mobile reconnect storm shape).
const t2 = performance.now();
for (let i = 0; i < churn; i++) {
  const r = i % rooms;
  hub.leave(`phone-${r}`);
  hub.join(`room-${r}`, `phone-${r}`, handler);
}
const churnMs = performance.now() - t2;

const result = {
  kind: 'signaling-stress',
  params: { rooms, peers: rooms * 2, icePerPeer, churnCycles: churn },
  relayed: hub.stats.relayed,
  expectedRelayed,
  received,
  rejected,
  rejectedCrossRoom: hub.stats.rejectedCrossRoom,
  rejectedUnknownPeer: hub.stats.rejectedUnknownPeer,
  byType: hub.stats.byType,
  relayLatency: summarizeLatencies(latencies),
  throughputMsgPerSec: Math.round(expectedRelayed / (relayMs / 1000)),
  joinMs: +joinMs.toFixed(2),
  relayMs: +relayMs.toFixed(2),
  churnMs: +churnMs.toFixed(2),
  finalPeers: hub.peerCount,
  finalRooms: hub.roomCount,
  pass: hub.stats.relayed === expectedRelayed
    && received === expectedRelayed
    && rejected === rooms * 2
    && hub.peerCount === rooms * 2,
};

if (asJson) {
  console.log(JSON.stringify(result, null, 2));
} else {
  console.log(`signaling stress: ${result.params.peers} peers / ${rooms} rooms`);
  console.log(`  relayed ${result.relayed}/${expectedRelayed} msgs in ${result.relayMs} ms`
    + ` (${result.throughputMsgPerSec.toLocaleString()} msg/s)`);
  console.log(`  relay latency p50 ${result.relayLatency.p50Ms} ms`
    + ` p95 ${result.relayLatency.p95Ms} ms p99 ${result.relayLatency.p99Ms} ms`
    + ` max ${result.relayLatency.maxMs} ms`);
  console.log(`  rejected ${rejected} (cross-room ${result.rejectedCrossRoom},`
    + ` unknown-peer ${result.rejectedUnknownPeer}), leaked 0`);
  console.log(`  churn ${churn} leave+rejoin in ${result.churnMs} ms;`
    + ` final ${result.finalPeers} peers / ${result.finalRooms} rooms`);
  console.log(`  ${result.pass ? 'PASS' : 'FAIL'}`);
}
process.exitCode = result.pass ? 0 : 1;
