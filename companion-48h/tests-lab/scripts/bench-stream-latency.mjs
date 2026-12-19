#!/usr/bin/env node
// Streaming-latency bench (companion-48h 续轮线C): loopback measurements of
// the three frame paths that exist today, using the REAL code wherever it
// can run in Node:
//
//   1. signaling relay      real signaling/server.mjs + real WS sockets
//   2. frame-chunk fallback host chunking mirrored from SignalingClient.swift
//                           (32 KiB raw slices, per-slice base64, v2 envelope),
//                           guest reassembly via the real FrameChunkReassembler
//                           from pwa/bridge-v2.mjs
//   3. LAN WS binary frames XI envelope mirrored from WebSocket.swift
//                           (FrameEnvelope.pack), guest parse via the real
//                           parseBinaryFrame + Blob([jpeg]) like showFrameBlob
//
// HONESTY BOX — what loopback does and does not prove:
//   - Host, relay and guest share ONE Node process/event loop on 127.0.0.1:
//     network RTT ~0, no Wi-Fi/NAT/TLS, but all endpoints contend for the
//     same CPU, which inflates per-message CPU cost vs separate devices.
//   - "Pre-render ready" = bytes reassembled/parsed and Blob created.
//     JPEG decode + <img> paint on a phone are NOT measured here
//     (see bench-jpeg-decode.py for a labelled sandbox decode proxy).
//   - Rate limits are raised for the bench so counts are not throttled;
//     the production buckets (wsMessage 600/min, wsFrameChunk 1800/min)
//     are evaluated analytically in the `analytic` section instead.
//   - Frame payloads are deterministic filler with JPEG SOI/EOI markers;
//     base64/JSON/WS costs are content-independent, decode cost is not
//     claimed from these bytes.
//
// Usage:
//   node scripts/bench-stream-latency.mjs            # human summary
//   node scripts/bench-stream-latency.mjs --json > results/stream-latency.json
//   node scripts/bench-stream-latency.mjs --quick    # fewer reps (smoke)
import net from 'node:net';
import http from 'node:http';
import crypto from 'node:crypto';
import { performance } from 'node:perf_hooks';
import { createSignalingServer } from '../../signaling/server.mjs';
import { FrameChunkReassembler, parseBinaryFrame, buildFrameAck } from '../../pwa/bridge-v2.mjs';
import { summarizeLatencies } from '../src/sim.mjs';

const QUICK = process.argv.includes('--quick');
const AS_JSON = process.argv.includes('--json');
const KiB = 1024;
const FRAME_SIZES_KIB = [30, 65, 140]; // real dynamic ~29-30KB; 96KB cap era mid; old 140KB ceiling
const CHUNK_RAW_BYTES = 32 * KiB;      // SignalingClient.chunkRawBytes
const PACING_MS = 400;                 // SignalingClient.minFrameInterval
const CAPTURE_FPS = 15;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// Watchdog: a wedged wait must fail loudly, not hang a CI/lab run forever.
setTimeout(() => { console.error('bench watchdog: exceeded 240s'); process.exit(2); }, 240_000).unref();
const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');

// Deterministic filler (LCG) with JPEG SOI/APP0/EOI markers.
function syntheticJpeg(bytes, seed = 7) {
  const buf = Buffer.alloc(bytes);
  let a = seed >>> 0;
  for (let i = 0; i < bytes; i++) {
    a = (Math.imul(a, 1664525) + 1013904223) >>> 0;
    buf[i] = (a >>> 24) & 0xff;
  }
  buf[0] = 0xff; buf[1] = 0xd8; buf[2] = 0xff; buf[3] = 0xe0;
  buf[bytes - 2] = 0xff; buf[bytes - 1] = 0xd9;
  return buf;
}

function publicKeyB64() {
  const { publicKey } = crypto.generateKeyPairSync('ed25519');
  return publicKey.export({ type: 'spki', format: 'der' }).toString('base64');
}

