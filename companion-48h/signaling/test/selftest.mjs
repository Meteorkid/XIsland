// Zero-dependency self-test: boots the real server on ephemeral ports and
// exercises pairing, expiry, rate limiting and WebSocket forwarding with a
// hand-rolled RFC 6455 client. Run: node test/selftest.mjs  (or npm test)

import net from "node:net";
import crypto from "node:crypto";
import assert from "node:assert/strict";
import { createSignalingServer } from "../server.mjs";

let passed = 0;
async function check(name, fn) {
  await fn();
  passed += 1;
  console.log(`  ok ${passed} - ${name}`);
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function publicKeyB64() {
  const { publicKey } = crypto.generateKeyPairSync("ed25519");
  return publicKey.export({ type: "spki", format: "der" }).toString("base64");
}
const HOST_KEY = publicKeyB64();
const DEVICE_KEY = publicKeyB64();

async function httpJson(base, method, path, { body, token } = {}) {
  const res = await fetch(base + path, {
    method,
    headers: {
      ...(body !== undefined ? { "content-type": "application/json" } : {}),
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, headers: res.headers, json: text ? JSON.parse(text) : null };
}

// --- minimal masked WebSocket client ---------------------------------------

function encodeClientFrame(opcode, payload) {
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(String(payload), "utf8");
  const mask = crypto.randomBytes(4);
  let header;
  if (data.length < 126) {
    header = Buffer.alloc(2);
    header[1] = 0x80 | data.length;
  } else if (data.length <= 0xffff) {
    header = Buffer.alloc(4);
    header[1] = 0x80 | 126;
    header.writeUInt16BE(data.length, 2);
  } else {
    header = Buffer.alloc(10);
    header[1] = 0x80 | 127;
    header.writeBigUInt64BE(BigInt(data.length), 2);
  }
  header[0] = 0x80 | opcode;
  const masked = Buffer.from(data);
  for (let i = 0; i < masked.length; i++) masked[i] ^= mask[i & 3];
  return Buffer.concat([header, mask, masked]);
}

function connectWs(port, path) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, "127.0.0.1");
    const key = crypto.randomBytes(16).toString("base64");
    let buffer = Buffer.alloc(0);
    let handshaken = false;
    const messages = [];
    const waiters = [];
    let closed = false;

    const client = {
      messages,
      get closed() { return closed; },
      send(obj) { socket.write(encodeClientFrame(0x1, JSON.stringify(obj))); },
      close() {
        try { socket.write(encodeClientFrame(0x8, Buffer.alloc(0))); } catch { /* ignore */ }
        socket.end();
      },
      waitFor(predicate, label = "message", timeoutMs = 3000) {
        const found = messages.find(predicate);
        if (found) return Promise.resolve(found);
        return new Promise((res, rej) => {
          const timer = setTimeout(
            () => rej(new Error(`timeout waiting for ${label}; got ${JSON.stringify(messages)}`)),
            timeoutMs,
          );
          waiters.push({ predicate, res: (m) => { clearTimeout(timer); res(m); } });
        });
      },
    };

    socket.on("connect", () => {
      socket.write(
        `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nUpgrade: websocket\r\n` +
          `Connection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`,
      );
    });
    socket.on("error", (err) => { if (!handshaken) reject(err); });
    socket.on("close", () => { closed = true; });
    socket.on("data", (chunk) => {
      buffer = buffer.length ? Buffer.concat([buffer, chunk]) : chunk;
      if (!handshaken) {
        const end = buffer.indexOf("\r\n\r\n");
        if (end === -1) return;
        const head = buffer.subarray(0, end).toString("utf8");
        const status = Number(head.split(" ")[1]);
        if (status !== 101) {
          socket.destroy();
          const err = new Error(`upgrade rejected: ${head.split("\r\n")[0]}`);
          err.status = status;
          return reject(err);
        }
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
          length = buffer.readUInt16BE(offset);
          offset += 2;
        } else if (length === 127) {
          if (buffer.length < offset + 8) return;
          length = Number(buffer.readBigUInt64BE(offset));
          offset += 8;
        }
        if (buffer.length < offset + length) return;
        const payload = buffer.subarray(offset, offset + length);
        buffer = buffer.subarray(offset + length);
        if (opcode === 0x9) {
          socket.write(encodeClientFrame(0xa, payload));
        } else if (opcode === 0x8) {
          closed = true;
          socket.end();
        } else if (opcode === 0x1) {
          const msg = JSON.parse(payload.toString("utf8"));
          messages.push(msg);
          for (let i = waiters.length - 1; i >= 0; i--) {
            if (waiters[i].predicate(msg)) {
              waiters[i].res(msg);
              waiters.splice(i, 1);
            }
          }
        }
      }
    });
  });
}

// --- tests ------------------------------------------------------------------

const app = createSignalingServer({ heartbeatMs: 60_000, sweepMs: 60_000 });
const { port } = await app.listen(0);
const base = `http://127.0.0.1:${port}`;
console.log(`selftest server on ${base}`);

let pairing;
let redeemed;
let host;
let guest;

