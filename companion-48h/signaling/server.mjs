// XIsland companion signaling service — clean-room, zero-dependency Node.js.
//
// Responsibilities (and nothing else):
//   1. QR pairing: one-time token + device public-key registration.
//   2. Room WebSocket signaling: SDP / ICE forwarding between host and guest.
//   3. Degraded status channel: small approval / progress messages over the
//      same socket, queued briefly when the peer is offline.
//   4. Bridge fallback (protocol v2): frame-chunk relay (JPEG slices when no
//      direct/DataChannel path exists) and control relay (window list /
//      capture / text injection). Frame chunks and control are never queued:
//      a stale frame is useless and a stale injectText must not fire later.
//   5. Guest-token scopes (protocol v2.1): the host grants view / approve /
//      inject at pairing creation; redeem issues the guest token bound to
//      that grant (a guest may only self-restrict, never escalate). Every
//      relayed message is scope-checked in both directions; violations get
//      `forbidden_scope` and an audit record (no token, no payload).
//      Pairings created without an explicit grant (legacy hosts) downgrade
//      to the minimal scope ["view"] instead of the old full control.
//   6. Protocol v2.2 additions (all additive, old clients unaffected):
//      screenshot attachment chunks (guest -> host, inject scope, size
//      and rate limited, never queued), task-follow controls and
//      categorized task-event pushes (supplement/approval/completion),
//      and a device registry: GET /v1/devices lists pairings sharing
//      the host public key (sanitized: no tokens, no public keys),
//      POST /v1/devices/:id/revoke (host token) or /self/revoke
//      (guest token, own device only) revokes a paired device.
// The service never decrypts payloads (frame data stays opaque base64), and
// keeps all state
// in memory. Restarting it invalidates pairings and rooms by design.

import http from "node:http";
import crypto from "node:crypto";
import { pathToFileURL } from "node:url";

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

const SIGNAL_KINDS = new Set([
  "sdp-offer",
  "sdp-answer",
  "ice-candidate",
  "ice-restart",
  "renegotiate",
]);

const STATUS_KINDS = new Set([
  "approval-request",
  "approval-result", // guest -> host signed decision
  "approval-resolved", // host -> guest receipt {ok,requestId,decision,code?}
  "progress",
  "state",
  "notice",
  // Protocol v2 bridge fallback. These used to ride the "notice" catch-all;
  // they are explicit whitelist entries now so payload limits, rate limits
  // and queueing can differ per kind instead of by payload sniffing.
  "frame-chunk", // host -> guest JPEG slice: payload {seq,index,count,data}
  "control", // guest -> host commands / host -> guest receipts, payload {action,...}
  "ack", // guest -> host frame ack, payload {seq}
  "path-probe", // path report {kind,rttMs} only; live-only, never queued
  "task-event", // host -> guest categorized push {category:supplement|approval|completion,...}
]);

// v2 envelope types accepted alongside the legacy status-kind form:
// {v:2,type:"control",kind:"injectText",...} and
// {v:2,type:"ack",kind:"frame",seq,...} forward exactly like their
// {type:"status",kind:"control"|"ack"} equivalents.
const CONTROL_KINDS = new Set([
  "listWindows",
  "startCapture",
  "stopCapture",
  "injectText",
  "injected", // host receipt for injectText
  "windows", // host reply to listWindows
  "window-list",
  "control",
  // Protocol v2.2 (additive): screenshot attachment upload, task
  // follow, device management. Guest kinds are live-only (never
  // queued: a stale chunk/follow/revoke must not replay later).
  "attachment-begin", "attachment-chunk", "attachment-complete",
  "attachment-cancel", // guest -> host
  "attachment-result", // host -> guest receipt {ok,attachmentId,delivery,code?}
  "follow-task", "unfollow-task", "set-follow-prefs", // guest -> host
  "follow-result", // host -> guest receipt {ok,follows,expiresAt}
  "listDevices", "revokeDevice", // guest -> host (revoke: own device only)
  "device-list", // host -> guest sanitized device list
  // Virtual keyboard / touchpad (inject scope, live-only): synthetic
  // key + pointer events into the captured window on the Mac.
  "injectKey", "pointer", // guest -> host
]);
const ACK_KINDS = new Set(["frame", "control", "approval"]);
const FRAME_KINDS = new Set(["frame-chunk"]);

// Only these status kinds survive a peer reconnect via the offline queue.
// frame-chunk / control / ack are live-only (see header note).
const QUEUEABLE_STATUS_KINDS = new Set([
  "approval-request",
  "progress",
  "state",
  "notice",
  // Categorized task pushes survive a brief reconnect (the follow
  // itself expires after 24h host-side; the queue TTL is 10 minutes).
  "task-event",
]);

// Direction policy: a guest must not forge host traffic (approval
// requests, frames, window lists) and a host must not forge guest
// traffic (decisions, control commands, frame acks). Kinds not listed
// (signal, notice, generic control) are checked by nested payload below.
const HOST_ONLY = new Set([
  "status:approval-request", "status:approval-resolved", "status:progress", "status:state",
  "status:frame-chunk", "frame:frame-chunk", "status:task-event",
  "control:windows", "control:window-list", "control:injected",
  "control:attachment-result", "control:follow-result", "control:device-list",
]);
const GUEST_ONLY = new Set([
  "status:approval-result",
  "control:listWindows", "control:startCapture", "control:stopCapture",
  "control:injectText",
  "control:attachment-begin", "control:attachment-chunk",
  "control:attachment-complete", "control:attachment-cancel",
  "control:follow-task", "control:unfollow-task", "control:set-follow-prefs",
  "control:listDevices", "control:revokeDevice",
  "control:injectKey", "control:pointer",
  "ack:frame", "ack:control", "ack:approval",
]);
const GUEST_CONTROL_ACTIONS = new Set([
  "listWindows", "startCapture", "stopCapture", "injectText", "text",
  "attachment-begin", "attachment-chunk", "attachment-complete",
  "attachment-cancel", "follow-task", "unfollow-task", "set-follow-prefs",
  "listDevices", "revokeDevice", "injectKey", "pointer",
]);

function nestedLiveKind(payload) {
  // Wrapped v2 live commands ride inside queueable kinds (the PWA wraps
  // injectText as status/notice); queueing them would replay a stale
  // injection/decision when the peer reconnects minutes later.
  if (!isPlainObject(payload)) return null;
  if (payload.envelope && isPlainObject(payload.envelope)) return "approval-decision";
  if (payload.type === "control" || payload.type === "approval") {
    return payload.kind ?? payload.type;
  }
  if (GUEST_CONTROL_ACTIONS.has(payload.kind) || GUEST_CONTROL_ACTIONS.has(payload.action)) {
    return payload.kind ?? payload.action;
  }
  if (payload.kind === "approval-decision") return payload.kind;
  return null;
}

function directionAllowed(role, msg) {
  const key = `${msg.type}:${msg.kind}`;
  if (HOST_ONLY.has(key)) return role === "host";
  if (GUEST_ONLY.has(key)) return role === "guest";
  if (msg.kind === "control" && isPlainObject(msg.payload)) {
    const action = msg.payload.action ?? msg.payload.kind;
    if (GUEST_CONTROL_ACTIONS.has(action)) return role === "guest";
    if (["windows", "injected", "attachment-result", "follow-result",
      "device-list"].includes(action)) return role === "host";
  }
  const nested = nestedLiveKind(msg.payload);
  if (nested) return role === "guest"; // live commands/decisions are guest-originated
  return true;
}

function isQueueable(msg) {
  return msg.type === "status"
    && QUEUEABLE_STATUS_KINDS.has(msg.kind)
    && !nestedLiveKind(msg.payload);
}

