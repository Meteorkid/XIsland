// Signed decision envelopes: anti-forgery design.
//
// Threat: approval decisions travel over channels that must not be trusted on
// their own (chat bridge, LAN relay, push callback). Anyone who can inject a
// message must not be able to approve. So every decision that crosses a
// process boundary is wrapped in a signed, expiring, single-use envelope:
//
//   { v, alg, kid, iat, exp, nonce, payload, sig }
//
// - alg "EdDSA" (Ed25519) is preferred: the companion/chat side holds the
//   private key, the Mac host only needs the public key, so a compromised
//   host-side verifier cannot mint approvals.
// - alg "HS256" (HMAC-SHA256) is the fallback for paired devices that already
//   share a secret from pairing; both sides can sign, so treat the key as
//   equivalent to approval authority and store it in the Keychain.
// - sig covers canonical JSON of everything except sig itself, so tampering
//   with payload/kid/exp/nonce invalidates it.
// - exp + nonce + ReplayGuard make a captured envelope useless after its
//   short window and un-replayable inside it.
// - kid enables key rotation: verifier holds a {kid: key} map, old kids are
//   dropped after rotation.
//
// Keys are never generated, stored, or logged by this module; callers inject
// them (Keychain / secure vault on device). Verification failures throw with
// a stable `code` so callers can audit without leaking detail to the sender.

import { createHmac, randomBytes, sign as cryptoSign, timingSafeEqual, verify as cryptoVerify } from 'node:crypto';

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

const b64url = (buf) => Buffer.from(buf).toString('base64url');
const fromB64url = (s) => Buffer.from(s, 'base64url');

function fail(code, message) {
  const err = new Error(message);
  err.code = code;
  return err;
}