try {
  await check("health check", async () => {
    const r = await httpJson(base, "GET", "/healthz");
    assert.equal(r.status, 200);
    assert.equal(r.json.ok, true);
    assert.equal(r.json.service, "x-island-signaling");
  });

  await check("create pairing returns one-time token + QR payload", async () => {
    const r = await httpJson(base, "POST", "/v1/pairings", {
      body: { hostName: "Mac", hostPublicKey: HOST_KEY,
        guestScopes: ["view", "approve", "inject"] },
    });
    assert.equal(r.status, 201);
    pairing = r.json;
    assert.ok(pairing.pairingId && pairing.roomId && pairing.token && pairing.hostToken);
    const qr = JSON.parse(pairing.qrText);
    assert.equal(qr.type, "x-island-pairing");
    assert.equal(qr.token, pairing.token);
    assert.equal(qr.pairingId, pairing.pairingId);
  });

  await check("create pairing rejects missing host public key", async () => {
    const r = await httpJson(base, "POST", "/v1/pairings", { body: { hostName: "Mac" } });
    assert.equal(r.status, 400);
  });

  await check("poll requires host token and shows pending", async () => {
    const anon = await httpJson(base, "GET", `/v1/pairings/${pairing.pairingId}`);
    assert.equal(anon.status, 401);
    const r = await httpJson(base, "GET", `/v1/pairings/${pairing.pairingId}`, {
      token: pairing.hostToken,
    });
    assert.equal(r.status, 200);
    assert.equal(r.json.status, "pending");
    assert.equal(r.json.host.publicKey, HOST_KEY);
    assert.match(r.json.host.fingerprint, /^[0-9a-f]{64}$/);
  });

  await check("redeem with wrong token is 401 and does not burn the token", async () => {
    const r = await httpJson(base, "POST", `/v1/pairings/${pairing.pairingId}/redeem`, {
      body: { token: "wrong-token", deviceName: "Phone", devicePublicKey: DEVICE_KEY },
    });
    assert.equal(r.status, 401);
  });

  await check("redeem registers device public key", async () => {
    const r = await httpJson(base, "POST", `/v1/pairings/${pairing.pairingId}/redeem`, {
      body: { token: pairing.token, deviceName: "Phone", devicePublicKey: DEVICE_KEY },
    });
    assert.equal(r.status, 200);
    redeemed = r.json;
    assert.ok(redeemed.guestToken);
    assert.equal(redeemed.roomId, pairing.roomId);
    assert.equal(redeemed.host.publicKey, HOST_KEY);
    assert.equal(redeemed.device.publicKey, DEVICE_KEY);
    assert.match(redeemed.device.fingerprint, /^[0-9a-f]{64}$/);
  });

  await check("token is one-time: second redeem is 409", async () => {
    const r = await httpJson(base, "POST", `/v1/pairings/${pairing.pairingId}/redeem`, {
      body: { token: pairing.token, deviceName: "Other", devicePublicKey: DEVICE_KEY },
    });
    assert.equal(r.status, 409);
  });

  await check("host poll shows redeemed device", async () => {
    const r = await httpJson(base, "GET", `/v1/pairings/${pairing.pairingId}`, {
      token: pairing.hostToken,
    });
    assert.equal(r.json.status, "redeemed");
    assert.equal(r.json.device.name, "Phone");
  });

  await check("websocket rejects bad token and unknown room", async () => {
    await assert.rejects(
      connectWs(port, `/v1/rooms/${pairing.roomId}/ws?token=nope`),
      (err) => err.status === 401,
    );
    await assert.rejects(
      connectWs(port, `/v1/rooms/does-not-exist/ws?token=${pairing.hostToken}`),
      (err) => err.status === 404,
    );
  });

  await check("host joins room, welcome says peer absent", async () => {
    host = await connectWs(port, `/v1/rooms/${pairing.roomId}/ws?token=${pairing.hostToken}`);
    const welcome = await host.waitFor((m) => m.type === "welcome", "host welcome");
    assert.equal(welcome.role, "host");
    assert.equal(welcome.peerPresent, false);
  });

  await check("signal to offline peer errors (never queued)", async () => {
    host.send({ type: "signal", kind: "sdp-offer", id: "early-offer", payload: { sdp: "x" } });
    const err = await host.waitFor(
      (m) => m.type === "error" && m.id === "early-offer",
      "peer_offline error",
    );
    assert.equal(err.code, "peer_offline");
  });

  await check("status to offline peer is queued with ack", async () => {
    host.send({
      type: "status",
      kind: "approval-request",
      id: "appr-1",
      payload: { title: "Allow command?", requestId: "r1" },
    });
    const ack = await host.waitFor((m) => m.type === "ack" && m.id === "appr-1", "queued ack");
    assert.equal(ack.queued, true);
    assert.equal(ack.delivered, false);
  });

  await check("guest joins, gets queued status replayed, host sees peer-joined", async () => {
    guest = await connectWs(port, `/v1/rooms/${pairing.roomId}/ws?token=${redeemed.guestToken}`);
    const welcome = await guest.waitFor((m) => m.type === "welcome", "guest welcome");
    assert.equal(welcome.role, "guest");
    assert.equal(welcome.peerPresent, true);
    const replayed = await guest.waitFor(
      (m) => m.type === "status" && m.id === "appr-1",
      "replayed approval-request",
    );
    assert.equal(replayed.from, "host");
    assert.equal(replayed.replayed, true);
    assert.equal(replayed.payload.requestId, "r1");
    await host.waitFor((m) => m.type === "peer-joined" && m.role === "guest", "peer-joined");
  });

  await check("SDP offer guest->host and ICE host->guest are forwarded", async () => {
    guest.send({
      type: "signal",
      kind: "sdp-offer",
      id: "offer-1",
      payload: { sdp: "v=0 fake-offer", type: "offer" },
    });
    const offer = await host.waitFor((m) => m.type === "signal" && m.id === "offer-1", "offer");
    assert.equal(offer.from, "guest");
    assert.equal(offer.kind, "sdp-offer");
    assert.equal(offer.payload.sdp, "v=0 fake-offer");
    const ack = await guest.waitFor((m) => m.type === "ack" && m.id === "offer-1", "offer ack");
    assert.equal(ack.delivered, true);

    host.send({
      type: "signal",
      kind: "ice-candidate",
      id: "ice-1",
      payload: { candidate: "candidate:1 1 udp 1 192.0.2.1 9 typ host" },
    });
    const ice = await guest.waitFor((m) => m.type === "signal" && m.id === "ice-1", "ice");
    assert.equal(ice.from, "host");
    assert.match(ice.payload.candidate, /^candidate:/);
  });

  await check("status approval-result + progress forwarded live", async () => {
    guest.send({
      type: "status",
      kind: "approval-result",
      id: "appr-1-result",
      payload: { requestId: "r1", decision: "approved" },
    });
    const result = await host.waitFor(
      (m) => m.type === "status" && m.id === "appr-1-result",
      "approval-result",
    );
    assert.equal(result.payload.decision, "approved");

    host.send({ type: "status", kind: "progress", id: "prog-1", payload: { percent: 42 } });
    const progress = await guest.waitFor((m) => m.type === "status" && m.id === "prog-1", "progress");
    assert.equal(progress.payload.percent, 42);
  });

  await check("frame-chunk >8KB payload forwards (64KB cap), sessionId preserved", async () => {
    const data = "A".repeat(48 * 1024); // protocol slice ceiling, >> 8KB status cap
    host.send({
      v: 2, type: "status", kind: "frame-chunk", id: "chunk-1", sessionId: "sess-1",
      payload: { seq: 7, index: 0, count: 1, data },
    });
    const chunk = await guest.waitFor((m) => m.kind === "frame-chunk" && m.id === "chunk-1", "frame-chunk");
    assert.equal(chunk.from, "host");
    assert.equal(chunk.v, 2);
    assert.equal(chunk.sessionId, "sess-1");
    assert.equal(chunk.payload.data.length, 48 * 1024);
    const ack = await host.waitFor((m) => m.type === "ack" && m.id === "chunk-1", "chunk ack");
    assert.equal(ack.delivered, true);
  });

  await check("control + ack forward in status-kind and v2 envelope forms", async () => {
    guest.send({
      v: 2, type: "status", kind: "control", id: "ctl-1", sessionId: "sess-1",
      payload: { action: "injectText", text: "hello", submit: true },
    });
    const ctl = await host.waitFor((m) => m.kind === "control" && m.id === "ctl-1", "control injectText");
    assert.equal(ctl.payload.action, "injectText");
    assert.equal(ctl.sessionId, "sess-1");

    guest.send({ v: 2, type: "control", kind: "listWindows", id: "ctl-2", payload: {} });
    const ctl2 = await host.waitFor((m) => m.type === "control" && m.id === "ctl-2", "v2 control");
    assert.equal(ctl2.kind, "listWindows");

    guest.send({ v: 2, type: "ack", kind: "frame", id: "ack-7", sessionId: "sess-1", seq: 7 });
    const ack = await host.waitFor((m) => m.type === "ack" && m.kind === "frame", "frame ack");
    assert.equal(ack.seq, 7);
    assert.equal(ack.sessionId, "sess-1");
  });

  await check("frame-chunk payload over 64KB and control over 8KB are rejected", async () => {
    host.send({
      type: "status", kind: "frame-chunk", id: "chunk-big",
      payload: { seq: 8, index: 0, count: 1, data: "B".repeat(70 * 1024) },
    });
    const err = await host.waitFor((m) => m.type === "error" && m.id === "chunk-big", "chunk oversize");
    assert.equal(err.code, "payload_too_large");

    guest.send({
      type: "status", kind: "control", id: "ctl-big",
      payload: { action: "injectText", text: "x".repeat(9000) },
    });
    const err2 = await guest.waitFor((m) => m.type === "error" && m.id === "ctl-big", "control oversize");
    assert.equal(err2.code, "payload_too_large");
  });

  await check("invalid kind and oversize status payload are rejected, socket stays open", async () => {
    guest.send({ type: "signal", kind: "teleport", id: "bad-1", payload: {} });
    const err = await guest.waitFor((m) => m.type === "error" && m.id === "bad-1", "invalid kind");
    assert.equal(err.code, "invalid_kind");

    guest.send({
      type: "status",
      kind: "progress",
      id: "big-1",
      payload: { blob: "x".repeat(9000) },
    });
    const big = await guest.waitFor((m) => m.type === "error" && m.id === "big-1", "oversize");
    assert.equal(big.code, "payload_too_large");

    guest.send({ type: "ping", id: "p1" });
    const pong = await guest.waitFor((m) => m.type === "pong" && m.id === "p1", "pong");
    assert.ok(pong.ts);
  });

  await check("reconnect replaces the stale connection for the role", async () => {
    const host2 = await connectWs(port, `/v1/rooms/${pairing.roomId}/ws?token=${pairing.hostToken}`);
    const welcome = await host2.waitFor((m) => m.type === "welcome", "host2 welcome");
    assert.equal(welcome.peerPresent, true);
    await sleep(150);
    assert.equal(host.closed, true);
    host = host2;
  });

  await check("peer-left is delivered on disconnect", async () => {
    guest.close();
    await host.waitFor((m) => m.type === "peer-left" && m.role === "guest", "peer-left");
    host.close();
  });

  await check("cancelled pairing cannot be redeemed", async () => {
    const created = await httpJson(base, "POST", "/v1/pairings", {
      body: { hostPublicKey: HOST_KEY },
    });
    const cancelled = await httpJson(base, "DELETE", `/v1/pairings/${created.json.pairingId}`, {
      token: created.json.hostToken,
    });
    assert.equal(cancelled.json.status, "cancelled");
    const r = await httpJson(base, "POST", `/v1/pairings/${created.json.pairingId}/redeem`, {
      body: { token: created.json.token, devicePublicKey: DEVICE_KEY },
    });
    assert.equal(r.status, 410);
  });
} finally {
  await app.close();
}