// ---------------------------------------------------------------------------
// guest-token scopes (protocol v2.1)
//
// Three independent scopes, granted by the host when the pairing is
// created and bound to the guest token at redeem:
//   view    — see the screen: window list, capture control, frame acks,
//             SDP/ICE negotiation, hello / snapshot / media requests.
//   approve — receive approval requests and send signed decisions
//             (approve / deny / modify-params). A decision that carries
//             injectable text (answer / modify with text) ALSO needs
//             inject: approving must not smuggle a text injection.
//   inject  — injectText / text into the frontmost app, plus
//             injectKey / pointer synthetic input into the captured
//             window.
// A pairing created without `guestScopes` (legacy host) is downgraded to
// LEGACY_GUEST_SCOPES (view only) — the old "guest token = full control"
// default is gone. Operators whose host cannot declare scopes yet may
// widen the legacy grant via the legacyGuestScopes option /
// LEGACY_GUEST_SCOPES env; that is an explicit, logged opt-in.

export const GUEST_SCOPES = ["view", "approve", "inject"];
export const LEGACY_GUEST_SCOPES = ["view"];

/** Normalize a scope grant: array of names, or a space/comma string.
    Returns the canonical-ordered array, or null when invalid (unknown
    scope, wrong type). An explicit empty array is valid: the guest may
    connect and ping, nothing else. */
export function normalizeGuestScopes(input) {
  let list;
  if (Array.isArray(input)) list = input;
  else if (typeof input === "string") list = input.split(/[\s,]+/).filter(Boolean);
  else return null;
  const wanted = new Set();
  for (const entry of list) {
    if (typeof entry !== "string" || !GUEST_SCOPES.includes(entry)) return null;
    wanted.add(entry);
  }
  return GUEST_SCOPES.filter((scope) => wanted.has(scope));
}

const VIEW_CONTROL_KINDS = new Set([
  "listWindows", "startCapture", "stopCapture", "setQuality",
  "permissions", "ping", "hello", "request-status", "request-snapshot",
  "request-media",
  // v2.2: following a task and reading the sanitized device list are
  // view-level; the pushes themselves are category-gated host-side.
  "follow-task", "unfollow-task", "set-follow-prefs", "listDevices",
]);
const INJECT_CONTROL_KINDS = new Set([
  "injectText", "text",
  // Synthetic key/pointer input is injection at the same level.
  "injectKey", "pointer",
  // v2.2: an attachment lands in the session (paste/path injection)
  // and self-revoke is destructive, so both sit at inject level.
  "attachment-begin", "attachment-chunk", "attachment-complete",
  "attachment-cancel", "revokeDevice",
]);

export const FOLLOW_CATEGORIES = ["supplement", "approval", "completion"];
export const ATTACHMENT_MAX_BYTES = 8 * 1024 * 1024;
export const ATTACHMENT_CHUNK_RAW_BYTES = 32 * 1024;
export const ATTACHMENT_MAX_CHUNKS =
  Math.ceil(ATTACHMENT_MAX_BYTES / ATTACHMENT_CHUNK_RAW_BYTES);
export const ATTACHMENT_MIME_TYPES = new Set([
  "image/png", "image/jpeg", "image/webp", "image/gif",
  "image/heic", "image/heif",
]);

/** Shape check for v2.2 attachment/follow/task-event payloads. The
    relay stays content-blind (chunk data is opaque base64) but bounds
    every declared size/count so a buggy or hostile guest cannot make
    the host buffer unbounded data. Returns an error string or null. */
export function validateV22Payload(kind, payload) {
  if (!isPlainObject(payload)) return "payload must be an object";
  if (kind === "attachment-begin") {
    if (typeof payload.attachmentId !== "string" || !payload.attachmentId
        || payload.attachmentId.length > 128) return "attachmentId required";
    if (!ATTACHMENT_MIME_TYPES.has(String(payload.mime || "").toLowerCase())) {
      return "unsupported attachment mime";
    }
    if (!Number.isInteger(payload.totalBytes) || payload.totalBytes <= 0
        || payload.totalBytes > ATTACHMENT_MAX_BYTES) {
      return `totalBytes must be 1..${ATTACHMENT_MAX_BYTES}`;
    }
    const count = Math.ceil(payload.totalBytes / ATTACHMENT_CHUNK_RAW_BYTES);
    if (payload.count !== count || count > ATTACHMENT_MAX_CHUNKS) {
      return "count does not match totalBytes";
    }
    if (payload.delivery !== undefined
        && !["paste", "path"].includes(payload.delivery)) {
      return "delivery must be paste|path";
    }
    if (payload.sha256 !== undefined
        && !/^[0-9a-f]{64}$/.test(String(payload.sha256))) {
      return "sha256 must be 64 hex chars";
    }
  } else if (kind === "attachment-chunk") {
    if (typeof payload.attachmentId !== "string" || !payload.attachmentId) {
      return "attachmentId required";
    }
    if (!Number.isInteger(payload.count) || payload.count < 1
        || payload.count > ATTACHMENT_MAX_CHUNKS
        || !Number.isInteger(payload.index)
        || payload.index < 0 || payload.index >= payload.count) {
      return "index/count out of range";
    }
    if (typeof payload.data !== "string" || !payload.data
        || payload.data.length > 48 * 1024
        || !/^[A-Za-z0-9+/=]+$/.test(payload.data)) {
      return "data must be base64 of at most 48KB";
    }
  } else if (kind === "attachment-complete" || kind === "attachment-cancel") {
    if (typeof payload.attachmentId !== "string" || !payload.attachmentId) {
      return "attachmentId required";
    }
  } else if (kind === "follow-task") {
    if (payload.windowID === undefined && !payload.sessionId) {
      return "follow-task needs windowID or sessionId";
    }
    if (payload.categories !== undefined
        && (!Array.isArray(payload.categories)
          || payload.categories.some((c) => !FOLLOW_CATEGORIES.includes(c)))) {
      return "unknown follow category";
    }
  } else if (kind === "set-follow-prefs") {
    if (payload.mutedCategories !== undefined
        && (!Array.isArray(payload.mutedCategories)
          || payload.mutedCategories.some((c) => !FOLLOW_CATEGORIES.includes(c)))) {
      return "unknown follow category";
    }
  } else if (kind === "task-event") {
    if (!FOLLOW_CATEGORIES.includes(payload.category)) {
      return "task-event category must be supplement|approval|completion";
    }
  } else if (kind === "revokeDevice") {
    if (typeof payload.pairingId !== "string" || !payload.pairingId) {
      return "pairingId required";
    }
  }
  return null;
}

/** Peek (never trust) at a decision's shape for scope purposes only:
    answer/modify carrying non-empty text triggers a host-side text
    injection, so it requires inject on top of approve. The peek only
    ever adds a requirement; the host still verifies the signature. */
function decisionCarriesText(payload) {
  if (!isPlainObject(payload)) return false;
  const inner = isPlainObject(payload.envelope) && isPlainObject(payload.envelope.payload)
    ? payload.envelope.payload
    : payload;
  if (inner.kind !== "answer" && inner.kind !== "modify") return false;
  const text = typeof inner.text === "string" ? inner.text
    : isPlainObject(inner.params) && typeof inner.params.text === "string"
      ? inner.params.text
      : "";
  return text.length > 0;
}

function nestedKindOf(payload) {
  if (!isPlainObject(payload)) return null;
  return payload.kind ?? payload.action ?? null;
}

/** Scopes the guest must hold for this message to be relayed.
    role "guest": what the sender needs. role "host": what the receiving
    guest needs (frames / window lists / approval cards must not flow to
    a guest that was never granted them). Unknown guest control kinds
    require inject (the highest scope) so a view/approve-only guest
    cannot smuggle a novel control past the table. */