/** Single-use nonce store with TTL pruning. checkAndAdd is the replay gate. */
export class ReplayGuard {
  #seen = new Map(); // nonce -> expiresAtMs
  constructor({ maxEntries = 10_000 } = {}) { this.maxEntries = maxEntries; }
  checkAndAdd(nonce, expiresAtMs, nowMs = Date.now()) {
    for (const [n, exp] of this.#seen) if (exp <= nowMs) this.#seen.delete(n);
    if (this.#seen.has(nonce)) return false;
    if (this.#seen.size >= this.maxEntries) throw fail('replay_guard_full', 'replay guard at capacity; refusing new envelope');
    this.#seen.set(nonce, expiresAtMs);
    return true;
  }
  get size() { return this.#seen.size; }
}

/**
 * Sign a payload. `key` is a Buffer/string secret for HS256, or a KeyObject /
 * PEM private key for EdDSA.
 */
export const MAX_ENVELOPE_LIFETIME_SEC = 15 * 60;

/** Reject algorithm/key-type confusion: an Ed25519 public key must never
 * double as an HMAC secret (anyone can read a public key and forge HS256),
 * and an HMAC secret must never be fed to EdDSA. Typed entries
 * {alg|type, key} are honoured; plain KeyObjects/PEM are sniffed. */
function assertKeyMatchesAlg(alg, key) {
  if (key && typeof key === 'object' && !Buffer.isBuffer(key)
      && ('alg' in key || 'type' in key) && 'key' in key) {
    const declared = key.alg ?? (key.type === 'hmac' ? 'HS256' : key.type === 'ed25519' ? 'EdDSA' : null);
    if (declared !== alg) {
      const err = new Error(`key is registered for ${declared ?? key.type}, not ${alg}`);
      err.code = 'alg_key_mismatch';
      throw err;
    }
    return key.key;
  }
  const keyType = key && typeof key === 'object' ? key.type : null; // KeyObject: secret|public|private
  const pem = typeof key === 'string' ? key : '';
  const asymmetric = keyType === 'public' || keyType === 'private'
    || /-----BEGIN (PUBLIC|PRIVATE) KEY-----/.test(pem);
  if (alg === 'HS256' && asymmetric) {
    const err = new Error('asymmetric key must not be used as an HMAC secret');
    err.code = 'alg_key_mismatch';
    throw err;
  }
  if (alg === 'EdDSA' && (keyType === 'secret' || Buffer.isBuffer(key))) {
    const err = new Error('symmetric secret must not be used for EdDSA');
    err.code = 'alg_key_mismatch';
    throw err;
  }
  return key;
}

export function signEnvelope(payload, { alg = 'HS256', kid, key, now = new Date(), ttlMs = 5 * 60_000, nonce } = {}) {
  if (!kid || typeof kid !== 'string' || kid.length > 128) throw new TypeError('signEnvelope: kid is required (<=128 chars, key rotation depends on it)');
  if (!key) throw new TypeError('signEnvelope: key is required');
  if (!['HS256', 'EdDSA'].includes(alg)) throw new TypeError(`unsupported alg ${alg}`);
  if (!Number.isFinite(ttlMs) || ttlMs <= 0 || ttlMs > MAX_ENVELOPE_LIFETIME_SEC * 1000) {
    throw new TypeError(`signEnvelope: ttlMs must be 1..${MAX_ENVELOPE_LIFETIME_SEC * 1000}`);
  }
  if (nonce !== undefined && (typeof nonce !== 'string' || nonce.length < 16 || nonce.length > 128)) {
    throw new TypeError('signEnvelope: caller-supplied nonce must be 16..128 chars (use the random default)');
  }
  key = assertKeyMatchesAlg(alg, key);
  const iat = Math.floor(now.getTime() / 1000);
  const envelope = {
    v: 1, alg, kid, iat, exp: iat + Math.ceil(ttlMs / 1000),
    nonce: nonce ?? b64url(randomBytes(16)), payload,
  };
  const signingInput = canonicalize(envelope);
  envelope.sig = alg === 'HS256'
    ? b64url(createHmac('sha256', key).update(signingInput).digest())
    : b64url(cryptoSign(null, Buffer.from(signingInput), key));
  return envelope;
}

/**
 * Verify and return the payload. `keys` maps kid -> secret (HS256) or public
 * key (EdDSA). Pass a ReplayGuard to enforce single use; without one the
 * envelope is still expiry- and signature-checked but replayable in-window,
 * which callers should only accept for read-only payloads.
 */
export function verifyEnvelope(envelope, { keys, now = new Date(), replayGuard, maxSkewSec = 60, maxLifetimeSec = MAX_ENVELOPE_LIFETIME_SEC } = {}) {
  if (!envelope || typeof envelope !== 'object') throw fail('malformed', 'envelope must be an object');
  const { v, alg, kid, iat, exp, nonce, payload, sig } = envelope;
  if (v !== 1 || !['HS256', 'EdDSA'].includes(alg)
      || typeof kid !== 'string' || !kid || kid.length > 128
      || typeof nonce !== 'string' || nonce.length < 16 || nonce.length > 128
      || typeof sig !== 'string' || sig.length > 512
      || !Number.isInteger(iat) || !Number.isInteger(exp) || payload === undefined) {
    throw fail('malformed', 'envelope fields missing or invalid');
  }
  // A far-future exp makes a captured envelope a long-lived bearer token
  // and pins its nonce in the replay guard; bound the lifetime outright.
  if (exp <= iat || exp - iat > maxLifetimeSec) {
    throw fail('lifetime_too_long', `envelope lifetime must be 1..${maxLifetimeSec}s`);
  }
  const registered = keys?.[kid];
  if (!registered) throw fail('unknown_kid', `unknown kid ${kid}`);
  let key;
  try { key = assertKeyMatchesAlg(alg, registered); }
  catch (e) { throw fail(e.code ?? 'alg_key_mismatch', e.message); }
  const nowSec = Math.floor(now.getTime() / 1000);
  if (iat > nowSec + maxSkewSec) throw fail('not_yet_valid', 'envelope issued in the future');
  if (exp <= nowSec) throw fail('expired', 'envelope expired');

  const signingInput = canonicalize({ v, alg, kid, iat, exp, nonce, payload });
  let ok = false;
  if (alg === 'HS256') {
    const expected = createHmac('sha256', key).update(signingInput).digest();
    const actual = fromB64url(sig);
    ok = actual.length === expected.length && timingSafeEqual(actual, expected);
  } else {
    try { ok = cryptoVerify(null, Buffer.from(signingInput), key, fromB64url(sig)); } catch { ok = false; }
  }
  if (!ok) throw fail('bad_signature', 'signature verification failed');
  if (replayGuard && !replayGuard.checkAndAdd(`${kid}:${nonce}`, exp * 1000, now.getTime())) {
    throw fail('replay', 'envelope nonce already used');
  }
  return payload;
}