async function httpJson(base, method, path, body) {
  const res = await fetch(base + path, {
    method,
    headers: body !== undefined ? { 'content-type': 'application/json' } : undefined,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, json: text ? JSON.parse(text) : null };
}

// --- minimal masked WS client (RFC 6455 subset, after e2e-bridge.test) -----
function encodeClientFrame(opcode, payload) {
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(String(payload), 'utf8');
  const mask = crypto.randomBytes(4);
  let header;
  if (data.length < 126) { header = Buffer.alloc(2); header[1] = 0x80 | data.length; }
  else if (data.length <= 0xffff) {
    header = Buffer.alloc(4); header[1] = 0x80 | 126; header.writeUInt16BE(data.length, 2);
  } else {
    header = Buffer.alloc(10); header[1] = 0x80 | 127;
    header.writeBigUInt64BE(BigInt(data.length), 2);
  }
  header[0] = 0x80 | opcode;
  const masked = Buffer.from(data);
  for (let i = 0; i < masked.length; i++) masked[i] ^= mask[i & 3];
  return Buffer.concat([header, mask, masked]);
}

// onText(msg, tRecvMs) / onBinary(buf, tRecvMs) fire after frame reassembly
// (+ JSON.parse for text): that is the guest-visible arrival instant.
function connectWs(port, path, { onText, onBinary } = {}) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1');
    socket.setNoDelay(true);
    const key = crypto.randomBytes(16).toString('base64');
    let buffer = Buffer.alloc(0);
    let handshaken = false;
    const waiters = [];
    const history = []; // welcome may land before waitFor is registered
    const client = {
      sendRaw(buf) { socket.write(buf); },
      send(obj) { socket.write(encodeClientFrame(0x1, JSON.stringify(obj))); },
      sendText(text) { socket.write(encodeClientFrame(0x1, text)); },
      close() {
        try { socket.write(encodeClientFrame(0x8, Buffer.alloc(0))); } catch { /* ignore */ }
        socket.end();
      },
      waitFor(predicate, label = 'message', timeoutMs = 10000) {
        const found = history.find((h) => predicate(h.msg));
        if (found) return Promise.resolve(found);
        return new Promise((res, rej) => {
          const timer = setTimeout(() => rej(new Error(`timeout: ${label}`)), timeoutMs);
          waiters.push({ predicate, res: (m, t) => { clearTimeout(timer); res({ msg: m, t }); } });
        });
      },
    };
    socket.on('connect', () => {
      socket.write(
        `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nUpgrade: websocket\r\n`
        + `Connection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`);
    });
    socket.on('error', (err) => { if (!handshaken) reject(err); });
    socket.on('data', (chunk) => {
      buffer = buffer.length ? Buffer.concat([buffer, chunk]) : chunk;
      if (!handshaken) {
        const end = buffer.indexOf('\r\n\r\n');
        if (end === -1) return;
        const status = Number(buffer.subarray(0, end).toString('utf8').split(' ')[1]);
        if (status !== 101) { socket.destroy(); return reject(new Error(`upgrade ${status}`)); }
        handshaken = true;
        buffer = buffer.subarray(end + 4);
        resolve(client);
      }
      for (;;) {
        if (buffer.length < 2) return;
        const opcode = buffer[0] & 0x0f;
        let length = buffer[1] & 0x7f;
        let offset = 2;
        if (length === 126) {
          if (buffer.length < offset + 2) return;
          length = buffer.readUInt16BE(offset); offset += 2;
        } else if (length === 127) {
          if (buffer.length < offset + 8) return;
          length = Number(buffer.readBigUInt64BE(offset)); offset += 8;
        }
        if (buffer.length < offset + length) return;
        const payload = buffer.subarray(offset, offset + length);
        buffer = buffer.subarray(offset + length);
        const t = performance.now();
        if (opcode === 0x9) socket.write(encodeClientFrame(0xa, payload));
        else if (opcode === 0x8) socket.end();
        else if (opcode === 0x2) onBinary?.(payload, t);
        else if (opcode === 0x1) {
          const msg = JSON.parse(payload.toString('utf8'));
          if (history.length < 8) history.push({ msg, t }); // handshake-era only
          onText?.(msg, t);
          for (let i = waiters.length - 1; i >= 0; i--) {
            if (waiters[i].predicate(msg)) { waiters[i].res(msg, t); waiters.splice(i, 1); }
          }
        }
      }
    });
  });
}

// Host chunking, mirrored from SignalingClient.frameChunkEnvelopes.
function frameChunkEnvelopes(jpeg, seq, sessionId = 'bench-session') {
  const count = Math.ceil(jpeg.length / CHUNK_RAW_BYTES);
  const out = [];
  for (let index = 0; index < count; index++) {
    const slice = jpeg.subarray(index * CHUNK_RAW_BYTES, Math.min((index + 1) * CHUNK_RAW_BYTES, jpeg.length));
    out.push({
      v: 2, type: 'frame', kind: 'frame-chunk', id: `frame-${seq}-${index}`,
      sessionId, seq, ts: Date.now(),
      payload: {
        seq, index, count, data: slice.toString('base64'),
        mime: 'image/jpeg', windowID: 1, width: 1440, height: 900,
        quality: 0.62, fps: CAPTURE_FPS, sessionId,
      },
    });
  }
  return out;
}

