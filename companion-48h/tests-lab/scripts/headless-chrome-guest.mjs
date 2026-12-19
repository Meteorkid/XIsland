// Headless-Chrome guest vs companion host: the REAL browser engine
// (Blink + libwebrtc) as the PWA-side peer, closing the gap the werift
// double-simulation in test/webrtc-e2e.test.mjs honestly cannot:
// browser SDP generation/parsing, ICE (incl. ICE-TCP), DTLS, SRTP
// depacketization and an actual H.264 decode into a <video> element.
//
// Two modes:
//
//   local (default)  Real signaling room (signaling/server.mjs) +
//                    werift SimHost (src/webrtc-sim.mjs) offerer sending
//                    a real, decodable H.264 stream (RFC 6184
//                    packetization: STAP-A SPS/PPS, single-NAL, FU-A),
//                    headless Chrome guest page answering recvonly.
//                    Proves browser<->werift interop + true decode.
//                    Does NOT prove Swift/libwebrtc host or Safari.
//
//   external         Headless Chrome guest against a real host (the
//                    Mac Swift host) through a real signaling service:
//                      node scripts/headless-chrome-guest.mjs \
//                        --signal wss://signal.example.com \
//                        --pairing-id <id> --token <one-time-token>
//                    or reuse an already-redeemed guest token:
//                        --signal ws://127.0.0.1:8787 \
//                        --room <roomId> --guest-token <guestToken>
//                    Media/DC checks only; no signed approval is sent
//                    (the guest key registered at redeem is a lab
//                    placeholder, same shape as the sims).
//
// The guest page is a minimal, instrumented mirror of the WebRTC
// slice of pwa/app.js (polite rollback, pending ICE queue, ontrack ->
// muted autoplay <video>, DataChannel hello, XI binary frame -> v2
// frame ack). It is served by this script on 127.0.0.1 (a secure
// context, so RTCPeerConnection exists) and driven over CDP with
// Node built-ins only: no puppeteer/playwright dependency. Chrome is
// launched with a throwaway --user-data-dir and --mute-audio; an
// already-running user Chrome is never touched.
//
// Chrome discovery order: --chrome, $CHROME_PATH/$CHROME, Playwright
// browser cache (~/.cache/ms-playwright, ~/Library/Caches/
// ms-playwright), /opt/meta-chromium, PATH (google-chrome /
// chromium / ...), then the usual macOS .app locations. On macOS no
// install is needed if Google Chrome is present; add --headful to
// watch the guest page while debugging.
//
// Media source (local mode), first hit wins:
//   --h264 <file>   Annex-B H.264, single slice per frame, SPS/PPS
//                   repeated before IDR, baseline profile.
//   ffmpeg in PATH  Generates 320x240@15 testsrc2 on the fly.
//   fixture         scripts/fixtures/headless-guest-176x144.h264.b64
//                   (176x144@10, looped). Regenerate with:
//   ffmpeg -f lavfi -i testsrc2=size=176x144:rate=10:duration=3 \
//     -c:v libx264 -profile:v baseline -level 3.1 -pix_fmt yuv420p \
//     -g 10 -keyint_min 10 -sc_threshold 0 -bf 0 -threads 1 \
//     -tune zerolatency -x264-params repeat-headers=1:sliced-threads=0 \
//     -crf 34 -f h264 fixture.h264 && base64 -w 100 fixture.h264
//
// Sandbox note: this lab's sandbox blocks UDP entirely (send EPERM,
// even loopback), and Chrome only gathers UDP host candidates. The
// pair that connects there is werift's ICE-TCP passive candidate,
// which Chrome actively connects to; on a normal LAN the UDP pair
// may win instead. The selected pair protocol is read back from
// getStats and reported, never assumed. Zero-relay holds throughout:
// iceServers defaults to [] (override with --ice-servers '<json>'
// only to test a deliberate STUN/TURN deployment) and any relay
// candidate fails the run.
//
// Tokens are never logged; candidate addresses are reported as
// transport/type only, same rule as Swift WebRTCSession.
// Exit code 0 iff every non-skipped check passes. --json emits the
// full machine-readable result instead of the human checklist.
//
// Run: cd companion-48h/tests-lab && npm install && npm run test:chrome

import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  validateSessionDescription, validateOfferAnswer, candidateType,
} from '../src/webrtc-sdp.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SESSION_ID = 'agent-session-42';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ------------------------------------------------------------------ args

function parseArgs(argv) {
  const opts = {
    chrome: null, headful: false, json: false,
    signal: null, pairingId: null, token: null, room: null, guestToken: null,
    iceServers: [], h264: null, fps: null, seconds: 6,
    connectTimeoutMs: 20000, offerFallbackMs: 6000,
  };
  const valueFlags = {
    '--chrome': 'chrome', '--signal': 'signal', '--pairing-id': 'pairingId',
    '--token': 'token', '--room': 'room', '--guest-token': 'guestToken',
    '--h264': 'h264',
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--headful') opts.headful = true;
    else if (arg === '--json') opts.json = true;
    else if (arg === '--ice-servers') opts.iceServers = JSON.parse(argv[++i]);
    else if (arg === '--fps') opts.fps = Number(argv[++i]);
    else if (arg === '--seconds') opts.seconds = Number(argv[++i]);
    else if (arg === '--connect-timeout-ms') opts.connectTimeoutMs = Number(argv[++i]);
    else if (arg === '--offer-fallback-ms') opts.offerFallbackMs = Number(argv[++i]);
    else if (valueFlags[arg]) opts[valueFlags[arg]] = argv[++i];
    else if (arg === '--help' || arg === '-h') { printHelp(); process.exit(0); }
    else throw new Error(`unknown argument: ${arg} (see --help)`);
  }
  opts.external = Boolean(opts.signal || opts.pairingId || opts.room);
  if (opts.external && !opts.signal) throw new Error('external mode needs --signal <ws(s)://host[:port]>');
  if (opts.external && !(opts.pairingId && opts.token) && !(opts.room && opts.guestToken)) {
    throw new Error('external mode needs --pairing-id + --token, or --room + --guest-token');
  }
  return opts;
}

