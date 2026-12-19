// SDP / ICE structural validation for the companion WebRTC negotiation.
//
// Why this exists: the Swift host (WebRTCSupport.swift) only shape-checks
// inbound signaling ({type,sdp} with an "v=" prefix and a 64 KB cap;
// candidate strings with a "candidate:" prefix and a 1 KB cap) and then
// hands the document to libwebrtc, which is the real validator. In the
// sandbox there is no libwebrtc, so this module is the strict checker the
// simulated guest/host run on every offer/answer/candidate that crosses
// the real signaling room: RFC 4566 line grammar, RFC 9429 (JSEP)
// offer/answer invariants for our topology (one sendonly/recvonly video
// m-line, one SCTP DataChannel m-line, BUNDLE, rtcp-mux, DTLS-SRTP
// fingerprint/setup), and RFC 8445 candidate grammar.
//
// It deliberately does NOT try to be a full SDP parser: unknown a= lines
// are preserved and ignored, exactly like a real stack tolerates them.
// Clean-room, zero dependencies.

// RFC 8445 ice-char is ALPHA / DIGIT / "+" / "/". Real stacks also emit
// base64url ufrag/pwd on ICE restart (werift does: e.g. "e_nlhd2X"),
// and rejecting those would fail a negotiation that actually works,
// so "-" and "_" are accepted here and flagged in the lab report.
const ICE_CHARS = /^[A-Za-z0-9+/_-]+$/;
const FINGERPRINT_SHA256 = /^sha-256 (?:[0-9A-Fa-f]{2}:){31}[0-9A-Fa-f]{2}$/;

/** Split an SDP document into session + media sections. */
export function parseSdp(sdp) {
  if (typeof sdp !== 'string') throw new TypeError('parseSdp: sdp must be a string');
  const lines = sdp.split(/\r\n|\n/).filter((l) => l.length > 0);
  const session = { lines: [], attrs: new Map() };
  const media = [];
  let current = session;
  for (const line of lines) {
    const eq = line.indexOf('=');
    const key = eq === 1 ? line[0] : null;
    const value = eq === 1 ? line.slice(2) : line;
    if (key === 'm') {
      const [type, port, proto, ...formats] = value.split(' ');
      current = {
        type, port: Number(port), proto, formats,
        lines: [line], attrs: new Map(), candidates: [],
      };
      media.push(current);
      continue;
    }
    current.lines.push(line);
    if (key === 'a') {
      const colon = value.indexOf(':');
      const name = colon >= 0 ? value.slice(0, colon) : value;
      const attrValue = colon >= 0 ? value.slice(colon + 1) : '';
      if (!current.attrs.has(name)) current.attrs.set(name, []);
      current.attrs.get(name).push(attrValue);
      if (name === 'candidate' && current !== session) {
        current.candidates.push(`candidate:${attrValue}`);
      }
    }
  }
  return { session, media, lines };
}

function attr(section, name) {
  return section.attrs.get(name)?.[0];
}
function hasAttr(section, name) {
  return section.attrs.has(name);
}

/** Codec table of one m=video section: [{pt, name, clock, fmtp}]. */
export function videoCodecs(section) {
  const fmtp = new Map();
  for (const value of section.attrs.get('fmtp') ?? []) {
    const [pt, params] = value.split(' ', 2);
    fmtp.set(pt, params ?? '');
  }
  const codecs = [];
  for (const pt of section.formats) {
    const rtpmap = (section.attrs.get('rtpmap') ?? [])
      .find((v) => v.startsWith(`${pt} `));
    if (!rtpmap) { codecs.push({ pt, name: null, clock: null, fmtp: fmtp.get(pt) }); continue; }
    const encoding = rtpmap.slice(pt.length + 1);
    const [name, clock] = encoding.split('/');
    codecs.push({ pt, name, clock: Number(clock), fmtp: fmtp.get(pt) });
  }
  return codecs;
}

/**
 * Validate one session description for the companion topology.
 * `type` is 'offer' | 'answer'. Returns {ok, errors, parsed, summary};
 * never throws on bad input (a malformed offer is a test case, not a crash).
 */