// XI binary envelope, mirrored from FrameEnvelope.pack (WebSocket.swift).
function packBinaryFrame(jpeg, seq) {
  const header = Buffer.from(JSON.stringify({
    v: 2, type: 'frame', kind: 'jpeg', id: `frame-${seq}`, sessionId: 'bench-session',
    seq, windowID: 1, width: 1440, height: 900, ts: Date.now(), quality: 0.62, fps: CAPTURE_FPS,
  }), 'utf8');
  const out = Buffer.alloc(5 + header.length + jpeg.length);
  out[0] = 0x58; out[1] = 0x49; out[2] = 2;
  out.writeUInt16BE(header.length, 3);
  header.copy(out, 5);
  jpeg.copy(out, 5 + header.length);
  return out;
}
function encodeServerFrame(opcode, payload) { // unmasked, like mac-host
  let header;
  if (payload.length < 126) { header = Buffer.alloc(2); header[1] = payload.length; }
  else if (payload.length <= 0xffff) {
    header = Buffer.alloc(4); header[1] = 126; header.writeUInt16BE(payload.length, 2);
  } else {
    header = Buffer.alloc(10); header[1] = 127;
    header.writeBigUInt64BE(BigInt(payload.length), 2);
  }
  header[0] = 0x80 | opcode;
  return Buffer.concat([header, payload]);
}

// ---------------------------------------------------------------------------
const result = {
  kind: 'stream-latency-loopback',
  measuredAt: new Date().toISOString(),
  node: process.version,
  platform: `${process.platform}/${process.arch}`,
  caveats: [
    'loopback 127.0.0.1, host+relay+guest in one Node process: RTT~0, no Wi-Fi/NAT/TLS, shared-CPU contention inflates CPU cost',
    'pre-render ready = reassembled/parsed + Blob created; phone JPEG decode + paint not measured',
    'rate limits raised for bench; production buckets evaluated analytically',
    'synthetic filler frames (JPEG markers only); base64/JSON/WS cost is content-independent',
  ],
  params: {
    frameSizesKiB: FRAME_SIZES_KIB, chunkRawBytes: CHUNK_RAW_BYTES,
    pacingMs: PACING_MS, captureFps: CAPTURE_FPS, quick: QUICK,
  },
};

// === signaling relay + frame-chunk over the real server ====================
const app = createSignalingServer({
  heartbeatMs: 600_000, sweepMs: 600_000, maxConnectionsPerIp: 100,
  rateLimits: {
    http: { limit: 100000, windowMs: 60_000 },
    createPairing: { limit: 100000, windowMs: 60_000 },
    redeem: { limit: 100000, windowMs: 60_000 },
    wsConnect: { limit: 100000, windowMs: 60_000 },
    wsMessage: { limit: 1000000, windowMs: 60_000 },
    wsFrameChunk: { limit: 1000000, windowMs: 60_000 },
  },
});
const { port } = await app.listen(0);
const base = `http://127.0.0.1:${port}`;

async function joinRoom(onGuestText, onHostText) {
  const pairing = (await httpJson(base, 'POST', '/v1/pairings',
    { hostName: 'Mac', hostPublicKey: publicKeyB64() })).json;
  const host = await connectWs(port,
    `/v1/rooms/${pairing.roomId}/ws?token=${encodeURIComponent(pairing.hostToken)}`,
    { onText: onHostText });
  await host.waitFor((m) => m.type === 'welcome', 'host welcome');
  const redeemed = (await httpJson(base, 'POST', `/v1/pairings/${pairing.pairingId}/redeem`,
    { token: pairing.token, deviceName: 'Phone', devicePublicKey: publicKeyB64() })).json;
  const guest = await connectWs(port,
    `/v1/rooms/${pairing.roomId}/ws?token=${encodeURIComponent(redeemed.guestToken)}`,
    { onText: onGuestText });
  await guest.waitFor((m) => m.type === 'welcome', 'guest welcome');
  return { host, guest, pairing, redeemed };
}

