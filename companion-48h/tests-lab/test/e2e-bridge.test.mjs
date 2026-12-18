// End-to-end bridge simulation (protocol v2 acceptance, sandbox side):
// real signaling server + simulated host client + simulated guest/PWA client.
//
//   host creates pairing -> host joins room -> guest redeems -> guest joins
//   -> host sends approval-request -> host sends frame-chunk slices of a
//   synthetic JPEG -> guest reassembles, checks JPEG magic, sends frame ack
//   -> guest sends HS256-signed approval decision (sessionId bound)
//   -> host verifies signature + replay guard -> guest sends injectText
//   control -> host replies injected receipt.
//
// This pins the wire contract between signaling/, approval/ signing and the
// two clients. TCC grants and a real phone scan stay on the manual checklist;
// nothing here pretends to cover them. Clean-room, zero dependencies.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import crypto from 'node:crypto';
import { createSignalingServer } from '../../signaling/server.mjs';
import { signEnvelope, verifyEnvelope, ReplayGuard } from '../../approval/src/signing.mjs';

const SESSION_ID = 'agent-session-42';
const REQUEST_ID = 'req-approve-1';
const FRAME_SEQ = 42;

function publicKeyB64() {
  const { publicKey } = crypto.generateKeyPairSync('ed25519');
  return publicKey.export({ type: 'spki', format: 'der' }).toString('base64');
}

