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

/* opts.subtle 显式传 null = 强制模拟非安全上下文（局域网 HTTP 下
   window.crypto.subtle 为 undefined），走纯 JS 降级；未传则取全局。 */
function subtleOf(opts) {
  if (opts && 'subtle' in opts) return opts.subtle || null;
  return globalThis.crypto?.subtle || null;
}

/* ---------- 纯 JS SHA-256 / HMAC-SHA256（clean-room，零依赖） ----------
   按 FIPS 180-4 算法规范自研实现：局域网 HTTP 非安全上下文拿不到
   WebCrypto subtle 时，HS256 派生与签名仍可完成，与服务端
   （approval signing.mjs / mac-host CryptoKit）HS256 验签互通。
   仅作降级：安全上下文仍优先 WebCrypto（Ed25519 / HMAC）。 */
const SHA256_K = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]);

export function sha256Pure(input) {
  const bytes = typeof input === 'string' ? te.encode(input)
    : input instanceof Uint8Array ? input : new Uint8Array(input);
  const bitLenHi = Math.floor(bytes.length / 0x20000000);
  const bitLenLo = (bytes.length << 3) >>> 0;
  const paddedLen = (((bytes.length + 9 + 63) >> 6) << 6);
  const msg = new Uint8Array(paddedLen);
  msg.set(bytes);
  msg[bytes.length] = 0x80;
  const view = new DataView(msg.buffer);
  view.setUint32(paddedLen - 8, bitLenHi >>> 0);
  view.setUint32(paddedLen - 4, bitLenLo);
  let h0 = 0x6a09e667; let h1 = 0xbb67ae85; let h2 = 0x3c6ef372; let h3 = 0xa54ff53a;
  let h4 = 0x510e527f; let h5 = 0x9b05688c; let h6 = 0x1f83d9ab; let h7 = 0x5be0cd19;
  const w = new Uint32Array(64);
  const rotr = (x, n) => ((x >>> n) | (x << (32 - n))) >>> 0;
  for (let block = 0; block < paddedLen; block += 64) {
    for (let i = 0; i < 16; i += 1) w[i] = view.getUint32(block + i * 4);
    for (let i = 16; i < 64; i += 1) {
      const s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      const s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
    }
    let a = h0; let b = h1; let c = h2; let d = h3;
    let e = h4; let f = h5; let g = h6; let h = h7;
    for (let i = 0; i < 64; i += 1) {
      const S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      const ch = (e & f) ^ (~e & g);
      const t1 = (h + S1 + ch + SHA256_K[i] + w[i]) >>> 0;
      const S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const t2 = (S0 + maj) >>> 0;
      h = g; g = f; f = e; e = (d + t1) >>> 0;
      d = c; c = b; b = a; a = (t1 + t2) >>> 0;
    }
    h0 = (h0 + a) >>> 0; h1 = (h1 + b) >>> 0; h2 = (h2 + c) >>> 0; h3 = (h3 + d) >>> 0;
    h4 = (h4 + e) >>> 0; h5 = (h5 + f) >>> 0; h6 = (h6 + g) >>> 0; h7 = (h7 + h) >>> 0;
  }
  const out = new Uint8Array(32);
  const outView = new DataView(out.buffer);
  [h0, h1, h2, h3, h4, h5, h6, h7].forEach((v, i) => outView.setUint32(i * 4, v));
  return out;
}

export function hmacSha256Pure(keyBytes, message) {
  let key = keyBytes instanceof Uint8Array ? keyBytes : new Uint8Array(keyBytes);
  if (key.length > 64) key = sha256Pure(key);
  const inner = new Uint8Array(64);
  const outer = new Uint8Array(64);
  for (let i = 0; i < 64; i += 1) {
    const kb = i < key.length ? key[i] : 0;
    inner[i] = kb ^ 0x36;
    outer[i] = kb ^ 0x5c;
  }
  const msgBytes = typeof message === 'string' ? te.encode(message)
    : message instanceof Uint8Array ? message : new Uint8Array(message);
  const innerFull = new Uint8Array(64 + msgBytes.length);
  innerFull.set(inner); innerFull.set(msgBytes, 64);
  const innerHash = sha256Pure(innerFull);
  const outerFull = new Uint8Array(64 + 32);
  outerFull.set(outer); outerFull.set(innerHash, 64);
  return sha256Pure(outerFull);
}

/** 随机字节：优先 crypto.getRandomValues（非安全上下文通常仍可用），
    实在没有才退 Math.random——仅用于 nonce / 不透明设备标识，
    不作密钥材料（HS256 密钥由配对 token 派生）。 */