// --- 1. relay one-way latency by message class (sequential, no queueing) ---
{
  const arrivals = new Map(); // id -> tRecv
  const ackArrivals = new Map();
  const { host, guest } = await joinRoom(
    (msg, t) => { if (msg.id) arrivals.set(msg.id, t); },
    (msg, t) => { if (msg.type === 'ack' && msg.id) ackArrivals.set(msg.id, t); },
  );
  const classes = [
    { name: 'status-small (~200B)', reps: QUICK ? 60 : 300,
      make: (i) => ({ v: 2, type: 'status', kind: 'progress', id: `s-${i}`,
        sessionId: 'bench-session', payload: { sessionId: 'bench-session', text: 'x'.repeat(80) } }) },
    { name: 'signal-sdp-like (~4KiB)', reps: QUICK ? 60 : 300,
      make: (i) => ({ type: 'signal', kind: 'sdp-offer', id: `sdp-${i}`,
        payload: { sdp: 'v=0\r\n' + 'a=candidate:'.padEnd(4000, 'x') } }) },
    { name: 'frame-chunk single (32KiB raw)', reps: QUICK ? 40 : 200,
      make: (i) => frameChunkEnvelopes(syntheticJpeg(CHUNK_RAW_BYTES, i + 1), 100000 + i)[0] },
  ];
  result.signalingRelay = {};
  for (const cls of classes) {
    // warmup
    for (let i = 0; i < 10; i++) {
      const m = cls.make(-1 - i); m.id = `warm-${cls.name}-${i}`;
      host.send(m);
      while (!arrivals.has(m.id)) await sleep(1);
    }
    const oneWay = []; const ackRtt = []; let wireBytes = 0;
    for (let i = 0; i < cls.reps; i++) {
      const m = cls.make(i);
      const text = JSON.stringify(m);
      wireBytes = Buffer.byteLength(text);
      const t0 = performance.now();
      host.sendText(text);
      while (!arrivals.has(m.id)) await sleep(1);
      oneWay.push(arrivals.get(m.id) - t0);
      while (!ackArrivals.has(m.id)) await sleep(1);
      ackRtt.push(ackArrivals.get(m.id) - t0);
    }
    result.signalingRelay[cls.name] = {
      reps: cls.reps, wireBytes,
      oneWayHostToGuest: summarizeLatencies(oneWay),
      serverAckRtt: summarizeLatencies(ackRtt),
    };
  }

  // --- 2. head-of-line: small control sent right behind a 140KiB chunk burst
  {
    const reps = QUICK ? 15 : 50;
    const jpeg = syntheticJpeg(140 * KiB, 99);
    const hol = []; const idle = [];
    for (let i = 0; i < reps; i++) {
      const idleId = `hol-idle-${i}`;
      let t0 = performance.now();
      host.send({ v: 2, type: 'status', kind: 'progress', id: idleId, payload: { text: 'ping' } });
      while (!arrivals.has(idleId)) await sleep(1);
      idle.push(arrivals.get(idleId) - t0);
      for (const env of frameChunkEnvelopes(jpeg, 200000 + i)) host.send(env);
      const holId = `hol-behind-${i}`;
      t0 = performance.now();
      host.send({ v: 2, type: 'status', kind: 'progress', id: holId, payload: { text: 'ping' } });
      while (!arrivals.has(holId)) await sleep(1);
      hol.push(arrivals.get(holId) - t0);
      await sleep(5);
    }
    result.headOfLine = {
      reps, burstFrameKiB: 140, chunksPerBurst: Math.ceil(140 * KiB / CHUNK_RAW_BYTES),
      controlIdle: summarizeLatencies(idle),
      controlBehindChunkBurst: summarizeLatencies(hol),
    };
  }
  host.close(); guest.close();
}

