#!/usr/bin/env node
// State/approval channel stress: many concurrent reliable channels over
// independently impaired links (loss + jitter), each verifying exactly-once
// in-order delivery. Virtual time => impairment replay is deterministic;
// wall time measures simulator throughput. Usage:
//   node scripts/stress-state.mjs [--channels 50] [--messages 400]
//                                 [--loss 0.05] [--jitter 50] [--json]
import { performance } from 'node:perf_hooks';
import { VirtualClock, summarizeLatencies } from '../src/sim.mjs';
import { createChannelPair } from '../src/channel.mjs';

function arg(name, fallback) {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 ? Number(process.argv[i + 1]) : fallback;
}
const channels = arg('channels', 50);
const messages = arg('messages', 400);
const loss = arg('loss', 0.05);
const jitterMs = arg('jitter', 50);
const asJson = process.argv.includes('--json');

const clock = new VirtualClock();
const pairs = [];
const deliveryLatencies = []; // virtual ms, submission -> delivery
for (let c = 0; c < channels; c++) {
  const pair = createChannelPair({
    clock, seed: 10_000 + c,
    linkAB: { loss, baseDelayMs: 25, jitterMs },
    linkBA: { loss, baseDelayMs: 25, jitterMs },
  });
  pair.submittedAt = new Map();
  pair.b.onDeliver = (payload) => {
    deliveryLatencies.push(clock.now - pair.submittedAt.get(payload));
  };
  pairs.push(pair);
}

const t0 = performance.now();
for (const [c, pair] of pairs.entries()) {
  for (let i = 0; i < messages; i++) {
    const payload = `ch${c}-msg-${i}`;
    pair.submittedAt.set(payload, clock.now);
    pair.a.send(payload);
  }
}
const total = channels * messages;
const done = clock.runUntil(
  () => pairs.every((p) => p.b.delivered.length === messages && p.a.pendingCount === 0),
  { budgetMs: 600_000, stepMs: 25 });
const wallMs = performance.now() - t0;

let orderOk = true;
let retransmissions = 0, duplicatesSuppressed = 0, outOfOrder = 0, dropped = 0;
for (const [c, pair] of pairs.entries()) {
  const expected = Array.from({ length: messages }, (_, i) => `ch${c}-msg-${i}`);
  if (JSON.stringify(pair.b.delivered) !== JSON.stringify(expected)) orderOk = false;
  retransmissions += pair.a.stats.retransmissions;
  duplicatesSuppressed += pair.b.stats.duplicatesSuppressed;
  outOfOrder += pair.b.stats.outOfOrderArrivals;
  dropped += pair.linkAB.stats.droppedLoss + pair.linkBA.stats.droppedLoss;
  pair.a.close(); pair.b.close();
}

const result = {
  kind: 'state-channel-stress',
  params: { channels, messagesPerChannel: messages, loss, jitterMs },
  totalMessages: total,
  delivered: pairs.reduce((n, p) => n + p.b.delivered.length, 0),
  exactlyOnceInOrder: orderOk,
  retransmissions,
  duplicatesSuppressed,
  outOfOrderArrivals: outOfOrder,
  packetsDroppedByImpairment: dropped,
  virtualMsToDrain: clock.now,
  deliveryLatencyVirtual: summarizeLatencies(deliveryLatencies),
  wallMs: +wallMs.toFixed(2),
  wallThroughputMsgPerSec: Math.round(total / (wallMs / 1000)),
  pass: done && orderOk,
};

if (asJson) {
  console.log(JSON.stringify(result, null, 2));
} else {
  console.log(`state-channel stress: ${channels} channels x ${messages} msgs`
    + ` (loss ${loss}, jitter ${jitterMs} ms)`);
  console.log(`  delivered ${result.delivered}/${total}, exactly-once in-order: ${orderOk}`);
  console.log(`  retransmissions ${retransmissions}, duplicates suppressed ${duplicatesSuppressed},`
    + ` out-of-order arrivals ${outOfOrder}, impairment drops ${dropped}`);
  console.log(`  virtual drain ${result.virtualMsToDrain} ms; delivery latency (virtual)`
    + ` p50 ${result.deliveryLatencyVirtual.p50Ms} ms`
    + ` p95 ${result.deliveryLatencyVirtual.p95Ms} ms`
    + ` p99 ${result.deliveryLatencyVirtual.p99Ms} ms`
    + ` max ${result.deliveryLatencyVirtual.maxMs} ms`);
  console.log(`  wall ${result.wallMs} ms (${result.wallThroughputMsgPerSec.toLocaleString()} msg/s simulated)`);
  console.log(`  ${result.pass ? 'PASS' : 'FAIL'}`);
}
process.exitCode = result.pass ? 0 : 1;
