// Simulated companion host + guest with a REAL WebRTC stack (werift,
// pure-JS, MIT) talking through the REAL signaling room service.
//
// What is real here:
//   * pairing + room WebSocket relay (signaling/server.mjs, unmodified)
//   * SDP generation/parsing, ICE candidate gathering + connectivity
//     checks, DTLS handshake, SRTP media, SCTP DataChannel (werift)
//   * the wire envelopes: {type:"signal",kind:"sdp-offer"|"sdp-answer"|
//     "ice-candidate"|"ice-restart",payload} exactly as Swift
//     WebRTCSignal.envelope / PWA sendSignal produce them; XI binary
//     frame envelopes; v2 frame-chunk fallback envelopes; frame acks
//   * guest frame handling: pwa/bridge-v2.mjs parseBinaryFrame /
//     buildFrameAck / FrameChunkReassembler, imported unmodified
//
// What is simulated (and must not be over-claimed):
//   * the host peer is werift, not Swift + libwebrtc (stasel/WebRTC).
//     The negotiation *logic* mirrors WebRTCSession.swift /
//     SignalingClient.swift (host offerer, impolite on collision,
//     pending-candidate queue, one automatic ICE restart, hello
//     capability bit, webrtc-unsupported notice, frame-chunk pause
//     while media is connected), but libwebrtc interop, VideoToolbox
//     H.264 encode and Safari receive remain Mac/phone verification.
//   * the guest peer is werift, not the PWA in a browser. Its logic
//     mirrors pwa/app.js (polite rollback, pending ICE, degraded
//     fallback), but browser RTCPeerConnection behaviour is not proven.
//   * media payloads are synthetic H.264 NAL units / JPEG-magic bytes,
//     not a captured screen. RTP/SRTP transport is real; pixels are not.
//   * ICE runs on loopback host candidates. This sandbox blocks UDP
//     entirely (even 127.0.0.1), so ICE-TCP candidates are enabled and
//     are what gets selected here; on a normal dev machine the UDP
//     pair may win instead. Either way this proves the negotiation +
//     transport stack, NOT NAT traversal. Zero-relay is preserved:
//     iceServers is empty and werift's built-in public-STUN fallback
//     is explicitly disabled (iceUseDefaultStunServer:false) — without
//     that, werift would phone stun.l.google.com, which the companion
//     zero-relay policy forbids as a default.
//
// werift is a tests-lab devDependency only. The zero-dependency rule
// binds mac-host/signaling/pwa production code, not this lab; nothing
// here ships. Requires Node >= 22 (werift engines + global WebSocket).

import crypto from 'node:crypto';
import {
  parseBinaryFrame, buildFrameAck, FrameChunkReassembler,
} from '../../pwa/bridge-v2.mjs';
import {
  validateSessionDescription, validateOfferAnswer,
  validateIceCandidatePayload, candidateType, preferVideoCodec,
} from './webrtc-sdp.mjs';

export const CHUNK_RAW_BYTES = 32 * 1024; // Swift SignalingClient.chunkRawBytes

let werift = null;
export async function loadWerift() {
  if (!werift) werift = await import('werift');
  return werift;
}

export function peerConfig(env = process.env) {
  const { useH264, useVP8 } = werift;
  const bind = env.XI_WEBRTC_BIND ?? '127.0.0.1';
  return {
    iceServers: [],
    iceUseDefaultStunServer: false, // zero-relay: never phone public STUN
    ...(bind === 'all' ? {} : { iceInterfaceAddresses: { udp4: bind } }),
    iceUseIpv6: env.XI_WEBRTC_IPV6 === '1',
    // Sandbox UDP is blocked; ICE-TCP is the pair that can connect here.
    iceUseTcp: env.XI_WEBRTC_ICE_TCP !== '0',
    bundlePolicy: 'max-bundle',
    codecs: { video: [useH264(), useVP8()] }, // H264 first = host preference
  };
}

// ---------------------------------------------------------------- room client

export class RoomClient {
  constructor(port, roomId, token, role) {
    this.role = role;
    this.messages = [];
    this.waiters = [];
    this.onMessage = null;
    this.ws = new WebSocket(`ws://127.0.0.1:${port}/v1/rooms/${roomId}/ws?token=${token}`);
    this.opened = new Promise((resolve, reject) => {
      this.ws.addEventListener('open', resolve, { once: true });
      this.ws.addEventListener('error', reject, { once: true });
    });
    this.ws.addEventListener('message', (ev) => {
      const msg = JSON.parse(ev.data);
      this.messages.push(msg);
      const idx = this.waiters.findIndex((w) => w.pred(msg));
      if (idx >= 0) this.waiters.splice(idx, 1)[0].resolve(msg);
      this.onMessage?.(msg);
    });
  }

  send(obj) { this.ws.send(JSON.stringify(obj)); }
  close() { try { this.ws.close(); } catch { /* already closed */ } }