// --- expiry -----------------------------------------------------------------

const expiring = createSignalingServer({ pairingTtlMs: 60, heartbeatMs: 60_000, sweepMs: 60_000 });
const expAddr = await expiring.listen(0);
const expBase = `http://127.0.0.1:${expAddr.port}`;
try {
  await check("expired pairing token is 410 and polls as expired", async () => {
    const created = await httpJson(expBase, "POST", "/v1/pairings", {
      body: { hostPublicKey: HOST_KEY },
    });
    assert.equal(created.status, 201);
    await sleep(120);
    const r = await httpJson(expBase, "POST", `/v1/pairings/${created.json.pairingId}/redeem`, {
      body: { token: created.json.token, devicePublicKey: DEVICE_KEY },
    });
    assert.equal(r.status, 410);
    assert.equal(r.json.error.code, "expired");
    const poll = await httpJson(expBase, "GET", `/v1/pairings/${created.json.pairingId}`, {
      token: created.json.hostToken,
    });
    assert.equal(poll.json.status, "expired");
  });
} finally {
  await expiring.close();
}

// --- rate limiting ------------------------------------------------------------

const limited = createSignalingServer({
  heartbeatMs: 60_000,
  sweepMs: 60_000,
  rateLimits: { createPairing: { limit: 2, windowMs: 60_000 } },
});
const limAddr = await limited.listen(0);
const limBase = `http://127.0.0.1:${limAddr.port}`;
try {
  await check("pairing creation is rate limited with 429 + Retry-After", async () => {
    for (let i = 0; i < 2; i++) {
      const r = await httpJson(limBase, "POST", "/v1/pairings", {
        body: { hostPublicKey: HOST_KEY },
      });
      assert.equal(r.status, 201);
    }
    const r = await httpJson(limBase, "POST", "/v1/pairings", {
      body: { hostPublicKey: HOST_KEY },
    });
    assert.equal(r.status, 429);
    assert.equal(r.json.error.code, "rate_limited");
    assert.ok(Number(r.headers.get("retry-after")) >= 1);
  });
} finally {
  await limited.close();
}