function printHelp() {
  console.log(`Usage:
  node scripts/headless-chrome-guest.mjs [options]            # local werift host
  node scripts/headless-chrome-guest.mjs --signal <url> \\
      (--pairing-id <id> --token <t> | --room <id> --guest-token <t>)

Options:
  --chrome <path>          Chrome/Chromium executable (else auto-discovered)
  --headful                show the browser window (Mac debugging)
  --json                   machine-readable result
  --h264 <file>            Annex-B clip for the local host (else ffmpeg/fixture)
  --fps <n>                clip frame rate (ffmpeg 15, fixture 10)
  --seconds <n>            media observation window (default 6)
  --ice-servers '<json>'   RTCIceServer[] for the guest (default [] = zero-relay)
  --offer-fallback-ms <n>  guest offers itself if no host offer by then (6000)
  --connect-timeout-ms <n> ICE/DTLS/DC connect budget (20000)`);
}

// ------------------------------------------------------------- check list

const checks = [];
function check(id, label, ok, detail = '') {
  checks.push({ id, label, status: ok ? 'pass' : 'fail', detail });
  return ok;
}
function skip(id, label, detail) {
  checks.push({ id, label, status: 'skip', detail });
}

// ---------------------------------------------------------- chrome + CDP

function findChrome(explicit) {
  const candidates = [];
  if (explicit) candidates.push(explicit);
  if (process.env.CHROME_PATH) candidates.push(process.env.CHROME_PATH);
  if (process.env.CHROME) candidates.push(process.env.CHROME);
  // Playwright browser cache (newest revision first).
  for (const root of [
    path.join(os.homedir(), '.cache/ms-playwright'),
    path.join(os.homedir(), 'Library/Caches/ms-playwright'),
  ]) {
    let entries = [];
    try { entries = fs.readdirSync(root).sort().reverse(); } catch { /* absent */ }
    for (const entry of entries) {
      if (!entry.startsWith('chromium')) continue;
      for (const rel of [
        'chrome-headless-shell-linux64/chrome-headless-shell',
        'chrome-linux64/chrome', 'chrome-linux/chrome',
        'chrome-mac/Chromium.app/Contents/MacOS/Chromium',
        'chrome-mac-arm64/Chromium.app/Contents/MacOS/Chromium',
      ]) candidates.push(path.join(root, entry, rel));
    }
  }
  candidates.push('/opt/meta-chromium/chrome');
  for (const name of ['google-chrome', 'google-chrome-stable', 'chromium',
    'chromium-browser', 'chrome']) {
    const found = spawnSync('which', [name], { encoding: 'utf8' });
    if (found.status === 0 && found.stdout.trim()) candidates.push(found.stdout.trim());
  }
  for (const app of ['Google Chrome', 'Chromium', 'Microsoft Edge', 'Brave Browser']) {
    candidates.push(`/Applications/${app}.app/Contents/MacOS/${app}`);
  }
  return candidates.find((c) => {
    try { fs.accessSync(c, fs.constants.X_OK); return true; } catch { return false; }
  }) ?? null;
}

class Cdp {
  constructor(ws) {
    this.ws = ws;
    this.id = 0;
    this.pending = new Map();
    ws.addEventListener('message', (ev) => {
      const msg = JSON.parse(ev.data);
      if (msg.id && this.pending.has(msg.id)) {
        this.pending.get(msg.id)(msg);
        this.pending.delete(msg.id);
      }
    });
  }

  send(method, params = {}, sessionId = undefined) {
    return new Promise((resolve) => {
      const id = ++this.id;
      this.pending.set(id, resolve);
      this.ws.send(JSON.stringify({
        id, method, params, ...(sessionId ? { sessionId } : {}),
      }));
    });
  }

  async evaluate(sessionId, expression) {
    const res = await this.send('Runtime.evaluate', {
      expression, awaitPromise: true, returnByValue: true,
    }, sessionId);
    const details = res.result?.exceptionDetails;
    if (details) {
      throw new Error(`page evaluate failed: ${
        details.exception?.description ?? details.text ?? 'unknown'}`);
    }
    return res.result?.result?.value;
  }
}

async function launchChrome(exe, { headful }) {
  const userDataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'xi-chrome-guest-'));
  const args = [
    ...(headful ? [] : ['--headless=new']),
    '--disable-gpu', '--disable-dev-shm-usage', '--mute-audio',
    '--autoplay-policy=no-user-gesture-required',
    // Expose real host IPs instead of mDNS .local names so the werift
    // host can also reach the guest; guest candidates stay host-only.
    '--disable-features=WebRtcHideLocalIpsWithMdns',
    '--remote-debugging-port=0', '--remote-debugging-address=127.0.0.1',
    `--user-data-dir=${userDataDir}`, '--no-first-run', 'about:blank',
  ];
  // The lab sandbox runs as root without a user namespace for Chrome's
  // own sandbox; on a Mac the stock sandbox stays on.
  if (process.platform === 'linux') args.splice(1, 0, '--no-sandbox');
  const proc = spawn(exe, args, { stdio: ['ignore', 'pipe', 'pipe'] });
  let stderr = '';
  proc.stderr.on('data', (d) => { stderr += d; });
  // Chrome writes the chosen debugging port to DevToolsActivePort.
  const portFile = path.join(userDataDir, 'DevToolsActivePort');
  let version = null;
  const deadline = Date.now() + 20000;
  while (Date.now() < deadline && !version) {
    try {
      const [port] = fs.readFileSync(portFile, 'utf8').trim().split('\n');
      version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
    } catch { await sleep(150); }
  }
  if (!version) {
    proc.kill('SIGKILL');
    throw new Error(`Chrome did not expose CDP in 20s. stderr tail: ${stderr.slice(-800)}`);
  }
  const ws = new WebSocket(version.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', reject, { once: true });
  });
  return {
    browser: version.Browser, cdp: new Cdp(ws),
    async close() {
      try { ws.close(); } catch { /* already closed */ }
      proc.kill('SIGKILL');
      await sleep(100);
      fs.rmSync(userDataDir, { recursive: true, force: true });
    },
  };
}