// --- 3. frame-chunk end-to-end: burst send -> reassembled pre-render ready --
{
  const reassembler = new FrameChunkReassembler({ timeoutMs: 3000 });
  const completed = new Map(); // seq -> {t, bytes, addCpuMs, firstChunkT}
  const firstChunkAt = new Map();
  const addCpu = new Map();
  const frameAckAt = new Map(); // seq -> t host received guest frame ack
  let guestRef = null;
  const { host, guest } = await joinRoom(
    (msg, t) => {
      if (msg.kind !== 'frame-chunk') return;
      const chunk = { ...msg.payload, id: msg.id, sessionId: msg.sessionId };
      if (!firstChunkAt.has(chunk.seq)) firstChunkAt.set(chunk.seq, t);
      const a0 = performance.now();
      const done = reassembler.add(chunk);
      addCpu.set(chunk.seq, (addCpu.get(chunk.seq) ?? 0) + (performance.now() - a0));
      if (done) {
        // showFrameBlob pre-render steps: Blob + (object URL is browser-only)
        const blob = new Blob([done.bytes], { type: 'image/jpeg' });
        completed.set(done.seq, { t: performance.now(), bytes: done.bytes, blobSize: blob.size });
        guestRef.send(buildFrameAck({ id: done.id, sessionId: done.sessionId, seq: done.seq }));
      }
    },
    (msg, t) => { if (msg.type === 'ack' && msg.kind === 'frame') frameAckAt.set(msg.seq, t); },
  );
  guestRef = guest;

  result.frameChunkE2E = {};
  let seq = 300000;
  for (const kib of FRAME_SIZES_KIB) {
    const jpeg = syntheticJpeg(kib * KiB, kib);
    const expectHash = sha256(jpeg);
    const reps = QUICK ? 25 : 120;
    const prep = []; const total = []; const firstChunk = []; const reassemblySpan = [];
    const addCpuList = []; const ackRtt = [];
    let wireBytes = 0; let errors = 0;
    for (let i = 0; i < reps + 5; i++) {
      seq += 1;
      const p0 = performance.now();
      const envelopes = frameChunkEnvelopes(jpeg, seq);
      const texts = envelopes.map((e) => JSON.stringify(e));
      const prepMs = performance.now() - p0;
      wireBytes = texts.reduce((n, s) => n + Buffer.byteLength(s), 0);
      const t0 = performance.now();
      for (const text of texts) host.sendText(text);
      while (!completed.has(seq)) await sleep(1);
      const done = completed.get(seq);
      while (!frameAckAt.has(seq)) await sleep(1);
      if (sha256(Buffer.from(done.bytes)) !== expectHash || done.blobSize !== jpeg.length) errors++;
      if (i >= 5) { // skip warmup
        prep.push(prepMs);
        total.push(done.t - t0);
        firstChunk.push(firstChunkAt.get(seq) - t0);
        reassemblySpan.push(done.t - firstChunkAt.get(seq));
        addCpuList.push(addCpu.get(seq) ?? 0);
        ackRtt.push(frameAckAt.get(seq) - t0);
      }
      completed.delete(seq); firstChunkAt.delete(seq); addCpu.delete(seq); frameAckAt.delete(seq);
    }
    result.frameChunkE2E[`${kib}KiB`] = {
      reps, frameBytes: jpeg.length,
      chunks: Math.ceil(jpeg.length / CHUNK_RAW_BYTES),
      wireBytes, wireOverheadPct: +((wireBytes / jpeg.length - 1) * 100).toFixed(1),
      hostPrepChunkBase64Json: summarizeLatencies(prep),
      sendToFirstChunk: summarizeLatencies(firstChunk),
      firstChunkToReassembled: summarizeLatencies(reassemblySpan),
      sendToPreRenderReady: summarizeLatencies(total),
      reassemblerAddCpuTotal: summarizeLatencies(addCpuList),
      sendToGuestFrameAckBackAtHost: summarizeLatencies(ackRtt),
      errors,
    };
  }

  // --- 4. paced trickle validation: capture 15fps grid + 400ms latest-wins
  // Screen changes land at random phase; every captured frame carries the
  // current screen state (changeId). Host gate mirrors SignalingClient:
  // drop frame if <400ms since last send (or previous chunks still sending,
  // which on loopback clears ~instantly). Measure change -> pre-render.
  {
    const kib = 65;
    const jpeg = syntheticJpeg(kib * KiB, 65);
    const changes = QUICK ? 8 : 18;
    const latencies = [];
    const sentSeqs = [];
    let changeId = 0;
    let pendingChange = null; // {id, tChange}
    let lastSentAt = -Infinity;
    let captureSeq = 400000;
    const frameChange = new Map(); // seq -> pendingChange snapshot
    const doneWaiters = [];
    const origCompleted = completed;
    // poll-based completion watcher reusing `completed` map above
    const startedAt = performance.now();
    // Change times are scheduled on an absolute random schedule, NOT
    // relative to the previous completion: completion-relative timing
    // phase-locks changes to just after a pacing slot and biases the
    // wait upward. Real screen changes are uncorrelated with pacing.
    let nextChangeAt = startedAt + 400 + Math.random() * 400;
    let nextCaptureAt = startedAt;
    let finished = false;
    const tick = async () => {
      while (!finished) {
        const now = performance.now();
        if (pendingChange === null && now >= nextChangeAt && changeId < changes) {
          changeId += 1;
          pendingChange = { id: changeId, tChange: now };
          nextChangeAt = now + 800 + Math.random() * 500;
        }
        if (now >= nextCaptureAt) {
          nextCaptureAt += 1000 / CAPTURE_FPS;
          captureSeq += 1;
          if (now - lastSentAt >= PACING_MS) {
            lastSentAt = now;
            sentSeqs.push(captureSeq);
            if (pendingChange) frameChange.set(captureSeq, pendingChange);
            for (const env of frameChunkEnvelopes(jpeg, captureSeq)) host.send(env);
          }
        }
        for (const [s, ch] of frameChange) {
          if (origCompleted.has(s)) {
            latencies.push(origCompleted.get(s).t - ch.tChange);
            frameChange.delete(s);
            if (pendingChange && pendingChange.id === ch.id) pendingChange = null;
          }
        }
        if (latencies.length >= changes) { finished = true; break; }
        if (now - startedAt > 60_000) throw new Error('paced trickle timeout');
        await sleep(1);
      }
    };
    await tick();
    const elapsedSec = (performance.now() - startedAt) / 1000;
    result.pacedTrickle = {
      frameKiB: kib, changes, captureFps: CAPTURE_FPS, pacingMs: PACING_MS,
      framesSent: sentSeqs.length, elapsedSec: +elapsedSec.toFixed(2),
      achievedFps: +(sentSeqs.length / elapsedSec).toFixed(2),
      changeToPreRenderReady: summarizeLatencies(latencies),
      modelNote: 'capture wait U[0,66.7ms] + pacing wait U[0,400ms] + measured burst transfer; '
        + 'screen state persists so a dropped frame is superseded by the next capture',
    };
  }
  host.close(); guest.close();
}

