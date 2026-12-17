/* XIsland Companion Bridge Protocol v2 — PWA 侧纯逻辑（无 DOM 依赖）。
   约定见 ../docs/bridge-protocol-v2.md；canonicalize 与
   ../approval/src/signing.mjs 逐字一致（排序键、无空白），
   本模块产出的签名信封可被 approval 的 verifyEnvelope 直接验。
   浏览器与 Node 共用：app.js 以 ES module 引入，test-bridge-v2.mjs 直接跑。 */

/** Deterministic JSON: sorted keys, no whitespace. Rejects non-JSON values. */
export function canonicalize(value) {
  if (value === null || typeof value === 'boolean' || typeof value === 'string') return JSON.stringify(value);
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) throw new TypeError('canonicalize: non-finite number');
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) return `[${value.map(canonicalize).join(',')}]`;
  if (value && typeof value === 'object') {
    const keys = Object.keys(value).sort();
    return `{${keys.map((k) => `${JSON.stringify(k)}:${canonicalize(value[k])}`).join(',')}}`;
  }
  throw new TypeError(`canonicalize: unsupported type ${typeof value}`);
}

const te = new TextEncoder();
const td = new TextDecoder();

export function b64urlEncode(bytes) {
  const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let bin = '';
  for (let i = 0; i < u8.length; i += 0x8000) {
    bin += String.fromCharCode(...u8.subarray(i, i + 0x8000));
  }
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function b64DecodeToBytes(s) {
  const clean = String(s).replace(/\s+/g, '').replace(/-/g, '+').replace(/_/g, '/');
  const bin = atob(clean);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i += 1) out[i] = bin.charCodeAt(i);
  return out;
}

function subtleOf(opts) {
  const subtle = (opts && opts.subtle) || globalThis.crypto?.subtle;
  if (!subtle) throw new Error('WebCrypto subtle 不可用（非安全上下文？）');
  return subtle;
}

async function sha256Bytes(text, subtle) {
  return new Uint8Array(await subtle.digest('SHA-256', te.encode(String(text))));
}

/** HS256 密钥派生（Ed25519 不可用时的兜底）：SHA-256(UTF-8 配对二维码 token)
    原始 32 字节作 HMAC key。host 创建配对时已知 token、guest 扫码已知；
    guestToken 不能作派生材料——host 从不见 guestToken（服务端只存哈希）。
    host 用同一派生喂 approval verifyEnvelope 的 keys[kid]（Buffer）。 */
export async function deriveHs256KeyBytes(pairingToken, opts = {}) {
  return sha256Bytes(pairingToken, subtleOf(opts));
}