  waitFor(pred, label = 'message', timeoutMs = 8000) {
    const found = this.messages.find(pred);
    if (found) return Promise.resolve(found);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(
        `${this.role} timeout waiting for ${label}; got ${
          JSON.stringify(this.messages.map((m) => `${m.type}/${m.kind ?? ''}`))}`,
      )), timeoutMs);
      this.waiters.push({ pred, resolve: (m) => { clearTimeout(timer); resolve(m); } });
    });
  }
}

/** Create a pairing, redeem it, join both roles to the room. */
export async function pairAndJoin(port, { onHostRoom, onGuestRoom } = {}) {
  const post = async (path, body) => {
    const res = await fetch(`http://127.0.0.1:${port}${path}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
    });
    return { status: res.status, json: await res.json() };
  };
  const created = await post('/v1/pairings', {
    hostName: 'SimMac', hostPublicKey: 'A'.repeat(43),
  });
  if (created.status !== 201) throw new Error(`pairing failed: ${created.status}`);
  const { pairingId, roomId, token, hostToken } = created.json;
  const redeemed = await post(`/v1/pairings/${pairingId}/redeem`, {
    token, deviceName: 'SimPhone', devicePublicKey: 'B'.repeat(43),
  });
  if (redeemed.status !== 200) throw new Error(`redeem failed: ${redeemed.status}`);
  const hostRoom = new RoomClient(port, roomId, hostToken, 'host');
  onHostRoom?.(hostRoom); // construct sims synchronously: no message race
  const guestRoom = new RoomClient(port, roomId, redeemed.json.guestToken, 'guest');
  onGuestRoom?.(guestRoom);
  await Promise.all([hostRoom.opened, guestRoom.opened]);
  await hostRoom.waitFor((m) => m.type === 'welcome', 'host welcome');
  await guestRoom.waitFor((m) => m.type === 'welcome', 'guest welcome');
  return { hostRoom, guestRoom, roomId };
}

// ------------------------------------------------------------------- frames

/** Synthetic JPEG-magic bytes (SOI + JFIF APP0 + filler + EOI). Not a
 *  decodable image; the envelope/reassembly path only checks magic. */
export function syntheticJpeg(size = 4096, fill = 0x5a) {
  const buf = Buffer.alloc(size, fill);
  buf.set([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10], 0);
  buf.write('JFIF\0', 6, 'latin1');
  buf.set([0xff, 0xd9], size - 2);
  return buf;
}

export function isJpegMagic(bytes) {
  return bytes.length >= 4 && bytes[0] === 0xff && bytes[1] === 0xd8
    && bytes[bytes.length - 2] === 0xff && bytes[bytes.length - 1] === 0xd9;
}

/** XI magic + version 2 + UInt16BE header length + JSON header + JPEG.
 *  Byte-identical to Swift FrameEnvelope.pack. */
export function packXiFrame(header, jpeg) {
  const headerBytes = Buffer.from(JSON.stringify(header), 'utf8');
  const out = Buffer.alloc(5 + headerBytes.length + jpeg.length);
  out[0] = 0x58; out[1] = 0x49; out[2] = 2;
  out.writeUInt16BE(headerBytes.length, 3);
  headerBytes.copy(out, 5);
  Buffer.from(jpeg).copy(out, 5 + headerBytes.length);
  return out;
}

export function frameHeader({ seq, sessionId, id }) {
  return {
    v: 2, type: 'frame', kind: 'jpeg', id: id ?? `frame-${seq}`,
    sessionId, seq, windowID: 7, width: 1280, height: 800,
    ts: Date.now(), quality: 0.7, fps: 10,
  };
}

/** Swift SignalingClient.frameChunkEnvelopes, shape for shape. */
export function frameChunkEnvelopes(header, jpeg) {
  const seq = header.seq ?? 0;
  const sessionId = header.sessionId;
  const count = Math.ceil(jpeg.length / CHUNK_RAW_BYTES);
  const envelopes = [];
  for (let index = 0; index < count; index += 1) {
    const slice = jpeg.subarray(index * CHUNK_RAW_BYTES, (index + 1) * CHUNK_RAW_BYTES);
    const payload = {
      seq, index, count, data: Buffer.from(slice).toString('base64'),
      mime: 'image/jpeg',
    };
    for (const key of ['windowID', 'width', 'height', 'quality', 'fps']) {
      if (header[key] !== undefined) payload[key] = header[key];
    }
    if (sessionId) payload.sessionId = sessionId;
    envelopes.push({
      v: 2, type: 'frame', kind: 'frame-chunk',
      id: `frame-${seq}-${index}`, sessionId, seq, ts: header.ts ?? Date.now(),
      payload,
    });
  }
  return envelopes;
}

// ---------------------------------------------------------------- peer base

class PeerSim {
  constructor(role, room, opts = {}) {
    this.role = role;
    this.room = room;
    this.opts = opts;
    this.events = [];
    this.sentSignals = [];
    this.receivedSignals = [];
    this.validationErrors = [];
    this.pendingRemoteCandidates = [];
    this.hasRemoteDescription = false;
    this.localDescriptionSent = false;
    this.queuedLocalCandidates = [];
    this.makingOffer = false;
    this.dc = null;
    this.dcOpen = false;
    this.mediaConnected = false;
    this.closed = false;
    room.onMessage = (msg) => { this.handleRoomMessage(msg).catch((err) => this.log('error', String(err))); };
  }

  log(event, detail = '') {
    // Candidate strings carry addresses; logs keep type/transport only,
    // same rule as Swift WebRTCSession.
    this.events.push({ role: this.role, event, detail, at: Date.now() });
  }

  ensurePeer() {
    if (this.pc) return this.pc;
    const { RTCPeerConnection } = werift;
    const pc = new RTCPeerConnection(peerConfig());
    this.pc = pc;
    pc.onicecandidate = (ev) => {
      if (!ev.candidate) { this.log('ice-end-of-candidates'); return; }
      const init = {
        candidate: ev.candidate.candidate,
        sdpMid: ev.candidate.sdpMid ?? undefined,
        sdpMLineIndex: ev.candidate.sdpMLineIndex ?? undefined,
      };
      const check = validateIceCandidatePayload(init);
      if (!check.ok) this.validationErrors.push(`local candidate: ${check.errors.join('; ')}`);
      this.log('ice-local', `${check.candidate?.transport}/${candidateType(init.candidate)}`);
      // libwebrtc/PWA trickle after the SDP is on the wire; werift
      // gathers during setLocalDescription, so hold candidates until
      // the offer/answer has been sent, then trickle in order.
      if (this.localDescriptionSent) this.sendCandidate(init);
      else this.queuedLocalCandidates.push(init);
    };
    pc.oniceconnectionstatechange = () => {
      this.log('ice-state', pc.iceConnectionState);
      if (['disconnected', 'failed', 'closed'].includes(pc.iceConnectionState)) {
        this.mediaConnected = false;
        this.onMediaDown?.(pc.iceConnectionState);
      } else {
        this.updateMediaConnected();
      }
    };
    pc.onconnectionstatechange = () => {
      this.log('connection-state', pc.connectionState);
      this.updateMediaConnected();
    };
    pc.ondatachannel = (ev) => this.bindDataChannel(ev.channel);
    pc.ontrack = (ev) => this.onTrack?.(ev);
    return pc;
  }

  // Media counts as connected only once DTLS is up
  // (connectionState === 'connected'). werift reports
  // iceConnectionState 'completed' when *gathering* finishes, before
  // any connectivity check, so ICE state alone would claim media on a
  // path that never connected. libwebrtc's ICE connected/completed
  // (Swift onMediaStateChange) implies DTLS follows immediately; the
  // stricter check is the honest equivalent here.
  updateMediaConnected() {
    const connected = this.pc?.connectionState === 'connected';
    if (connected && !this.mediaConnected) {
      this.mediaConnected = true;
      this.onMediaConnected?.();
    }
  }

  bindDataChannel(dc) {
    this.dc = dc;
    dc.binaryType = 'arraybuffer';
    dc.onopen = () => {
      this.dcOpen = true;
      this.log('dc-open', dc.label);
      this.onDataChannelOpen?.();
    };
    dc.onclose = () => { this.dcOpen = false; this.log('dc-close', dc.label); };
    dc.onmessage = (ev) => this.onDataChannelMessage?.(ev.data);
  }

  sendSignal(kind, payload) {
    const envelope = { type: 'signal', kind, id: crypto.randomUUID(), payload };
    this.sentSignals.push(envelope);
    this.log('signal-out', kind);
    this.room.send(envelope);
  }

  sendCandidate(init) {
    if (this.opts.dropTrickle) { this.log('ice-dropped', 'simulated unreachable path'); return; }
    this.sendSignal('ice-candidate', init);
  }

  flushLocalCandidates() {
    this.localDescriptionSent = true;
    for (const init of this.queuedLocalCandidates.splice(0)) this.sendCandidate(init);
  }

  /** Strip embedded candidates from an SDP before sending (failure sim:
   *  candidates never reach the peer; the document stays legal SDP). */
  maybeStripCandidates(sdp) {
    if (!this.opts.dropTrickle) return sdp;
    return sdp.split(/\r\n|\n/)
      .filter((l) => !l.startsWith('a=candidate:') && l !== 'a=end-of-candidates')
      .join('\r\n') + '\r\n';
  }

  async addRemoteCandidate(payload) {
    const check = validateIceCandidatePayload(payload);
    if (check.endOfCandidates) { this.log('ice-remote-end'); return; }
    if (!check.ok) {
      this.validationErrors.push(`remote candidate: ${check.errors.join('; ')}`);
      this.log('ice-remote-invalid', check.errors.join('; '));
      return; // Swift drops malformed candidates; PWA ignores single failures
    }
    this.log('ice-remote', `${check.candidate.transport}/${check.candidate.type}`);
    if (!this.hasRemoteDescription) {
      this.pendingRemoteCandidates.push(payload);
      return;
    }
    try { await this.pc.addIceCandidate(payload); }
    catch (err) { this.log('ice-add-failed', String(err?.message ?? err)); }
  }

  async flushPendingRemoteCandidates() {
    this.hasRemoteDescription = true;
    for (const payload of this.pendingRemoteCandidates.splice(0)) {
      try { await this.pc.addIceCandidate(payload); }
      catch (err) { this.log('ice-add-failed', String(err?.message ?? err)); }
    }
  }

  validateRemoteDescription(desc) {
    const check = validateSessionDescription(desc);
    if (!check.ok) this.validationErrors.push(`remote ${desc.type}: ${check.errors.join('; ')}`);
    return check;
  }

  async waitForState(pred, label, timeoutMs = 10000) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      if (pred()) return true;
      await new Promise((r) => setTimeout(r, 25));
    }
    throw new Error(`${this.role} timeout waiting for ${label}; events=${
      JSON.stringify(this.events.map((e) => `${e.event}:${e.detail}`))}`);
  }

  async selectedPair() {
    if (!this.pc) return null;
    const stats = await this.pc.getStats();
    let pair = null;
    let transport = null;
    stats.forEach((s) => {
      if (s.type === 'transport') transport = s;
      if (s.type === 'candidate-pair' && (s.nominated || s.state === 'succeeded')) {
        if (!pair || s.state === 'succeeded') pair = s;
      }
    });
    const local = pair ? stats.get(pair.localCandidateId) : null;
    const remote = pair ? stats.get(pair.remoteCandidateId) : null;
    return {
      pairState: pair?.state ?? null,
      protocol: local?.protocol ?? null,
      localCandidateType: local?.candidateType ?? null,
      remoteCandidateType: remote?.candidateType ?? null,
      dtlsState: transport?.dtlsState ?? null,
      tlsVersion: transport?.tlsVersion ?? null,
      dtlsCipher: transport?.dtlsCipher ?? null,
    };
  }

  close() {
    this.closed = true;
    try { this.dc?.close(); } catch { /* ignore */ }
    try { this.pc?.close(); } catch { /* ignore */ }
    this.room.close();
  }
}

// ---------------------------------------------------------------- sim host
// Mirrors WebRTCSession.swift + the WebRTC-relevant slice of
// SignalingClient.swift. `webrtcEnabled:false` mirrors the env gate off.

export class SimHost extends PeerSim {
  constructor(room, opts = {}) {
    super('host', room, opts);
    this.webrtcEnabled = opts.webrtcEnabled !== false;
    this.sessionId = opts.sessionId ?? 'agent-session-42';
    this.iceRestartAttempted = false;
    this.webrtcNoticeSent = false;
    this.receivedAcks = [];
    this.receivedAppMessages = [];
    this.rtpSeq = 1000;
    this.rtpTimestamp = 0;
    this.negotiatedH264Pt = null;
    this.offerSdp = null;
    this.answerSdp = null;
  }

  sendHello() {
    // HostCore.helloObject + stampedV2, re-wrapped by SignalingClient
    // .sendText into {v2,type:"status",kind:"state",payload:{...}}.
    const hello = {
      type: 'hello', version: 2, permissions: {}, capturing: true,
      webrtc: { enabled: this.webrtcEnabled, compiledIn: this.webrtcEnabled },
      sessionId: this.sessionId,
    };
    this.room.send({
      v: 2, type: 'status', kind: 'state', id: crypto.randomUUID(),
      sessionId: this.sessionId, ts: Date.now(),
      payload: { ...hello, kind: 'hello' },
    });
    this.log('hello-out', `webrtc.enabled=${this.webrtcEnabled}`);
  }

  ensureHostPeer(createDataChannel) {
    const pc = this.ensurePeer();
    if (!this.track) {
      const { MediaStreamTrack } = werift;
      this.track = new MediaStreamTrack({ kind: 'video' });
      pc.addTransceiver(this.track, { direction: 'sendonly' });
    }
    if (createDataChannel && !this.dc) {
      this.bindDataChannel(pc.createDataChannel('companion', { ordered: true }));
    }
    return pc;
  }

  async startAsOfferer(iceRestart = false) {
    if (!this.webrtcEnabled) return;
    const pc = this.ensureHostPeer(true);
    if (pc.signalingState !== 'stable') { this.log('offer-skipped', pc.signalingState); return; }
    this.makingOffer = true;
    try {
      if (iceRestart) { pc.restartIce(); this.mediaConnected = false; }
      const offer = await pc.createOffer();
      // Swift munges H264 to the front before setLocalDescription so
      // both sides agree on the same document.
      const munged = preferVideoCodec(offer.sdp);
      await pc.setLocalDescription({ type: 'offer', sdp: munged });
      this.offerSdp = pc.localDescription.sdp;
      this.localDescriptionSent = false;
      this.sendSignal('sdp-offer', {
        type: 'offer', sdp: this.maybeStripCandidates(this.offerSdp),
      });
      this.flushLocalCandidates();
    } finally {
      this.makingOffer = false;
    }
  }

  async handleSignal(kind, payload) {
    this.receivedSignals.push({ kind, payload });
    if (!this.webrtcEnabled) { this.noteWebRTCUnsupported(kind); return; }
    switch (kind) {
      case 'sdp-answer': {
        const check = this.validateRemoteDescription(payload);
        this.answerSdp = payload.sdp;
        if (!check.ok) { this.log('answer-invalid', check.errors.join('; ')); return; }
        if (!this.pc || this.pc.signalingState !== 'have-local-offer') {
          this.log('answer-ignored', this.pc?.signalingState ?? 'no-pc');
          return;
        }
        const pairCheck = validateOfferAnswer(
          { type: 'offer', sdp: this.offerSdp }, payload);
        if (!pairCheck.ok) this.validationErrors.push(`offer/answer: ${pairCheck.errors.join('; ')}`);
        this.negotiatedH264Pt = Number(pairCheck.answer.summary.media
          .find((m) => m.type === 'video')?.h264Pt);
        await this.pc.setRemoteDescription(payload);
        await this.flushPendingRemoteCandidates();
        break;
      }
      case 'sdp-offer': {
        const check = this.validateRemoteDescription(payload);
        if (!check.ok) { this.log('offer-invalid', check.errors.join('; ')); return; }
        if (this.pc && this.pc.signalingState !== 'stable') {
          this.log('offer-collision-ignored', 'host is impolite');
          return;
        }
        const pc = this.ensureHostPeer(false);
        this.offerSdp = payload.sdp;
        await pc.setRemoteDescription(payload);
        await this.flushPendingRemoteCandidates();
        const answer = await pc.createAnswer();
        const munged = preferVideoCodec(answer.sdp);
        await pc.setLocalDescription({ type: 'answer', sdp: munged });
        this.answerSdp = pc.localDescription.sdp;
        const pairCheck = validateOfferAnswer(payload, { type: 'answer', sdp: this.answerSdp });
        if (!pairCheck.ok) this.validationErrors.push(`offer/answer: ${pairCheck.errors.join('; ')}`);
        this.negotiatedH264Pt = Number(pairCheck.answer.summary.media
          .find((m) => m.type === 'video')?.h264Pt);
        this.localDescriptionSent = false;
        this.sendSignal('sdp-answer', {
          type: 'answer', sdp: this.maybeStripCandidates(this.answerSdp),
        });
        this.flushLocalCandidates();
        break;
      }
      case 'ice-candidate':
        await this.addRemoteCandidate(payload);
        break;
      case 'ice-restart':
        this.iceRestartAttempted = false;
        await this.startAsOfferer(true);
        break;
      case 'renegotiate':
        await this.startAsOfferer(false);
        break;
      default:
        this.log('signal-unknown', kind);
    }
  }

  noteWebRTCUnsupported(kind) {
    this.log('webrtc-unsupported', kind);
    if (this.webrtcNoticeSent) return;
    this.webrtcNoticeSent = true;
    this.room.send({
      v: 2, type: 'status', kind: 'notice', id: crypto.randomUUID(),
      sessionId: this.sessionId, ts: Date.now(),
      payload: {
        kind: 'webrtc-unsupported',
        message: 'host WebRTC is disabled; streaming frame-chunk',
      },
    });
  }

  onMediaDown(state) {
    this.log('media-down', state);
    // Swift: one automatic ICE restart per failure episode.
    if (state === 'failed' && !this.iceRestartAttempted
        && this.pc?.signalingState === 'stable' && this.webrtcEnabled) {
      this.iceRestartAttempted = true;
      this.startAsOfferer(true).catch((err) => this.log('error', String(err)));
    }
  }

  onDataChannelOpen() {
    // Swift sends hello over the DataChannel itself once it opens.
    const hello = {
      v: 2, type: 'hello', kind: 'hello', id: crypto.randomUUID(),
      ts: Date.now(), sessionId: this.sessionId, version: 2,
      permissions: {}, capturing: true,
      webrtc: { enabled: this.webrtcEnabled, compiledIn: this.webrtcEnabled },
    };
    hello.payload = { ...hello };
    delete hello.payload.payload;
    this.dc.send(JSON.stringify(hello));
  }

  onDataChannelMessage(data) {
    if (typeof data !== 'string') { this.log('dc-binary-in', String(data?.byteLength ?? '')); return; }
    let msg;
    try { msg = JSON.parse(data); } catch { return; }
    // Room-lifecycle types are rejected on the DataChannel (Swift).
    if (['welcome', 'peer-joined', 'peer-left', 'signal', 'pong'].includes(msg.type)) {
      this.log('dc-lifecycle-rejected', msg.type);
      return;
    }
    this.routeAppMessage(msg, 'datachannel');
  }

  routeAppMessage(msg, via) {
    if (msg.type === 'ack' || msg.kind === 'ack' || msg.payload?.type === 'ack') {
      const ack = msg.payload?.type === 'ack' ? msg.payload : msg;
      if (ack.delivered !== undefined || ack.queued !== undefined) return; // delivery ack
      if (Number.isInteger(ack.seq)) {
        this.receivedAcks.push({ ...ack, via });
        this.log('frame-ack', `seq=${ack.seq} via=${via}`);
      }
      return;
    }
    this.receivedAppMessages.push({ ...msg, via });
    this.log('app-in', `${msg.kind ?? msg.type} via=${via}`);
  }

  async handleRoomMessage(msg) {
    if (msg.type === 'signal' && msg.from === 'guest') {
      await this.handleSignal(msg.kind, msg.payload ?? {});
    } else if (msg.type === 'status' && msg.payload) {
      const p = msg.payload;
      if (p.v === 2 && p.type === 'ack') this.routeAppMessage(p, 'signaling');
      else this.routeAppMessage(p, 'signaling');
    } else if (msg.type === 'ack' && Number.isInteger(msg.seq)) {
      this.routeAppMessage(msg, 'signaling');
    }
    // welcome / peer-joined / delivery ack: bookkeeping only.
    if (msg.type === 'peer-joined' && msg.role === 'guest') {
      this.sendHello();
      if (this.webrtcEnabled && this.opts.autoOffer !== false) {
        await this.startAsOfferer(false);
      }
    }
  }

  /** One synthetic H.264 access unit as a single-NAL RTP packet over
   *  SRTP. Payload embeds the frame seq/session so the guest can verify
   *  media-frame identity after depacketization. */
  sendMediaFrame(seq, { keyframe = false } = {}) {
    const { RtpPacket, RtpHeader } = werift;
    const pt = this.negotiatedH264Pt ?? 96;
    const marker = Buffer.from(`XI-FRAME seq=${seq} session=${this.sessionId}`, 'utf8');
    const payload = Buffer.concat([
      Buffer.from([keyframe ? 0x65 : 0x41]), // IDR / non-IDR slice NAL header
      marker,
      Buffer.alloc(64, 0xab),
    ]);
    const packet = new RtpPacket(new RtpHeader({
      payloadType: pt,
      sequenceNumber: this.rtpSeq,
      timestamp: this.rtpTimestamp,
      ssrc: 0x5849534c, // "XISL"
      marker: true,
    }), payload);
    this.rtpSeq = (this.rtpSeq + 1) & 0xffff;
    this.rtpTimestamp = (this.rtpTimestamp + 3000) >>> 0; // 30 fps @ 90 kHz
    this.track.writeRtp(packet);
    this.log('rtp-out', `frameSeq=${seq} pt=${pt}`);
  }

  /** XI binary frame over the DataChannel (Swift: DC up, media down). */
  sendXiFrameOverDc(header, jpeg) {
    if (!this.dcOpen) return false;
    // Latest-frame-wins backpressure cap, same 1 MB as Swift.
    if ((this.dc.bufferedAmount ?? 0) > 1_048_576) return false;
    this.dc.send(packXiFrame(header, jpeg));
    this.log('xi-frame-dc-out', `seq=${header.seq}`);
    return true;
  }

  /** frame-chunk fallback over the signaling room. Paused while media
   *  is connected, exactly like Swift sendBinary. */
  sendFrameChunkFallback(header, jpeg, { force = false } = {}) {
    if (this.mediaConnected && !force) {
      this.log('frame-chunk-paused', 'media connected');
      return 0;
    }
    const envelopes = frameChunkEnvelopes(header, jpeg);
    for (const envelope of envelopes) this.room.send(envelope);
    this.log('frame-chunk-out', `seq=${header.seq} chunks=${envelopes.length}`);
    return envelopes.length;
  }
}

// ---------------------------------------------------------------- sim guest
// Mirrors the WebRTC slice of pwa/app.js: polite peer, pending ICE,
// degraded fallback to frame-chunk, ack after frame display.

export class SimGuest extends PeerSim {
  constructor(room, opts = {}) {
    super('guest', room, opts);
    this.hostWebRTC = null; // null=unknown, boolean from hello
    this.mode = 'connecting'; // connecting | live | degraded
    this.degradedReasons = [];
    this.gotOffer = false;
    this.ignoreOffer = false;
    this.offerSdp = null;
    this.answerSdp = null;
    this.negotiatedH264Pt = null;
    this.rtpPackets = [];
    this.xiFrames = [];
    this.chunkFrames = [];
    this.receivedAppMessages = [];
    this.reassembler = new FrameChunkReassembler();
    this.mediaTimeoutMs = opts.mediaTimeoutMs ?? 16000; // PWA media timer scale
  }

  enterDegraded(reason) {
    // PWA updates the degraded reason on repeat entry; record every
    // reason so tests can see hello-disabled AND unsupported.
    this.mode = 'degraded';
    this.degradedReasons.push(reason);
    this.log('degraded', reason);
  }

  onMediaConnected() {
    if (this.mode === 'degraded') this.mode = 'live';
    this.log('media-live', '');
  }

  onMediaDown(state) {
    if (state === 'failed') this.enterDegraded('direct path failed; frame-chunk fallback');
  }

  onTrack(ev) {
    this.log('track', ev.track.kind);
    ev.track.onReceiveRtp.subscribe((packet) => {
      const payload = Buffer.from(packet.payload);
      const text = payload.subarray(1).toString('utf8');
      const match = text.match(/^XI-FRAME seq=(\d+) session=([A-Za-z0-9-]+)/);
      this.rtpPackets.push({
        payloadType: packet.header.payloadType,
        sequenceNumber: packet.header.sequenceNumber,
        timestamp: packet.header.timestamp,
        marker: packet.header.marker,
        ssrc: packet.header.ssrc,
        nalType: payload[0] & 0x1f,
        frameSeq: match ? Number(match[1]) : null,
        sessionId: match ? match[2] : null,
        payloadBytes: payload.length,
      });
      if (this.mode === 'connecting') this.mode = 'live';
    });
  }

  onDataChannelOpen() {
    this.dc.send(JSON.stringify({
      kind: 'hello', type: 'hello', role: 'viewer',
      caps: ['video', 'frame', 'approval', 'status', 'text'], ts: Date.now(),
    }));
  }

  onDataChannelMessage(data) {
    if (typeof data === 'string') {
      try {
        const msg = JSON.parse(data);
        this.receivedAppMessages.push(msg);
        this.log('app-in', `${msg.kind ?? msg.type} via=datachannel`);
        if (msg.kind === 'hello' && msg.webrtc) this.hostWebRTC = msg.webrtc.enabled;
      } catch { /* ignore */ }
      return;
    }
    const parsed = parseBinaryFrame(data);
    if (!parsed) { this.log('dc-binary-unparsed', ''); return; }
    const { header, jpeg } = parsed;
    this.xiFrames.push({ header, jpegBytes: jpeg.length, jpegMagic: isJpegMagic(jpeg) });
    this.log('xi-frame-dc-in', `seq=${header.seq}`);
    this.sendFrameAck(header);
  }

  /** PWA sendFrameAck -> sendV2: DataChannel if open, else the ack
   *  rides the room as status/notice with the full v2 ack as payload. */
  sendFrameAck(meta) {
    const ack = buildFrameAck(meta);
    if (this.dcOpen) {
      this.dc.send(JSON.stringify(ack));
      this.log('frame-ack-out', `seq=${ack.seq} via=datachannel`);
      return 'datachannel';
    }
    this.room.send({
      v: 2, type: 'status', kind: 'notice', id: ack.id,
      sessionId: ack.sessionId, ts: ack.ts, payload: ack,
    });
    this.log('frame-ack-out', `seq=${ack.seq} via=signaling`);
    return 'signaling';
  }

  async makeOffer(iceRestart = false) {
    const pc = this.ensurePeer();
    this.makingOffer = true;
    try {
      if (!pc.getTransceivers().some((t) => t.receiver?.track?.kind === 'video')
          && !this.hasRemoteDescription) {
        pc.addTransceiver('video', { direction: 'recvonly' });
      }
      if (!this.dc) this.bindDataChannel(pc.createDataChannel('companion'));
      if (iceRestart) pc.restartIce();
      const offer = await pc.createOffer();
      if (pc.signalingState !== 'stable') return;
      await pc.setLocalDescription(offer);
      this.offerSdp = pc.localDescription.sdp;
      this.localDescriptionSent = false;
      this.sendSignal('sdp-offer', {
        type: 'offer', sdp: this.maybeStripCandidates(this.offerSdp),
      });
      this.flushLocalCandidates();
    } finally {
      this.makingOffer = false;
    }
  }

  async handleOffer(payload) {
    const pc = this.ensurePeer();
    if (this.gotOffer) this.mediaConnected = false; // renegotiation/restart
    this.gotOffer = true;
    this.offerSdp = payload.sdp;
    const check = this.validateRemoteDescription(payload);
    if (!check.ok) {
      this.log('offer-invalid', check.errors.join('; '));
      this.enterDegraded('malformed host offer');
      return;
    }
    // Polite peer: roll back our own offer on collision (PWA handleOffer).
    const collision = this.makingOffer || pc.signalingState !== 'stable';
    this.ignoreOffer = false;
    if (collision) {
      try { await pc.setLocalDescription({ type: 'rollback' }); }
      catch { this.ignoreOffer = true; return; }
      this.log('offer-rollback', 'polite guest');
    }
    await pc.setRemoteDescription(payload);
    await this.flushPendingRemoteCandidates();
    const answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);
    this.answerSdp = pc.localDescription.sdp;
    const pairCheck = validateOfferAnswer(payload, { type: 'answer', sdp: this.answerSdp });
    if (!pairCheck.ok) this.validationErrors.push(`offer/answer: ${pairCheck.errors.join('; ')}`);
    this.negotiatedH264Pt = Number(pairCheck.answer.summary.media
      .find((m) => m.type === 'video')?.h264Pt);
    this.localDescriptionSent = false;
    this.sendSignal('sdp-answer', {
      type: 'answer', sdp: this.maybeStripCandidates(this.answerSdp),
    });
    this.flushLocalCandidates();
  }

  async handleAnswer(payload) {
    const pc = this.ensurePeer();
    this.answerSdp = payload.sdp;
    const check = this.validateRemoteDescription(payload);
    if (!check.ok) { this.log('answer-invalid', check.errors.join('; ')); return; }
    if (pc.signalingState !== 'have-local-offer') {
      this.log('answer-ignored', pc.signalingState);
      return;
    }
    const pairCheck = validateOfferAnswer(
      { type: 'offer', sdp: this.offerSdp }, payload);
    if (!pairCheck.ok) this.validationErrors.push(`offer/answer: ${pairCheck.errors.join('; ')}`);
    this.negotiatedH264Pt = Number(pairCheck.answer.summary.media
      .find((m) => m.type === 'video')?.h264Pt);
    await pc.setRemoteDescription(payload);
    await this.flushPendingRemoteCandidates();
  }

  requestIceRestart() {
    this.sendSignal('ice-restart', {});
  }

  /** Media never arrived within the budget -> degraded (PWA timers). */
  async awaitMediaOrDegrade(timeoutMs = this.mediaTimeoutMs) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      if (this.mediaConnected || this.rtpPackets.length > 0) return true;
      if (this.mode === 'degraded') return false;
      await new Promise((r) => setTimeout(r, 25));
    }
    this.enterDegraded('media timeout; frame-chunk fallback');
    return false;
  }

  handleFrameChunk(chunk) {
    const done = this.reassembler.add(chunk);
    if (!done) return;
    this.chunkFrames.push({
      seq: done.seq, sessionId: done.sessionId, id: done.id,
      jpegBytes: done.bytes.length, jpegMagic: isJpegMagic(done.bytes),
    });
    this.log('frame-chunk-in', `seq=${done.seq} bytes=${done.bytes.length}`);
    this.sendFrameAck(done);
  }

  async handleRoomMessage(msg) {
    if (msg.type === 'signal' && msg.from === 'host') {
      this.receivedSignals.push({ kind: msg.kind, payload: msg.payload });
      if (msg.kind === 'sdp-offer') await this.handleOffer(msg.payload);
      else if (msg.kind === 'sdp-answer') await this.handleAnswer(msg.payload);
      else if (msg.kind === 'ice-candidate') await this.addRemoteCandidate(msg.payload);
      else if (msg.kind === 'ice-restart' || msg.kind === 'renegotiate') {
        this.gotOffer = false;
        this.log('restart-requested-by-host', msg.kind);
      }
      return;
    }
    if (msg.type === 'frame' && msg.kind === 'frame-chunk') {
      this.handleFrameChunk({ ...msg.payload, id: msg.payload.id ?? msg.id,
        sessionId: msg.payload.sessionId ?? msg.sessionId });
      return;
    }
    if (msg.type === 'status' && msg.payload) {
      const p = msg.payload;
      if (msg.kind === 'frame-chunk') {
        this.handleFrameChunk({ ...p, sessionId: p.sessionId ?? msg.sessionId });
        return;
      }
      const app = { kind: 'status', ...p, sessionId: p.sessionId ?? msg.sessionId };
      this.receivedAppMessages.push(app);
      if (app.kind === 'hello' && app.webrtc
          && typeof app.webrtc.enabled === 'boolean') {
        this.hostWebRTC = app.webrtc.enabled;
        this.log('hello-in', `webrtc.enabled=${app.webrtc.enabled}`);
        if (!app.webrtc.enabled) {
          this.enterDegraded('host WebRTC disabled; frame-chunk fallback');
        }
      } else if (app.kind === 'webrtc-unsupported') {
        this.hostWebRTC = false;
        this.enterDegraded('host WebRTC unsupported; frame-chunk fallback');
      }
    }
  }
}