// ------------------------------------------------------------- guest page
// Minimal instrumented mirror of the pwa/app.js WebRTC slice. State is
// exposed as window.__xi for CDP snapshots; SDPs are returned whole to
// the driver for structural validation but never printed.

const GUEST_HTML = `<!doctype html>
<meta charset="utf-8"><title>XIsland headless guest</title>
<body style="background:#111;color:#ddd;font-family:monospace">
<video id="v" autoplay muted playsinline style="width:480px;background:#000"></video>
<pre id="log"></pre>
<script>
'use strict';
var q = new URLSearchParams(location.search);
var X = window.__xi = {
  events: [], errors: [], sentKinds: [], recvKinds: [],
  iceSent: [], iceRecv: [], dcIn: [], dcOpen: false, dcLabel: null,
  track: null, offer: null, answer: null, guestOffered: false,
  hostHello: null, lastAckSeq: null, xiFrames: 0, wsOpen: false
};
function log(event, detail) {
  X.events.push(event + (detail ? ':' + detail : ''));
  document.getElementById('log').textContent = X.events.slice(-14).join('\\n');
}
var ws = new WebSocket(q.get('ws'));
var iceServers = JSON.parse(q.get('ice') || '[]');
var offerFallbackMs = Number(q.get('offerFallbackMs') || 6000);
var pc = null, dc = null, hasRemote = false, makingOffer = false;
var pendingIce = [];

function sendSignal(kind, payload) {
  X.sentKinds.push(kind);
  ws.send(JSON.stringify({
    type: 'signal', kind: kind,
    id: kind + '-' + Math.random().toString(36).slice(2, 10), payload: payload
  }));
}
function bindDataChannel(channel) {
  dc = channel; X.dcLabel = channel.label;
  channel.binaryType = 'arraybuffer';
  channel.onopen = function () {
    X.dcOpen = true; log('dc-open', channel.label);
    // Same hello the PWA sends on DataChannel open (app.js).
    channel.send(JSON.stringify({
      kind: 'hello', type: 'hello', role: 'viewer',
      caps: ['video', 'frame', 'approval', 'status', 'text'], ts: Date.now()
    }));
  };
  channel.onclose = function () { X.dcOpen = false; log('dc-close'); };
  channel.onmessage = function (ev) {
    if (typeof ev.data === 'string') {
      try {
        var msg = JSON.parse(ev.data);
        X.dcIn.push(msg.kind || msg.type || '?');
        if ((msg.kind === 'hello' || msg.type === 'hello') && msg.webrtc) {
          X.hostHello = { via: 'datachannel', webrtcEnabled: msg.webrtc.enabled };
        }
        log('dc-in', msg.kind || msg.type);
      } catch (e) { /* ignore non-JSON */ }
      return;
    }
    // XI binary frame envelope -> v2 frame ack (bridge-v2 buildFrameAck
    // shape), exactly the PWA's handleBinaryFrame ack path.
    var b = new Uint8Array(ev.data);
    if (b.length > 5 && b[0] === 0x58 && b[1] === 0x49) {
      var hl = (b[3] << 8) | b[4];
      var hdr = JSON.parse(new TextDecoder().decode(b.subarray(5, 5 + hl)));
      X.xiFrames += 1; X.lastAckSeq = hdr.seq;
      channel.send(JSON.stringify({
        v: 2, type: 'ack', kind: 'frame',
        id: hdr.id, sessionId: hdr.sessionId, seq: hdr.seq, ts: Date.now()
      }));
      log('xi-frame-ack', 'seq=' + hdr.seq);
    } else {
      log('dc-binary-unparsed', String(b.length));
    }
  };
}
function ensurePeer() {
  if (pc) return pc;
  pc = new RTCPeerConnection({ iceServers: iceServers, bundlePolicy: 'max-bundle' });
  pc.ontrack = function (ev) {
    X.track = { kind: ev.track.kind, muted: ev.track.muted };
    log('ontrack', ev.track.kind);
    var v = document.getElementById('v');
    if (ev.streams[0] && v.srcObject !== ev.streams[0]) v.srcObject = ev.streams[0];
    v.play().catch(function (e) { X.errors.push('video.play: ' + e.message); });
  };
  pc.ondatachannel = function (ev) { bindDataChannel(ev.channel); };
  pc.onicecandidate = function (ev) {
    if (!ev.candidate) { log('ice-end-of-candidates'); return; }
    var init = ev.candidate.toJSON();
    X.iceSent.push(init.candidate);
    sendSignal('ice-candidate', init);
  };
  pc.oniceconnectionstatechange = function () { log('ice-state', pc.iceConnectionState); };
  pc.onconnectionstatechange = function () { log('connection-state', pc.connectionState); };
  return pc;
}
function flushPendingIce() {
  hasRemote = true;
  var queued = pendingIce.splice(0);
  return Promise.all(queued.map(function (c) {
    return pc.addIceCandidate(c).catch(function (e) {
      X.errors.push('addIceCandidate(queued): ' + e.message);
    });
  }));
}
function handleOffer(payload) {
  var p = ensurePeer();
  X.offer = payload;
  // Polite peer: roll back our own offer on collision (app.js).
  var collision = makingOffer || p.signalingState !== 'stable';
  var rollback = collision
    ? p.setLocalDescription({ type: 'rollback' }).then(function () { log('offer-rollback'); })
    : Promise.resolve();
  return rollback
    .then(function () { return p.setRemoteDescription(payload); })
    .then(flushPendingIce)
    .then(function () { return p.createAnswer(); })
    .then(function (answer) { return p.setLocalDescription(answer); })
    .then(function () {
      X.answer = { type: 'answer', sdp: p.localDescription.sdp };
      sendSignal('sdp-answer', X.answer);
      log('answer-sent');
    });
}
function handleAnswer(payload) {
  var p = ensurePeer();
  X.answer = null; X.offer = X.guestOffer || X.offer;
  if (p.signalingState !== 'have-local-offer') { log('answer-ignored', p.signalingState); return Promise.resolve(); }
  X.hostAnswer = payload;
  return p.setRemoteDescription(payload).then(flushPendingIce);
}
function makeOffer() {
  // PWA fallback (app.js makeOffer): recvonly video + companion DC.
  var p = ensurePeer();
  if (X.offer || X.guestOffered) return Promise.resolve();
  X.guestOffered = true;
  makingOffer = true;
  if (!p.getTransceivers().some(function (t) {
    return t.receiver && t.receiver.track && t.receiver.track.kind === 'video';
  }) && !hasRemote) {
    p.addTransceiver('video', { direction: 'recvonly' });
  }
  if (!dc) bindDataChannel(p.createDataChannel('companion'));
  return p.createOffer()
    .then(function (offer) {
      if (p.signalingState !== 'stable') return null;
      return p.setLocalDescription(offer);
    })
    .then(function () {
      if (!p.localDescription) return;
      X.guestOffer = { type: 'offer', sdp: p.localDescription.sdp };
      sendSignal('sdp-offer', X.guestOffer);
      log('guest-offer-sent');
    })
    .catch(function (e) { X.errors.push('makeOffer: ' + e.message); })
    .then(function () { makingOffer = false; });
}
ws.onopen = function () {
  X.wsOpen = true; log('ws-open');
  if (offerFallbackMs > 0) {
    setTimeout(function () {
      if (!X.offer && !(X.hostHello && X.hostHello.webrtcEnabled === false)) makeOffer();
    }, offerFallbackMs);
  }
};
ws.onerror = function () { X.errors.push('websocket error'); };
ws.onmessage = function (ev) {
  var m;
  try { m = JSON.parse(ev.data); } catch (e) { return; }
  X.recvKinds.push(m.type + '/' + (m.kind || ''));
  var work = Promise.resolve();
  if (m.type === 'signal' && m.from === 'host') {
    if (m.kind === 'sdp-offer') work = handleOffer(m.payload);
    else if (m.kind === 'sdp-answer') work = handleAnswer(m.payload);
    else if (m.kind === 'ice-candidate') {
      X.iceRecv.push(m.payload.candidate || '');
      var p = ensurePeer();
      if (!hasRemote) pendingIce.push(m.payload);
      else work = p.addIceCandidate(m.payload).catch(function (e) {
        X.errors.push('addIceCandidate: ' + e.message);
      });
    }
  } else if (m.type === 'status' && m.payload && m.payload.kind === 'hello') {
    X.hostHello = {
      via: 'signaling',
      webrtcEnabled: m.payload.webrtc ? m.payload.webrtc.enabled : null
    };
    log('hello-in', 'webrtc.enabled=' + X.hostHello.webrtcEnabled);
  }
  work.catch(function (e) { X.errors.push('signal ' + m.kind + ': ' + e.message); });
};
X.snapshot = function () {
  var v = document.getElementById('v');
  var base = {
    events: X.events, errors: X.errors, wsOpen: X.wsOpen,
    sentKinds: X.sentKinds, recvKinds: X.recvKinds,
    iceSent: X.iceSent, iceRecv: X.iceRecv,
    dcOpen: X.dcOpen, dcLabel: X.dcLabel, dcIn: X.dcIn,
    track: X.track, hostHello: X.hostHello, guestOffered: X.guestOffered,
    offer: X.offer, answer: X.answer,
    guestOffer: X.guestOffer || null, hostAnswer: X.hostAnswer || null,
    xiFrames: X.xiFrames, lastAckSeq: X.lastAckSeq,
    iceState: pc ? pc.iceConnectionState : null,
    connectionState: pc ? pc.connectionState : null,
    signalingState: pc ? pc.signalingState : null,
    video: {
      currentTime: v.currentTime, videoWidth: v.videoWidth,
      videoHeight: v.videoHeight, readyState: v.readyState, paused: v.paused
    },
    stats: null
  };
  if (!pc) return Promise.resolve(base);
  return pc.getStats().then(function (report) {
    var stats = { codecs: [] };
    var byId = {};
    report.forEach(function (r) { byId[r.id] = r; });
    report.forEach(function (r) {
      if (r.type === 'inbound-rtp' && r.kind === 'video') {
        stats.inbound = {
          framesDecoded: r.framesDecoded || 0,
          framesReceived: r.framesReceived || 0,
          framesDropped: r.framesDropped || 0,
          packetsReceived: r.packetsReceived || 0,
          bytesReceived: r.bytesReceived || 0,
          frameWidth: r.frameWidth || 0, frameHeight: r.frameHeight || 0,
          keyFramesDecoded: r.keyFramesDecoded || 0
        };
        var codec = byId[r.codecId];
        if (codec) stats.inboundCodec = codec.mimeType + ' pt=' + codec.payloadType;
      }
      if (r.type === 'codec') stats.codecs.push(r.mimeType);
      if (r.type === 'transport') stats.dtlsState = r.dtlsState;
      if (r.type === 'candidate-pair' && (r.nominated || r.state === 'succeeded')
          && r.state !== 'failed') {
        var local = byId[r.localCandidateId];
        var remote = byId[r.remoteCandidateId];
        stats.pair = {
          state: r.state, nominated: Boolean(r.nominated),
          localProtocol: local ? local.protocol : null,
          localType: local ? local.candidateType : null,
          remoteProtocol: remote ? remote.protocol : null,
          remoteType: remote ? remote.candidateType : null,
          currentRoundTripTime: r.currentRoundTripTime != null
            ? r.currentRoundTripTime : null
        };
      }
    });
    base.stats = stats;
    return base;
  });
};
</script>
</body>
`;