export function requiredGuestScopes(role, msg) {
  const payload = isPlainObject(msg.payload) ? msg.payload : {};
  if (role === "guest") {
    if (msg.type === "signal") return ["view"];
    if (msg.type === "ack") return msg.kind === "approval" ? ["approve"] : ["view"];
    if (msg.type === "control") {
      if (INJECT_CONTROL_KINDS.has(msg.kind)) return ["inject"];
      if (VIEW_CONTROL_KINDS.has(msg.kind)) return ["view"];
      return ["inject"];
    }
    if (msg.type === "status") {
      if (msg.kind === "approval-result") {
        return decisionCarriesText(payload) ? ["approve", "inject"] : ["approve"];
      }
      if (msg.kind === "path-probe") return []; // sanitized kind+RTT telemetry
      // notice / control / ack wrappers: judge by the nested app kind.
      if (payload.envelope && isPlainObject(payload.envelope)) {
        return decisionCarriesText(payload) ? ["approve", "inject"] : ["approve"];
      }
      const nested = nestedKindOf(payload);
      if (nested === "approval-decision" || payload.type === "approval") {
        return decisionCarriesText(payload) ? ["approve", "inject"] : ["approve"];
      }
      if (INJECT_CONTROL_KINDS.has(nested)) return ["inject"];
      if (VIEW_CONTROL_KINDS.has(nested)) return ["view"];
      if (payload.type === "control") return ["inject"]; // unknown wrapped control
      if (payload.type === "ack") return payload.kind === "approval" ? ["approve"] : ["view"];
      if (nested === null && typeof payload.text === "string" && payload.text) {
        return ["inject"]; // kind-less text is injected by the host router
      }
      if (nested !== null) return ["inject"]; // unrecognized app kind: highest gate
      return []; // plain notice without an app kind
    }
    return ["inject"];
  }
  // host -> guest: gate by what the guest was granted to receive.
  if (msg.type === "signal" || msg.type === "frame") return ["view"];
  if (msg.type === "control") {
    if (msg.kind === "injected" || msg.kind === "attachment-result") {
      return ["inject"];
    }
    return ["view"]; // windows / window-list / device-list / follow-result
  }
  if (msg.type === "status") {
    if (msg.kind === "frame-chunk") return ["view"];
    if (msg.kind === "approval-request" || msg.kind === "approval-resolved") {
      return ["approve"];
    }
    if (msg.kind === "task-event") {
      // Approval-category pushes carry approval content: approve scope.
      return payload.category === "approval" ? ["approve"] : ["view"];
    }
    const nested = nestedKindOf(payload);
    if (nested === "frame-chunk" || nested === "windows" || nested === "window-list"
        || nested === "device-list" || nested === "follow-result") {
      return ["view"];
    }
    if (nested === "approval-request" || nested === "approval-resolved") return ["approve"];
    if (nested === "task-event") {
      return payload.category === "approval" ? ["approve"] : ["view"];
    }
    if (nested === "injected" || nested === "attachment-result") return ["inject"];
    return []; // progress / state / notice (incl. error receipts)
  }
  return [];
}

const DEFAULTS = {
  pairingTtlMs: 5 * 60_000, // QR token lifetime
  sessionTtlMs: 24 * 60 * 60_000, // room / session-token lifetime
  maxBodyBytes: 16 * 1024,
  // Whole-message cap. Must exceed the frame-chunk payload cap plus envelope
  // overhead, otherwise a legal 64 KB chunk payload would be closed (1009)
  // by the framing layer before the payload check ever runs.
  maxWsPayloadBytes: 96 * 1024,
  maxStatusPayloadBytes: 8 * 1024, // status/control/ack stay small
  maxFrameChunkPayloadBytes: 64 * 1024, // frame-chunk payload only (protocol: data slice <= 48 KB)
  maxAttachmentChunkPayloadBytes: 64 * 1024, // attachment-chunk payload (32KB raw -> ~43.7KB base64)
  statusQueueMax: 50,
  statusQueueTtlMs: 10 * 60_000,
  maxConnections: 1000,
  maxConnectionsPerIp: 20,
  maxRooms: 10_000,
  heartbeatMs: 30_000,
  sweepMs: 30_000,
  trustProxy: false,
  // Grant for pairings created without guestScopes (legacy hosts).
  // Minimal by default; widening it is an explicit operator opt-in.
  legacyGuestScopes: LEGACY_GUEST_SCOPES,
  iceServers: null, // null = public STUN defaults; [] disables hole-punching
  corsOrigin: "*",
  rateLimits: {
    // fixed windows, per client IP
    http: { limit: 300, windowMs: 60_000 },
    createPairing: { limit: 20, windowMs: 60_000 },
    redeem: { limit: 30, windowMs: 60_000 },
    wsConnect: { limit: 60, windowMs: 60_000 },
    // per WebSocket connection (room + role)
    wsMessage: { limit: 600, windowMs: 60_000 },
    // Frame chunks get their own bucket: at even 5 fps x 3 chunks/frame a
    // shared 600/min bucket (10/s) would throttle the picture and, worse,
    // starve approval/control messages queued behind chunk counting.
    // 1800/min = 30 chunks/s (e.g. 10 fps x 3) while still bounding a
    // runaway host to ~30 x 64 KB/s worst case inside its own room.
    wsFrameChunk: { limit: 1800, windowMs: 60_000 },
    // Attachment chunks: 900/min = 15 chunks/s (~480KB/s raw). A max
    // 8MiB image is 256 chunks, so ~3 max-size images/minute sustained;
    // enough for screenshots, bounded against a runaway guest, and in
    // its own bucket so uploads never starve approval/control traffic.
    wsAttachmentChunk: { limit: 900, windowMs: 60_000 },
    // Pointer move/scroll: the PWA touchpad streams at 20 Hz
    // (1200/min), which would exhaust the shared 600/min bucket in
    // 30 s and starve approval/control traffic behind it. Own bucket
    // at 1800/min (30/s) bounds a runaway guest while leaving the
    // host-side limiter (30/s sustained) as the tighter gate.
    wsPointer: { limit: 1800, windowMs: 60_000 },
  },
};

// ---------------------------------------------------------------------------
// small helpers

const now = () => Date.now();
const iso = (ms) => new Date(ms).toISOString();
const randomId = (bytes = 16) => crypto.randomBytes(bytes).toString("base64url");
const sha256Hex = (value) =>
  crypto.createHash("sha256").update(String(value), "utf8").digest("hex");