// --- frame-chunk rate bucket + live-only semantics ---------------------------

const framed = createSignalingServer({
  heartbeatMs: 60_000,
  sweepMs: 60_000,
  rateLimits: {
    wsMessage: { limit: 5, windowMs: 60_000 },
    wsFrameChunk: { limit: 50, windowMs: 60_000 },
  },
});
const frameAddr = await framed.listen(0);
const frameBase = `http://127.0.0.1:${frameAddr.port}`;
try {
  const created = await httpJson(frameBase, "POST", "/v1/pairings", {
    body: { hostPublicKey: HOST_KEY },
  });
  const fHost = await connectWs(
    frameAddr.port,
    `/v1/rooms/${created.json.roomId}/ws?token=${created.json.hostToken}`,
  );
  await fHost.waitFor((m) => m.type === "welcome", "frame host welcome");

  await check("frame-chunk to offline peer errors peer_offline (never queued)", async () => {
    fHost.send({
      type: "status", kind: "frame-chunk", id: "chunk-offline",
      payload: { seq: 1, index: 0, count: 1, data: "AAAA" },
    });
    const err = await fHost.waitFor(
      (m) => m.type === "error" && m.id === "chunk-offline",
      "chunk peer_offline",
    );
    assert.equal(err.code, "peer_offline");
    // injectText is guest-originated: a host sending it is a direction
    // violation, rejected before any queueing question arises.
    fHost.send({
      type: "status", kind: "control", id: "ctl-offline",
      payload: { action: "injectText", text: "stale" },
    });
    const err2 = await fHost.waitFor(
      (m) => m.type === "error" && m.id === "ctl-offline",
      "control forbidden_direction",
    );
    assert.equal(err2.code, "forbidden_direction");
  });

  const redeemed2 = await httpJson(
    frameBase, "POST", `/v1/pairings/${created.json.pairingId}/redeem`,
    { body: { token: created.json.token, devicePublicKey: DEVICE_KEY } },
  );
  const fGuest = await connectWs(
    frameAddr.port,
    `/v1/rooms/${created.json.roomId}/ws?token=${redeemed2.json.guestToken}`,
  );
  await fGuest.waitFor((m) => m.type === "welcome", "frame guest welcome");

  await check("frame chunks draw their own bucket, general bucket still enforced", async () => {
    // 20 chunks >> wsMessage limit of 5: all must deliver.
    for (let i = 0; i < 20; i++) {
      fHost.send({
        type: "status", kind: "frame-chunk", id: `fc-${i}`,
        payload: { seq: i, index: 0, count: 1, data: "AAAA" },
      });
    }
    await fGuest.waitFor((m) => m.kind === "frame-chunk" && m.id === "fc-19", "20th chunk");
    assert.equal(
      fGuest.messages.filter((m) => m.kind === "frame-chunk").length, 20,
      "no chunk may be rate-limited by the general bucket",
    );
    // General traffic from the same connection is still capped at 5/min:
    // 2 were spent above (offline chunk is frame-bucket; offline control +
    // these progress messages are general), so a rate_limited must appear.
    for (let i = 0; i < 8; i++) {
      fHost.send({ type: "status", kind: "progress", id: `gp-${i}`, payload: { percent: i } });
    }
    const err = await fHost.waitFor(
      (m) => m.type === "error" && m.code === "rate_limited",
      "general rate_limited",
    );
    assert.ok(err.id.startsWith("gp-"));
  });

  fHost.close();
  fGuest.close();
} finally {
  await framed.close();
}

// --- security regressions: direction, live-only queue, reclamation -------

const sec = createSignalingServer({ heartbeatMs: 60_000, sweepMs: 50, pairingTtlMs: 120 });
const secAddr = await sec.listen(0);
const secBase = `http://127.0.0.1:${secAddr.port}`;
try {
  const created = await httpJson(secBase, "POST", "/v1/pairings", {
    body: { hostPublicKey: HOST_KEY, guestScopes: ["view", "approve", "inject"] },
  });
  const redeemedSec = await httpJson(
    secBase, "POST", `/v1/pairings/${created.json.pairingId}/redeem`,
    { body: { token: created.json.token, devicePublicKey: DEVICE_KEY } },
  );
  const sGuest = await connectWs(
    secAddr.port, `/v1/rooms/${created.json.roomId}/ws?token=${redeemedSec.json.guestToken}`);
  await sGuest.waitFor((m) => m.type === "welcome", "sec guest welcome");

  await check("guest cannot forge host approval-request / frame-chunk", async () => {
    sGuest.send({ type: "status", kind: "approval-request", id: "forge-1",
      payload: { requestId: "x", title: "fake" } });
    const e1 = await sGuest.waitFor((m) => m.type === "error" && m.id === "forge-1", "forge-1");
    assert.equal(e1.code, "forbidden_direction");
    sGuest.send({ type: "status", kind: "frame-chunk", id: "forge-2",
      payload: { seq: 1, index: 0, count: 1, data: "AAAA" } });
    const e2 = await sGuest.waitFor((m) => m.type === "error" && m.id === "forge-2", "forge-2");
    assert.equal(e2.code, "forbidden_direction");
    // Host receipt kind is host-only too: guest cannot fake an approval receipt.
    sGuest.send({ type: "status", kind: "approval-resolved", id: "forge-3",
      payload: { requestId: "x", ok: true } });
    const e3 = await sGuest.waitFor((m) => m.type === "error" && m.id === "forge-3", "forge-3");
    assert.equal(e3.code, "forbidden_direction");
  });

  await check("approval-result and notice-wrapped injectText are never queued", async () => {
    // Host is offline: live decisions/injections must error, not replay later.
    sGuest.send({ type: "status", kind: "approval-result", id: "live-1",
      payload: { requestId: "r", envelope: { sig: "x" } } });
    const e1 = await sGuest.waitFor((m) => m.type === "error" && m.id === "live-1", "live-1");
    assert.equal(e1.code, "peer_offline");
    sGuest.send({ v: 2, type: "status", kind: "notice", id: "live-2",
      payload: { v: 2, type: "control", kind: "injectText", text: "stale injection" } });
    const e2 = await sGuest.waitFor((m) => m.type === "error" && m.id === "live-2", "live-2");
    assert.equal(e2.code, "peer_offline");
  });

  await check("expired unredeemed pairing reclaims its room", async () => {
    const short = await httpJson(secBase, "POST", "/v1/pairings", {
      body: { hostPublicKey: HOST_KEY },
    });
    assert.equal(short.status, 201);
    await sleep(400); // pairingTtlMs=120, sweepMs=50
    await assert.rejects(
      connectWs(secAddr.port, `/v1/rooms/${short.json.roomId}/ws?token=${short.json.hostToken}`),
      (e) => e.status === 404);
  });

  sGuest.close();
} finally {
  await sec.close();
}

