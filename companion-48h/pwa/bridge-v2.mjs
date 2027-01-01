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

/** HS256 密钥派生（降级路径，Ed25519 不可用时才用）：SHA-256(UTF-8
    配对二维码 token) 原始 32 字节作 HMAC key。host 创建配对时已知
    token、guest 扫码已知；guestToken 不能作派生材料——host 从不见
    guestToken（服务端只存哈希）。安全标注：这是对称密钥，拿到派生
    密钥（或原始配对 token）即可冒充审批签名，且无域分离（审计 M12，
    派生升级需双侧协议协商，未在本版擅改）；因此派生密钥只在确需
    降级时落盘、记录带 downgrade 标注（makeHs256Record），安全上下文
    且 Ed25519 身份可用时只留内存不落盘。 */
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
 * 生成 Ed25519 设备身份（协议 v2.1）：私钥 **不可导出**
 * （extractable=false），只能以 CryptoKey 形式存 IndexedDB（见下方
 * createSigningKeyStore），任何同源脚本都拿不到私钥字节、只能请求
 * 签名；公钥 SPKI 经 redeem 的 devicePublicKey 注册，host 从配对状态
 * 取公钥验签。privatePkcs8 恒为 null——旧版明文 PKCS8 落
 * localStorage 的做法已废弃，存量走 migrateLegacySigningIdentity。
 * 浏览器不支持 Ed25519 时抛错，调用方落 HS256 降级。
 */
export async function generateEd25519Identity(opts = {}) {
  const subtle = subtleOf(opts);
  if (!subtle) throw new Error('WebCrypto subtle 不可用（非安全上下文），落 HS256 纯 JS 降级');
  const pair = await subtle.generateKey({ name: 'Ed25519' }, false, ['sign', 'verify']);
  const publicSpki = new Uint8Array(await subtle.exportKey('spki', pair.publicKey));
  return {
    privateKey: pair.privateKey, publicKey: pair.publicKey, publicSpki,
    privatePkcs8: null, extractable: false,
  };
}

