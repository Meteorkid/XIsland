// WebRTC negotiation end-to-end: simulated guest <-> simulated host,
// real signaling room, real SDP/ICE/DTLS/SRTP/SCTP via werift (pure-JS
// WebRTC stack, lab-only devDependency). See src/webrtc-sim.mjs header
// for the honest boundary: this proves the companion signaling
// envelopes + negotiation logic + transport stack interoperate; it does
// NOT prove Swift/libwebrtc or Safari interop, NAT traversal, or real
// screen pixels. ICE runs on loopback host candidates (sandbox UDP is
// blocked, so ICE-TCP is what connects here; the selected protocol is
// asserted from getStats, not assumed).
//
// Run: npm install (once, tests-lab) && npm run test:webrtc
// Without werift installed the e2e cases skip loudly; the SDP/ICE
// structural unit cases are zero-dependency and always run.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { createSignalingServer } from '../../signaling/server.mjs';
import {
  validateSessionDescription, validateOfferAnswer, parseIceCandidate,
  validateIceCandidatePayload, preferVideoCodec, candidateType,
} from '../src/webrtc-sdp.mjs';
import {
  loadWerift, pairAndJoin, SimHost, SimGuest,
  syntheticJpeg, frameHeader, CHUNK_RAW_BYTES,
} from '../src/webrtc-sim.mjs';

const SESSION_ID = 'agent-session-42';
let weriftReady = false;
let weriftError = null;

before(async () => {
  try {
    await loadWerift();
    weriftReady = true;
  } catch (err) {
    weriftError = err;
  }
});

function requireWerift(t) {
  if (weriftReady) return true;
  t.skip(`werift not installed (cd tests-lab && npm install): ${weriftError?.message}`);
  return false;
}

/** Fresh signaling server + paired sim host/guest per scenario. */
async function setup(t, { hostOpts = {}, guestOpts = {} } = {}) {
  const app = createSignalingServer({});
  const { port } = await app.listen(0);
  let host;
  let guest;
  const { hostRoom, guestRoom } = await pairAndJoin(port, {
    onHostRoom: (room) => { host = new SimHost(room, { sessionId: SESSION_ID, ...hostOpts }); },
    onGuestRoom: (room) => { guest = new SimGuest(room, guestOpts); },
  });
  t.after(async () => {
    guest?.close();
    host?.close();
    await app.close();
  });
  return { app, port, host, guest, hostRoom, guestRoom };
}

async function waitConnected(host, guest) {
  const up = (peer) => peer.pc?.connectionState === 'connected'
    && peer.pc?.signalingState === 'stable' && peer.dcOpen;
  await guest.waitForState(() => up(guest), 'guest media+DC connected');
  await host.waitForState(() => up(host), 'host media+DC connected');
  // Let the sims' own media flags catch up with the transport state.
  guest.updateMediaConnected();
  host.updateMediaConnected();
}

/** A real sender keeps sending through an ICE restart; frames sent
 *  while ICE is checking are simply lost. Send until the guest has
 *  the full sequence, then verify identity/order of what arrived. */
async function sendMediaUntilReceived(host, guest, seqs, timeoutMs = 10000) {
  const deadline = Date.now() + timeoutMs;
  let attempt = 0;
  while (Date.now() < deadline) {
    for (const [i, seq] of seqs.entries()) {
      if (!guest.rtpPackets.some((p) => p.frameSeq === seq)) {
        host.sendMediaFrame(seq, { keyframe: i === 0 });
      }
    }
    attempt += 1;
    await new Promise((r) => setTimeout(r, 150));
    if (seqs.every((seq) => guest.rtpPackets.some((p) => p.frameSeq === seq))) break;
  }
  const got = seqs.map((seq) => guest.rtpPackets.find((p) => p.frameSeq === seq));
  assert.ok(got.every(Boolean),
    `media frames ${seqs} not received after ${attempt} attempts`);
  for (const packet of got) {
    assert.equal(packet.sessionId, SESSION_ID);
    assert.equal(packet.payloadType, guest.negotiatedH264Pt);
  }
  return got;
}