function hashEquals(aHex, bHex) {
  if (!aHex || !bHex) return false;
  const a = Buffer.from(aHex, "hex");
  const b = Buffer.from(bHex, "hex");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function isPlainObject(v) {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function validatePublicKey(value, field) {
  if (typeof value !== "string") return `${field} is required and must be a string`;
  const key = value.trim();
  if (key.length < 32 || key.length > 4096)
    return `${field} must be 32..4096 characters`;
  // Opaque to this service: PEM, base64 DER, base64url raw key, etc. are all
  // accepted. The service stores it verbatim and reports a SHA-256
  // fingerprint so both sides can confirm they registered the same key.
  if (!/^[A-Za-z0-9+/=_\-:. \r\n]+$/.test(key))
    return `${field} contains unsupported characters`;
  return null;
}

function validateName(value, field) {
  if (value === undefined || value === null) return null;
  if (typeof value !== "string" || value.length > 64)
    return `${field} must be a string of at most 64 characters`;
  return null;
}

// ---------------------------------------------------------------------------
// rate limiting (fixed window)

class RateLimiter {
  constructor() {
    this.buckets = new Map();
  }
  check(key, { limit, windowMs }) {
    const t = now();
    let bucket = this.buckets.get(key);
    if (!bucket || t >= bucket.resetAt) {
      bucket = { count: 0, resetAt: t + windowMs };
      this.buckets.set(key, bucket);
    }
    bucket.count += 1;
    if (bucket.count > limit) {
      return { ok: false, retryAfterSec: Math.max(1, Math.ceil((bucket.resetAt - t) / 1000)) };
    }
    return { ok: true, retryAfterSec: 0 };
  }
  sweep() {
    const t = now();
    for (const [key, bucket] of this.buckets) {
      if (t >= bucket.resetAt) this.buckets.delete(key);
    }
  }
}

// ---------------------------------------------------------------------------
// WebSocket framing (RFC 6455 subset: text, ping/pong, close, fragmentation)

function encodeFrame(opcode, payload) {
  const data = Buffer.isBuffer(payload) ? payload : Buffer.from(String(payload), "utf8");
  let header;
  if (data.length < 126) {
    header = Buffer.alloc(2);
    header[1] = data.length;
  } else if (data.length <= 0xffff) {
    header = Buffer.alloc(4);
    header[1] = 126;
    header.writeUInt16BE(data.length, 2);
  } else {
    header = Buffer.alloc(10);
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(data.length), 2);
  }
  header[0] = 0x80 | opcode; // FIN + opcode; server frames are never masked
  return Buffer.concat([header, data]);
}

class WsConnection {
  constructor(socket, { maxPayloadBytes, onMessage, onClose }) {
    this.socket = socket;
    this.maxPayloadBytes = maxPayloadBytes;
    this.onMessage = onMessage;
    this.onClose = onClose;
    this.buffer = Buffer.alloc(0);
    this.fragments = [];
    this.fragmentBytes = 0;
    this.closed = false;
    this.alive = true; // heartbeat bookkeeping

    socket.on("data", (chunk) => this.#feed(chunk));
    socket.on("close", () => this.#emitClose());
    socket.on("error", () => this.#emitClose());
  }

  sendJson(obj) {
    if (this.closed || this.socket.destroyed) return false;
    try {
      this.socket.write(encodeFrame(0x1, JSON.stringify(obj)));
      return true;
    } catch {
      return false;
    }
  }

  ping() {
    if (this.closed || this.socket.destroyed) return;
    try {
      this.socket.write(encodeFrame(0x9, Buffer.alloc(0)));
    } catch { /* socket error handler will clean up */ }
  }

  close(code = 1000, reason = "") {
    if (this.closed) return;
    const reasonBuf = Buffer.from(String(reason).slice(0, 100), "utf8");
    const payload = Buffer.alloc(2 + reasonBuf.length);
    payload.writeUInt16BE(code, 0);
    reasonBuf.copy(payload, 2);
    try {
      if (!this.socket.destroyed) this.socket.write(encodeFrame(0x8, payload));
    } catch { /* ignore */ }
    this.socket.end();
    // Do not wait forever for the peer to finish the closing handshake.
    setTimeout(() => this.socket.destroy(), 250).unref?.();
    this.#emitClose();
  }

  terminate() {
    this.socket.destroy();
    this.#emitClose();
  }

  #emitClose() {
    if (this.closed) return;
    this.closed = true;
    this.onClose?.(this);
  }

  #feed(chunk) {
    this.buffer = this.buffer.length ? Buffer.concat([this.buffer, chunk]) : chunk;
    for (;;) {
      const frame = this.#tryParseFrame();
      if (!frame) return; // need more bytes (or connection closed)
      if (!this.#handleFrame(frame)) return;
    }
  }

  #tryParseFrame() {
    const buf = this.buffer;
    if (buf.length < 2) return null;
    const fin = (buf[0] & 0x80) !== 0;
    if ((buf[0] & 0x70) !== 0) { // RSV1-3: no extensions negotiated
      this.close(1002, "reserved bits set");
      return null;
    }
    const opcode = buf[0] & 0x0f;
    const masked = (buf[1] & 0x80) !== 0;
    let length = buf[1] & 0x7f;
    let offset = 2;

    if (length === 126) {
      if (buf.length < offset + 2) return null;
      length = buf.readUInt16BE(offset);
      offset += 2;
    } else if (length === 127) {
      if (buf.length < offset + 8) return null;
      const big = buf.readBigUInt64BE(offset);
      offset += 8;
      if (big > BigInt(this.maxPayloadBytes)) {
        this.close(1009, "message too big");
        return null;
      }
      length = Number(big);
    }

    if (length > this.maxPayloadBytes) {
      this.close(1009, "message too big");
      return null;
    }
    if (opcode >= 0x8 && (!fin || length > 125)) { // control frames: never fragmented, <=125B
      this.close(1002, "invalid control frame");
      return null;
    }
    // RFC 6455: client-to-server frames MUST be masked.
    if (!masked) {
      this.close(1002, "unmasked client frame");
      return null;
    }
    if (buf.length < offset + 4 + length) return null;
    const mask = buf.subarray(offset, offset + 4);
    offset += 4;
    const payload = Buffer.from(buf.subarray(offset, offset + length));
    for (let i = 0; i < payload.length; i++) payload[i] ^= mask[i & 3];
    this.buffer = buf.subarray(offset + length);
    return { fin, opcode, payload };
  }

  // Returns false when parsing should stop.
  #handleFrame({ fin, opcode, payload }) {
    switch (opcode) {
      case 0x8: // close
        this.close(1000);
        return false;
      case 0x9: // ping -> pong with same payload
        if (!this.socket.destroyed) {
          try { this.socket.write(encodeFrame(0xa, payload)); } catch { /* ignore */ }
        }
        return true;
      case 0xa: // pong
        this.alive = true;
        return true;
      case 0x1: // text
      case 0x0: { // continuation
        if (opcode === 0x0 && this.fragments.length === 0) {
          this.close(1002, "continuation without start");
          return false;
        }
        if (opcode === 0x1 && this.fragments.length > 0) {
          this.close(1002, "new message inside fragmented message");
          return false;
        }
        this.fragments.push(payload);
        this.fragmentBytes += payload.length;
        if (this.fragmentBytes > this.maxPayloadBytes) {
          this.close(1009, "message too big");
          return false;
        }
        if (!fin) return true;
        const full = Buffer.concat(this.fragments, this.fragmentBytes);
        this.fragments = [];
        this.fragmentBytes = 0;
        this.onMessage?.(full.toString("utf8"), this);
        return !this.closed;
      }
      default: // binary and anything else is unsupported
        this.sendJson({ type: "error", code: "unsupported_frame", message: "only text frames are supported" });
        this.close(1003, "unsupported data");
        return false;
    }
  }
}

// ---------------------------------------------------------------------------
// service

export function createSignalingServer(options = {}) {
  const config = {
    ...DEFAULTS,
    ...options,
    rateLimits: { ...DEFAULTS.rateLimits, ...(options.rateLimits ?? {}) },
  };
  const legacyGuestScopes = normalizeGuestScopes(config.legacyGuestScopes);
  if (!legacyGuestScopes) {
    throw new TypeError(
      `legacyGuestScopes must be a subset of: ${GUEST_SCOPES.join(", ")}`);
  }
  config.legacyGuestScopes = legacyGuestScopes;
  const startedAt = now();
  const pairings = new Map(); // pairingId -> pairing
  const rooms = new Map(); // roomId -> room
  const connections = new Set(); // WsConnection with .room/.role attached
  const limiter = new RateLimiter();
  let scopeDenials = 0;

  // Audit trail for scope violations: structured, and deliberately free
  // of tokens and payloads. Operators may collect it via onScopeDenied;
  // the default is one JSON line on stderr per denial (the per-connection
  // message rate limiter bounds how fast these can be produced).
  function recordScopeDenial(record) {
    scopeDenials += 1;
    if (typeof config.onScopeDenied === "function") {
      try { config.onScopeDenied(record); } catch { /* audit must not break relay */ }
      return;
    }
    console.warn(JSON.stringify({ event: "scope_denied", ...record }));
  }

  function clientIp(req) {
    if (config.trustProxy) {
      const fwd = req.headers["x-forwarded-for"];
      if (typeof fwd === "string" && fwd.trim()) return fwd.split(",")[0].trim();
    }
    return req.socket.remoteAddress ?? "unknown";
  }

  function sendJson(res, status, obj, extraHeaders = {}) {
    const body = JSON.stringify(obj);
    res.writeHead(status, {
      "content-type": "application/json; charset=utf-8",
      "content-length": Buffer.byteLength(body),
      "cache-control": "no-store",
      "x-content-type-options": "nosniff",
      "access-control-allow-origin": config.corsOrigin,
      ...extraHeaders,
    });
    res.end(body);
  }

  function sendError(res, status, code, message, extraHeaders) {
    sendJson(res, status, { error: { code, message } }, extraHeaders);
  }

  function rateLimited(req, res, bucketName) {
    const result = limiter.check(`${bucketName}:${clientIp(req)}`, config.rateLimits[bucketName]);
    if (result.ok) return false;
    sendError(res, 429, "rate_limited", "too many requests", {
      "retry-after": String(result.retryAfterSec),
    });
    return true;
  }

  function readJsonBody(req, res) {
    return new Promise((resolve) => {
      const chunks = [];
      let total = 0;
      req.on("data", (chunk) => {
        total += chunk.length;
        if (total > config.maxBodyBytes) {
          sendError(res, 413, "body_too_large", `body exceeds ${config.maxBodyBytes} bytes`);
          req.destroy();
          resolve(undefined);
          return;
        }
        chunks.push(chunk);
      });
      req.on("end", () => {
        if (total === 0) return resolve({});
        try {
          const parsed = JSON.parse(Buffer.concat(chunks).toString("utf8"));
          if (!isPlainObject(parsed)) {
            sendError(res, 400, "invalid_json", "body must be a JSON object");
            return resolve(undefined);
          }
          resolve(parsed);
        } catch {
          sendError(res, 400, "invalid_json", "body is not valid JSON");
          resolve(undefined);
        }
      });
      req.on("error", () => resolve(undefined));
    });
  }

  function bearerToken(req) {
    const header = req.headers.authorization;
    if (typeof header === "string" && header.toLowerCase().startsWith("bearer ")) {
      return header.slice(7).trim();
    }
    return null;
  }

  // -- pairing ------------------------------------------------------------

  function createPairing(req, res, body) {
    if (rooms.size >= config.maxRooms) {
      return sendError(res, 503, "capacity", "too many active rooms; try again later");
    }
    const keyError = validatePublicKey(body.hostPublicKey, "hostPublicKey");
    const nameError = validateName(body.hostName, "hostName");
    if (keyError || nameError) {
      return sendError(res, 400, "invalid_request", keyError ?? nameError);
    }
    // Scope grant (v2.1): the host declares what the guest token may do.
    // Absent = legacy host: downgrade to the minimal legacy grant rather
    // than silently restoring the old full-control default.
    let guestScopes;
    let guestScopesSource;
    if (body.guestScopes === undefined) {
      guestScopes = [...config.legacyGuestScopes];
      guestScopesSource = "legacy-minimal";
    } else {
      guestScopes = normalizeGuestScopes(body.guestScopes);
      if (!guestScopes) {
        return sendError(res, 400, "invalid_request",
          `guestScopes must be an array subset of: ${GUEST_SCOPES.join(", ")}`);
      }
      guestScopesSource = "host-grant";
    }
    const pairingId = randomId(12);
    const roomId = randomId(16);
    const token = randomId(24); // one-time QR token, shown exactly once
    const hostToken = randomId(32); // host session credential
    const createdAt = now();
    const expiresAt = createdAt + config.pairingTtlMs;

    const room = {
      id: roomId,
      pairingId,
      createdAt,
      expiresAt: createdAt + config.sessionTtlMs,
      lastActivityAt: createdAt,
      peers: { host: null, guest: null },
      queues: { host: [], guest: [] }, // status messages awaiting that role
    };
    rooms.set(roomId, room);

    pairings.set(pairingId, {
      id: pairingId,
      roomId,
      tokenHash: sha256Hex(token),
      hostTokenHash: sha256Hex(hostToken),
      guestTokenHash: null,
      status: "pending", // pending | redeemed | expired | cancelled | revoked
      revokedAt: null,
      guestScopes, // host grant (or legacy-minimal downgrade)
      effectiveGuestScopes: null, // bound to the guest token at redeem
      guestScopesSource,
      createdAt,
      expiresAt,
      sessionExpiresAt: room.expiresAt,
      host: {
        name: body.hostName ?? "",
        publicKey: body.hostPublicKey.trim(),
        fingerprint: sha256Hex(body.hostPublicKey.trim()),
      },
      device: null,
    });

    const qrPayload = {
      v: 1,
      type: "x-island-pairing",
      pairingId,
      token,
      expiresAt: iso(expiresAt),
      redeemPath: `/v1/pairings/${pairingId}/redeem`,
      // Informational copy for the guest UI; the server-side grant is
      // authoritative and the guest cannot widen it at redeem.
      guestScopes,
      ...(config.publicBaseUrl ? { server: config.publicBaseUrl } : {}),
    };

    sendJson(res, 201, {
      pairingId,
      roomId,
      token,
      hostToken,
      expiresAt: iso(expiresAt),
      guestScopes,
      guestScopesSource,
      qrPayload,
      qrText: JSON.stringify(qrPayload),
      wsPath: `/v1/rooms/${roomId}/ws`,
    });
  }

  function pairingStatusView(pairing) {
    const expired = pairing.status === "pending" && now() > pairing.expiresAt;
    return {
      pairingId: pairing.id,
      roomId: pairing.roomId,
      status: expired ? "expired" : pairing.status,
      expiresAt: iso(pairing.expiresAt),
      // Effective scopes bound to the guest token (the grant itself
      // before redeem). The mac-host reads these to enforce the same
      // scopes on the DataChannel path, which bypasses this relay.
      guestScopes: pairing.effectiveGuestScopes ?? pairing.guestScopes,
      grantedGuestScopes: pairing.guestScopes,
      guestScopesSource: pairing.guestScopesSource,
      host: pairing.host,
      device: pairing.device,
    };
  }

  function getPairing(req, res, pairingId) {
    const pairing = pairings.get(pairingId);
    if (!pairing) return sendError(res, 404, "not_found", "pairing not found");
    const token = bearerToken(req);
    if (!token || !hashEquals(sha256Hex(token), pairing.hostTokenHash)) {
      return sendError(res, 401, "unauthorized", "host token required");
    }
    sendJson(res, 200, pairingStatusView(pairing));
  }

  function cancelPairing(req, res, pairingId) {
    const pairing = pairings.get(pairingId);
    if (!pairing) return sendError(res, 404, "not_found", "pairing not found");
    const token = bearerToken(req);
    if (!token || !hashEquals(sha256Hex(token), pairing.hostTokenHash)) {
      return sendError(res, 401, "unauthorized", "host token required");
    }
    pairing.status = "cancelled";
    closeRoom(pairing.roomId, 4003, "pairing cancelled");
    sendJson(res, 200, pairingStatusView(pairing));
  }

  // -- device registry (protocol v2.2) -------------------------------------
  // Devices are the pairings created under one host public key. The
  // host token of any pairing in the group authenticates list/revoke
  // (it is a host credential); a guest token may only revoke itself.
  // Views are sanitized: name, fingerprint short code, scopes, status
  // and timestamps — never tokens, never public keys.

  function deviceView(pairing, currentPairingId) {
    return {
      pairingId: pairing.id,
      name: pairing.device?.name ?? "",
      fingerprintShort: pairing.device
        ? pairing.device.fingerprint.slice(0, 16) : "",
      guestScopes: pairing.effectiveGuestScopes ?? pairing.guestScopes,
      grantedGuestScopes: pairing.guestScopes,
      status: pairing.status === "pending" && now() > pairing.expiresAt
        ? "expired" : pairing.status,
      isCurrent: pairing.id === currentPairingId,
      registeredAt: pairing.device?.registeredAt ?? null,
      lastSeenAt: pairing.device?.lastSeenAt ?? null,
      sessionExpiresAt: pairing.sessionExpiresAt
        ? iso(pairing.sessionExpiresAt) : null,
      revokedAt: pairing.revokedAt ? iso(pairing.revokedAt) : null,
    };
  }

  function pairingForHostToken(req) {
    const token = bearerToken(req);
    if (!token) return null;
    const hash = sha256Hex(token);
    for (const pairing of pairings.values()) {
      if (hashEquals(hash, pairing.hostTokenHash)) return pairing;
    }
    return null;
  }

  function revokePairing(pairing) {
    if (pairing.status === "revoked") return false;
    pairing.status = "revoked";
    pairing.revokedAt = now();
    pairing.guestTokenHash = null; // guest credential dies immediately
    closeRoom(pairing.roomId, 4004, "device revoked");
    return true;
  }

  function listDevices(req, res) {
    const auth = pairingForHostToken(req);
    if (!auth) return sendError(res, 401, "unauthorized", "host token required");
    const devices = [...pairings.values()]
      .filter((pairing) => pairing.host.fingerprint === auth.host.fingerprint)
      .sort((a, b) => (b.device?.registeredAt ?? "")
        .localeCompare(a.device?.registeredAt ?? ""))
      .map((pairing) => deviceView(pairing, auth.id));
    sendJson(res, 200, {
      hostFingerprintShort: auth.host.fingerprint.slice(0, 16),
      devices,
    });
  }

  function revokeDevice(req, res, pairingId) {
    const auth = pairingForHostToken(req);
    if (!auth) return sendError(res, 401, "unauthorized", "host token required");
    const target = pairings.get(pairingId);
    // Same-host check without leaking other hosts' pairing ids.
    if (!target || target.host.fingerprint !== auth.host.fingerprint) {
      return sendError(res, 404, "not_found", "device not found");
    }
    const changed = revokePairing(target);
    sendJson(res, 200, { ok: true, changed, device: deviceView(target, auth.id) });
  }

  function revokeSelf(req, res) {
    const token = bearerToken(req);
    if (!token) return sendError(res, 401, "unauthorized", "guest token required");
    const hash = sha256Hex(token);
    for (const pairing of pairings.values()) {
      if (pairing.guestTokenHash && hashEquals(hash, pairing.guestTokenHash)) {
        const changed = revokePairing(pairing);
        return sendJson(res, 200,
          { ok: true, changed, device: deviceView(pairing, pairing.id) });
      }
    }
    return sendError(res, 401, "unauthorized", "guest token not recognized");
  }

  function redeemPairing(req, res, pairingId, body) {
    const pairing = pairings.get(pairingId);
    if (!pairing) return sendError(res, 404, "not_found", "pairing not found");

    // Validate the registration first so a malformed request does not burn
    // the one-time token.
    const keyError = validatePublicKey(body.devicePublicKey, "devicePublicKey");
    const nameError = validateName(body.deviceName, "deviceName");
    if (keyError || nameError) {
      return sendError(res, 400, "invalid_request", keyError ?? nameError);
    }
    if (typeof body.token !== "string" || !body.token) {
      return sendError(res, 400, "invalid_request", "token is required");
    }
    // A guest may ask for less than the grant (self-restriction, e.g. a
    // view-only tablet) but never more: the effective scopes bound to
    // the issued guest token are the intersection with the host grant.
    const requestedRaw = body.requestedScopes ?? body.guestScopes;
    let requestedScopes = null;
    if (requestedRaw !== undefined) {
      requestedScopes = normalizeGuestScopes(requestedRaw);
      if (!requestedScopes) {
        return sendError(res, 400, "invalid_request",
          `requestedScopes must be an array subset of: ${GUEST_SCOPES.join(", ")}`);
      }
    }
    if (pairing.status === "redeemed") {
      return sendError(res, 409, "already_redeemed", "pairing token has already been used");
    }
    if (pairing.status === "cancelled") {
      return sendError(res, 410, "cancelled", "pairing was cancelled");
    }
    if (pairing.status === "expired" || now() > pairing.expiresAt) {
      pairing.status = "expired";
      return sendError(res, 410, "expired", "pairing token has expired");
    }
    if (!hashEquals(sha256Hex(body.token), pairing.tokenHash)) {
      return sendError(res, 401, "invalid_token", "pairing token does not match");
    }

    const guestToken = randomId(32);
    pairing.status = "redeemed";
    pairing.guestTokenHash = sha256Hex(guestToken);
    pairing.effectiveGuestScopes = requestedScopes
      ? pairing.guestScopes.filter((scope) => requestedScopes.includes(scope))
      : [...pairing.guestScopes];
    pairing.device = {
      name: body.deviceName ?? "",
      publicKey: body.devicePublicKey.trim(),
      fingerprint: sha256Hex(body.devicePublicKey.trim()),
      registeredAt: iso(now()),
      lastSeenAt: iso(now()),
    };
    const room = rooms.get(pairing.roomId);
    if (room) room.lastActivityAt = now();

    sendJson(res, 200, {
      pairingId: pairing.id,
      roomId: pairing.roomId,
      guestToken,
      guestScopes: pairing.effectiveGuestScopes,
      grantedGuestScopes: pairing.guestScopes,
      guestScopesSource: pairing.guestScopesSource,
      host: pairing.host,
      device: pairing.device,
      sessionExpiresAt: room ? iso(room.expiresAt) : null,
      wsPath: `/v1/rooms/${pairing.roomId}/ws`,
    });
  }

  // -- rooms / websocket ----------------------------------------------------

  function closeRoom(roomId, code, reason) {
    const room = rooms.get(roomId);
    if (!room) return;
    for (const role of ["host", "guest"]) {
      room.peers[role]?.close(code, reason);
      room.peers[role] = null;
    }
    rooms.delete(roomId);
  }

  function roleForToken(room, token) {
    if (!token) return null;
    const pairing = pairings.get(room.pairingId);
    if (!pairing) return null;
    const hash = sha256Hex(token);
    if (hashEquals(hash, pairing.hostTokenHash)) return "host";
    if (pairing.guestTokenHash && hashEquals(hash, pairing.guestTokenHash)) return "guest";
    return null;
  }

  /** Effective scopes bound to this room's guest token. Read live from
      the pairing record so enforcement always matches what redeem
      issued, never anything the guest claims on the wire. */
  function guestScopesForRoom(room) {
    const pairing = pairings.get(room.pairingId);
    if (!pairing) return [...LEGACY_GUEST_SCOPES];
    return pairing.effectiveGuestScopes ?? pairing.guestScopes
      ?? [...LEGACY_GUEST_SCOPES];
  }

  function handleWsMessage(room, role, conn, text) {
    if (room.peers[role] !== conn) return;
    let msg;
    try {
      msg = JSON.parse(text);
    } catch {
      // Unparseable floods still count against the general bucket.
      limiter.check(`wsMessage:${room.id}:${role}`, config.rateLimits.wsMessage);
      conn.sendJson({ type: "error", code: "invalid_json", message: "message must be JSON" });
      return;
    }
    const id = typeof msg?.id === "string" && msg.id.length <= 64 ? msg.id : undefined;
    const fail = (code, message, extra = {}) =>
      conn.sendJson({ type: "error", code, message, ...(id ? { id } : {}), ...extra });

    // Rate-limit after parsing so frame chunks draw from their own bucket
    // and can neither be throttled by, nor starve, approval/control traffic.
    const isFrameChunk =
      isPlainObject(msg) &&
      msg.kind === "frame-chunk" &&
      (msg.type === "status" || msg.type === "frame");
    const isAttachmentChunk =
      isPlainObject(msg) &&
      msg.kind === "attachment-chunk" &&
      (msg.type === "control" || msg.type === "status");
    // Pointer stream in any of its shapes: direct control envelope,
    // or the PWA room form (status/control wrapping a v2 control
    // envelope). Draws from its own bucket; see wsPointer above.
    const isPointer =
      isPlainObject(msg) &&
      ((msg.type === "control" && msg.kind === "pointer") ||
        (isPlainObject(msg.payload) && msg.payload.type === "control" &&
          msg.payload.kind === "pointer") ||
        (msg.type === "status" && msg.kind === "control" &&
          isPlainObject(msg.payload) && msg.payload.kind === "pointer"));
    const limit = isFrameChunk
      ? limiter.check(`wsFrameChunk:${room.id}:${role}`, config.rateLimits.wsFrameChunk)
      : isAttachmentChunk
        ? limiter.check(`wsAttachmentChunk:${room.id}:${role}`,
            config.rateLimits.wsAttachmentChunk)
        : isPointer
          ? limiter.check(`wsPointer:${room.id}:${role}`,
              config.rateLimits.wsPointer)
          : limiter.check(`wsMessage:${room.id}:${role}`, config.rateLimits.wsMessage);
    if (!limit.ok) return fail("rate_limited", "too many messages");
    if (!isPlainObject(msg)) return fail("invalid_message", "message must be a JSON object");
    if (msg.type === "ping") {
      conn.sendJson({ type: "pong", ts: iso(now()), ...(id ? { id } : {}) });
      return;
    }
    const kindsByType = {
      signal: SIGNAL_KINDS,
      status: STATUS_KINDS,
      control: CONTROL_KINDS,
      ack: ACK_KINDS,
      frame: FRAME_KINDS,
    };
    const kinds = kindsByType[msg.type];
    if (!kinds) {
      return fail(
        "invalid_message",
        'type must be "signal", "status", "control", "ack", "frame" or "ping"',
      );
    }
    if (!kinds.has(msg.kind)) {
      return fail("invalid_kind", `kind must be one of: ${[...kinds].join(", ")}`);
    }
    // ack may carry seq at envelope level with no payload (protocol v2);
    // every other forwarded type must carry a payload object.
    if (msg.payload === undefined && msg.type === "ack") msg.payload = {};
    if (!isPlainObject(msg.payload)) {
      return fail("invalid_message", "payload must be a JSON object");
    }
    if (msg.type !== "signal") {
      const payloadLimit = isFrameChunk
        ? config.maxFrameChunkPayloadBytes
        : isAttachmentChunk
          ? config.maxAttachmentChunkPayloadBytes
          : config.maxStatusPayloadBytes;
      if (Buffer.byteLength(JSON.stringify(msg.payload), "utf8") > payloadLimit) {
        return fail("payload_too_large", `${msg.kind} payload exceeds ${payloadLimit} bytes`);
      }
    }

    if (msg.kind === "path-probe") {
      // Privacy: path reports carry kind + RTT only. Strip anything else
      // (address/port/candidate) even if a buggy client sends it.
      const kinds = new Set(["lan", "ipv6", "stun", "relay-chunk", "state"]);
      msg.payload = {
        kind: kinds.has(msg.payload.kind) ? msg.payload.kind : "state",
        ...(Number.isFinite(msg.payload.rttMs)
          ? { rttMs: Math.max(0, Math.min(10000, Math.round(msg.payload.rttMs))) } : {}),
      };
    }
    if (!directionAllowed(role, msg)) {
      return fail("forbidden_direction", `${msg.type}/${msg.kind} is not accepted from ${role}`);
    }
    // v2.2 shape bounds (attachment sizes/counts, follow/task-event
    // categories): checked on the outer kind and on a nested kind
    // wrapped in status/notice, so wrapping cannot bypass the bounds.
    const v22Kinds = new Set([
      "attachment-begin", "attachment-chunk", "attachment-complete",
      "attachment-cancel", "follow-task", "set-follow-prefs",
      "task-event", "revokeDevice",
    ]);
    const nestedKind = nestedKindOf(msg.payload);
    for (const candidate of [msg.kind, nestedKind]) {
      if (candidate && v22Kinds.has(candidate)) {
        const problem = validateV22Payload(candidate, msg.payload);
        if (problem) return fail("invalid_payload", `${candidate}: ${problem}`);
      }
    }

    // Scope gate (v2.1), both directions: a guest may only send what its
    // token was granted, and the host may only push frames / window
    // lists / approval cards to a guest granted to receive them. Checked
    // before queueing so a denied message is never replayed later.
    const guestScopes = guestScopesForRoom(room);
    const required = requiredGuestScopes(role, msg);
    const missing = required.filter((scope) => !guestScopes.includes(scope));
    if (missing.length) {
      recordScopeDenial({
        roomId: room.id,
        pairingId: room.pairingId,
        role,
        type: msg.type,
        kind: msg.kind,
        required,
        granted: guestScopes,
        ts: iso(now()),
      });
      return fail(
        "forbidden_scope",
        `${msg.type}/${msg.kind} requires guest scope ${missing.join(", ")}`
          + ` (granted: ${guestScopes.join(", ") || "none"})`,
        { requiredScopes: required, grantedScopes: guestScopes },
      );
    }

    room.lastActivityAt = now();
    const peerRole = role === "host" ? "guest" : "host";
    const envelope = {
      type: msg.type,
      from: role,
      kind: msg.kind,
      payload: msg.payload,
      ...(id ? { id } : {}),
      // Protocol v2 envelope fields ride through untouched: sessionId binds
      // approvals/acks to one agent session and must never be stripped or
      // rewritten by the relay.
      ...(Number.isInteger(msg.v) ? { v: msg.v } : {}),
      ...(typeof msg.sessionId === "string" && msg.sessionId.length <= 128
        ? { sessionId: msg.sessionId }
        : {}),
      ...(Number.isInteger(msg.seq) ? { seq: msg.seq } : {}),
      // Server-asserted scopes on guest traffic: the mac-host enforces
      // the same grant again (defense in depth) and must never have to
      // trust a scope claim inside the guest-controlled payload. Any
      // guest-supplied top-level guestScopes is overwritten here.
      ...(role === "guest" ? { guestScopes } : {}),
      ts: iso(now()),
    };
    const peer = room.peers[peerRole];
    if (peer && !peer.closed) {
      // 客人替换连接后，网络中迟到的整屏分片只能丢弃。标记只在主机和服务端之间传递。
      if (role === "host" && isFrameChunk && msg.payload?.displayID != null &&
          (!peer.guestConnection || msg.guestConnection !== peer.guestConnection)) {
        return fail("stale_display", "display frame belongs to another connection");
      }
      peer.sendJson(envelope);
      conn.sendJson({ type: "ack", delivered: true, queued: false, ...(id ? { id } : {}) });
      return;
    }
    if (isQueueable(msg)) {
      // Degraded channel: hold small approval/progress messages briefly so
      // they survive a peer reconnect. SDP/ICE, frame chunks, control and
      // acks are never queued — stale signaling/frames/injections are
      // worse than a clear peer_offline error.
      const queue = room.queues[peerRole];
      queue.push({ envelope, queuedAt: now() });
      while (queue.length > config.statusQueueMax) queue.shift();
      conn.sendJson({ type: "ack", delivered: false, queued: true, ...(id ? { id } : {}) });
      return;
    }
    fail("peer_offline", "peer is not connected");
  }

  function handleUpgrade(req, socket, head) {
    const reject = (status, message) => {
      socket.write(
        `HTTP/1.1 ${status} ${message}\r\ncontent-type: application/json\r\nconnection: close\r\n\r\n` +
          JSON.stringify({ error: { code: "upgrade_rejected", message } }),
      );
      socket.destroy();
    };

    let url;
    try {
      url = new URL(req.url, "http://localhost");
    } catch {
      return reject(400, "Bad Request");
    }
    const match = url.pathname.match(/^\/v1\/rooms\/([^/]+)\/ws$/);
    if (!match) return reject(404, "Not Found");

    const ip = clientIp(req);
    const limit = limiter.check(`wsConnect:${ip}`, config.rateLimits.wsConnect);
    if (!limit.ok) return reject(429, "Too Many Requests");
    if (connections.size >= config.maxConnections) return reject(503, "Service Unavailable");
    let sameIp = 0;
    for (const c of connections) if (c.ip === ip) sameIp += 1;
    if (sameIp >= config.maxConnectionsPerIp) return reject(503, "Service Unavailable");

    const room = rooms.get(decodeURIComponent(match[1]));
    if (!room) return reject(404, "Not Found");
    if (now() > room.expiresAt) {
      closeRoom(room.id, 4002, "session expired");
      return reject(410, "Gone");
    }
    // Browsers cannot set Authorization on WebSocket; accept ?token= too.
    // Prefer the header where the client supports it, and never log either.
    const token = bearerToken(req) ?? url.searchParams.get("token");
    const role = roleForToken(room, token);
    if (!role) return reject(401, "Unauthorized");

    const key = req.headers["sec-websocket-key"];
    if (typeof key !== "string" || !key) return reject(400, "Bad Request");
    const accept = crypto.createHash("sha1").update(key + WS_GUID).digest("base64");
    socket.write(
      "HTTP/1.1 101 Switching Protocols\r\n" +
        "upgrade: websocket\r\n" +
        "connection: Upgrade\r\n" +
        `sec-websocket-accept: ${accept}\r\n\r\n`,
    );
    socket.setNoDelay(true);

    const conn = new WsConnection(socket, {
      maxPayloadBytes: config.maxWsPayloadBytes,
      onMessage: (text, c) => handleWsMessage(room, role, c, text),
      onClose: (c) => {
        connections.delete(c);
        if (room.peers[role] === c) {
          room.peers[role] = null;
          const peer = room.peers[role === "host" ? "guest" : "host"];
          peer?.sendJson({ type: "peer-left", role, ts: iso(now()) });
        }
      },
    });
    conn.room = room;
    conn.role = role;
    if (role === "guest") conn.guestConnection = randomId(12);
    conn.ip = ip;
    connections.add(conn);
    if (role === "guest") {
      const pairing = pairings.get(room.pairingId);
      if (pairing && pairing.device) pairing.device.lastSeenAt = iso(now());
    }

    // One live connection per role: a reconnect replaces the stale socket.
    const previous = room.peers[role];
    room.peers[role] = conn;
    if (previous && previous !== conn) previous.close(4001, "replaced by new connection");
    room.lastActivityAt = now();

    const peerRole = role === "host" ? "guest" : "host";
    const peer = room.peers[peerRole];
    conn.sendJson({
      type: "welcome",
      roomId: room.id,
      role,
      peerPresent: Boolean(peer && !peer.closed),
      ...(role === "host" && peer?.guestConnection ? { guestConnection: peer.guestConnection } : {}),
      // Both sides learn the guest grant here: the PWA gates its UI on
      // it, the mac-host enforces it on paths that bypass this relay
      // (DataChannel). Absent on pre-v2.1 servers = legacy-minimal.
      guestScopes: guestScopesForRoom(room),
      sessionExpiresAt: iso(room.expiresAt),
      // Zero-relay path policy: LAN / IPv6 / STUN hole-punch, then
      // frame-chunk, then state mode. No TURN is offered, ever.
      // Public STUN only echoes the caller's mapped address back to
      // itself; it sees source IP + timing, never media/approvals.
      pathPolicy: {
        zeroRelay: true,
        kinds: ["lan", "ipv6", "stun", "relay-chunk", "state"],
        iceServers: config.iceServers ?? [
          { urls: ["stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302"] },
          { urls: ["stun:stun.cloudflare.com:3478"] },
        ],
      },
      ts: iso(now()),
    });
    peer?.sendJson({
      type: "peer-joined",
      role,
      ...(role === "guest" ? { guestScopes: guestScopesForRoom(room), guestConnection: conn.guestConnection } : {}),
      ts: iso(now()),
    });

    // Flush queued status messages for this role, dropping expired ones.
    const queue = room.queues[role];
    room.queues[role] = [];
    for (const item of queue) {
      if (now() - item.queuedAt <= config.statusQueueTtlMs) {
        conn.sendJson({ ...item.envelope, replayed: true });
      }
    }
    if (head?.length) conn.socket.emit("data", head);
  }

  // -- http routing ---------------------------------------------------------

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url, "http://localhost");
      const path = url.pathname;

      if (req.method === "OPTIONS") {
        res.writeHead(204, {
          "access-control-allow-origin": config.corsOrigin,
          "access-control-allow-methods": "GET, POST, DELETE, OPTIONS",
          "access-control-allow-headers": "authorization, content-type",
          "access-control-max-age": "86400",
        });
        return res.end();
      }

      if (req.method === "GET" && (path === "/healthz" || path === "/readyz")) {
        // Liveness only: room/connection counts are operational detail
        // an anonymous caller does not need (capacity probing).
        return sendJson(res, 200, {
          ok: true,
          service: "x-island-signaling",
          uptimeSec: Math.floor((now() - startedAt) / 1000),
        });
      }

      if (rateLimited(req, res, "http")) return;

      if (req.method === "POST" && path === "/v1/pairings") {
        if (rateLimited(req, res, "createPairing")) return;
        const body = await readJsonBody(req, res);
        if (body !== undefined) createPairing(req, res, body);
        return;
      }

      if (req.method === "GET" && path === "/v1/devices") {
        return listDevices(req, res);
      }
      if (req.method === "POST" && path === "/v1/devices/self/revoke") {
        return revokeSelf(req, res);
      }
      const deviceMatch = path.match(/^\/v1\/devices\/([^/]+)\/revoke$/);
      if (deviceMatch && req.method === "POST") {
        return revokeDevice(req, res, decodeURIComponent(deviceMatch[1]));
      }

      const pairingMatch = path.match(/^\/v1\/pairings\/([^/]+)(\/redeem)?$/);
      if (pairingMatch) {
        const pairingId = decodeURIComponent(pairingMatch[1]);
        if (req.method === "POST" && pairingMatch[2]) {
          if (rateLimited(req, res, "redeem")) return;
          const body = await readJsonBody(req, res);
          if (body !== undefined) redeemPairing(req, res, pairingId, body);
          return;
        }
        if (req.method === "GET" && !pairingMatch[2]) return getPairing(req, res, pairingId);
        if (req.method === "DELETE" && !pairingMatch[2]) {
          return cancelPairing(req, res, pairingId);
        }
      }

      sendError(res, 404, "not_found", "route not found");
    } catch {
      if (!res.headersSent) sendError(res, 500, "internal_error", "internal error");
      else res.end();
    }
  });

  server.on("upgrade", handleUpgrade);
  server.headersTimeout = 10_000;
  server.requestTimeout = 15_000;
  server.keepAliveTimeout = 5_000;

  // -- housekeeping ---------------------------------------------------------

  const heartbeat = setInterval(() => {
    for (const conn of [...connections]) {
      if (!conn.alive) {
        conn.terminate();
        continue;
      }
      conn.alive = false;
      conn.ping();
    }
  }, config.heartbeatMs);
  heartbeat.unref?.();

  const sweeper = setInterval(() => {
    limiter.sweep();
    const t = now();
    for (const pairing of [...pairings.values()]) {
      if (pairing.status === "pending" && t > pairing.expiresAt) {
        pairing.status = "expired";
        // The room was created for this pairing; an unredeemed QR must
        // not pin a room (and its host token) for the full session TTL.
        closeRoom(pairing.roomId, 4002, "pairing expired");
      }
      // Keep tombstones for a while so late redeems get 410/409, not 404.
      // Redeemed pairings live exactly as long as their session: after
      // that the host token must stop answering pairing-status polls.
      const tombstoneUntil = pairing.status === "redeemed"
          || pairing.status === "revoked"
        ? (pairing.sessionExpiresAt ?? pairing.expiresAt) + 10 * 60_000
        : pairing.expiresAt + 10 * 60_000;
      if (t > tombstoneUntil) pairings.delete(pairing.id);
    }
    for (const room of [...rooms.values()]) {
      if (t > room.expiresAt) closeRoom(room.id, 4002, "session expired");
    }
  }, config.sweepMs);
  sweeper.unref?.();

  return {
    server,
    config,
    listen(port = 0, host = "127.0.0.1") {
      return new Promise((resolve, reject) => {
        server.once("error", reject);
        server.listen(port, host, () => resolve(server.address()));
      });
    },
    close() {
      clearInterval(heartbeat);
      clearInterval(sweeper);
      for (const conn of [...connections]) conn.terminate();
      return new Promise((resolve) => server.close(() => resolve()));
    },
    stats() {
      return {
        rooms: rooms.size,
        connections: connections.size,
        pairings: pairings.size,
        scopeDenials,
      };
    },
  };
}