/** 仅供旧明文私钥迁移：导入即不可导出，导入后调用方必须清除明文。 */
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
    const key = JSON.stringify([sessionId, seq, chunk.windowID ?? null, chunk.displayID ?? null]);
    let entry = this.pending.get(key);
    if (entry && entry.count !== count) { this.pending.delete(key); entry = null; } // 同 seq 规格变了，旧的作废
    if (!entry) {
      if (this.pending.size >= this.maxPending) {
        const oldest = this.pending.keys().next().value;
        this.pending.delete(oldest);
      }
      entry = {
        count, parts: new Map(), bytes: 0, firstAt: nowMs,
        meta: { id: chunk.id, sessionId: chunk.sessionId, seq, windowID: chunk.windowID, displayID: chunk.displayID },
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

function isPrivateOrLanHost(hostname) {
  const h = String(hostname || '').toLowerCase().replace(/^\[|\]$/g, '');
  if (!h) return false;
  if (isLoopbackHost(h) || h.endsWith('.local')) return true;
  const ipv4 = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (ipv4) {
    const [a, b, c, d] = ipv4.slice(1).map(Number);
    if ([a, b, c, d].some((n) => n < 0 || n > 255)) return false;
    return a === 10
      || (a === 172 && b >= 16 && b <= 31)
      || (a === 192 && b === 168)
      || (a === 100 && b >= 64 && b <= 127)
      || (a === 169 && b === 254);
  }
  if (h.includes(':')) {
    return /^(fc|fd)[0-9a-f]{0,2}:/.test(h) || /^fe[89ab][0-9a-f]?:/.test(h);
  }
  return false;
}

/**
 * 页面 HTTPS 时禁止 ws:// / http:// 局域网直连（浏览器必拦 Mixed Content，
 * 且不该把配对令牌发到明文通道）。loopback 除外（潜在可信源）。
 * Android 原生壳用 https://appassets.androidplatform.net 托管本地资产且已开启
 * usesCleartextTraffic 与 MIXED_CONTENT_ALWAYS_ALLOW，仅对内网/Tailscale/.local
 * 放行局域网配对（公网明文仍拦截）。
 * 返回 {ok:true} 或 {ok:false, reason:'mixed-content'|'bad-url'}。
 */
export function mixedContentGuard(pageProtocol, targetUrl, opts = {}) {
  let url;
  try { url = new URL(String(targetUrl)); } catch { return { ok: false, reason: 'bad-url' }; }
  if (pageProtocol === 'https:' && (url.protocol === 'ws:' || url.protocol === 'http:')
      && !isLoopbackHost(url.hostname)) {
    if (opts && opts.allowCleartextLan && isPrivateOrLanHost(url.hostname)) {
      return { ok: true };
    }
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

/* ---------- guest token scope（协议 v2.1） ---------- */

/** 与 signaling/server.mjs、mac-host GuestScopes 三处一致的 scope 表：
    view=看画面/窗口/采集，approve=收审批卡+签决定，
    inject=文字注入（带 text 的 answer/modify 决定同时需要 approve+inject）。
    host 在建配对时授权，redeem 时绑定 guest token；旧配对/旧服务端
    无 scope 信息时降级最小权限 view，绝不默认全权。 */
export const GUEST_SCOPES = ['view', 'approve', 'inject'];
export const LEGACY_GUEST_SCOPES = ['view'];
export const GUEST_SCOPE_LABELS = { view: '查看', approve: '审批', inject: '注入' };

/** 规范化 scope 列表（数组或空格/逗号串）；非法返回 null，
    缺失（undefined/null）返回 legacy 最小权限——旧 token 降级入口。 */
export function normalizeGuestScopes(input) {
  if (input === undefined || input === null) return [...LEGACY_GUEST_SCOPES];
  const list = Array.isArray(input) ? input
    : typeof input === 'string' ? input.split(/[\s,]+/).filter(Boolean)
      : null;
  if (!list) return null;
  const wanted = new Set();
  for (const entry of list) {
    if (typeof entry !== 'string' || !GUEST_SCOPES.includes(entry)) return null;
    wanted.add(entry);
  }
  return GUEST_SCOPES.filter((scope) => wanted.has(scope));
}

/** scopes=null 表示本地直连（LAN token，非 guest token），不做 scope 限制；
    数组（含空）表示房间 guest token，按表校验。 */
export function hasGuestScope(scopes, scope) {
  if (scopes === null || scopes === undefined) return true;
  return Array.isArray(scopes) && scopes.includes(scope);
}

/** 审批决定需要的 scope：approve 必备；answer/modify 带 text 会在
    host 侧触发注入，必须再加 inject（与 signaling/mac-host 同规则）。 */
export function requiredScopesForDecision(kind, extra = {}) {
  const text = typeof extra.text === 'string' ? extra.text
    : extra.params && typeof extra.params.text === 'string' ? extra.params.text : '';
  return (kind === 'answer' || kind === 'modify') && text
    ? ['approve', 'inject'] : ['approve'];
}

export function describeGuestScopes(scopes) {
  if (scopes === null || scopes === undefined) return '本地直连（不限）';
  if (!scopes.length) return '无权限';
  return scopes.map((s) => GUEST_SCOPE_LABELS[s] || s).join(' / ');
}

/* ---------- HS256 降级记录（安全标注 + 最小暴露） ---------- */

/** HS256 派生密钥落盘记录：显式标注降级与派生方式，任何读到这条
    记录的代码/人都能一眼看出它是对称密钥、等同审批签名权。
    只应在确需降级（非安全上下文或无 Ed25519 身份）时写入。 */
export function makeHs256Record(keyB64url, nowMs = Date.now()) {
  return {
    keyB64url: String(keyB64url || ''),
    alg: 'HS256',
    downgrade: true,
    derivation: 'sha256(pairing-token)',
    warning: '对称降级密钥：泄露即可冒充审批签名，勿外传',
    storedAt: nowMs,
  };
}

/** 从签名记录读 HS256 密钥：兼容旧扁平字段 hs256KeyB64url 与新标注记录。 */
export function readHs256KeyB64url(record) {
  if (!record || typeof record !== 'object') return '';
  if (record.hs256 && typeof record.hs256.keyB64url === 'string') {
    return record.hs256.keyB64url;
  }
  return typeof record.hs256KeyB64url === 'string' ? record.hs256KeyB64url : '';
}

/** 清除签名记录里的明文私钥与旧扁平 HS256 字段，返回新记录（不改原对象）：
    edPrivatePkcs8/edPublicSpki 一律删除；HS256 若存在则转成标注记录保留
    （调用方决定是否还要它），其余字段原样保留。 */
export function stripLegacySigningSecrets(record) {
  const out = { ...(record && typeof record === 'object' ? record : {}) };
  const hs256KeyB64url = readHs256KeyB64url(out);
  delete out.edPrivatePkcs8;
  delete out.edPublicSpki;
  delete out.hs256KeyB64url;
  if (hs256KeyB64url && !out.hs256) out.hs256 = makeHs256Record(hs256KeyB64url);
  return out;
}

/* ---------- Ed25519 私钥存储：不可导出 CryptoKey + IndexedDB ---------- */

export const SIGNING_DB_NAME = 'xisland-pwa-signing';
export const SIGNING_STORE_NAME = 'keys';
export const SIGNING_RECORD_ID = 'ed25519-identity-v2';

function idbRequest(request) {
  return new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error || new Error('IndexedDB 请求失败'));
  });
}

/**
 * 签名身份存储：记录 {id, version:2, privateKey:CryptoKey(不可导出),
 * publicSpki:b64url, createdAt}。CryptoKey 经结构化克隆进 IndexedDB，
 * 读回仍是不可导出句柄——同源 XSS 最多能请求签名，拿不到私钥字节
 * 带走冒充（与旧 localStorage 明文 PKCS8 的本质区别）。
 * indexedDB 可注入（测试用 fake）；不可用时 available=false，
 * 调用方降级为内存身份 + HS256，绝不回退明文落盘。
 */
export function createSigningKeyStore(opts = {}) {
  const factory = 'indexedDB' in opts ? opts.indexedDB : globalThis.indexedDB;
  const dbName = opts.dbName || SIGNING_DB_NAME;
  const storeName = opts.storeName || SIGNING_STORE_NAME;
  const recordId = opts.recordId || SIGNING_RECORD_ID;
  let dbPromise = null;

  function openDb() {
    if (!factory) return Promise.reject(new Error('IndexedDB 不可用'));
    if (!dbPromise) {
      dbPromise = new Promise((resolve, reject) => {
        const request = factory.open(dbName, 1);
        request.onupgradeneeded = () => {
          const db = request.result;
          if (!db.objectStoreNames.contains(storeName)) {
            db.createObjectStore(storeName, { keyPath: 'id' });
          }
        };
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error || new Error('IndexedDB 打开失败'));
        request.onblocked = () => reject(new Error('IndexedDB 被其他标签页阻塞'));
      }).catch((err) => { dbPromise = null; throw err; });
    }
    return dbPromise;
  }

  async function withStore(mode, run) {
    const db = await openDb();
    const tx = db.transaction(storeName, mode);
    const store = tx.objectStore(storeName);
    // 完成回调必须在发请求前挂好：请求成功后再挂，事务可能已自动提交。
    const completed = mode === 'readwrite'
      ? new Promise((resolve, reject) => {
        tx.oncomplete = () => resolve();
        tx.onerror = () => reject(tx.error || new Error('IndexedDB 事务失败'));
        tx.onabort = () => reject(tx.error || new Error('IndexedDB 事务中止'));
      })
      : null;
    const result = await run(store);
    if (completed) await completed;
    return result;
  }

  return {
    available: Boolean(factory),
    async get() {
      if (!factory) return null;
      return (await withStore('readonly', (store) => idbRequest(store.get(recordId)))) || null;
    },
    async put(identity, nowMs = Date.now()) {
      if (!factory) throw new Error('IndexedDB 不可用');
      if (!identity || !identity.privateKey || identity.privateKey.extractable) {
        throw new TypeError('只存不可导出的 Ed25519 私钥 CryptoKey');
      }
      const record = {
        id: recordId,
        version: 2,
        privateKey: identity.privateKey,
        publicSpki: b64urlEncode(identity.publicSpki),
        createdAt: nowMs,
      };
      await withStore('readwrite', (store) => idbRequest(store.put(record)));
      return record;
    },
    async delete() {
      if (!factory) return;
      await withStore('readwrite', (store) => idbRequest(store.delete(recordId)));
    },
  };
}