function serveGuestPage() {
  const server = http.createServer((req, res) => {
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
    res.end(GUEST_HTML);
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({
      port: server.address().port,
      close: () => new Promise((r) => server.close(r)),
    }));
  });
}

// ------------------------------------------------------------------ H.264
// Annex-B parsing + RFC 6184 packetization for the local werift host.
// Assumes one slice NAL per frame (the ffmpeg/fixture encode flags
// guarantee it); SPS/PPS preceding an IDR ride in one STAP-A.

export function parseAnnexB(buf) {
  const starts = [];
  for (let j = 0; j + 3 <= buf.length; j += 1) {
    if (buf[j] === 0 && buf[j + 1] === 0 && buf[j + 2] === 1) {
      starts.push(j + 3);
      j += 2;
    }
  }
  const nals = [];
  for (let k = 0; k < starts.length; k += 1) {
    let end = k + 1 < starts.length ? starts[k + 1] - 3 : buf.length;
    if (end > starts[k] && buf[end - 1] === 0) end -= 1; // 4-byte start code
    if (end > starts[k]) nals.push(Buffer.from(buf.subarray(starts[k], end)));
  }
  return nals;
}

export function framesFromNals(nals) {
  const frames = [];
  let pending = [];
  for (const nal of nals) {
    const type = nal[0] & 0x1f;
    if (type === 6 || type === 9) continue; // SEI / AUD: not needed by decoder
    if (type === 7 || type === 8) { pending.push(nal); continue; }
    if (type === 5 || type === 1) {
      frames.push({ nals: [...pending, nal], keyframe: type === 5 });
      pending = [];
    }
  }
  return frames;
}