async function sendMediaAndVerify(host, guest, seqs) {
  const beforeCount = guest.rtpPackets.length;
  for (const [i, seq] of seqs.entries()) {
    host.sendMediaFrame(seq, { keyframe: i === 0 });
    await new Promise((r) => setTimeout(r, 20));
  }
  await guest.waitForState(
    () => guest.rtpPackets.length >= beforeCount + seqs.length,
    `${seqs.length} RTP packets at guest`);
  const got = guest.rtpPackets.slice(beforeCount);
  assert.deepEqual(got.map((p) => p.frameSeq), seqs);
  for (const [i, packet] of got.entries()) {
    assert.equal(packet.sessionId, SESSION_ID);
    assert.equal(packet.payloadType, guest.negotiatedH264Pt,
      'RTP payload type must be the negotiated H264 PT');
    assert.equal(packet.marker, true);
    assert.equal(packet.nalType, i === 0 ? 5 : 1, 'IDR first, then non-IDR slices');
    if (i > 0) {
      assert.equal(packet.sequenceNumber, (got[i - 1].sequenceNumber + 1) & 0xffff);
      assert.equal(packet.timestamp, (got[i - 1].timestamp + 3000) >>> 0);
    }
  }
  return got;
}

// ------------------------------------------------------- SDP/ICE unit cases

const VALID_OFFER = [
  'v=0',
  'o=- 4611733050430602919 2 IN IP4 127.0.0.1',
  's=-',
  't=0 0',
  'a=group:BUNDLE 0 1',
  'a=msid-semantic: WMS stream1',
  'm=video 9 UDP/TLS/RTP/SAVPF 102 96',
  'c=IN IP4 0.0.0.0',
  'a=rtcp:9 IN IP4 0.0.0.0',
  'a=ice-ufrag:abcd',
  'a=ice-pwd:abcdefghijklmnopqrstuv',
  'a=ice-options:trickle',
  'a=fingerprint:sha-256 ' + Array(32).fill('AB').join(':'),
  'a=setup:actpass',
  'a=mid:0',
  'a=sendonly',
  'a=rtcp-mux',
  'a=rtpmap:102 H264/90000',
  'a=rtcp-fb:102 nack pli',
  'a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f',
  'a=rtpmap:96 VP8/90000',
  'a=rtcp-fb:96 nack pli',
  'm=application 9 UDP/DTLS/SCTP webrtc-datachannel',
  'c=IN IP4 0.0.0.0',
  'a=ice-ufrag:abcd',
  'a=ice-pwd:abcdefghijklmnopqrstuv',
  'a=fingerprint:sha-256 ' + Array(32).fill('AB').join(':'),
  'a=setup:actpass',
  'a=mid:1',
  'a=sctp-port:5000',
  'a=max-message-size:65536',
  '',
].join('\r\n');

test('sdp validator accepts a well-formed companion offer', () => {
  const check = validateSessionDescription({ type: 'offer', sdp: VALID_OFFER });
  assert.deepEqual(check.errors, []);
  assert.equal(check.ok, true);
  assert.equal(check.summary.media[0].h264Pt, '102');
  assert.equal(check.summary.media[0].direction, 'sendonly');
  assert.equal(check.summary.media[1].sctpPort, 5000);
});

test('sdp validator rejects topology violations', () => {
  const cases = [
    ['answer with actpass setup',
      { type: 'answer', sdp: VALID_OFFER }, /a=setup must be active\|passive/],
    ['missing fingerprint',
      { type: 'offer', sdp: VALID_OFFER.replace(/a=fingerprint:[^\r]+\r\n/g, '') },
      /fingerprint/],
    ['VP8 ahead of H264',
      { type: 'offer', sdp: VALID_OFFER.replace('SAVPF 102 96', 'SAVPF 96 102') },
      /H264 must be the first/],
    ['H264 without packetization-mode=1',
      { type: 'offer', sdp: VALID_OFFER.replace('packetization-mode=1', 'packetization-mode=0') },
      /packetization-mode=1/],
    ['short ice-pwd',
      { type: 'offer', sdp: VALID_OFFER.replaceAll('abcdefghijklmnopqrstuv', 'short') },
      /ice-pwd/],
    ['audio m-line',
      { type: 'offer', sdp: VALID_OFFER.replace('m=application', 'm=audio') },
      /m=audio|application/],
    ['oversize sdp',
      { type: 'offer', sdp: VALID_OFFER + `a=x-pad:${'x'.repeat(70 * 1024)}\r\n` },
      /64 KB/],
    ['not sdp at all',
      { type: 'offer', sdp: 'hello' }, /starting with v=/],
  ];
  for (const [label, desc, pattern] of cases) {
    const check = validateSessionDescription(desc);
    assert.equal(check.ok, false, label);
    assert.match(check.errors.join('; '), pattern, label);
  }
});