/** 校验并还原 IndexedDB 里的身份；记录损坏或私钥竟是可导出的
    （旧代码/篡改写入）一律删除并返回 null，宁可重新配对/落 HS256，
    也不用一把能被脚本导出的私钥。 */
export async function loadStoredEd25519Identity(keyStore) {
  if (!keyStore || !keyStore.available) return null;
  let record;
  try {
    record = await keyStore.get();
  } catch {
    return null;
  }
  if (!record) return null;
  const key = record.privateKey;
  const valid = key && typeof key === 'object'
    && key.type === 'private' && key.extractable === false
    && Array.isArray(key.usages) && key.usages.includes('sign')
    && typeof record.publicSpki === 'string' && record.publicSpki;
  if (!valid) {
    try { await keyStore.delete(); } catch { /* ignore */ }
    return null;
  }
  try {
    return {
      privateKey: key,
      publicSpki: b64DecodeToBytes(record.publicSpki),
      privatePkcs8: null,
      extractable: false,
      fromStorage: true,
      storedIn: 'indexeddb',
    };
  } catch {
    try { await keyStore.delete(); } catch { /* ignore */ }
    return null;
  }
}

function readStorageRecord(storage, key) {
  try {
    const raw = storage && storage.getItem(key);
    if (!raw) return null;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? parsed : null;
  } catch {
    return null;
  }
}