export function validateSessionDescription({ type, sdp } = {}) {
  const errors = [];
  const fail = (msg) => errors.push(msg);
  if (type !== 'offer' && type !== 'answer') fail(`type must be offer|answer, got ${type}`);
  if (typeof sdp !== 'string' || !sdp.startsWith('v=')) {
    return { ok: false, errors: [...errors, 'sdp must be a string starting with v='], parsed: null, summary: null };
  }
  // Same cap the Swift host enforces before libwebrtc sees the document.
  if (sdp.length > 64 * 1024) fail(`sdp exceeds 64 KB host cap (${sdp.length} bytes)`);

  let parsed;
  try { parsed = parseSdp(sdp); } catch (err) { return { ok: false, errors: [String(err)], parsed: null, summary: null }; }
  const { session, media } = parsed;

  for (const line of parsed.lines) {
    if (!/^[a-z]=/.test(line)) fail(`malformed SDP line: ${JSON.stringify(line.slice(0, 40))}`);
  }
  if (parsed.lines[0] !== 'v=0') fail('first line must be v=0');
  for (const key of ['o=', 's=', 't=']) {
    if (!session.lines.some((l) => l.startsWith(key))) fail(`missing session ${key} line`);
  }
  if (media.length === 0) fail('no m= sections');

  const mids = media.map((m) => attr(m, 'mid'));
  if (mids.some((mid) => mid === undefined)) fail('every m= section needs a=mid');
  if (new Set(mids).size !== mids.length) fail(`duplicate mids: ${mids.join(',')}`);
  const bundle = attr(session, 'group');
  if (!bundle || !bundle.startsWith('BUNDLE ')) {
    fail('missing a=group:BUNDLE (host negotiates max-bundle)');
  } else {
    const bundled = bundle.slice('BUNDLE '.length).trim().split(/\s+/);
    const active = media.filter((m) => m.port !== 0).map((m) => attr(m, 'mid'));
    if (JSON.stringify(bundled) !== JSON.stringify(active)) {
      fail(`BUNDLE mids ${bundled} != active m-line mids ${active}`);
    }
  }

  const summary = { mids, media: [] };
  for (const section of media) {
    const mid = attr(section, 'mid');
    const info = { mid, type: section.type, proto: section.proto, port: section.port };
    summary.media.push(info);
    if (section.port === 0) { info.rejected = true; continue; } // rejected m-line
    if (!Number.isInteger(section.port) || section.port < 0 || section.port > 65535) {
      fail(`mid ${mid}: bad m= port ${section.port}`);
    }
    // ICE + DTLS identity, per m-line (BUNDLE duplicates are fine).
    const ufrag = attr(section, 'ice-ufrag');
    const pwd = attr(section, 'ice-pwd');
    if (!ufrag || ufrag.length < 4 || ufrag.length > 256 || !ICE_CHARS.test(ufrag)) {
      fail(`mid ${mid}: a=ice-ufrag missing or not 4..256 ice-chars`);
    }
    if (!pwd || pwd.length < 22 || pwd.length > 256 || !ICE_CHARS.test(pwd)) {
      fail(`mid ${mid}: a=ice-pwd missing or not 22..256 ice-chars`);
    }
    info.ufrag = ufrag;
    const fingerprint = section.attrs.get('fingerprint')?.[0];
    const sessionFingerprint = session.attrs.get('fingerprint')?.[0];
    const fp = fingerprint ?? sessionFingerprint;
    if (!fp || !FINGERPRINT_SHA256.test(fp)) {
      fail(`mid ${mid}: a=fingerprint must be sha-256 with 32 hex bytes`);
    }
    info.fingerprint = fp;
    const setup = attr(section, 'setup') ?? attr(session, 'setup');
    info.setup = setup;
    // Initial offers are actpass; renegotiation offers keep the
    // established DTLS role (RFC 5763 §5), so active/passive are legal
    // there. Complementarity with the answer is cross-checked in
    // validateOfferAnswer.
    if (type === 'offer' && !['actpass', 'active', 'passive'].includes(setup)) {
      fail(`mid ${mid}: offer a=setup must be actpass|active|passive, got ${setup}`);
    }
    if (type === 'answer' && setup !== 'active' && setup !== 'passive') {
      fail(`mid ${mid}: answer a=setup must be active|passive, got ${setup}`);
    }
    for (const candidate of section.candidates) {
      const parsedCandidate = parseIceCandidate(candidate);
      if (!parsedCandidate.ok) fail(`mid ${mid}: embedded candidate invalid: ${parsedCandidate.errors.join('; ')}`);
    }

    if (section.type === 'video') {
      if (section.proto !== 'UDP/TLS/RTP/SAVPF') fail(`mid ${mid}: video proto must be UDP/TLS/RTP/SAVPF, got ${section.proto}`);
      if (!hasAttr(section, 'rtcp-mux')) fail(`mid ${mid}: video needs a=rtcp-mux (host requires it)`);
      const direction = ['sendonly', 'recvonly', 'sendrecv', 'inactive']
        .find((d) => hasAttr(section, d));
      info.direction = direction ?? 'sendrecv';
      const codecs = videoCodecs(section);
      info.codecs = codecs;
      for (const codec of codecs) {
        if (!codec.name) fail(`mid ${mid}: payload type ${codec.pt} has no a=rtpmap`);
        else if (codec.clock !== 90000) fail(`mid ${mid}: ${codec.name} clock must be 90000, got ${codec.clock}`);
      }
      const h264 = codecs.find((c) => c.name?.toUpperCase() === 'H264');
      if (!h264) fail(`mid ${mid}: H264 not offered (host hardware path + Safari receiver)`);
      else {
        info.h264Pt = h264.pt;
        if (!/(?:^|;)packetization-mode=1(?:;|$)/.test(h264.fmtp ?? '')) {
          fail(`mid ${mid}: H264 fmtp must carry packetization-mode=1, got ${h264.fmtp}`);
        }
      }
      // Host munges its offer/answer so H264 payload types come first
      // (WebRTCSDP.preferringVideoCodec); the guest answer inherits the
      // offer order. Either way H264 must lead the m=video format list.
      if (codecs[0]?.name?.toUpperCase() !== 'H264') {
        fail(`mid ${mid}: H264 must be the first video payload type, got ${codecs[0]?.name}`);
      }
    } else if (section.type === 'application') {
      if (section.proto !== 'UDP/DTLS/SCTP') fail(`mid ${mid}: application proto must be UDP/DTLS/SCTP, got ${section.proto}`);
      if (!section.formats.includes('webrtc-datachannel')) {
        fail(`mid ${mid}: application format must include webrtc-datachannel`);
      }
      const sctpPort = Number(attr(section, 'sctp-port'));
      if (!Number.isInteger(sctpPort) || sctpPort < 1 || sctpPort > 65535) {
        fail(`mid ${mid}: a=sctp-port missing/invalid`);
      }
      info.sctpPort = sctpPort;
      const maxMessage = Number(attr(section, 'max-message-size'));
      if (attr(section, 'max-message-size') !== undefined
          && (!Number.isInteger(maxMessage) || maxMessage < 0)) {
        fail(`mid ${mid}: a=max-message-size invalid`);
      }
      info.maxMessageSize = Number.isInteger(maxMessage) ? maxMessage : null;
    } else if (section.type === 'audio') {
      // The companion has no audio track; an m=audio section means a peer
      // added one by mistake (the PWA used to, and it only negotiated a
      // rejected section). Flag it so regressions are loud.
      fail(`mid ${mid}: unexpected m=audio (companion is video + DataChannel only)`);
    }
  }
  return { ok: errors.length === 0, errors, parsed, summary };
}