test('offer/answer cross-validation catches mismatched pairs', () => {
  const answer = VALID_OFFER
    .replaceAll('a=setup:actpass', 'a=setup:active')
    .replace('a=sendonly', 'a=recvonly')
    .replaceAll('a=ice-ufrag:abcd', 'a=ice-ufrag:wxyz')
    .replaceAll(Array(32).fill('AB').join(':'), Array(32).fill('CD').join(':'));
  const good = validateOfferAnswer(
    { type: 'offer', sdp: VALID_OFFER }, { type: 'answer', sdp: answer });
  assert.deepEqual(good.errors, []);

  const sameDirection = validateOfferAnswer(
    { type: 'offer', sdp: VALID_OFFER },
    { type: 'answer', sdp: answer.replace('a=recvonly', 'a=sendonly') });
  assert.match(sameDirection.errors.join('; '), /direction sendonly answered as sendonly/);

  const unofferedPt = validateOfferAnswer(
    { type: 'offer', sdp: VALID_OFFER },
    { type: 'answer', sdp: answer.replace('SAVPF 102 96', 'SAVPF 102 111')
      .replace('a=rtpmap:96 VP8/90000', 'a=rtpmap:111 VP9/90000') });
  assert.match(unofferedPt.errors.join('; '), /payload type 111 was not offered/);
});

test('preferVideoCodec mirrors Swift WebRTCSDP munging', () => {
  const vp8First = VALID_OFFER.replace('SAVPF 102 96', 'SAVPF 96 102');
  const munged = preferVideoCodec(vp8First);
  assert.match(munged, /m=video 9 UDP\/TLS\/RTP\/SAVPF 102 96\r\n/);
  assert.equal(preferVideoCodec(VALID_OFFER), VALID_OFFER, 'already-first is a no-op');
  const noH264 = VALID_OFFER.replace('H264/90000', 'VP9/90000');
  assert.equal(preferVideoCodec(noH264), noH264, 'no H264 rtpmap is a no-op');
});

test('ice candidate grammar: valid shapes parse, invalid shapes reject', () => {
  const valid = [
    'candidate:1 1 udp 2122260223 192.168.1.8 54321 typ host generation 0 ufrag abcd',
    'candidate:2 1 tcp 1518280447 127.0.0.1 9 typ host tcptype active generation 0',
    'candidate:3 1 udp 1686052607 203.0.113.9 3478 typ srflx raddr 192.168.1.8 rport 54321 generation 0',
    'candidate:4 1 udp 2122260223 fd00::1 54321 typ host',
    'candidate:5 1 udp 2122260223 abc123.local 54321 typ host',
  ];
  for (const text of valid) {
    const parsed = parseIceCandidate(text);
    assert.deepEqual(parsed.errors, [], text);
    assert.equal(candidateType(text), parsed.candidate.type);
  }
  const invalid = [
    ['candidate:1 1 udp 2122260223 192.168.1.8 70000 typ host', /port/],
    ['candidate:1 1 udp 0 192.168.1.8 54321 typ host', /priority/],
    ['candidate:1 1 udp 2122260223 999.168.1.8 54321 typ host', /address/],
    ['candidate:1 1 udp 2122260223 192.168.1.8 54321 typ bogus', /type/],
    ['candidate:1 1 tcp 1518280447 127.0.0.1 54321 typ host', /tcptype/],
    ['candidate:1 1 udp 1686052607 203.0.113.9 3478 typ srflx', /raddr/],
    ['1 1 udp 2122260223 192.168.1.8 54321 typ host', /candidate:/],
    ['candidate:1 1 udp', /at least 8/],
  ];
  for (const [text, pattern] of invalid) {
    const parsed = parseIceCandidate(text);
    assert.equal(parsed.ok, false, text);
    assert.match(parsed.errors.join('; '), pattern, text);
  }
  // Payload-level rules mirror Swift WebRTCSignal.iceCandidate.
  assert.equal(validateIceCandidatePayload({ candidate: '' }).endOfCandidates, true);
  assert.equal(validateIceCandidatePayload({
    candidate: valid[0], sdpMid: '0', sdpMLineIndex: 0,
  }).ok, true);
  assert.match(validateIceCandidatePayload({ candidate: valid[0] }).errors.join('; '),
    /sdpMid or sdpMLineIndex/);
  assert.match(validateIceCandidatePayload({
    candidate: valid[0], sdpMLineIndex: -1,
  }).errors.join('; '), /sdpMLineIndex/);
});