function writeCleanedStorageRecord(storage, key, record) {
  try {
    const cleaned = stripLegacySigningSecrets(record);
    if (Object.keys(cleaned).length) storage.setItem(key, JSON.stringify(cleaned));
    else storage.removeItem(key);
  } catch { /* 私密模式等写不下：明文清除尽力而为，调用方如实标注 */ }
}

/**
 * 旧明文私钥迁移：local/session Storage 里的 edPrivatePkcs8（旧版
 * localStorage 明文）导入为不可导出 CryptoKey，校验与登记公钥配对后
 * 存 IndexedDB（仅当来源是 localStorage=用户勾过记住，或 persist=true；
 * session 来源只进内存、不擅自转长期存储），随后**无条件清除**两处
 * 明文——IndexedDB 不可用/写入失败也清，身份退为内存 + HS256 降级，
 * 绝不把明文继续留在盘上。IndexedDB 已有不同身份时以已有为准
 * （不覆盖），明文照样清除，旧配对的 Ed 验签失败会落 HS256。
 * 返回 {identity, migrated, stored, clearedPlaintext, source, conflict}。
 */
export async function migrateLegacySigningIdentity(opts = {}) {
  const {
    local = null, session = null, storageKey, keyStore = null,
    persist = null,
  } = opts;
  const subtle = subtleOf(opts);
  const result = {
    identity: null, migrated: false, stored: false,
    clearedPlaintext: false, source: null, conflict: false,
  };
  const localRecord = readStorageRecord(local, storageKey);
  const sessionRecord = readStorageRecord(session, storageKey);
  const legacy = (localRecord && localRecord.edPrivatePkcs8)
    ? { record: localRecord, source: 'local' }
    : (sessionRecord && sessionRecord.edPrivatePkcs8)
      ? { record: sessionRecord, source: 'session' }
      : null;
  if (!legacy) return result;
  result.source = legacy.source;

  const clearPlaintext = () => {
    if (localRecord) writeCleanedStorageRecord(local, storageKey, localRecord);
    if (sessionRecord) writeCleanedStorageRecord(session, storageKey, sessionRecord);
    result.clearedPlaintext = true;
  };

  if (!subtle) {
    // 非安全上下文连导入都做不了：明文私钥在这里也签不了名，清掉，
    // 本次连接走 HS256 降级；换安全入口重新配对生成新身份。
    clearPlaintext();
    return result;
  }

  let privateKey;
  let publicSpki = null;
  try {
    privateKey = await importEd25519Private(
      b64DecodeToBytes(legacy.record.edPrivatePkcs8), { subtle });
    if (legacy.record.edPublicSpki) {
      publicSpki = b64DecodeToBytes(legacy.record.edPublicSpki);
      // 配对校验：私钥签的探针必须能被登记公钥验过，否则这把明文
      // 与已注册身份对不上，留着只会签出 host 验不过的决定。
      const probe = te.encode('xisland-signing-migration-probe');
      const sig = await subtle.sign({ name: 'Ed25519' }, privateKey, probe);
      const publicKey = await subtle.importKey(
        'spki', publicSpki, { name: 'Ed25519' }, false, ['verify']);
      const ok = await subtle.verify({ name: 'Ed25519' }, publicKey, sig, probe);
      if (!ok) throw new Error('legacy keypair mismatch');
    }
  } catch {
    clearPlaintext();
    return result;
  }

  const identity = {
    privateKey, publicSpki, privatePkcs8: null, extractable: false,
    fromStorage: true, migrated: true,
  };

  const shouldPersist = persist !== null ? persist : legacy.source === 'local';
  if (keyStore && keyStore.available && publicSpki) {
    const existing = await loadStoredEd25519Identity(keyStore);
    if (existing) {
      const sameKey = b64urlEncode(existing.publicSpki) === b64urlEncode(publicSpki);
      clearPlaintext();
      result.identity = existing;
      result.conflict = !sameKey;
      result.stored = true;
      return result;
    }
    if (shouldPersist) {
      try {
        await keyStore.put(identity);
        result.stored = true;
        identity.storedIn = 'indexeddb';
      } catch { /* 存不下：内存身份 + 清明文，如实标注 stored=false */ }
    }
  }
  clearPlaintext();
  result.identity = identity;
  result.migrated = true;
  return result;
}