// --- 5. cold first frame via signaling (pairing -> guest pre-render) -------
{
  const reps = QUICK ? 5 : 12;
  const jpeg = syntheticJpeg(65 * KiB, 65);
  const rows = { pairingCreate: [], hostJoin: [], redeem: [], guestJoin: [], firstFrameTransfer: [], total: [] };
  for (let i = 0; i < reps; i++) {
    const reassembler = new FrameChunkReassembler({ timeoutMs: 3000 });
    let doneAt = null;
    const t0 = performance.now();
    const pairing = (await httpJson(base, 'POST', '/v1/pairings',
      { hostName: 'Mac', hostPublicKey: publicKeyB64() })).json;
    const t1 = performance.now();
    const host = await connectWs(port,
      `/v1/rooms/${pairing.roomId}/ws?token=${encodeURIComponent(pairing.hostToken)}`);
    await host.waitFor((m) => m.type === 'welcome', 'host welcome');
    const t2 = performance.now();
    const redeemed = (await httpJson(base, 'POST', `/v1/pairings/${pairing.pairingId}/redeem`,
      { token: pairing.token, deviceName: 'Phone', devicePublicKey: publicKeyB64() })).json;
    const t3 = performance.now();
    const guest = await connectWs(port,
      `/v1/rooms/${pairing.roomId}/ws?token=${encodeURIComponent(redeemed.guestToken)}`,
      { onText: (msg) => {
          if (msg.kind !== 'frame-chunk') return;
          const done = reassembler.add({ ...msg.payload, id: msg.id, sessionId: msg.sessionId });
          if (done) { new Blob([done.bytes], { type: 'image/jpeg' }); doneAt = performance.now(); }
        } });
    await guest.waitFor((m) => m.type === 'welcome', 'guest welcome');
    const t4 = performance.now();
    for (const env of frameChunkEnvelopes(jpeg, 500000 + i)) host.send(env);
    while (doneAt === null) await sleep(1);
    rows.pairingCreate.push(t1 - t0); rows.hostJoin.push(t2 - t1);
    rows.redeem.push(t3 - t2); rows.guestJoin.push(t4 - t3);
    rows.firstFrameTransfer.push(doneAt - t4); rows.total.push(doneAt - t0);
    host.close(); guest.close();
    await sleep(10);
  }
  result.coldFirstFrameSignaling = {
    reps, frameKiB: 65,
    note: 'excludes QR scan + user action + Mac capture start; HTTP/WS all loopback, no TLS',
    ...Object.fromEntries(Object.entries(rows).map(([k, v]) => [k, summarizeLatencies(v)])),
  };
}
await app.close();