export function randomBytes(length) {
  const out = new Uint8Array(length);
  if (globalThis.crypto?.getRandomValues) {
    globalThis.crypto.getRandomValues(out);
    return out;
  }
  for (let i = 0; i < length; i += 1) out[i] = Math.floor(Math.random() * 256);
  return out;
}

async function sha256Bytes(text, subtle) {
  if (subtle) {
    try {
      return new Uint8Array(await subtle.digest('SHA-256', te.encode(String(text))));
    } catch { /* subtle 存在但调用失败 → 纯 JS 降级 */ }
  }
  return sha256Pure(String(text));
}

/**
 * redeem 前探测签名能力（不烧令牌）：真跑一遍 HS256 派生+签名自检，
 * 并确认 Ed25519 是否可用。返回 {ed25519, hs256:'webcrypto'|'pure-js', ok}。
 * ok=false 时调用方必须中止 redeem、保留一次性令牌并提示用户，
 * 绝不能先兑换再发现签不了名。
 */
export async function probeSigningCapability(opts = {}) {
  const subtle = subtleOf(opts);
  let ed25519 = false;
  if (subtle) {
    try {
      await subtle.generateKey({ name: 'Ed25519' }, false, ['sign', 'verify']);
      ed25519 = true;
    } catch { ed25519 = false; }
  }
  try {
    const key = await deriveHs256KeyBytes('xisland-probe', { subtle });
    let sig = null;
    let via = 'pure-js';
    if (subtle) {
      try {
        sig = new Uint8Array(await subtle.sign('HMAC',
          await subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']),
          te.encode('xisland-probe-message')));
        via = 'webcrypto';
      } catch { sig = null; }
    }
    if (!sig) sig = hmacSha256Pure(key, 'xisland-probe-message');
    // 与纯 JS 结果交叉核对：两条路径必须逐字节一致才算可用
    const expected = hmacSha256Pure(sha256Pure('xisland-probe'), 'xisland-probe-message');
    const ok = sig.length === 32 && sig.every((b, i) => b === expected[i]);
    return { ed25519, hs256: via, ok };
  } catch {
    return { ed25519, hs256: 'pure-js', ok: false };
  }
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
  if (!subtle) throw new Error('WebCrypto subtle 不可用（非安全上下文），落 HS256 纯 JS 降级');
  const pair = await subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify']);
  const publicSpki = new Uint8Array(await subtle.exportKey('spki', pair.publicKey));
  const privatePkcs8 = new Uint8Array(await subtle.exportKey('pkcs8', pair.privateKey));
  return { privateKey: pair.privateKey, publicKey: pair.publicKey, publicSpki, privatePkcs8 };
}

export async function importEd25519Private(privatePkcs8, opts = {}) {
  const subtle = subtleOf(opts);
  if (!subtle) throw new Error('WebCrypto subtle 不可用（非安全上下文），落 HS256 纯 JS 降级');
  return subtle.importKey('pkcs8', privatePkcs8, { name: 'Ed25519' }, false, ['sign']);
}

async function ed25519Sign(signingInput, { ed25519PrivateKey, ed25519PrivatePkcs8 }, subtle) {
  if (!subtle) throw new Error('WebCrypto subtle 不可用（非安全上下文）');
  const key = ed25519PrivateKey
    || await importEd25519Private(ed25519PrivatePkcs8, { subtle });
  return new Uint8Array(await subtle.sign({ name: 'Ed25519' }, key, te.encode(signingInput)));
}

async function hs256Sign(signingInput, { hs256KeyBytes, pairingToken }, subtle) {
  const keyBytes = hs256KeyBytes || await deriveHs256KeyBytes(pairingToken, { subtle });
  if (subtle) {
    try {
      const key = await subtle.importKey('raw', keyBytes, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
      return new Uint8Array(await subtle.sign('HMAC', key, te.encode(signingInput)));
    } catch { /* WebCrypto HMAC 失败 → 纯 JS 降级，结果逐字节一致 */ }
  }
  return hmacSha256Pure(keyBytes, signingInput);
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
    nowMs = Date.now(), nonce, forceAlg,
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
  const subtle = subtleOf(opts); // null = 非安全上下文，HS256 走纯 JS
  const cleanPayload = {};
  for (const [k, v] of Object.entries(payload)) if (v !== undefined) cleanPayload[k] = v;
  const kid = kidOpt || await deriveKid(
    { deviceFingerprint, secret: pairingToken || '' }, { subtle });
  const iat = Math.floor(nowMs / 1000);
  const nonceValue = nonce || b64urlEncode(randomBytes(16));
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