const RTP_MTU = 1200;
export function packetizeFrame(frame) {
  const packets = [];
  const paramSets = frame.nals.filter((n) => [7, 8].includes(n[0] & 0x1f));
  const slices = frame.nals.filter((n) => [1, 5].includes(n[0] & 0x1f));
  if (paramSets.length > 1) {
    const parts = [Buffer.from([(paramSets[0][0] & 0xe0) | 24])]; // STAP-A
    for (const nal of paramSets) {
      const len = Buffer.alloc(2);
      len.writeUInt16BE(nal.length);
      parts.push(len, nal);
    }
    packets.push(Buffer.concat(parts));
  } else if (paramSets.length === 1) {
    packets.push(paramSets[0]);
  }
  for (const nal of slices) {
    if (nal.length <= RTP_MTU) { packets.push(nal); continue; }
    const type = nal[0] & 0x1f;
    const body = nal.subarray(1);
    for (let off = 0; off < body.length; off += RTP_MTU - 2) {
      const chunk = body.subarray(off, off + RTP_MTU - 2);
      const fuIndicator = (nal[0] & 0xe0) | 28; // FU-A
      const fuHeader = (off === 0 ? 0x80 : 0)
        | (off + chunk.length >= body.length ? 0x40 : 0) | type;
      packets.push(Buffer.concat([Buffer.from([fuIndicator, fuHeader]), chunk]));
    }
  }
  return packets;
}

function loadMedia(opts) {
  if (opts.h264) {
    const frames = framesFromNals(parseAnnexB(fs.readFileSync(opts.h264)));
    return { frames, fps: opts.fps ?? 15, source: `--h264 ${path.basename(opts.h264)}` };
  }
  const ffmpeg = spawnSync('which', ['ffmpeg'], { encoding: 'utf8' });
  if (ffmpeg.status === 0 && ffmpeg.stdout.trim()) {
    const tmp = path.join(os.tmpdir(), `xi-guest-${process.pid}.h264`);
    const gen = spawnSync(ffmpeg.stdout.trim(), [
      '-hide_banner', '-loglevel', 'error',
      '-f', 'lavfi', '-i', 'testsrc2=size=320x240:rate=15:duration=4',
      '-c:v', 'libx264', '-profile:v', 'baseline', '-level', '3.1',
      '-pix_fmt', 'yuv420p', '-g', '15', '-keyint_min', '15',
      '-sc_threshold', '0', '-bf', '0', '-threads', '1',
      '-tune', 'zerolatency',
      '-x264-params', 'repeat-headers=1:sliced-threads=0',
      '-crf', '30', '-f', 'h264', '-y', tmp,
    ], { encoding: 'utf8' });
    if (gen.status === 0 && fs.existsSync(tmp)) {
      const frames = framesFromNals(parseAnnexB(fs.readFileSync(tmp)));
      fs.rmSync(tmp, { force: true });
      if (frames.length) {
        return { frames, fps: opts.fps ?? 15, source: 'ffmpeg testsrc2 320x240@15 (generated)' };
      }
    }
  }
  const fixture = path.join(HERE, 'fixtures/headless-guest-176x144.h264.b64');
  const frames = framesFromNals(parseAnnexB(
    Buffer.from(fs.readFileSync(fixture, 'utf8'), 'base64')));
  return { frames, fps: opts.fps ?? 10, source: 'embedded fixture 176x144@10 (looped)' };
}

// ------------------------------------------------------------------- main