/** Offer/answer pair invariants (RFC 9429 §5.3, companion topology). */
export function validateOfferAnswer(offer, answer) {
  const errors = [];
  const o = validateSessionDescription(offer);
  const a = validateSessionDescription(answer);
  if (!o.ok) errors.push(...o.errors.map((e) => `offer: ${e}`));
  if (!a.ok) errors.push(...a.errors.map((e) => `answer: ${e}`));
  if (!o.parsed || !a.parsed) return { ok: false, errors, offer: o, answer: a };

  const oMedia = o.parsed.media;
  const aMedia = a.parsed.media;
  if (oMedia.length !== aMedia.length) {
    errors.push(`m-line count differs: offer ${oMedia.length} vs answer ${aMedia.length}`);
  }
  const complement = { sendonly: 'recvonly', recvonly: 'sendonly', sendrecv: null, inactive: 'inactive' };
  for (let i = 0; i < Math.min(oMedia.length, aMedia.length); i += 1) {
    const om = oMedia[i];
    const am = aMedia[i];
    if (om.type !== am.type) errors.push(`m-line ${i}: type ${om.type} answered as ${am.type}`);
    if (attr(om, 'mid') !== attr(am, 'mid')) {
      errors.push(`m-line ${i}: mid ${attr(om, 'mid')} answered as ${attr(am, 'mid')}`);
    }
    if (am.port !== 0 && om.port === 0) errors.push(`m-line ${i}: answer un-rejects a rejected section`);
    if (om.type === 'video' && am.port !== 0) {
      const offered = new Set(om.formats);
      for (const pt of am.formats) {
        if (!offered.has(pt)) errors.push(`m-line ${i}: answer payload type ${pt} was not offered`);
      }
      const oDir = o.summary.media[i].direction;
      const aDir = a.summary.media[i].direction;
      const want = complement[oDir];
      if (want && aDir !== want) errors.push(`m-line ${i}: direction ${oDir} answered as ${aDir}, want ${want}`);
    }
    const oSetup = o.summary.media[i].setup;
    const aSetup = a.summary.media[i].setup;
    const setupOk = oSetup === 'actpass'
      ? ['active', 'passive'].includes(aSetup)
      : (oSetup === 'passive' && aSetup === 'active')
        || (oSetup === 'active' && aSetup === 'passive');
    if (!setupOk) errors.push(`m-line ${i}: setup ${oSetup} answered as ${aSetup}`);
    const oUfrag = o.summary.media[i].ufrag;
    const aUfrag = a.summary.media[i].ufrag;
    if (oUfrag && aUfrag && oUfrag === aUfrag) errors.push(`m-line ${i}: both sides share ice-ufrag`);
    const oFp = o.summary.media[i].fingerprint;
    const aFp = a.summary.media[i].fingerprint;
    if (oFp && aFp && oFp.toLowerCase() === aFp.toLowerCase()) {
      errors.push(`m-line ${i}: both sides share the DTLS fingerprint`);
    }
  }
  return { ok: errors.length === 0, errors, offer: o, answer: a };
}