/** kid：deviceFingerprint 前 16 位；无指纹时退化为 SHA-256(secret) 前 16 位 hex。 */
export async function deriveKid({ deviceFingerprint = '', secret = '' } = {}, opts = {}) {
  const fp = String(deviceFingerprint || '');
  if (fp.length >= 16) return fp.slice(0, 16);
  if (fp) return fp;
  const digest = await sha256Bytes(secret, subtleOf(opts));
  return [...digest.slice(0, 8)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/** 标准 base64（redeem 的 devicePublicKey 沿用既有格式）。 */
export function b64Encode(bytes) {
  const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let bin = '';
  for (let i = 0; i < u8.length; i += 0x8000) {
    bin += String.fromCharCode(...u8.subarray(i, i + 0x8000));
  }
  return btoa(bin);
}

/**
 * 生成 Ed25519 设备身份：公钥经 redeem 的 devicePublicKey 注册
 * （SPKI DER，标准 base64），host 从配对状态取公钥验签；
 * 私钥 PKCS8 由调用方存 localStorage 仅本机，绝不发送。
 * 浏览器不支持 Ed25519 时抛错，调用方落 HS256 兜底。
 */
export async function generateEd25519Identity(opts = {}) {
  const subtle = subtleOf(opts);
  const pair = await subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify']);
  const publicSpki = new Uint8Array(await subtle.exportKey('spki', pair.publicKey));
  const privatePkcs8 = new Uint8Array(await subtle.exportKey('pkcs8', pair.privateKey));
  return { privateKey: pair.privateKey, publicKey: pair.publicKey, publicSpki, privatePkcs8 };
}

export async function importEd25519Private(privatePkcs8, opts = {}) {
  const subtle = subtleOf(opts);
  return subtle.importKey('pkcs8', privatePkcs8, { name: 'Ed25519' }, false, ['sign']);
}

async function ed25519Sign(signingInput, { ed25519PrivateKey, ed25519PrivatePkcs8 }, subtle) {
  const key = ed25519PrivateKey
    || await importEd25519Private(ed25519PrivatePkcs8, { subtle });
  return new Uint8Array(await subtle.sign({ name: 'Ed25519' }, key, te.encode(signingInput)));
}

async function hs256Sign(signingInput, { hs256KeyBytes, pairingToken }, subtle) {
  const keyBytes = hs256KeyBytes || await deriveHs256KeyBytes(pairingToken, { subtle });
  const key = await subtle.importKey('raw', keyBytes, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await subtle.sign('HMAC', key, te.encode(signingInput)));
}

/**
 * 签审批决定。payload = {requestId, sessionId, kind, params?, text?}
 * kind ∈ approve|deny|modify|answer；undefined 字段自动剔除（canonicalize 不接受）。
 * 优先 Ed25519（ed25519PrivateKey / ed25519PrivatePkcs8，公钥已随 redeem 注册）；
 * 不可用时 HS256（hs256KeyBytes，或 pairingToken 现场派生 SHA-256(token)）。
 * kid = deviceFingerprint 前 16 位（或显式 kid）。
 * 返回 { envelope }：approval 信封 {v:1, alg, kid, iat, exp, nonce, payload, sig}，
 * sig 覆盖 canonical JSON（不含 sig 本身），与 approval/src/signing.mjs 同构。
 */
export async function signDecisionEnvelope(payload, opts = {}) {
  const {
    deviceFingerprint = '', kid: kidOpt, ttlMs = 5 * 60_000,
    nowMs = Date.now(), nonce, forceAlg, subtle: subtleOpt,
    ed25519PrivateKey, ed25519PrivatePkcs8, hs256KeyBytes, pairingToken,
  } = opts;
  if (!payload || !payload.requestId || !payload.kind) {
    throw new TypeError('signDecisionEnvelope: payload.requestId 与 payload.kind 必填');
  }
  const hasEd = Boolean(ed25519PrivateKey || ed25519PrivatePkcs8);
  const hasHs = Boolean(hs256KeyBytes || pairingToken);
  if (!hasEd && !hasHs) {
    throw new TypeError('signDecisionEnvelope: 无签名材料（Ed25519 私钥或 HS256 派生材料）');
  }
  const subtle = subtleOf({ subtle: subtleOpt });
  const cleanPayload = {};
  for (const [k, v] of Object.entries(payload)) if (v !== undefined) cleanPayload[k] = v;
  const kid = kidOpt || await deriveKid(
    { deviceFingerprint, secret: pairingToken || '' }, { subtle });
  const iat = Math.floor(nowMs / 1000);
  const nonceValue = nonce || b64urlEncode(globalThis.crypto.getRandomValues(new Uint8Array(16)));
  const base = {
    v: 1, kid, iat, exp: iat + Math.ceil(ttlMs / 1000), nonce: nonceValue, payload: cleanPayload,
  };

  if (forceAlg !== 'HS256' && hasEd) {
    try {
      const envelope = { ...base, alg: 'EdDSA' };
      envelope.sig = b64urlEncode(await ed25519Sign(
        canonicalize(envelope), { ed25519PrivateKey, ed25519PrivatePkcs8 }, subtle));
      return { envelope };
    } catch (err) {
      if (forceAlg === 'EdDSA' || !hasHs) throw err;
      // Ed25519 不可用 → 落 HS256
    }
  }
  if (!hasHs) throw new TypeError('signDecisionEnvelope: HS256 无派生材料');
  const envelope = { ...base, alg: 'HS256' };
  envelope.sig = b64urlEncode(await hs256Sign(
    canonicalize(envelope), { hs256KeyBytes, pairingToken }, subtle));
  return { envelope };
}

/* ---------- frame-chunk 重组 ---------- */

/**
 * 按 seq（+sessionId）收齐 index/count 分片，拼回 JPEG 字节。
 * data 为 base64：兼容两种切法——整帧 base64 切字符串（拼串后解码），
 * 或原始字节切片逐片 base64（非末片带 '=' padding 时逐片解码再拼字节）。
 * 超时未收齐整帧丢弃；pending 帧数与单帧字节数有上限，防内存被灌爆。
 */
export class FrameChunkReassembler {
  constructor({ timeoutMs = 3000, maxPending = 8, maxChunks = 512, maxBytes = 8 * 1024 * 1024 } = {}) {
    this.timeoutMs = timeoutMs;
    this.maxPending = maxPending;
    this.maxChunks = maxChunks;
    this.maxBytes = maxBytes;
    this.pending = new Map(); // key -> {meta, count, parts:Map, bytes, firstAt}
  }

  prune(nowMs = Date.now()) {
    for (const [key, entry] of this.pending) {
      if (nowMs - entry.firstAt > this.timeoutMs) this.pending.delete(key);
    }
  }

  get size() { return this.pending.size; }

  /** 返回 null（未收齐/坏片/已丢弃）或 {bytes, id, sessionId, seq, meta}。 */
  add(chunk, nowMs = Date.now()) {
    this.prune(nowMs);
    if (!chunk || typeof chunk !== 'object') return null;
    const seq = chunk.seq;
    const index = chunk.index;
    const count = chunk.count;
    const data = typeof chunk.data === 'string' ? chunk.data : '';
    if (!Number.isInteger(seq) || !Number.isInteger(index) || !Number.isInteger(count)) return null;
    if (count < 1 || count > this.maxChunks || index < 0 || index >= count || !data) return null;
    if (data.length > 96 * 1024) return null; // 单片协议 ≤48KB，留一倍余量

    const sessionId = chunk.sessionId != null ? String(chunk.sessionId) : '';
    const key = sessionId + '|' + seq;
    let entry = this.pending.get(key);
    if (entry && entry.count !== count) { this.pending.delete(key); entry = null; } // 同 seq 规格变了，旧的作废
    if (!entry) {
      if (this.pending.size >= this.maxPending) {
        const oldest = this.pending.keys().next().value;
        this.pending.delete(oldest);
      }
      entry = {
        count, parts: new Map(), bytes: 0, firstAt: nowMs,
        meta: { id: chunk.id, sessionId: chunk.sessionId, seq, windowID: chunk.windowID },
      };
      this.pending.set(key, entry);
    }
    if (chunk.id != null && entry.meta.id == null) entry.meta.id = chunk.id;
    const prev = entry.parts.get(index);
    if (prev === data) return null; // 重复片
    entry.bytes += data.length - (prev ? prev.length : 0);
    if (entry.bytes > this.maxBytes * 1.4) { this.pending.delete(key); return null; }
    entry.parts.set(index, data);
    if (entry.parts.size < count) return null;

    this.pending.delete(key);
    const ordered = [];
    for (let i = 0; i < count; i += 1) ordered.push(entry.parts.get(i));
    let bytes;
    try {
      const paddedMidway = ordered.slice(0, -1).some((p) => p.includes('='));
      if (paddedMidway) {
        const decoded = ordered.map(b64DecodeToBytes);
        const total = decoded.reduce((n, d) => n + d.length, 0);
        bytes = new Uint8Array(total);
        let off = 0;
        for (const d of decoded) { bytes.set(d, off); off += d.length; }
      } else {
        bytes = b64DecodeToBytes(ordered.join(''));
      }
    } catch {
      return null; // 坏 base64 整帧丢弃
    }
    if (!bytes.length || bytes.length > this.maxBytes) return null;
    return { bytes, ...entry.meta };
  }
}

/* ---------- 二进制帧（本地 WS / DataChannel） ---------- */

/** XI magic + version 2 + UInt16BE 头长 + JSON 头 + JPEG。
    返回 {header, jpeg}；非 XI 帧（旧裸 JPEG）返回 null，调用方按裸图处理。 */
export function parseBinaryFrame(data) {
  const buf = data instanceof Uint8Array ? data
    : data instanceof ArrayBuffer ? new Uint8Array(data)
      : ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength)
        : null;
  if (!buf || buf.length < 5) return null;
  if (buf[0] !== 0x58 /* X */ || buf[1] !== 0x49 /* I */ || buf[2] !== 2) return null;
  const headerLen = (buf[3] << 8) | buf[4];
  if (headerLen <= 0 || 5 + headerLen >= buf.length) return null;
  let header;
  try {
    header = JSON.parse(td.decode(buf.subarray(5, 5 + headerLen)));
  } catch {
    return null;
  }
  if (!header || typeof header !== 'object') return null;
  return { header, jpeg: buf.subarray(5 + headerLen) };
}

/** 统一帧 ack：{v:2,type:'ack',kind:'frame',id,sessionId,seq,ts}。
    缺失的 id/sessionId/seq 不伪造，直接省略该键。 */
export function buildFrameAck({ id, sessionId, seq } = {}, ts = Date.now()) {
  const ack = { v: 2, type: 'ack', kind: 'frame' };
  if (id !== undefined && id !== null && id !== '') ack.id = id;
  if (sessionId !== undefined && sessionId !== null && sessionId !== '') ack.sessionId = sessionId;
  if (seq !== undefined && seq !== null) ack.seq = seq;
  ack.ts = ts;
  return ack;
}

/* ---------- Mixed Content 防护 ---------- */

function isLoopbackHost(hostname) {
  const h = String(hostname || '').toLowerCase();
  return h === 'localhost' || h === '127.0.0.1' || h === '[::1]' || h === '::1' || h.endsWith('.localhost');
}

/**
 * 页面 HTTPS 时禁止 ws:// / http:// 局域网直连（浏览器必拦 Mixed Content，
 * 且不该把配对令牌发到明文通道）。loopback 除外（潜在可信源）。
 * 返回 {ok:true} 或 {ok:false, reason:'mixed-content'|'bad-url'}。
 */
export function mixedContentGuard(pageProtocol, targetUrl) {
  let url;
  try { url = new URL(String(targetUrl)); } catch { return { ok: false, reason: 'bad-url' }; }
  if (pageProtocol === 'https:' && (url.protocol === 'ws:' || url.protocol === 'http:')
      && !isLoopbackHost(url.hostname)) {
    return { ok: false, reason: 'mixed-content' };
  }
  return { ok: true };
}

export const MIXED_CONTENT_HINT =
  '当前页面是 HTTPS，不能直连局域网的 ws:// 地址（浏览器会拦 Mixed Content）。'
  + '请改用 Mac 同源入口打开本页（在 Mac 局域网地址的 http 页面里连接），或改填 wss:// 信令地址走远程信令。';

/** 同源默认 WS：location.host 的 /ws，协议随页面（https→wss，http→ws）。 */
export function sameOriginWsUrl(loc) {
  const proto = loc.protocol === 'https:' ? 'wss:' : 'ws:';
  return proto + '//' + loc.host + '/ws';
}