async function setupLocalHost() {
  const { createSignalingServer } = await import('../../signaling/server.mjs');
  const sim = await import('../src/webrtc-sim.mjs');
  await sim.loadWerift();
  const werift = await import('werift');
  const app = createSignalingServer({});
  const { port } = await app.listen(0);
  const post = async (route, body) => {
    const res = await fetch(`http://127.0.0.1:${port}${route}`, {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
    });
    return { status: res.status, json: await res.json() };
  };
  const created = await post('/v1/pairings', {
    hostName: 'SimMac', hostPublicKey: 'A'.repeat(43),
  });
  if (created.status !== 201) throw new Error(`pairing failed: HTTP ${created.status}`);
  const { pairingId, roomId, token, hostToken } = created.json;
  const redeemed = await post(`/v1/pairings/${pairingId}/redeem`, {
    token, deviceName: 'HeadlessChromeGuest', devicePublicKey: 'B'.repeat(43),
  });
  if (redeemed.status !== 200) throw new Error(`redeem failed: HTTP ${redeemed.status}`);
  const hostRoom = new sim.RoomClient(port, roomId, hostToken, 'host');
  const host = new sim.SimHost(hostRoom, { sessionId: SESSION_ID });
  await hostRoom.opened;
  return {
    sim, werift, host,
    guestWsUrl: `ws://127.0.0.1:${port}/v1/rooms/${roomId}/ws?token=${redeemed.json.guestToken}`,
    async close() { host.close(); await app.close(); },
  };
}

async function setupExternalGuest(opts) {
  const signal = new URL(opts.signal);
  const wsBase = `${signal.protocol === 'https:' ? 'wss:' : signal.protocol === 'http:' ? 'ws:' : signal.protocol}//${signal.host}`;
  const httpBase = `${signal.protocol === 'wss:' || signal.protocol === 'https:' ? 'https:' : 'http:'}//${signal.host}`;
  if (opts.room && opts.guestToken) {
    return {
      guestWsUrl: `${wsBase}/v1/rooms/${encodeURIComponent(opts.room)}/ws?token=${encodeURIComponent(opts.guestToken)}`,
      close: async () => {},
    };
  }
  const res = await fetch(
    `${httpBase}/v1/pairings/${encodeURIComponent(opts.pairingId)}/redeem`, {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        token: opts.token, deviceName: 'HeadlessChromeGuest',
        devicePublicKey: 'B'.repeat(43),
      }),
    });
  const json = await res.json().catch(() => ({}));
  if (res.status !== 200 || !json.guestToken || !json.roomId) {
    throw new Error(`redeem failed: HTTP ${res.status} ${json.error ?? ''}`.trim());
  }
  const wsPath = json.wsPath ?? `/v1/rooms/${json.roomId}/ws`;
  return {
    guestWsUrl: `${wsBase}${wsPath}?token=${encodeURIComponent(json.guestToken)}`,
    guestScopes: json.guestScopes ?? null,
    close: async () => {},
  };
}

/** Pace real H.264 access units into the werift host track, looping
 *  the clip (each loop restarts on an IDR) until stop() is called. */
function startLocalStream({ host, werift, media }) {
  const { RtpPacket, RtpHeader } = werift;
  let seq = 2000;
  let timestamp = 0;
  let sentFrames = 0;
  let sentPackets = 0;
  let stopped = false;
  const frameIntervalMs = 1000 / media.fps;
  const tsStep = Math.round(90000 / media.fps);
  (async () => {
    let index = 0;
    let nextAt = Date.now();
    while (!stopped) {
      const frame = media.frames[index % media.frames.length];
      index += 1;
      const payloads = packetizeFrame(frame);
      payloads.forEach((payload, i) => {
        host.track.writeRtp(new RtpPacket(new RtpHeader({
          payloadType: host.negotiatedH264Pt ?? 96,
          sequenceNumber: seq, timestamp,
          ssrc: 0x5849534c, marker: i === payloads.length - 1,
        }), payload));
        seq = (seq + 1) & 0xffff;
        sentPackets += 1;
      });
      timestamp = (timestamp + tsStep) >>> 0;
      sentFrames += 1;
      nextAt += frameIntervalMs;
      const wait = nextAt - Date.now();
      if (wait > 0) await sleep(wait);
      else nextAt = Date.now();
    }
  })().catch(() => { /* host closed during teardown */ });
  return {
    stop: () => { stopped = true; },
    get sentFrames() { return sentFrames; },
    get sentPackets() { return sentPackets; },
  };
}

function candidateKinds(candidates) {
  const kinds = new Map();
  for (const c of candidates) {
    if (!c) continue;
    const transport = c.split(' ')[2] ?? '?';
    const key = `${transport}/${candidateType(c) ?? '?'}`;
    kinds.set(key, (kinds.get(key) ?? 0) + 1);
  }
  return [...kinds.entries()].map(([k, n]) => `${k}×${n}`).join(', ') || 'none';
}