async function httpJson(base, method, path, { body, token } = {}) {
  const res = await fetch(base + path, {
    method,
    headers: {
      ...(body !== undefined ? { 'content-type': 'application/json' } : {}),
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, json: text ? JSON.parse(text) : null };
}

// --- minimal masked WebSocket client (RFC 6455 subset) ---------------------

function encodeClientFrame(opcode, payload) {
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(String(payload), 'utf8');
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
    const socket = net.connect(port, '127.0.0.1');
    const key = crypto.randomBytes(16).toString('base64');
    let buffer = Buffer.alloc(0);
    let handshaken = false;
    const messages = [];
    const waiters = [];

    const client = {
      messages,
      send(obj) { socket.write(encodeClientFrame(0x1, JSON.stringify(obj))); },
      close() {
        try { socket.write(encodeClientFrame(0x8, Buffer.alloc(0))); } catch { /* ignore */ }
        socket.end();
      },
      waitFor(predicate, label = 'message', timeoutMs = 5000) {
        const found = messages.find(predicate);
        if (found) return Promise.resolve(found);
        return new Promise((res, rej) => {
          const timer = setTimeout(
            () => rej(new Error(`timeout waiting for ${label}; got kinds=${JSON.stringify(messages.map((m) => `${m.type}/${m.kind ?? ''}/${m.id ?? ''}`))}`)),
            timeoutMs,
          );
          waiters.push({ predicate, res: (m) => { clearTimeout(timer); res(m); } });
        });
      },
    };

    socket.on('connect', () => {
      socket.write(
        `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nUpgrade: websocket\r\n` +
          `Connection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`,
      );
    });
    socket.on('error', (err) => { if (!handshaken) reject(err); });
    socket.on('data', (chunk) => {
      buffer = buffer.length ? Buffer.concat([buffer, chunk]) : chunk;
      if (!handshaken) {
        const end = buffer.indexOf('\r\n\r\n');
        if (end === -1) return;
        const head = buffer.subarray(0, end).toString('utf8');
        const status = Number(head.split(' ')[1]);
        if (status !== 101) {
          socket.destroy();
          return reject(new Error(`upgrade rejected: ${head.split('\r\n')[0]}`));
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
          socket.end();
        } else if (opcode === 0x1) {
          const msg = JSON.parse(payload.toString('utf8'));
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

// Synthetic JPEG: real SOI/APP0/EOI markers around deterministic filler.
// ~110 KB so it needs several frame-chunk slices at the protocol ceiling
// (48 KB base64 data per chunk => 36 KB raw per slice).
function syntheticJpeg(bytes = 110_000) {
  const buf = Buffer.alloc(bytes);
  for (let i = 0; i < bytes; i++) buf[i] = (i * 31 + 7) & 0xff;
  buf[0] = 0xff; buf[1] = 0xd8; // SOI
  buf[2] = 0xff; buf[3] = 0xe0; // APP0
  buf[bytes - 2] = 0xff; buf[bytes - 1] = 0xd9; // EOI
  return buf;
}

// --- shared state across the sequential steps --------------------------------

let app;
let port;
let base;
let pairing;
let redeemed;
let host;
let guest;
let decisionEnvelope;
const replayGuard = new ReplayGuard();

before(async () => {
  app = createSignalingServer({ heartbeatMs: 60_000, sweepMs: 60_000 });
  ({ port } = await app.listen(0));
  base = `http://127.0.0.1:${port}`;
});

after(async () => {
  host?.close();
  guest?.close();
  await app.close();
});

test('e2e bridge: pairing -> frame -> ack -> signed decision -> inject', async (t) => {
  await t.test('host creates pairing, joins room, peer absent', async () => {
    const r = await httpJson(base, 'POST', '/v1/pairings', {
      // v2.1 scope: full flow needs explicit grant (legacy default is view-only)
      body: { hostName: 'Mac', hostPublicKey: publicKeyB64(),
        guestScopes: ['view', 'approve', 'inject'] },
    });
    assert.equal(r.status, 201);
    pairing = r.json;
    assert.ok(pairing.pairingId && pairing.roomId && pairing.token && pairing.hostToken);
    const qr = JSON.parse(pairing.qrText);
    assert.equal(qr.token, pairing.token, 'QR payload carries the one-time token');

    host = await connectWs(port, `/v1/rooms/${pairing.roomId}/ws?token=${pairing.hostToken}`);
    const welcome = await host.waitFor((m) => m.type === 'welcome', 'host welcome');
    assert.equal(welcome.role, 'host');
    assert.equal(welcome.roomId, pairing.roomId);
    assert.equal(welcome.peerPresent, false);
  });

  await t.test('guest redeems pairing and joins room, host sees peer-joined', async () => {
    const r = await httpJson(base, 'POST', `/v1/pairings/${pairing.pairingId}/redeem`, {
      body: { token: pairing.token, deviceName: 'Phone', devicePublicKey: publicKeyB64() },
    });
    assert.equal(r.status, 200);
    redeemed = r.json;
    assert.ok(redeemed.guestToken);
    assert.equal(redeemed.roomId, pairing.roomId);
    assert.match(redeemed.device.fingerprint, /^[0-9a-f]{64}$/);

    guest = await connectWs(port, `/v1/rooms/${pairing.roomId}/ws?token=${redeemed.guestToken}`);
    const welcome = await guest.waitFor((m) => m.type === 'welcome', 'guest welcome');
    assert.equal(welcome.role, 'guest');
    assert.equal(welcome.peerPresent, true);
    await host.waitFor((m) => m.type === 'peer-joined' && m.role === 'guest', 'host peer-joined');
  });

  await t.test('host approval-request reaches guest with sessionId intact', async () => {
    host.send({
      v: 2, type: 'status', kind: 'approval-request', id: 'msg-appr-req',
      sessionId: SESSION_ID, ts: Date.now(),
      payload: {
        requestId: REQUEST_ID, sessionId: SESSION_ID,
        title: '允许执行 npm test？', risk: 'medium',
      },
    });
    const msg = await guest.waitFor(
      (m) => m.kind === 'approval-request' && m.id === 'msg-appr-req', 'approval-request',
    );
    assert.equal(msg.from, 'host');
    assert.equal(msg.v, 2);
    assert.equal(msg.sessionId, SESSION_ID);
    assert.equal(msg.payload.requestId, REQUEST_ID);
    assert.equal(msg.payload.sessionId, SESSION_ID);
    const ack = await host.waitFor((m) => m.type === 'ack' && m.id === 'msg-appr-req', 'relay ack');
    assert.equal(ack.delivered, true);
    assert.equal(ack.queued, false);
  });

  await t.test('host frame-chunk slices reassemble on guest into the same JPEG', async () => {
    const jpeg = syntheticJpeg();
    const rawSlice = 36 * 1024; // -> 48 KB base64, the protocol chunk ceiling
    const count = Math.ceil(jpeg.length / rawSlice);
    assert.ok(count >= 3, `expected a multi-chunk frame, got count=${count}`);

    for (let index = 0; index < count; index++) {
      const data = jpeg.subarray(index * rawSlice, (index + 1) * rawSlice).toString('base64');
      assert.ok(data.length <= 48 * 1024, 'chunk data within protocol ceiling');
      host.send({
        v: 2, type: 'status', kind: 'frame-chunk', id: `chunk-${FRAME_SEQ}-${index}`,
        sessionId: SESSION_ID, ts: Date.now(),
        payload: { seq: FRAME_SEQ, index, count, data, width: 1280, height: 800 },
      });
    }

    // Guest-side reassembly keyed by seq, tolerant of arrival order.
    const parts = new Map();
    for (let index = 0; index < count; index++) {
      const chunk = await guest.waitFor(
        (m) => m.kind === 'frame-chunk' && m.payload?.seq === FRAME_SEQ && m.payload?.index === index,
        `frame-chunk ${index}/${count}`,
      );
      assert.equal(chunk.from, 'host');
      assert.equal(chunk.sessionId, SESSION_ID);
      assert.equal(chunk.payload.count, count);
      parts.set(chunk.payload.index, Buffer.from(chunk.payload.data, 'base64'));
    }
    const frame = Buffer.concat([...Array(count).keys()].map((i) => parts.get(i)));
    assert.equal(frame.length, jpeg.length);
    assert.ok(frame.equals(jpeg), 'reassembled frame is byte-identical');
    assert.equal(frame[0], 0xff); assert.equal(frame[1], 0xd8); // JPEG SOI magic
    assert.equal(frame[2], 0xff); assert.equal(frame[3], 0xe0); // APP0
    assert.equal(frame[frame.length - 2], 0xff);
    assert.equal(frame[frame.length - 1], 0xd9); // EOI

    for (let index = 0; index < count; index++) {
      const ack = await host.waitFor(
        (m) => m.type === 'ack' && m.id === `chunk-${FRAME_SEQ}-${index}`, `chunk relay ack ${index}`,
      );
      assert.equal(ack.delivered, true);
    }
  });

  await t.test('guest frame ack reaches host bound to seq + sessionId', async () => {
    guest.send({
      v: 2, type: 'ack', kind: 'frame', id: 'msg-frame-ack',
      sessionId: SESSION_ID, seq: FRAME_SEQ, ts: Date.now(),
    });
    const ack = await host.waitFor(
      (m) => m.type === 'ack' && m.kind === 'frame' && m.id === 'msg-frame-ack', 'frame ack',
    );
    assert.equal(ack.from, 'guest');
    assert.equal(ack.seq, FRAME_SEQ);
    assert.equal(ack.sessionId, SESSION_ID);
  });

  await t.test('guest HS256-signed decision verifies on host, session-bound', async () => {
    // Protocol v2: HS256 key derived from the pairing QR token (host created
    // it, guest scanned it; guestToken is never visible to the host).
    // Raw 32-byte SHA-256(pairing token), matching the PWA derivation.
    const key = crypto.createHash('sha256').update(pairing.token).digest();
    const kid = redeemed.device.fingerprint.slice(0, 16);
    decisionEnvelope = signEnvelope(
      { requestId: REQUEST_ID, sessionId: SESSION_ID, kind: 'approve' },
      { alg: 'HS256', kid, key },
    );
    assert.equal(decisionEnvelope.alg, 'HS256');
    assert.equal(decisionEnvelope.kid, kid);

    // Room-degraded form the PWA actually sends: signed envelope plus plain
    // mirror fields; the host trusts only the verified envelope payload.
    guest.send({
      v: 2, type: 'status', kind: 'approval-result', id: 'msg-decision',
      sessionId: SESSION_ID, ts: Date.now(),
      payload: {
        requestId: REQUEST_ID, sessionId: SESSION_ID, kind: 'approve',
        decision: 'approved', envelope: decisionEnvelope,
      },
    });
    const msg = await host.waitFor(
      (m) => m.kind === 'approval-result' && m.id === 'msg-decision', 'approval-result',
    );
    assert.equal(msg.from, 'guest');
    assert.equal(msg.sessionId, SESSION_ID);

    assert.equal(msg.payload.envelope.sig, decisionEnvelope.sig);
    const payload = verifyEnvelope(msg.payload.envelope, { keys: { [kid]: key }, replayGuard });
    assert.equal(payload.requestId, REQUEST_ID);
    assert.equal(payload.sessionId, SESSION_ID, 'decision lands on its own session');
    assert.equal(payload.kind, 'approve');
  });

  await t.test('replayed decision is rejected by host and reported, not silent', async () => {
    const key = crypto.createHash('sha256').update(pairing.token).digest();
    const kid = redeemed.device.fingerprint.slice(0, 16);
    guest.send({
      v: 2, type: 'status', kind: 'approval-result', id: 'msg-decision-replay',
      sessionId: SESSION_ID, ts: Date.now(),
      payload: { requestId: REQUEST_ID, sessionId: SESSION_ID, kind: 'approve', envelope: decisionEnvelope },
    });
    const msg = await host.waitFor(
      (m) => m.kind === 'approval-result' && m.id === 'msg-decision-replay', 'replayed decision',
    );
    assert.throws(
      () => verifyEnvelope(msg.payload.envelope, { keys: { [kid]: key }, replayGuard }),
      (err) => err.code === 'replay',
    );
    // Host reports the rejection back instead of dropping it silently.
    host.send({
      v: 2, type: 'status', kind: 'notice', id: 'msg-decision-rejected',
      sessionId: SESSION_ID,
      payload: { code: 'replay', requestId: REQUEST_ID, sessionId: SESSION_ID },
    });
    const notice = await guest.waitFor(
      (m) => m.kind === 'notice' && m.id === 'msg-decision-rejected', 'rejection notice',
    );
    assert.equal(notice.payload.code, 'replay');

    // Tampering with the signed payload breaks the signature.
    const tampered = structuredClone(decisionEnvelope);
    tampered.payload.kind = 'deny';
    assert.throws(
      () => verifyEnvelope(tampered, { keys: { [kid]: key } }),
      (err) => err.code === 'bad_signature',
    );
  });

  await t.test('guest injectText control reaches host, injected receipt returns', async () => {
    const text = '继续，跑测试';
    // v2 envelope form the PWA sends; the status-kind control form is
    // covered by the signaling selftest.
    guest.send({
      v: 2, type: 'control', kind: 'injectText', id: 'msg-inject',
      sessionId: SESSION_ID, ts: Date.now(),
      payload: { text, submit: true, sessionId: SESSION_ID },
    });
    const ctl = await host.waitFor(
      (m) => m.type === 'control' && m.kind === 'injectText' && m.id === 'msg-inject',
      'injectText control',
    );
    assert.equal(ctl.from, 'guest');
    assert.equal(ctl.sessionId, SESSION_ID);
    assert.equal(ctl.payload.text, text);
    assert.equal(ctl.payload.submit, true);

    host.send({
      v: 2, type: 'control', kind: 'injected', id: 'msg-injected',
      sessionId: SESSION_ID, ts: Date.now(),
      payload: { ok: true, chars: [...text].length },
    });
    const receipt = await guest.waitFor(
      (m) => m.type === 'control' && m.kind === 'injected' && m.id === 'msg-injected',
      'injected receipt',
    );
    assert.equal(receipt.from, 'host');
    assert.equal(receipt.sessionId, SESSION_ID);
    assert.equal(receipt.payload.ok, true);
    assert.equal(receipt.payload.chars, [...text].length);
  });

  await t.test('payload caps: non-chunk stays 8KB, chunk caps at 64KB, socket survives', async () => {
    guest.send({
      type: 'status', kind: 'progress', id: 'msg-too-big',
      payload: { blob: 'x'.repeat(9000) },
    });
    const err = await guest.waitFor(
      (m) => m.type === 'error' && m.id === 'msg-too-big', 'progress oversize',
    );
    assert.equal(err.code, 'payload_too_large');

    host.send({
      type: 'status', kind: 'frame-chunk', id: 'msg-chunk-too-big',
      payload: { seq: 99, index: 0, count: 1, data: 'A'.repeat(70 * 1024) },
    });
    const err2 = await host.waitFor(
      (m) => m.type === 'error' && m.id === 'msg-chunk-too-big', 'chunk oversize',
    );
    assert.equal(err2.code, 'payload_too_large');

    guest.send({ type: 'ping', id: 'msg-ping' });
    const pong = await guest.waitFor((m) => m.type === 'pong' && m.id === 'msg-ping', 'pong');
    assert.ok(pong.ts);
  });
});
