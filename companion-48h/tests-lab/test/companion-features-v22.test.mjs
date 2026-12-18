// Protocol v2.2 end-to-end simulation: real signaling server +
// simulated host + simulated guest using the PWA's own pure logic
// (features-v22.mjs) for attachment chunking and follow evaluation.
//   guest uploads a screenshot in chunks -> host reassembles + sha256
//   guest follows a window -> host task-event (completion) delivered,
//   muted category suppressed client-side by the same policy code
//   host lists devices (sanitized) -> revokes guest -> token dies
// The Mac-side store/inject and real SpeechRecognition stay on the
// manual checklist; nothing here pretends to cover them.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import crypto from 'node:crypto';
import { createSignalingServer } from '../../signaling/server.mjs';
import {
  buildAttachmentMessages, makeFollow, evaluateFollowPush,
} from '../../pwa/features-v22.mjs';

function publicKeyB64() {
  const { publicKey } = crypto.generateKeyPairSync('ed25519');
  return publicKey.export({ type: 'spki', format: 'der' }).toString('base64');
}
const HOST_KEY = publicKeyB64();
const DEVICE_KEY = publicKeyB64();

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
    let closed = false;
    const client = {
      messages,
      get closed() { return closed; },
      send(obj) { socket.write(encodeClientFrame(0x1, JSON.stringify(obj))); },
      close() {
        try { socket.write(encodeClientFrame(0x8, Buffer.alloc(0))); } catch { /* ignore */ }
        socket.end();
      },
      waitFor(predicate, label = 'message', timeoutMs = 4000) {
        const found = messages.find(predicate);
        if (found) return Promise.resolve(found);
        return new Promise((res, rej) => {
          const timer = setTimeout(
            () => rej(new Error(`timeout waiting for ${label}`)), timeoutMs);
          waiters.push({ predicate, res: (m) => { clearTimeout(timer); res(m); } });
        });
      },
    };
    socket.on('connect', () => {
      socket.write(
        `GET ${path} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nUpgrade: websocket\r\n`
        + `Connection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\n`
        + 'Sec-WebSocket-Version: 13\r\n\r\n');
    });
    socket.on('error', (err) => { if (!handshaken) reject(err); });
    socket.on('close', () => { closed = true; });
    socket.on('data', (chunk) => {
      buffer = buffer.length ? Buffer.concat([buffer, chunk]) : chunk;
      if (!handshaken) {
        const end = buffer.indexOf('\r\n\r\n');
        if (end === -1) return;
        const status = Number(buffer.subarray(0, end).toString('utf8').split(' ')[1]);
        if (status !== 101) {
          socket.destroy();
          const err = new Error(`upgrade rejected: ${status}`);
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

let app; let base; let port; let created; let redeemed; let host; let guest;

before(async () => {
  app = createSignalingServer({ heartbeatMs: 60_000, sweepMs: 60_000 });
  ({ port } = await app.listen(0));
  base = `http://127.0.0.1:${port}`;
  const c = await httpJson(base, 'POST', '/v1/pairings', {
    body: { hostName: 'Mac', hostPublicKey: HOST_KEY,
      guestScopes: ['view', 'approve', 'inject'] },
  });
  assert.equal(c.status, 201);
  created = c.json;
  const r = await httpJson(base, 'POST', `/v1/pairings/${created.pairingId}/redeem`, {
    body: { token: created.token, deviceName: 'Phone', devicePublicKey: DEVICE_KEY },
  });
  assert.equal(r.status, 200);
  redeemed = r.json;
  host = await connectWs(port, `/v1/rooms/${created.roomId}/ws?token=${created.hostToken}`);
  guest = await connectWs(port, `/v1/rooms/${created.roomId}/ws?token=${redeemed.guestToken}`);
  await guest.waitFor((m) => m.type === 'welcome', 'guest welcome');
});

after(async () => {
  host?.close(); guest?.close();
  await app?.close();
});

test('screenshot attachment: chunked upload reassembles byte-identical', async () => {
  const bytes = new Uint8Array(32 * 1024 * 2 + 123);
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  for (let i = 8; i < bytes.length; i++) bytes[i] = i % 251;
  const { begin, chunks, complete } = buildAttachmentMessages({
    attachmentId: 'att-e2e', name: 'shot.png', mime: 'image/png', bytes,
    delivery: 'paste', caption: '看这里', sessionId: 'sess-1',
  });
  guest.send({ v: 2, type: 'control', kind: 'attachment-begin', id: 'b1', payload: begin });
  for (const [i, chunk] of chunks.entries()) {
    guest.send({ v: 2, type: 'control', kind: 'attachment-chunk',
      id: `c${i}`, payload: chunk });
  }
  guest.send({ v: 2, type: 'control', kind: 'attachment-complete',
    id: 'done', payload: complete });

  const gotBegin = await host.waitFor((m) => m.kind === 'attachment-begin', 'begin');
  assert.equal(gotBegin.payload.sha256,
    crypto.createHash('sha256').update(bytes).digest('hex'));
  assert.deepEqual(gotBegin.guestScopes, ['view', 'approve', 'inject'],
    'server-asserted scopes stamp rides guest traffic');
  await host.waitFor((m) => m.kind === 'attachment-complete', 'complete');
  const gotChunks = host.messages
    .filter((m) => m.kind === 'attachment-chunk')
    .sort((a, b) => a.payload.index - b.payload.index);
  assert.equal(gotChunks.length, chunks.length);
  const joined = Buffer.concat(
    gotChunks.map((m) => Buffer.from(m.payload.data, 'base64')));
  assert.deepEqual(new Uint8Array(joined), bytes);
  // Host receipt flows back at inject scope.
  host.send({ v: 2, type: 'control', kind: 'attachment-result', id: 'r1',
    payload: { ok: true, attachmentId: 'att-e2e', phase: 'stored',
      delivery: 'paste', fileName: 'att-e2e-shot.png' } });
  const receipt = await guest.waitFor((m) => m.kind === 'attachment-result', 'receipt');
  assert.equal(receipt.payload.ok, true);
});

test('task follow: categorized push delivered, mute policy suppresses', async () => {
  const follow = makeFollow({
    windowID: 42, sessionId: 'sess-1', title: '长任务',
    categories: ['supplement', 'approval', 'completion'],
  });
  guest.send({ v: 2, type: 'control', kind: 'follow-task', id: 'f1',
    payload: { windowID: 42, sessionId: 'sess-1', title: '长任务',
      categories: follow.categories } });
  await host.waitFor((m) => m.kind === 'follow-task', 'follow relayed');
  host.send({ type: 'status', kind: 'follow-result', id: 'fr1',
    payload: { kind: 'follow-result', ok: true, follows: [{
      key: follow.key, windowID: 42, sessionId: 'sess-1', title: '长任务',
      categories: follow.categories,
      createdAt: follow.createdAt, expiresAt: follow.expiresAt,
    }], muted: false, mutedCategories: [] } });
  host.send({ type: 'status', kind: 'task-event', id: 'te1',
    payload: { kind: 'task-event', category: 'completion', windowID: 42,
      sessionId: 'sess-1', title: '长任务', detail: '跑完了', state: 'completed' } });
  const event = await guest.waitFor((m) => m.kind === 'task-event', 'task-event');
  assert.equal(event.payload.category, 'completion');
  // Same policy code the PWA runs: deliver when unmuted, suppress muted.
  assert.equal(evaluateFollowPush([follow], {}, event.payload).deliver, true);
  assert.equal(evaluateFollowPush([follow], { muted: true }, event.payload).reason,
    'muted');
  assert.equal(evaluateFollowPush([follow],
    { mutedCategories: ['completion'] }, event.payload).reason, 'category_muted');
  assert.equal(evaluateFollowPush([follow], {},
    { ...event.payload, windowID: 99, sessionId: 'other' }).reason, 'not_followed');
});

test('device registry: sanitized list, revoke kills the guest token', async () => {
  guest.send({ v: 2, type: 'control', kind: 'listDevices', id: 'd1', payload: {} });
  await host.waitFor((m) => m.kind === 'listDevices', 'listDevices relayed');
  const list = await httpJson(base, 'GET', '/v1/devices', { token: created.hostToken });
  assert.equal(list.status, 200);
  assert.equal(list.json.devices.length, 1);
  const [device] = list.json.devices;
  assert.equal(device.name, 'Phone');
  assert.equal(device.isCurrent, true);
  assert.deepEqual(device.guestScopes, ['view', 'approve', 'inject']);
  assert.ok(!JSON.stringify(list.json).includes(redeemed.guestToken));
  host.send({ v: 2, type: 'control', kind: 'device-list', id: 'dl1',
    payload: { kind: 'device-list', devices: list.json.devices } });
  await guest.waitFor((m) => m.kind === 'device-list', 'device-list to guest');

  const revoked = await httpJson(base, 'POST',
    `/v1/devices/${created.pairingId}/revoke`, { token: created.hostToken });
  assert.equal(revoked.status, 200);
  assert.equal(revoked.json.device.status, 'revoked');
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(guest.closed, true, 'revoked guest socket closed');
  await assert.rejects(
    connectWs(port, `/v1/rooms/${created.roomId}/ws?token=${redeemed.guestToken}`),
    'revoked token must not rejoin');
});