async function run(opts) {
  const result = {
    mode: opts.external ? 'external' : 'local-werift-host',
    browser: null, chromePath: null, mediaSource: null, checks,
  };
  const chromePath = findChrome(opts.chrome);
  result.chromePath = chromePath;
  if (!chromePath) {
    check('chrome', 'headless Chrome/Chromium available', false,
      'not found via --chrome, $CHROME_PATH, Playwright cache, PATH, or /Applications');
    return result;
  }

  const setup = opts.external
    ? await setupExternalGuest(opts)
    : await setupLocalHost();
  if (setup.guestScopes) result.guestScopes = setup.guestScopes;
  const page = await serveGuestPage();
  let chrome = null;
  let stream = null;
  try {
    chrome = await launchChrome(chromePath, opts);
    result.browser = chrome.browser;
    check('chrome', 'headless Chrome launched (throwaway profile, muted)', true,
      `${chrome.browser} via ${chromePath}`);

    const guestUrl = `http://127.0.0.1:${page.port}/guest.html`
      + `?ws=${encodeURIComponent(setup.guestWsUrl)}`
      + `&ice=${encodeURIComponent(JSON.stringify(opts.iceServers))}`
      + `&offerFallbackMs=${opts.offerFallbackMs}`;
    const { result: { targetId } } = await chrome.cdp.send(
      'Target.createTarget', { url: guestUrl });
    const { result: { sessionId } } = await chrome.cdp.send(
      'Target.attachToTarget', { targetId, flatten: true });
    await chrome.cdp.send('Runtime.enable', {}, sessionId);
    const snapshot = async () => JSON.parse(await chrome.cdp.evaluate(
      sessionId, 'window.__xi.snapshot().then(function (s) { return JSON.stringify(s); })'));
    // Page may still be parsing on first poll.
    let snap = null;
    const snapDeadline = Date.now() + 10000;
    while (!snap && Date.now() < snapDeadline) {
      try { snap = await snapshot(); } catch { await sleep(200); }
    }
    if (!snap) throw new Error('guest page did not initialise window.__xi in 10s');

    // ---- connect phase: ICE + DTLS + DataChannel
    const connectDeadline = Date.now() + opts.connectTimeoutMs;
    while (Date.now() < connectDeadline) {
      snap = await snapshot();
      if (snap.connectionState === 'connected' && snap.dcOpen) break;
      if (snap.connectionState === 'failed' || snap.iceState === 'failed') break;
      await sleep(250);
    }
    const connected = snap.connectionState === 'connected' && snap.dcOpen;

    // ---- media phase
    let media = null;
    if (!opts.external) {
      media = loadMedia(opts);
      result.mediaSource = `${media.source}, ${media.frames.length} frames @${media.fps}fps`;
      if (connected && setup.host.track) {
        stream = startLocalStream({ host: setup.host, werift: setup.werift, media });
      }
    }
    const before = await snapshot();
    await sleep(Math.max(1000, opts.seconds * 500));
    const mid = await snapshot();
    await sleep(Math.max(1000, opts.seconds * 500));
    const after = await snapshot();
    if (stream) {
      result.hostSent = { frames: stream.sentFrames, packets: stream.sentPackets };
      stream.stop();
    }
    snap = after;
    result.finalState = {
      iceState: snap.iceState, connectionState: snap.connectionState,
      signalingState: snap.signalingState, dcOpen: snap.dcOpen,
      video: snap.video, stats: snap.stats, events: snap.events,
    };

    // ---- checks
    check('ws', 'guest joined signaling room (WebSocket open + welcome)',
      snap.wsOpen && snap.recvKinds.some((k) => k.startsWith('welcome')),
      `recv: ${[...new Set(snap.recvKinds)].join(', ')}`);
    if (snap.hostHello) {
      check('hello', 'host hello capability bit received',
        snap.hostHello.webrtcEnabled === true,
        `via ${snap.hostHello.via}, webrtc.enabled=${snap.hostHello.webrtcEnabled}`);
    } else if (opts.external) {
      skip('hello', 'host hello capability bit received',
        'no hello observed (host may send it only over the DataChannel after media)');
    } else {
      check('hello', 'host hello capability bit received', false, 'no hello observed');
    }

    const offer = snap.offer ?? snap.guestOffer;
    const answer = snap.answer ?? snap.hostAnswer;
    const guestOffered = !snap.offer && Boolean(snap.guestOffer);
    if (offer && answer) {
      const offerCheck = validateSessionDescription(offer);
      const answerCheck = validateSessionDescription(answer);
      const pairCheck = validateOfferAnswer(offer, answer);
      const offerDir = offerCheck.summary?.media.find((m) => m.type === 'video')?.direction;
      const answerDir = answerCheck.summary?.media.find((m) => m.type === 'video')?.direction;
      const h264Pt = answerCheck.summary?.media.find((m) => m.type === 'video')?.h264Pt;
      check('sdp-offer', `SDP offer shape valid (${guestOffered ? 'guest' : 'host'} offerer)`,
        offerCheck.ok && offerDir === (guestOffered ? 'recvonly' : 'sendonly'),
        `video direction=${offerDir}${offerCheck.errors.length ? `; ${offerCheck.errors.join('; ')}` : ''}`);
      check('sdp-answer', 'SDP answer shape valid + offer/answer pair consistent',
        answerCheck.ok && pairCheck.ok
          && answerDir === (guestOffered ? 'sendonly' : 'recvonly'),
        `video direction=${answerDir}, negotiated H264 pt=${h264Pt}`
        + `${pairCheck.errors.length ? `; ${pairCheck.errors.join('; ')}` : ''}`);
    } else {
      check('sdp-offer', 'SDP offer/answer exchanged', false,
        `offer=${Boolean(offer)} answer=${Boolean(answer)} guestOffered=${snap.guestOffered}`);
      skip('sdp-answer', 'SDP answer shape valid', 'no complete offer/answer pair');
    }

    check('trickle', 'ICE trickle crossed the room both ways',
      snap.iceSent.length >= 1 && snap.iceRecv.length >= 1,
      `guest sent ${candidateKinds(snap.iceSent)}; host sent ${candidateKinds(snap.iceRecv)}`);
    const allCandidates = [...snap.iceSent, ...snap.iceRecv];
    check('zero-relay', 'zero-relay: no relay candidates',
      !allCandidates.some((c) => candidateType(c) === 'relay'),
      `candidate kinds: ${candidateKinds(allCandidates)}`);
    check('ice', 'ICE connected in browser',
      ['connected', 'completed'].includes(snap.iceState),
      `iceConnectionState=${snap.iceState}`);
    check('dtls', 'DTLS connected (connectionState + transport stats)',
      snap.connectionState === 'connected' && snap.stats?.dtlsState === 'connected',
      `connectionState=${snap.connectionState}, dtlsState=${snap.stats?.dtlsState ?? 'n/a'}`);
    const pair = snap.stats?.pair;
    check('selected-pair', 'selected candidate pair succeeded',
      pair?.state === 'succeeded',
      pair ? `${pair.localProtocol}/${pair.localType} <-> ${pair.remoteProtocol}/${pair.remoteType}`
        + (pair.currentRoundTripTime != null
          ? `, rtt=${(pair.currentRoundTripTime * 1000).toFixed(1)}ms` : '')
        : 'no nominated/succeeded pair in getStats');
    check('ontrack', 'ontrack fired with a video track',
      snap.track?.kind === 'video', JSON.stringify(snap.track));
    check('datachannel', "DataChannel 'companion' open in browser",
      snap.dcOpen && snap.dcLabel === 'companion', `label=${snap.dcLabel}`);

    if (!opts.external) {
      const host = setup.host;
      await sleep(300); // let the guest hello land at the host
      check('dc-hello', 'guest hello envelope reached host over DataChannel',
        host.receivedAppMessages.some((m) => m.kind === 'hello' && m.via === 'datachannel'),
        `host app messages: ${host.receivedAppMessages.map((m) => m.kind).join(', ') || 'none'}`);
      check('host-validation', 'host structurally validated browser SDP/candidates',
        host.validationErrors.length === 0,
        host.validationErrors.join('; ') || 'no validation errors');
    } else if (snap.dcIn.includes('hello')) {
      check('dc-hello', 'host hello envelope received over DataChannel', true,
        `dc inbound kinds: ${[...new Set(snap.dcIn)].join(', ')}`);
    } else {
      skip('dc-hello', 'host hello envelope received over DataChannel',
        `dc inbound kinds so far: ${[...new Set(snap.dcIn)].join(', ') || 'none'}`);
    }

    check('decode-size', 'video element has decoded dimensions',
      snap.video.videoWidth > 0 && snap.video.videoHeight > 0
        && snap.video.readyState >= 3,
      `${snap.video.videoWidth}x${snap.video.videoHeight}, readyState=${snap.video.readyState}, paused=${snap.video.paused}`);
    const timeDelta = after.video.currentTime - before.video.currentTime;
    check('decode-time', 'video currentTime advances (real playback)',
      timeDelta >= Math.min(1.5, opts.seconds / 2),
      `currentTime ${before.video.currentTime.toFixed(2)}s -> ${mid.video.currentTime.toFixed(2)}s -> ${after.video.currentTime.toFixed(2)}s (Δ${timeDelta.toFixed(2)}s)`);
    const decodedBefore = before.stats?.inbound?.framesDecoded ?? 0;
    const decodedAfter = after.stats?.inbound?.framesDecoded ?? 0;
    const bytesAfter = after.stats?.inbound?.bytesReceived ?? 0;
    check('inbound-rtp', 'getStats inbound-rtp framesDecoded grows (H264)',
      decodedAfter - decodedBefore >= 10 && decodedAfter >= 20
        && /H264/i.test(after.stats?.inboundCodec ?? ''),
      `framesDecoded ${decodedBefore} -> ${decodedAfter}, `
      + `framesReceived=${after.stats?.inbound?.framesReceived ?? 0}, `
      + `packets=${after.stats?.inbound?.packetsReceived ?? 0}, bytes=${bytesAfter}, `
      + `codec=${after.stats?.inboundCodec ?? 'n/a'}`);

    if (!opts.external) {
      const host = setup.host;
      const header = setup.sim.frameHeader({
        seq: 42, sessionId: SESSION_ID, id: 'frame-42',
      });
      const sent = host.sendXiFrameOverDc(header, setup.sim.syntheticJpeg(6000));
      const ackDeadline = Date.now() + 5000;
      while (Date.now() < ackDeadline
        && !host.receivedAcks.some((a) => a.seq === 42)) await sleep(100);
      const ack = host.receivedAcks.find((a) => a.seq === 42);
      const finalSnap = await snapshot();
      check('dc-ack', 'XI frame envelope over DC -> v2 ack back to host',
        sent && ack?.via === 'datachannel' && ack?.sessionId === SESSION_ID
          && ack?.id === 'frame-42' && finalSnap.lastAckSeq === 42,
        ack ? `ack seq=${ack.seq} via=${ack.via}` : 'no ack received at host');
    } else {
      skip('dc-ack', 'XI frame envelope over DC -> v2 ack back to host',
        'external host cannot be asked to inject a frame from here; '
        + 'covered by local mode and webrtc-e2e');
    }

    check('page-errors', 'no page errors during negotiation/media',
      snap.errors.length === 0, snap.errors.join('; ') || 'none');
    return result;
  } finally {
    stream?.stop();
    await chrome?.close();
    await page.close();
    await setup.close();
  }
}