// === 6. LAN WS binary frame channel (mac-host shape, loopback) =============
{
  const lanSockets = []; // server-side peer per guest connection, in order
  const lanServer = http.createServer();
  lanServer.on('upgrade', (req, socket) => {
    const accept = crypto.createHash('sha1')
      .update(req.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
      .digest('base64');
    socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n'
      + `Connection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
    socket.setNoDelay(true);
    lanSockets.push(socket);
    socket.on('data', () => {}); // drain client close/pong
    socket.on('error', () => {});
  });
  await new Promise((r) => lanServer.listen(0, '127.0.0.1', r));
  const lanPort = lanServer.address().port;

  const parsedAt = new Map(); // seq -> {t, jpegBytes}
  const parseCpu = new Map();
  const guest = await connectWs(lanPort, '/ws', {
    onBinary: (buf, t) => {
      const p0 = performance.now();
      const parsed = parseBinaryFrame(buf);
      if (!parsed) return;
      const blob = new Blob([parsed.jpeg], { type: 'image/jpeg' });
      parseCpu.set(parsed.header.seq, performance.now() - p0);
      parsedAt.set(parsed.header.seq, { t: performance.now(), jpegBytes: blob.size, wireT: t });
    },
  });
  while (lanSockets.length < 1) await sleep(1);
  const mainSocket = lanSockets[0];

  // cold first frame: fresh TCP+WS handshake -> first binary frame parsed
  {
    const reps = QUICK ? 5 : 12;
    const jpeg = syntheticJpeg(65 * KiB, 65);
    const totals = []; const handshakes = [];
    for (let i = 0; i < reps; i++) {
      const seq = 600000 + i;
      const t0 = performance.now();
      const c = await connectWs(lanPort, '/ws', {
        onBinary: (buf) => {
          const parsed = parseBinaryFrame(buf);
          if (parsed) { new Blob([parsed.jpeg], { type: 'image/jpeg' }); parsedAt.set(parsed.header.seq, { t: performance.now() }); }
        },
      });
      const t1 = performance.now();
      const peer = lanSockets[lanSockets.length - 1]; // this connection's server peer
      peer.write(encodeServerFrame(0x2, packBinaryFrame(jpeg, seq)));
      while (!parsedAt.has(seq)) await sleep(1);
      handshakes.push(t1 - t0);
      totals.push(parsedAt.get(seq).t - t0);
      parsedAt.delete(seq);
      c.close();
      await sleep(10);
    }
    result.coldFirstFrameLan = {
      reps, frameKiB: 65, note: 'TCP+WS handshake + first XI frame parsed; excludes capture start',
      handshake: summarizeLatencies(handshakes),
      connectToPreRenderReady: summarizeLatencies(totals),
    };
  }

  // paced streams: size x fps matrix
  result.lanBinaryStream = {};
  let seq = 700000;
  const combos = [
    { kib: 30, fps: 15 }, { kib: 65, fps: 15 }, { kib: 140, fps: 15 },
    { kib: 65, fps: 5 }, { kib: 65, fps: 10 }, { kib: 65, fps: 20 },
  ];
  for (const { kib, fps } of combos) {
    const jpeg = syntheticJpeg(kib * KiB, kib);
    const packed = packBinaryFrame(jpeg, 0); // size reference; seq patched per frame below
    const frames = QUICK ? 15 : 30;
    const lat = []; const gaps = []; const cpu = [];
    let prevArrival = null; let errors = 0;
    const tStart = performance.now();
    for (let i = 0; i < frames; i++) {
      seq += 1;
      const frame = packBinaryFrame(jpeg, seq);
      const target = tStart + (i * 1000) / fps;
      const wait = target - performance.now();
      if (wait > 0) await sleep(wait);
      const t0 = performance.now();
      mainSocket.write(encodeServerFrame(0x2, frame));
      while (!parsedAt.has(seq)) await sleep(1);
      const rec = parsedAt.get(seq);
      if (rec.jpegBytes !== jpeg.length) errors++;
      if (i >= 3) { // skip warmup frames
        lat.push(rec.t - t0);
        cpu.push(parseCpu.get(seq) ?? 0);
        if (prevArrival !== null) gaps.push(rec.t - prevArrival);
      }
      prevArrival = rec.t;
      parsedAt.delete(seq); parseCpu.delete(seq);
    }
    const elapsedSec = (performance.now() - tStart) / 1000;
    result.lanBinaryStream[`${kib}KiB@${fps}fps`] = {
      frames, frameBytes: jpeg.length, wireBytesPerFrame: packed.length + 4,
      bitrateMbps: +(packed.length * fps * 8 / 1e6).toFixed(2),
      achievedFps: +(frames / elapsedSec).toFixed(2),
      sendToPreRenderReady: summarizeLatencies(lat),
      guestParsePlusBlobCpu: summarizeLatencies(cpu),
      interArrivalGap: summarizeLatencies(gaps),
      errors,
    };
  }

  // burst saturation: unpaced back-to-back, queueing included (ceiling probe)
  result.lanBinaryBurst = {};
  for (const kib of FRAME_SIZES_KIB) {
    const jpeg = syntheticJpeg(kib * KiB, kib);
    const frames = QUICK ? 80 : 200;
    const lat = [];
    const sendAt = new Map();
    const baseSeq = seq;
    const t0 = performance.now();
    for (let i = 0; i < frames; i++) {
      seq += 1;
      sendAt.set(seq, performance.now());
      mainSocket.write(encodeServerFrame(0x2, packBinaryFrame(jpeg, seq)));
    }
    while (parsedAt.size < frames) await sleep(1);
    const tEnd = performance.now();
    for (let i = 1; i <= frames; i++) {
      lat.push(parsedAt.get(baseSeq + i).t - sendAt.get(baseSeq + i));
      parsedAt.delete(baseSeq + i); parseCpu.delete(baseSeq + i);
    }
    result.lanBinaryBurst[`${kib}KiB`] = {
      frames, wallMs: +(tEnd - t0).toFixed(1),
      framesPerSec: Math.round(frames / ((tEnd - t0) / 1000)),
      goodputMbps: +(jpeg.length * frames * 8 / ((tEnd - t0) / 1000) / 1e6).toFixed(1),
      sendToPreRenderReadyInclQueueing: summarizeLatencies(lat),
    };
  }
  guest.close();
  for (const s of lanSockets) s.destroy();
  await new Promise((r) => lanServer.close(r));
}

// === 7. guest/host CPU microbench (in-process, no socket) ==================
{
  result.cpuMicrobench = {};
  for (const kib of FRAME_SIZES_KIB) {
    const jpeg = syntheticJpeg(kib * KiB, kib);
    const reps = QUICK ? 100 : 400;
    // host prep
    const prep = [];
    for (let i = 0; i < reps; i++) {
      const t0 = performance.now();
      const texts = frameChunkEnvelopes(jpeg, i).map((e) => JSON.stringify(e));
      prep.push(performance.now() - t0);
      if (texts.length === 0) throw new Error('unreachable');
    }
    // guest: JSON.parse each chunk + reassembler.add + Blob
    const texts = frameChunkEnvelopes(jpeg, 1).map((e) => JSON.stringify(e));
    const guestChunk = [];
    for (let i = 0; i < reps; i++) {
      const r = new FrameChunkReassembler({ timeoutMs: 3000 });
      const t0 = performance.now();
      let done = null;
      for (const text of texts) {
        const msg = JSON.parse(text);
        done = r.add({ ...msg.payload, id: msg.id, sessionId: msg.sessionId }) ?? done;
      }
      new Blob([done.bytes], { type: 'image/jpeg' });
      guestChunk.push(performance.now() - t0);
    }
    // guest LAN: parseBinaryFrame + Blob
    const packed = packBinaryFrame(jpeg, 1);
    const guestLan = [];
    for (let i = 0; i < reps; i++) {
      const t0 = performance.now();
      const parsed = parseBinaryFrame(packed);
      new Blob([parsed.jpeg], { type: 'image/jpeg' });
      guestLan.push(performance.now() - t0);
    }
    result.cpuMicrobench[`${kib}KiB`] = {
      reps,
      hostChunkBase64Json: summarizeLatencies(prep),
      guestJsonParseReassembleBlob: summarizeLatencies(guestChunk),
      guestBinaryParseBlob: summarizeLatencies(guestLan),
    };
  }
}

// === 8. analytic: bitrate / rate-limit headroom / serialization ============
{
  const rows = {};
  for (const kib of FRAME_SIZES_KIB) {
    const jpeg = syntheticJpeg(kib * KiB, kib);
    const chunks = Math.ceil(jpeg.length / CHUNK_RAW_BYTES);
    const chunkWire = frameChunkEnvelopes(jpeg, 1)
      .reduce((n, e) => n + Buffer.byteLength(JSON.stringify(e)), 0);
    const lanWire = packBinaryFrame(jpeg, 1).length + 4;
    rows[`${kib}KiB`] = {
      frameBytes: jpeg.length, chunksPerFrame: chunks,
      chunkWireBytes: chunkWire, lanWireBytes: lanWire,
      bitrateMbps: Object.fromEntries([2.5, 5, 10, 15, 20].map((fps) => [fps, {
        lan: +(lanWire * fps * 8 / 1e6).toFixed(2),
        chunk: +(chunkWire * fps * 8 / 1e6).toFixed(2),
      }])),
      chunkMsgsPerMinAtPacing2_5fps: chunks * 2.5 * 60,
      chunkBucket1800PerMinUtilizationPct: +(chunks * 2.5 * 60 / 1800 * 100).toFixed(0),
      maxFpsUnderChunkBucket: +(1800 / 60 / chunks).toFixed(1),
      serializationMs: Object.fromEntries([1, 5, 10, 50].map((mbps) => [`${mbps}Mbps`, {
        lan: +(lanWire * 8 / (mbps * 1e6) * 1000).toFixed(1),
        chunk: +(chunkWire * 8 / (mbps * 1e6) * 1000).toFixed(1),
      }])),
    };
  }
  result.analytic = {
    note: 'wire bytes measured from real envelopes; serialization = wireBits/bandwidth, '
      + 'excludes RTT, pacing wait, capture wait, decode',
    pacingWaitModel: {
      captureWaitMs: { mean: +(500 / CAPTURE_FPS).toFixed(1), p95: +(950 / CAPTURE_FPS).toFixed(1) },
      pacingWaitMs: { mean: PACING_MS / 2, p50: PACING_MS / 2, p95: PACING_MS * 0.95 },
    },
    byFrameSize: rows,
  };
}

result.pass = Object.values(result.frameChunkE2E).every((r) => r.errors === 0)
  && Object.values(result.lanBinaryStream).every((r) => r.errors === 0);

if (AS_JSON) {
  console.log(JSON.stringify(result, null, 2));
} else {
  const f = (s) => `p50 ${s.p50Ms}ms p95 ${s.p95Ms}ms max ${s.maxMs}ms`;
  console.log('stream latency bench (loopback, one process — see caveats in --json)');
  for (const [k, v] of Object.entries(result.signalingRelay)) {
    console.log(`  relay ${k}: one-way ${f(v.oneWayHostToGuest)}`);
  }
  for (const [k, v] of Object.entries(result.frameChunkE2E)) {
    console.log(`  chunk ${k} (${v.chunks} chunks, wire +${v.wireOverheadPct}%): `
      + `send->pre-render ${f(v.sendToPreRenderReady)}`);
  }
  console.log(`  paced trickle 65KiB change->pre-render: ${f(result.pacedTrickle.changeToPreRenderReady)} `
    + `(achieved ${result.pacedTrickle.achievedFps}fps)`);
  console.log(`  cold first frame signaling total: ${f(result.coldFirstFrameSignaling.total)}`);
  console.log(`  cold first frame LAN total: ${f(result.coldFirstFrameLan.connectToPreRenderReady)}`);
  for (const [k, v] of Object.entries(result.lanBinaryStream)) {
    console.log(`  LAN ${k} (${v.bitrateMbps}Mbps): send->pre-render ${f(v.sendToPreRenderReady)}`);
  }
  console.log(result.pass ? 'PASS' : 'FAIL');
}
process.exitCode = result.pass ? 0 : 1;