/**
 * Parse + validate one ICE candidate string (RFC 8445 §5.1).
 * Returns {ok, errors, candidate:{foundation,component,transport,priority,
 * address,port,type,relatedAddress,relatedPort,tcpType,generation,ufrag}}.
 */
export function parseIceCandidate(text) {
  const errors = [];
  if (typeof text !== 'string' || !text.startsWith('candidate:')) {
    return { ok: false, errors: ['candidate must start with "candidate:"'], candidate: null };
  }
  if (text.length > 1024) errors.push('candidate exceeds 1 KB host cap');
  const parts = text.slice('candidate:'.length).trim().split(/\s+/);
  if (parts.length < 8) {
    return { ok: false, errors: [...errors, `candidate has ${parts.length} fields, need at least 8`], candidate: null };
  }
  const [foundation, componentRaw, transportRaw, priorityRaw, address, portRaw, typKey, type, ...rest] = parts;
  const candidate = { foundation, address, type };
  if (!/^[A-Za-z0-9+/]{1,32}$/.test(foundation)) errors.push(`bad foundation ${foundation}`);
  candidate.component = Number(componentRaw);
  if (!Number.isInteger(candidate.component) || candidate.component < 1 || candidate.component > 256) {
    errors.push(`bad component ${componentRaw}`);
  }
  candidate.transport = transportRaw.toLowerCase();
  if (candidate.transport !== 'udp' && candidate.transport !== 'tcp') {
    errors.push(`bad transport ${transportRaw}`);
  }
  candidate.priority = Number(priorityRaw);
  if (!/^\d+$/.test(priorityRaw) || candidate.priority < 1 || candidate.priority > 0xffffffff) {
    errors.push(`bad priority ${priorityRaw}`);
  }
  if (!isAddress(address)) errors.push(`bad candidate address ${address}`);
  candidate.port = Number(portRaw);
  // Port 9 (discard) is the conventional placeholder for tcptype active.
  if (!/^\d+$/.test(portRaw) || candidate.port < 1 || candidate.port > 65535) {
    errors.push(`bad candidate port ${portRaw}`);
  }
  if (typKey !== 'typ') errors.push(`expected "typ" at field 7, got ${typKey}`);
  if (!['host', 'srflx', 'prflx', 'relay'].includes(type)) errors.push(`bad candidate type ${type}`);

  const extensions = {};
  for (let i = 0; i + 1 < rest.length; i += 2) extensions[rest[i]] = rest[i + 1];
  if (rest.length % 2 !== 0) errors.push('candidate extensions must be key/value pairs');
  candidate.extensions = extensions;
  candidate.relatedAddress = extensions.raddr ?? null;
  candidate.relatedPort = extensions.rport !== undefined ? Number(extensions.rport) : null;
  candidate.tcpType = extensions.tcptype ?? null;
  candidate.generation = extensions.generation !== undefined ? Number(extensions.generation) : null;
  candidate.ufrag = extensions.ufrag ?? null;
  if (candidate.transport === 'tcp' && !['active', 'passive', 'so'].includes(candidate.tcpType)) {
    errors.push('tcp candidate needs tcptype active|passive|so');
  }
  if (candidate.transport === 'udp' && candidate.tcpType) errors.push('udp candidate must not carry tcptype');
  if (['srflx', 'prflx', 'relay'].includes(type)) {
    if (!candidate.relatedAddress || !isAddress(candidate.relatedAddress)) {
      errors.push(`${type} candidate needs a valid raddr`);
    }
    if (!Number.isInteger(candidate.relatedPort) || candidate.relatedPort < 1 || candidate.relatedPort > 65535) {
      errors.push(`${type} candidate needs a valid rport`);
    }
  }
  return { ok: errors.length === 0, errors, candidate };
}