function report(result, opts) {
  const failed = checks.filter((c) => c.status === 'fail');
  const passed = checks.filter((c) => c.status === 'pass');
  const skipped = checks.filter((c) => c.status === 'skip');
  result.summary = {
    pass: passed.length, fail: failed.length, skip: skipped.length,
    ok: failed.length === 0,
  };
  if (opts.json) {
    console.log(JSON.stringify(result, null, 2));
  } else {
    console.log(`headless-chrome-guest [${result.mode}]`
      + (result.browser ? ` — ${result.browser}` : '')
      + (result.mediaSource ? `\nmedia: ${result.mediaSource}` : ''));
    for (const c of checks) {
      const mark = c.status === 'pass' ? 'ok  ' : c.status === 'skip' ? 'skip' : 'FAIL';
      console.log(`${mark} - ${c.label}${c.detail ? ` (${c.detail})` : ''}`);
    }
    console.log(`\n${passed.length} passed, ${failed.length} failed, ${skipped.length} skipped`);
  }
  return failed.length === 0;
}

const invokedDirectly = process.argv[1]
  && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (invokedDirectly) {
  const opts = parseArgs(process.argv.slice(2));
  run(opts)
    .then((result) => { process.exitCode = report(result, opts) ? 0 : 1; })
    .catch((err) => {
      console.error(`headless-chrome-guest: ${err.message}`);
      process.exitCode = 1;
    });
}