// --- guest-token scopes (protocol v2.1) ---------------------------------------

const denials = [];
const scoped = createSignalingServer({
  heartbeatMs: 60_000, sweepMs: 60_000,
  onScopeDenied: (record) => denials.push(record),
});
const scopedAddr = await scoped.listen(0);
const scopedBase = `http://127.0.0.1:${scopedAddr.port}`;
async function scopedPair(grant, requested) {
  const created = await httpJson(scopedBase, "POST", "/v1/pairings", {
    body: { hostPublicKey: HOST_KEY, ...(grant ? { guestScopes: grant } : {}) },
  });
  assert.equal(created.status, 201, JSON.stringify(created.json));
  const redeemedScoped = await httpJson(
    scopedBase, "POST", `/v1/pairings/${created.json.pairingId}/redeem`,
    { body: { token: created.json.token, devicePublicKey: DEVICE_KEY,
        ...(requested ? { requestedScopes: requested } : {}) } });
  assert.equal(redeemedScoped.status, 200, JSON.stringify(redeemedScoped.json));
  const sHost = await connectWs(scopedAddr.port,
    `/v1/rooms/${created.json.roomId}/ws?token=${created.json.hostToken}`);
  const sGuest = await connectWs(scopedAddr.port,
    `/v1/rooms/${created.json.roomId}/ws?token=${redeemedScoped.json.guestToken}`);
  await sGuest.waitFor((m) => m.type === "welcome", "scoped guest welcome");
  return { created: created.json, redeemed: redeemedScoped.json, host: sHost, guest: sGuest };
}
try {
  await check("replacement page cannot inherit a previous display stream", async () => {
    const { created, redeemed, host, guest } = await scopedPair(["view"]);
    const first = await host.waitFor(m => m.type === "peer-joined", "first connection");
    const second = await connectWs(scopedAddr.port,
      `/v1/rooms/${created.roomId}/ws?token=${redeemed.guestToken}`);
    try {
      await second.waitFor(m => m.type === "welcome", "replacement welcome");
      const joined = await host.waitFor(m => m.type === "peer-joined" && m !== first, "replacement joined");
      assert.ok(first.guestConnection && joined.guestConnection !== first.guestConnection);
      function frame(id, guestConnection) {
        host.send({ type: "frame", kind: "frame-chunk", id, guestConnection,
          payload: { displayID: 91, seq: 1, index: 0, count: 1, data: "AQID" } });
      }
      frame("stale-display", first.guestConnection);
      frame("unbound-display", undefined);
      frame("fresh-display", joined.guestConnection);
      await second.waitFor(m => m.id === "fresh-display", "current display frame");
      assert.ok(!second.messages.some(m => ["stale-display", "unbound-display"].includes(m.id)));
    } finally { guest.close(); second.close(); host.close(); }
  });

  await check("legacy pairing without grant downgrades to view-only, redeem cannot escalate", async () => {
    const { created, redeemed: r, host: h, guest: g } =
      await scopedPair(null, ["view", "approve", "inject"]);
    assert.deepEqual(created.guestScopes, ["view"]);
    assert.equal(created.guestScopesSource, "legacy-minimal");
    assert.deepEqual(JSON.parse(created.qrText).guestScopes, ["view"]);
    assert.deepEqual(r.guestScopes, ["view"], "requested escalation must be intersected away");
    const welcome = g.messages.find((m) => m.type === "welcome");
    assert.deepEqual(welcome.guestScopes, ["view"]);

    g.send({ v: 2, type: "control", kind: "injectText", id: "sc-inject",
      payload: { text: "rm -rf", submit: true } });
    const e1 = await g.waitFor((m) => m.type === "error" && m.id === "sc-inject", "inject denied");
    assert.equal(e1.code, "forbidden_scope");
    assert.deepEqual(e1.requiredScopes, ["inject"]);
    assert.deepEqual(e1.grantedScopes, ["view"]);

    g.send({ type: "status", kind: "approval-result", id: "sc-approve",
      payload: { requestId: "r1", envelope: { payload: { kind: "approve" } } } });
    const e2 = await g.waitFor((m) => m.type === "error" && m.id === "sc-approve", "approve denied");
    assert.equal(e2.code, "forbidden_scope");

    // Notice-wrapped injection cannot smuggle past the scope gate either.
    g.send({ v: 2, type: "status", kind: "notice", id: "sc-wrap",
      payload: { v: 2, type: "control", kind: "injectText", text: "stale" } });
    const e3 = await g.waitFor((m) => m.type === "error" && m.id === "sc-wrap", "wrapped denied");
    assert.equal(e3.code, "forbidden_scope");

    // View traffic still flows, stamped with server-asserted scopes.
    g.send({ v: 2, type: "control", kind: "listWindows", id: "sc-list", payload: {} });
    const ctl = await h.waitFor((m) => m.type === "control" && m.id === "sc-list", "listWindows");
    assert.deepEqual(ctl.guestScopes, ["view"]);

    // Host cannot push approval cards to a view-only guest, frames are fine.
    h.send({ type: "status", kind: "approval-request", id: "sc-card",
      payload: { requestId: "r1", title: "Allow?" } });
    const e4 = await h.waitFor((m) => m.type === "error" && m.id === "sc-card", "card denied");
    assert.equal(e4.code, "forbidden_scope");
    h.send({ type: "status", kind: "frame-chunk", id: "sc-frame",
      payload: { seq: 1, index: 0, count: 1, data: "AAAA" } });
    await g.waitFor((m) => m.kind === "frame-chunk" && m.id === "sc-frame", "frame flows");

    // Audit trail: every denial recorded, no payload/token in the record.
    assert.equal(denials.length, 4);
    assert.ok(denials.every((d) => d.granted.join() === "view" && !("payload" in d)));
    assert.equal(scoped.stats().scopeDenials, 4);
    h.close(); g.close();
  });

  await check("approve-only guest: decisions flow, text-carrying answer and frames do not", async () => {
    const { redeemed: r, host: h, guest: g } =
      await scopedPair(["approve"], ["approve", "inject", "view"]);
    assert.deepEqual(r.guestScopes, ["approve"]);

    g.send({ type: "status", kind: "approval-result", id: "ap-ok",
      payload: { requestId: "r1", envelope: { payload: { kind: "approve" } } } });
    await h.waitFor((m) => m.kind === "approval-result" && m.id === "ap-ok", "decision flows");

    // answer + text would inject on the host: needs inject on top of approve.
    g.send({ type: "status", kind: "approval-result", id: "ap-text",
      payload: { requestId: "r1",
        envelope: { payload: { kind: "answer", text: "yes\n" } } } });
    const e1 = await g.waitFor((m) => m.type === "error" && m.id === "ap-text", "answer-text denied");
    assert.equal(e1.code, "forbidden_scope");
    assert.deepEqual(e1.requiredScopes, ["approve", "inject"]);

    g.send({ v: 2, type: "control", kind: "listWindows", id: "ap-list", payload: {} });
    const e2 = await g.waitFor((m) => m.type === "error" && m.id === "ap-list", "list denied");
    assert.equal(e2.code, "forbidden_scope");

    h.send({ type: "status", kind: "approval-request", id: "ap-card",
      payload: { requestId: "r2", title: "Allow?" } });
    await g.waitFor((m) => m.kind === "approval-request" && m.id === "ap-card", "card flows");
    h.send({ type: "status", kind: "frame-chunk", id: "ap-frame",
      payload: { seq: 1, index: 0, count: 1, data: "AAAA" } });
    const e3 = await h.waitFor((m) => m.type === "error" && m.id === "ap-frame", "frame denied");
    assert.equal(e3.code, "forbidden_scope");
    h.close(); g.close();
  });

  await check("guest self-restriction at redeem narrows a full grant", async () => {
    const { redeemed: r, host: h, guest: g } =
      await scopedPair(["view", "approve", "inject"], ["view"]);
    assert.deepEqual(r.guestScopes, ["view"]);
    assert.deepEqual(r.grantedGuestScopes, ["view", "approve", "inject"]);
    g.send({ v: 2, type: "control", kind: "injectText", id: "sr-inject",
      payload: { text: "x" } });
    const e = await g.waitFor((m) => m.type === "error" && m.id === "sr-inject", "inject denied");
    assert.equal(e.code, "forbidden_scope");
    // Host poll reports the effective (narrowed) scopes for mac-host enforcement.
    const poll = await httpJson(scopedBase, "GET", `/v1/pairings/${r.pairingId}`,
      { token: (await httpJson(scopedBase, "POST", "/v1/pairings",
          { body: { hostPublicKey: HOST_KEY } })).json.hostToken });
    assert.equal(poll.status, 401, "another pairing's host token must not read this one");
    h.close(); g.close();
  });

  await check("injectKey/pointer need inject scope, relay live, host cannot forge them", async () => {
    const view = await scopedPair(["view"], null);
    view.guest.send({ v: 2, type: "control", kind: "injectKey", id: "vk-key",
      payload: { key: "escape", modifiers: [] } });
    const e1 = await view.guest.waitFor(
      (m) => m.type === "error" && m.id === "vk-key", "injectKey denied");
    assert.equal(e1.code, "forbidden_scope");
    assert.deepEqual(e1.requiredScopes, ["inject"]);
    // PWA room form: status/control wrapping the v2 control envelope.
    view.guest.send({ v: 2, type: "status", kind: "control", id: "vk-ptr",
      payload: { v: 2, type: "control", kind: "pointer",
        payload: { kind: "click", button: "left" } } });
    const e2 = await view.guest.waitFor(
      (m) => m.type === "error" && m.id === "vk-ptr", "pointer denied");
    assert.equal(e2.code, "forbidden_scope");
    view.host.close(); view.guest.close();

    const full = await scopedPair(["view", "inject"], null);
    full.guest.send({ v: 2, type: "control", kind: "injectKey", id: "ik-1",
      payload: { key: "c", modifiers: ["command"] } });
    const key = await full.host.waitFor(
      (m) => m.kind === "injectKey" && m.id === "ik-1", "injectKey relayed");
    assert.equal(key.payload.key, "c");
    full.guest.send({ v: 2, type: "status", kind: "control", id: "pt-1",
      payload: { v: 2, type: "control", kind: "pointer",
        payload: { kind: "move", dx: 12, dy: -4 } } });
    const ptr = await full.host.waitFor(
      (m) => m.kind === "control" && m.id === "pt-1", "pointer relayed");
    assert.equal(ptr.payload.kind, "pointer");
    assert.equal(ptr.payload.payload.dx, 12);
    // Direction: pointer/injectKey are guest-originated only.
    full.host.send({ v: 2, type: "control", kind: "pointer", id: "pt-forge",
      payload: { kind: "click", button: "left" } });
    const e3 = await full.host.waitFor(
      (m) => m.type === "error" && m.id === "pt-forge", "host pointer rejected");
    assert.equal(e3.code, "forbidden_direction");
    full.host.close(); full.guest.close();
  });

  await check("pointer stream draws its own rate bucket, never starves control", async () => {
    const limited = createSignalingServer({
      heartbeatMs: 60_000, sweepMs: 60_000,
      rateLimits: {
        wsMessage: { limit: 2, windowMs: 60_000 },
        wsPointer: { limit: 100, windowMs: 60_000 },
      },
    });
    const addr = await limited.listen(0);
    const base = `http://127.0.0.1:${addr.port}`;
    try {
      const created = await httpJson(base, "POST", "/v1/pairings", {
        body: { hostPublicKey: HOST_KEY, guestScopes: ["view", "inject"] },
      });
      const redeemed = await httpJson(
        base, "POST", `/v1/pairings/${created.json.pairingId}/redeem`,
        { body: { token: created.json.token, devicePublicKey: DEVICE_KEY } });
      assert.equal(redeemed.status, 200, JSON.stringify(redeemed.json));
      const h = await connectWs(addr.port,
        `/v1/rooms/${created.json.roomId}/ws?token=${created.json.hostToken}`);
      const g = await connectWs(addr.port,
        `/v1/rooms/${created.json.roomId}/ws?token=${redeemed.json.guestToken}`);
      await g.waitFor((m) => m.type === "welcome", "limited guest welcome");
      // Five pointer moves (PWA room form) all relay despite the
      // 2/min general bucket: they draw from wsPointer instead.
      for (let i = 0; i < 5; i++) {
        g.send({ v: 2, type: "status", kind: "control", id: `mv-${i}`,
          payload: { v: 2, type: "control", kind: "pointer",
            payload: { kind: "move", dx: 3, dy: 0 } } });
      }
      await h.waitFor((m) => m.id === "mv-4", "pointer flood relayed");
      // General control still has its full bucket afterwards...
      g.send({ v: 2, type: "control", kind: "injectKey", id: "lk-1",
        payload: { key: "tab", modifiers: [] } });
      await h.waitFor((m) => m.id === "lk-1", "key after pointer flood");
      g.send({ v: 2, type: "control", kind: "injectKey", id: "lk-2",
        payload: { key: "tab", modifiers: [] } });
      await h.waitFor((m) => m.id === "lk-2", "second key relayed");
      // ...and the general bucket still bounds non-pointer traffic.
      g.send({ v: 2, type: "control", kind: "injectKey", id: "lk-3",
        payload: { key: "tab", modifiers: [] } });
      const e = await g.waitFor(
        (m) => m.type === "error" && m.id === "lk-3", "general bucket bounds keys");
      assert.equal(e.code, "rate_limited");
      h.close(); g.close();
    } finally {
      await limited.close();
    }
  });

  await check("invalid scope grants are 400 and do not burn the pairing token", async () => {
    const bad = await httpJson(scopedBase, "POST", "/v1/pairings", {
      body: { hostPublicKey: HOST_KEY, guestScopes: ["view", "root"] },
    });
    assert.equal(bad.status, 400);
    const created = await httpJson(scopedBase, "POST", "/v1/pairings", {
      body: { hostPublicKey: HOST_KEY, guestScopes: "view approve" },
    });
    assert.equal(created.status, 201);
    assert.deepEqual(created.json.guestScopes, ["view", "approve"]);
    const badRedeem = await httpJson(
      scopedBase, "POST", `/v1/pairings/${created.json.pairingId}/redeem`,
      { body: { token: created.json.token, devicePublicKey: DEVICE_KEY,
          requestedScopes: ["everything"] } });
    assert.equal(badRedeem.status, 400);
    const goodRedeem = await httpJson(
      scopedBase, "POST", `/v1/pairings/${created.json.pairingId}/redeem`,
      { body: { token: created.json.token, devicePublicKey: DEVICE_KEY } });
    assert.equal(goodRedeem.status, 200, "token must survive the invalid redeem");
    assert.deepEqual(goodRedeem.json.guestScopes, ["view", "approve"]);
  });
} finally {
  await scoped.close();
}