// ------------------------------------------------------------- e2e scenarios

test('host offerer: hello -> offer/answer/trickle -> ICE+DTLS -> RTP + DC XI frame + ack',
  { timeout: 30000 }, async (t) => {
    if (!requireWerift(t)) return;
    const { host, guest } = await setup(t);

    await guest.waitForState(() => guest.hostWebRTC === true, 'hello capability bit');
    await waitConnected(host, guest);

    // Both sides structurally validated every SDP/candidate they received.
    assert.deepEqual(host.validationErrors, []);
    assert.deepEqual(guest.validationErrors, []);
    const pair = validateOfferAnswer(
      { type: 'offer', sdp: host.offerSdp }, { type: 'answer', sdp: guest.answerSdp });
    assert.deepEqual(pair.errors, []);
    assert.equal(pair.offer.summary.media[0].direction, 'sendonly');
    assert.equal(pair.answer.summary.media[0].direction, 'recvonly');

    // Trickle actually crossed the room in both directions, after the SDP.
    const hostKinds = host.sentSignals.map((s) => s.kind);
    const guestKinds = guest.sentSignals.map((s) => s.kind);
    assert.equal(hostKinds[0], 'sdp-offer');
    assert.ok(hostKinds.filter((k) => k === 'ice-candidate').length >= 1, 'host trickle');
    assert.equal(guestKinds[0], 'sdp-answer');
    assert.ok(guestKinds.filter((k) => k === 'ice-candidate').length >= 1, 'guest trickle');
    for (const signal of [...host.sentSignals, ...guest.sentSignals]) {
      assert.equal(signal.type, 'signal');
      if (signal.kind === 'ice-candidate') {
        assert.equal(validateIceCandidatePayload(signal.payload).ok, true);
        assert.equal(candidateType(signal.payload.candidate), 'host',
          'zero-relay: only host candidates, no srflx/relay in the lab');
      }
    }

    // Real transport: selected pair + DTLS state from getStats.
    const selected = await guest.selectedPair();
    t.diagnostic(`selected pair: ${JSON.stringify(selected)}`);
    assert.equal(selected.pairState, 'succeeded');
    assert.ok(['udp', 'tcp'].includes(selected.protocol));
    assert.equal(selected.localCandidateType, 'host');
    assert.equal(selected.remoteCandidateType, 'host');
    assert.equal(selected.dtlsState, 'connected');
    assert.match(selected.tlsVersion ?? '', /DTLS/);

    // Media frames over SRTP, depacketized + identity-checked at guest.
    await sendMediaAndVerify(host, guest, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    assert.equal(guest.mode, 'live');

    // App traffic over the DataChannel both ways (hello each side).
    await host.waitForState(
      () => host.receivedAppMessages.some((m) => m.kind === 'hello' && m.via === 'datachannel'),
      'guest hello over DC');
    await guest.waitForState(
      () => guest.receivedAppMessages.some((m) => m.kind === 'hello'),
      'host hello over DC');

    // XI binary frame envelope over DC -> guest parses with the real
    // PWA bridge-v2 code -> ack returns over DC with seq/sessionId/id.
    const header = frameHeader({ seq: 42, sessionId: SESSION_ID, id: 'frame-42' });
    assert.equal(host.sendXiFrameOverDc(header, syntheticJpeg(6000)), true);
    await guest.waitForState(() => guest.xiFrames.length === 1, 'XI frame at guest');
    assert.equal(guest.xiFrames[0].header.seq, 42);
    assert.equal(guest.xiFrames[0].header.sessionId, SESSION_ID);
    assert.equal(guest.xiFrames[0].header.v, 2);
    assert.equal(guest.xiFrames[0].jpegMagic, true);
    assert.equal(guest.xiFrames[0].jpegBytes, 6000);
    await host.waitForState(() => host.receivedAcks.length === 1, 'frame ack at host');
    assert.deepEqual(
      (({ seq, sessionId, id, via }) => ({ seq, sessionId, id, via }))(host.receivedAcks[0]),
      { seq: 42, sessionId: SESSION_ID, id: 'frame-42', via: 'datachannel' });

    // While media is connected the frame-chunk relay stays paused.
    assert.equal(host.sendFrameChunkFallback(
      frameHeader({ seq: 43, sessionId: SESSION_ID }), syntheticJpeg(6000)), 0);
    await new Promise((r) => setTimeout(r, 200));
    assert.equal(guest.chunkFrames.length, 0);
  });

test('ice-restart: guest request -> host re-offer with new ufrag -> media resumes',
  { timeout: 30000 }, async (t) => {
    if (!requireWerift(t)) return;
    const { host, guest } = await setup(t);
    await waitConnected(host, guest);
    await sendMediaAndVerify(host, guest, [1, 2, 3]);
    const ufragOf = (sdp) => sdp.match(/a=ice-ufrag:(\S+)/)[1];
    const firstUfrag = ufragOf(host.offerSdp);
    const offersBefore = guest.receivedSignals.filter((s) => s.kind === 'sdp-offer').length;

    guest.requestIceRestart();
    await guest.waitForState(
      () => guest.receivedSignals.filter((s) => s.kind === 'sdp-offer').length > offersBefore,
      'restart offer at guest');
    assert.notEqual(ufragOf(host.offerSdp), firstUfrag, 'ICE restart must rotate ufrag');
    await waitConnected(host, guest);
    assert.deepEqual(host.validationErrors, []);
    assert.deepEqual(guest.validationErrors, []);
    await sendMediaUntilReceived(host, guest, [4, 5, 6]);

    // DataChannel survives the restart; XI frame + ack still round-trip.
    const header = frameHeader({ seq: 7, sessionId: SESSION_ID });
    assert.equal(host.sendXiFrameOverDc(header, syntheticJpeg(3000)), true);
    await host.waitForState(
      () => host.receivedAcks.some((a) => a.seq === 7), 'post-restart ack');
  });

test('guest offer fallback: PWA offers recvonly+DC, host answers and adopts DC',
  { timeout: 30000 }, async (t) => {
    if (!requireWerift(t)) return;
    const { host, guest } = await setup(t, { hostOpts: { autoOffer: false } });
    await guest.waitForState(() => guest.hostWebRTC === true, 'hello capability bit');
    await guest.makeOffer(false);
    await waitConnected(host, guest);
    assert.deepEqual(host.validationErrors, []);
    assert.deepEqual(guest.validationErrors, []);
    const pair = validateOfferAnswer(
      { type: 'offer', sdp: guest.offerSdp }, { type: 'answer', sdp: host.answerSdp });
    assert.deepEqual(pair.errors, []);
    assert.equal(pair.offer.summary.media[0].direction, 'recvonly');
    assert.equal(pair.answer.summary.media[0].direction, 'sendonly');
    await sendMediaAndVerify(host, guest, [11, 12, 13]);
  });

test('glare: crossing offers resolve host-wins, guest rolls back (polite)',
  { timeout: 30000 }, async (t) => {
    if (!requireWerift(t)) return;
    const { host, guest } = await setup(t, { hostOpts: { autoOffer: false } });
    await guest.waitForState(() => guest.hostWebRTC === true, 'hello capability bit');

    // Hold guest->host room traffic so the two offers genuinely cross:
    // guest offers, host offers before seeing it, then release.
    const held = [];
    const dispatch = host.room.onMessage;
    host.room.onMessage = (msg) => held.push(msg);
    await guest.makeOffer(false);
    await host.startAsOfferer(false);
    host.room.onMessage = dispatch;
    for (const msg of held.splice(0)) await dispatch(msg);

    await waitConnected(host, guest);
    assert.ok(guest.events.some((e) => e.event === 'offer-rollback'),
      'guest must roll back its own offer');
    assert.ok(host.events.some((e) => e.event === 'offer-collision-ignored'),
      'host must ignore the crossing guest offer');
    assert.deepEqual(host.validationErrors, []);
    assert.deepEqual(guest.validationErrors, []);
    await sendMediaAndVerify(host, guest, [21, 22]);
  });

test('gate off: hello enabled=false -> degraded -> webrtc-unsupported once -> frame-chunk + ack',
  { timeout: 30000 }, async (t) => {
    if (!requireWerift(t)) return;
    const { host, guest, guestRoom } = await setup(t, {
      hostOpts: { webrtcEnabled: false },
    });
    await guest.waitForState(() => guest.mode === 'degraded', 'guest degraded on hello');
    assert.equal(guest.hostWebRTC, false);
    assert.equal(host.pc, undefined, 'gate-off host must not create a peer connection');

    // An older PWA that offers anyway gets exactly one unsupported notice.
    await guest.makeOffer(false);
    await guest.waitForState(
      () => guest.degradedReasons.some((r) => r.includes('unsupported')),
      'webrtc-unsupported at guest');
    await guest.makeOffer(false).catch(() => {});
    await new Promise((r) => setTimeout(r, 300));
    const notices = guestRoom.messages.filter(
      (m) => m.payload?.kind === 'webrtc-unsupported');
    assert.equal(notices.length, 1, 'unsupported notice is sent once (Swift guard)');

    // Frame-chunk fallback carries a >64 KB frame in 32 KB raw slices;
    // guest reassembles with the real PWA reassembler and acks over
    // signaling (no DataChannel), seq/sessionId intact.
    const jpeg = syntheticJpeg(70 * 1024);
    const header = frameHeader({ seq: 99, sessionId: SESSION_ID, id: 'frame-99' });
    const chunks = host.sendFrameChunkFallback(header, jpeg);
    assert.equal(chunks, Math.ceil(jpeg.length / CHUNK_RAW_BYTES));
    const wireChunks = guestRoom.messages.filter((m) => m.kind === 'frame-chunk');
    for (const chunk of wireChunks) {
      assert.equal(chunk.v, 2);
      assert.equal(chunk.type, 'frame');
      assert.equal(chunk.sessionId, SESSION_ID);
      assert.equal(chunk.seq, 99);
      assert.ok(chunk.payload.data.length <= 48 * 1024,
        'base64 slice stays inside the 48 KB chunk budget');
      assert.equal(chunk.payload.sessionId, SESSION_ID);
    }
    await guest.waitForState(() => guest.chunkFrames.length === 1, 'reassembled frame');
    assert.equal(guest.chunkFrames[0].seq, 99);
    assert.equal(guest.chunkFrames[0].sessionId, SESSION_ID);
    assert.equal(guest.chunkFrames[0].jpegBytes, jpeg.length);
    assert.equal(guest.chunkFrames[0].jpegMagic, true);
    await host.waitForState(() => host.receivedAcks.length === 1, 'chunk ack at host');
    assert.equal(host.receivedAcks[0].seq, 99);
    assert.equal(host.receivedAcks[0].sessionId, SESSION_ID);
    assert.equal(host.receivedAcks[0].via, 'signaling');
  });

test('ice unreachable: offer/answer complete, media times out, frame-chunk takes over',
  { timeout: 30000 }, async (t) => {
    if (!requireWerift(t)) return;
    // Candidates never reach the peer (stripped from SDP + trickle
    // dropped): the symmetric-NAT / zero-relay failure shape.
    const { host, guest } = await setup(t, {
      hostOpts: { dropTrickle: true },
      guestOpts: { dropTrickle: true, mediaTimeoutMs: 1500 },
    });
    await guest.waitForState(() => guest.answerSdp !== null, 'answer exchanged');
    assert.deepEqual(guest.validationErrors, [],
      'candidate-less SDP is still structurally valid');
    assert.equal(await guest.awaitMediaOrDegrade(1500), false);
    assert.equal(guest.mode, 'degraded');
    assert.match(guest.degradedReasons.join('; '), /media timeout/);
    assert.equal(guest.mediaConnected, false);
    assert.notEqual(guest.pc.iceConnectionState, 'connected');

    const jpeg = syntheticJpeg(40 * 1024);
    const header = frameHeader({ seq: 55, sessionId: SESSION_ID });
    assert.ok(host.sendFrameChunkFallback(header, jpeg) >= 2,
      'fallback resumes while media is down');
    await guest.waitForState(() => guest.chunkFrames.length === 1, 'fallback frame');
    assert.equal(guest.chunkFrames[0].jpegMagic, true);
    await host.waitForState(
      () => host.receivedAcks.some((a) => a.seq === 55 && a.via === 'signaling'),
      'fallback ack at host');
  });

test('malformed signaling is rejected without wedging negotiation',
  { timeout: 30000 }, async (t) => {
    if (!requireWerift(t)) return;
    const { host, guest, hostRoom, guestRoom } = await setup(t, {
      hostOpts: { autoOffer: false },
    });
    await guest.waitForState(() => guest.hostWebRTC === true, 'hello capability bit');

    // Answer before any offer: Swift have-local-offer guard ignores it.
    guestRoom.send({
      type: 'signal', kind: 'sdp-answer', id: 'early-answer',
      payload: { type: 'answer', sdp: VALID_OFFER.replaceAll('actpass', 'active') },
    });
    // Malformed candidates both ways + end-of-candidates: dropped, no crash.
    guestRoom.send({
      type: 'signal', kind: 'ice-candidate', id: 'bad-ice-1',
      payload: { candidate: 'candidate:1 1 udp 1 999.1.1.1 9 typ host', sdpMid: '0', sdpMLineIndex: 0 },
    });
    hostRoom.send({
      type: 'signal', kind: 'ice-candidate', id: 'bad-ice-2',
      payload: { candidate: 'not-a-candidate', sdpMid: '0', sdpMLineIndex: 0 },
    });
    hostRoom.send({
      type: 'signal', kind: 'ice-candidate', id: 'eoc',
      payload: { candidate: '', sdpMid: '0', sdpMLineIndex: 0 },
    });
    // Malformed offer (no fingerprint): guest rejects + degrades, but a
    // later valid offer still negotiates.
    hostRoom.send({
      type: 'signal', kind: 'sdp-offer', id: 'bad-offer',
      payload: {
        type: 'offer',
        sdp: VALID_OFFER.replace(/a=fingerprint:[^\r]+\r\n/g, ''),
      },
    });
    await guest.waitForState(
      () => guest.events.some((e) => e.event === 'offer-invalid'), 'bad offer rejected');
    await host.waitForState(
      () => host.events.some((e) => e.event === 'answer-ignored'), 'early answer ignored');
    assert.ok(host.validationErrors.some((e) => e.includes('remote candidate')));
    assert.ok(guest.validationErrors.some((e) => e.includes('remote candidate')));
    assert.ok(guest.events.some((e) => e.event === 'ice-remote-end'));

    host.validationErrors.length = 0;
    guest.validationErrors.length = 0;
    await host.startAsOfferer(false);
    await waitConnected(host, guest);
    assert.deepEqual(host.validationErrors, []);
    assert.deepEqual(guest.validationErrors, []);
    await sendMediaAndVerify(host, guest, [31, 32]);
    assert.equal(guest.mode, 'live', 'valid negotiation recovers from degraded');
  });

after(() => {
  // Nothing global to tear down; per-test cleanup runs via t.after.
});