// ---------------------------------------------------------------------------
// entry point

function envInt(name, fallback) {
  const value = Number.parseInt(process.env[name] ?? "", 10);
  return Number.isFinite(value) && value > 0 ? value : fallback;
}

const isMain =
  process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;

if (isMain) {
  const app = createSignalingServer({
    pairingTtlMs: envInt("PAIRING_TTL_MS", DEFAULTS.pairingTtlMs),
    sessionTtlMs: envInt("SESSION_TTL_MS", DEFAULTS.sessionTtlMs),
    trustProxy: process.env.TRUST_PROXY === "1",
    // Explicit operator opt-in only: widening the legacy (no-grant)
    // guest scopes beyond view restores part of the old full-control
    // default for hosts that cannot declare guestScopes yet.
    legacyGuestScopes: process.env.LEGACY_GUEST_SCOPES ?? DEFAULTS.legacyGuestScopes,
    corsOrigin: process.env.CORS_ORIGIN ?? DEFAULTS.corsOrigin,
    publicBaseUrl: process.env.PUBLIC_BASE_URL || undefined,
  });
  const port = envInt("PORT", 8787);
  const host = process.env.HOST ?? "0.0.0.0";
  const address = await app.listen(port, host);
  console.log(`x-island-signaling listening on http://${address.address}:${address.port}`);
  for (const signal of ["SIGTERM", "SIGINT"]) {
    process.on(signal, async () => {
      await app.close();
      process.exit(0);
    });
  }
}