// --- protocol v2.2: attachment / follow / devices ---------------------------

const v22 = createSignalingServer({ heartbeatMs: 60_000, sweepMs: 60_000 });
const v22Addr = await v22.listen(0);
const v22Base = `http://127.0.0.1:${v22Addr.port}`;
async function v22Pair(grant, deviceName) {
  const created = await httpJson(v22Base, "POST", "/v1/pairings", {
    body: { hostName: "Mac", hostPublicKey: HOST_KEY, guestScopes: grant },
  });
  assert.equal(created.status, 201, JSON.stringify(created.json));
  const redeemedV22 = await httpJson(
    v22Base, "POST", `/v1/pairings/${created.json.pairingId}/redeem`,
    { body: { token: created.json.token, deviceName,
        devicePublicKey: DEVICE_KEY } });
  assert.equal(redeemedV22.status, 200, JSON.stringify(redeemedV22.json));
  const h = await connectWs(v22Addr.port,
    `/v1/rooms/${created.json.roomId}/ws?token=${created.json.hostToken}`);
  const g = await connectWs(v22Addr.port,
    `/v1/rooms/${created.json.roomId}/ws?token=${redeemedV22.json.guestToken}`);
  await g.waitFor((m) => m.type === "welcome", "v22 guest welcome");
  return { created: created.json, redeemed: redeemedV22.json, host: h, guest: g };
}
try {
  await check("v2.2 attachment chunks relay with size/shape bounds, never queued", async () => {
    const { host: h, guest: g } = await v22Pair(["view", "inject"], "Phone A");
    const data = Buffer.alloc(32 * 1024, 7).toString("base64");
    g.send({ v: 2, type: "control", kind: "attachment-begin", id: "att-begin",
      payload: { attachmentId: "a1", name: "shot.png", mime: "image/png",
        totalBytes: 32 * 1024 + 5, count: 2, delivery: "paste",
        sha256: "0".repeat(64), sessionId: "sess-1" } });
    const begin = await h.waitFor((m) => m.kind === "attachment-begin", "begin relayed");
    assert.equal(begin.payload.totalBytes, 32 * 1024 + 5);
    g.send({ v: 2, type: "control", kind: "attachment-chunk", id: "att-c0",
      payload: { attachmentId: "a1", index: 0, count: 2, data } });
    const chunk = await h.waitFor((m) => m.kind === "attachment-chunk", "chunk relayed");
    assert.equal(chunk.payload.data.length, data.length);
    // Oversize declaration and bad mime are rejected before relay.
    g.send({ v: 2, type: "control", kind: "attachment-begin", id: "att-big",
      payload: { attachmentId: "a2", mime: "image/png",
        totalBytes: 9 * 1024 * 1024, count: 288 } });
    const e1 = await g.waitFor((m) => m.type === "error" && m.id === "att-big", "oversize denied");
    assert.equal(e1.code, "invalid_payload");
    g.send({ v: 2, type: "control", kind: "attachment-begin", id: "att-mime",
      payload: { attachmentId: "a3", mime: "application/pdf",
        totalBytes: 100, count: 1 } });
    const e2 = await g.waitFor((m) => m.type === "error" && m.id === "att-mime", "mime denied");
    assert.equal(e2.code, "invalid_payload");
    // Host cannot forge guest attachment traffic.
    h.send({ v: 2, type: "control", kind: "attachment-chunk", id: "att-forge",
      payload: { attachmentId: "a1", index: 1, count: 2, data: "AAAA" } });
    const e3 = await h.waitFor((m) => m.type === "error" && m.id === "att-forge", "forge denied");
    assert.equal(e3.code, "forbidden_direction");
    h.close(); g.close();
  });

  await check("v2.2 attachment needs inject scope; follow/listDevices need view", async () => {
    const { host: h, guest: g } = await v22Pair(["view"], "Tablet");
    g.send({ v: 2, type: "control", kind: "attachment-begin", id: "att-scope",
      payload: { attachmentId: "a1", mime: "image/png", totalBytes: 10, count: 1 } });
    const e = await g.waitFor((m) => m.type === "error" && m.id === "att-scope", "scope denied");
    assert.equal(e.code, "forbidden_scope");
    assert.deepEqual(e.requiredScopes, ["inject"]);
    g.send({ v: 2, type: "control", kind: "follow-task", id: "fol-1",
      payload: { windowID: 42, categories: ["completion", "approval"] } });
    await h.waitFor((m) => m.kind === "follow-task" && m.id === "fol-1", "follow relayed");
    g.send({ v: 2, type: "control", kind: "follow-task", id: "fol-bad",
      payload: { windowID: 42, categories: ["everything"] } });
    const e2 = await g.waitFor((m) => m.type === "error" && m.id === "fol-bad", "bad category");
    assert.equal(e2.code, "invalid_payload");
    g.send({ v: 2, type: "control", kind: "listDevices", id: "dev-1", payload: {} });
    await h.waitFor((m) => m.kind === "listDevices" && m.id === "dev-1", "listDevices relayed");
    h.close(); g.close();
  });

  await check("v2.2 task-event pushes are category scope-gated", async () => {
    const { host: h, guest: g } = await v22Pair(["view"], "Watch");
    h.send({ type: "status", kind: "task-event", id: "te-done",
      payload: { category: "completion", windowID: 42, title: "done" } });
    await g.waitFor((m) => m.kind === "task-event" && m.id === "te-done", "completion flows");
    h.send({ type: "status", kind: "task-event", id: "te-appr",
      payload: { category: "approval", windowID: 42, title: "approve?" } });
    const e = await h.waitFor((m) => m.type === "error" && m.id === "te-appr", "approval gated");
    assert.equal(e.code, "forbidden_scope");
    assert.deepEqual(e.requiredScopes, ["approve"]);
    h.send({ type: "status", kind: "task-event", id: "te-bad",
      payload: { category: "spam", title: "x" } });
    const e2 = await h.waitFor((m) => m.type === "error" && m.id === "te-bad", "bad category");
    assert.equal(e2.code, "invalid_payload");
    h.close(); g.close();
  });

  await check("v2.2 device registry: list sanitized, revoke kills guest token", async () => {
    const a = await v22Pair(["view", "approve", "inject"], "Phone A2");
    const b = await v22Pair(["view"], "iPad B");
    const anon = await httpJson(v22Base, "GET", "/v1/devices");
    assert.equal(anon.status, 401);
    const list = await httpJson(v22Base, "GET", "/v1/devices",
      { token: a.created.hostToken });
    assert.equal(list.status, 200);
    const mine = list.json.devices.filter((d) => d.name === "Phone A2" || d.name === "iPad B");
    assert.equal(mine.length, 2, "both devices under the same host key are listed");
    const phoneA = mine.find((d) => d.name === "Phone A2");
    assert.equal(phoneA.isCurrent, true);
    assert.deepEqual(phoneA.guestScopes, ["view", "approve", "inject"]);
    assert.ok(phoneA.fingerprintShort.length === 16);
    assert.ok(!JSON.stringify(list.json).includes(a.redeemed.guestToken),
      "guest token must never appear in the device list");
    assert.ok(!JSON.stringify(list.json).includes(DEVICE_KEY),
      "device public key must never appear in the device list");
    // Revoke iPad B with Phone A2's pairing host token (same host group).
    const revoked = await httpJson(v22Base, "POST",
      `/v1/devices/${b.created.pairingId}/revoke`, { token: a.created.hostToken });
    assert.equal(revoked.status, 200);
    assert.equal(revoked.json.device.status, "revoked");
    await sleep(150);
    assert.equal(b.guest.closed, true, "revoked guest socket is closed (4004)");
    await assert.rejects(
      connectWs(v22Addr.port,
        `/v1/rooms/${b.created.roomId}/ws?token=${b.redeemed.guestToken}`),
      "revoked guest token must not rejoin");
    // Idempotent, and unknown/other-host ids are 404 without leaking.
    const again = await httpJson(v22Base, "POST",
      `/v1/devices/${b.created.pairingId}/revoke`, { token: a.created.hostToken });
    assert.equal(again.json.changed, false);
    const missing = await httpJson(v22Base, "POST",
      "/v1/devices/nope/revoke", { token: a.created.hostToken });
    assert.equal(missing.status, 404);
    // Self-revoke with the guest token revokes only itself.
    const self = await httpJson(v22Base, "POST", "/v1/devices/self/revoke",
      { token: a.redeemed.guestToken });
    assert.equal(self.status, 200);
    assert.equal(self.json.device.status, "revoked");
    a.host.close(); a.guest.close(); b.host.close(); b.guest.close();
  });
} finally {
  await v22.close();
}

console.log(`\nselftest passed: ${passed} checks`);