function isAddress(address) {
  if (typeof address !== 'string' || address.length === 0) return false;
  if (/^\d{1,3}(?:\.\d{1,3}){3}$/.test(address)) {
    return address.split('.').every((octet) => Number(octet) <= 255);
  }
  if (address.includes(':')) return /^[0-9A-Fa-f:]+$/.test(address); // IPv6 (zone ids not expected)
  return /^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/.test(address); // hostname / mDNS .local
}

/**
 * Validate an ice-candidate signaling payload the way the Swift host does
 * (WebRTCSignal.iceCandidate) plus full candidate grammar. An empty
 * candidate string is end-of-candidates: Swift returns nil and trickle
 * simply stops, so that is reported, not an error.
 */
export function validateIceCandidatePayload(payload) {
  if (!payload || typeof payload !== 'object') {
    return { ok: false, errors: ['payload must be an object'], endOfCandidates: false, candidate: null };
  }
  const { candidate, sdpMid, sdpMLineIndex } = payload;
  if (candidate === '' || candidate === null || candidate === undefined) {
    return { ok: true, errors: [], endOfCandidates: true, candidate: null };
  }
  const parsed = parseIceCandidate(candidate);
  const errors = [...parsed.errors];
  if (sdpMid !== undefined && sdpMid !== null && typeof sdpMid !== 'string') {
    errors.push('sdpMid must be a string');
  }
  if (sdpMLineIndex !== undefined && sdpMLineIndex !== null
      && (!Number.isInteger(sdpMLineIndex) || sdpMLineIndex < 0)) {
    errors.push('sdpMLineIndex must be a non-negative integer');
  }
  if ((sdpMid === undefined || sdpMid === null)
      && (sdpMLineIndex === undefined || sdpMLineIndex === null)) {
    errors.push('candidate needs sdpMid or sdpMLineIndex');
  }
  return { ok: errors.length === 0, errors, endOfCandidates: false, candidate: parsed.candidate };
}

/** Candidate type only — the only part logs may carry (mirrors Swift). */
export function candidateType(text) {
  const parts = String(text).split(' ');
  const idx = parts.indexOf('typ');
  if (idx < 0 || idx + 1 >= parts.length) return null;
  return ['host', 'srflx', 'prflx', 'relay'].includes(parts[idx + 1]) ? parts[idx + 1] : null;
}

/**
 * JS port of Swift WebRTCSDP.preferringVideoCodec: move the preferred
 * codec's payload types to the front of every m=video line. Kept
 * behaviour-identical so the lab can pin the munging the host applies to
 * its offer/answer before setLocalDescription.
 */
export function preferVideoCodec(sdp, codec = 'H264') {
  const separator = sdp.includes('\r\n') ? '\r\n' : '\n';
  const lines = sdp.split(separator);
  const preferred = [];
  for (const line of lines) {
    if (!line.startsWith('a=rtpmap:')) continue;
    const rest = line.slice('a=rtpmap:'.length);
    const space = rest.indexOf(' ');
    if (space < 0) continue;
    const pt = rest.slice(0, space);
    const encoding = rest.slice(space + 1).split('/')[0];
    if (encoding.toLowerCase() === codec.toLowerCase()) preferred.push(pt);
  }
  if (preferred.length === 0) return sdp;
  return lines.map((line) => {
    if (!line.startsWith('m=video ')) return line;
    const fields = line.split(' ');
    if (fields.length <= 3) return line;
    const payloads = fields.slice(3);
    const front = preferred.filter((pt) => payloads.includes(pt));
    if (front.length === 0) return line;
    if (JSON.stringify(front) === JSON.stringify(payloads.slice(0, front.length))) return line;
    const rest = payloads.filter((pt) => !front.includes(pt));
    return [...fields.slice(0, 3), ...front, ...rest].join(' ');
  }).join(separator);
}
