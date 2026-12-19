// WebRTC signaling handshake self-test (no browser, no media):
// drives the real companion-48h/signaling room service with the exact
// wire shapes mac-host (WebRTCSignal.envelope) and this PWA
// (sendSignal) exchange, including an SDP larger than the 8 KB
// status-payload cap (signal payloads are exempt by design).
//
// Run: node test-webrtc-signaling.mjs
import assert from 'node:assert/strict';
import { createSignalingServer } from '../signaling/server.mjs';

const app = createSignalingServer({});
const { port } = await app.listen(0);
const base = `http://127.0.0.1:${port}`;

async function post(path, body, headers = {}) {
  const res = await fetch(base + path, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...headers },
    body: JSON.stringify(body),
  });
  return { status: res.status, json: await res.json() };
}

function connectRoom(roomId, token) {
  const ws = new WebSocket(
    `ws://127.0.0.1:${port}/v1/rooms/${roomId}/ws?token=${token}`);
  const queue = [];
  const waiters = [];
  ws.addEventListener('message', (ev) => {
    const msg = JSON.parse(ev.data);
    const idx = waiters.findIndex((w) => w.pred(msg));
    if (idx >= 0) waiters.splice(idx, 1)[0].resolve(msg);
    else queue.push(msg);
  });
  return {
    ws,
    opened: new Promise((resolve, reject) => {
      ws.addEventListener('open', resolve, { once: true });
      ws.addEventListener('error', reject, { once: true });
    }),
    send(obj) { ws.send(JSON.stringify(obj)); },
    waitFor(pred, label) {
      const idx = queue.findIndex(pred);
      if (idx >= 0) return Promise.resolve(queue.splice(idx, 1)[0]);
      return new Promise((resolve, reject) => {
        const timer = setTimeout(
          () => reject(new Error(`timeout waiting for ${label}`)), 5000);
        waiters.push({ pred, resolve: (m) => { clearTimeout(timer); resolve(m); } });
      });
    },
  };
}

try {
  const created = await post('/v1/pairings', {
    hostName: 'Mac', hostPublicKey: 'A'.repeat(43),
  });
  assert.equal(created.status, 201);
  const { pairingId, roomId, token, hostToken } = created.json;
  const redeemed = await post(`/v1/pairings/${pairingId}/redeem`, {
    token, deviceName: 'Phone', devicePublicKey: 'B'.repeat(43),
  });
  assert.equal(redeemed.status, 200);
  const { guestToken } = redeemed.json;

  const host = connectRoom(roomId, hostToken);
  const guest = connectRoom(roomId, guestToken);
  await Promise.all([host.opened, guest.opened]);
  await host.waitFor((m) => m.type === 'welcome', 'host welcome');
  await guest.waitFor((m) => m.type === 'welcome', 'guest welcome');

  // Host offer with a realistic-size SDP (>8 KB): must not hit the
  // status payload cap.
  const bigSdp = 'v=0\r\n' + 'a=x-filler:'.padEnd(120, 'x') + '\r\n'
    + Array.from({ length: 90 }, (_, i) => `a=candidate-filler-${i}:${'y'.repeat(80)}`).join('\r\n')
    + '\r\nm=video 9 UDP/TLS/RTP/SAVPF 102 96\r\na=rtpmap:102 H264/90000\r\n';
  assert.ok(bigSdp.length > 8192, 'test SDP should exceed 8 KB');
  host.send({
    type: 'signal', kind: 'sdp-offer', id: 'offer-1',
    payload: { type: 'offer', sdp: bigSdp },
  });
  const offer = await guest.waitFor(
    (m) => m.type === 'signal' && m.kind === 'sdp-offer', 'offer at guest');
  assert.equal(offer.from, 'host');
  assert.equal(offer.payload.sdp, bigSdp);
  console.log('ok - host sdp-offer (>8 KB) forwarded intact');

  // Guest answer + trickle ICE both ways.
  guest.send({
    type: 'signal', kind: 'sdp-answer', id: 'answer-1',
    payload: { type: 'answer', sdp: 'v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 102\r\n' },
  });
  const answer = await host.waitFor(
    (m) => m.type === 'signal' && m.kind === 'sdp-answer', 'answer at host');
  assert.equal(answer.from, 'guest');

  host.send({
    type: 'signal', kind: 'ice-candidate', id: 'ice-h1',
    payload: {
      candidate: 'candidate:1 1 udp 2122260223 192.168.1.8 54321 typ host',
      sdpMid: '0', sdpMLineIndex: 0,
    },
  });
  guest.send({
    type: 'signal', kind: 'ice-candidate', id: 'ice-g1',
    payload: {
      candidate: 'candidate:2 1 udp 1686052607 203.0.113.9 3478 typ srflx',
      sdpMid: '0', sdpMLineIndex: 0,
    },
  });
  const iceAtGuest = await guest.waitFor(
    (m) => m.type === 'signal' && m.id === 'ice-h1', 'host ICE at guest');
  const iceAtHost = await host.waitFor(
    (m) => m.type === 'signal' && m.id === 'ice-g1', 'guest ICE at host');
  assert.match(iceAtGuest.payload.candidate, /typ host/);
  assert.match(iceAtHost.payload.candidate, /typ srflx/);
  console.log('ok - sdp-answer + bidirectional ICE trickle forwarded');

  // ICE restart request (PWA retry path) is a whitelisted kind.
  guest.send({ type: 'signal', kind: 'ice-restart', id: 'restart-1', payload: {} });
  const restart = await host.waitFor(
    (m) => m.type === 'signal' && m.kind === 'ice-restart', 'ice-restart at host');
  assert.equal(restart.from, 'guest');
  console.log('ok - ice-restart forwarded');

  host.ws.close();
  guest.ws.close();
  console.log('\n全部通过：WebRTC 信令握手形状与 signaling 房间契约一致');
} finally {
  await app.close();
}
