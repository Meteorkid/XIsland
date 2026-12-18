// Security regression tests (5h sprint, line F audit).
import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import {
  createApprovalRequest, redactParams, redactText, shortCodeFor,
  signEnvelope, verifyEnvelope, formatApprovalPush,
} from '../src/index.mjs';

const NOW = new Date('2026-12-18T00:00:00Z');
const base = {
  sessionId: 'sess-1', agent: 'Codex', title: 't', createdAt: NOW,
  expiresAt: new Date(NOW.getTime() + 600_000),
};

test('alg confusion: Ed25519 public key cannot be used as HMAC secret', () => {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const pem = publicKey.export({ type: 'spki', format: 'pem' });
  // Attacker knows the public key and tries to forge an HS256 envelope.
  assert.throws(
    () => signEnvelope({ kind: 'approve' }, { alg: 'HS256', kid: 'phone-1', key: pem, now: NOW }),
    (e) => e.code === 'alg_key_mismatch');
  assert.throws(
    () => signEnvelope({ kind: 'approve' }, { alg: 'HS256', kid: 'phone-1', key: publicKey, now: NOW }),
    (e) => e.code === 'alg_key_mismatch');
  // Verifier side: same kid registered for EdDSA rejects HS256 envelopes,
  // and typed entries pin the algorithm.
  const hs = signEnvelope({ kind: 'approve' }, { alg: 'HS256', kid: 'phone-1', key: 'shared', now: NOW });
  assert.throws(() => verifyEnvelope(hs, { keys: { 'phone-1': publicKey }, now: NOW }),
    (e) => e.code === 'alg_key_mismatch');
  assert.throws(() => verifyEnvelope(hs, { keys: { 'phone-1': { alg: 'EdDSA', key: publicKey } }, now: NOW }),
    (e) => e.code === 'alg_key_mismatch');
  const ed = signEnvelope({ kind: 'deny' }, { alg: 'EdDSA', kid: 'phone-1', key: privateKey, now: NOW });
  assert.equal(verifyEnvelope(ed, { keys: { 'phone-1': { alg: 'EdDSA', key: publicKey } }, now: NOW }).kind, 'deny');
  assert.throws(() => verifyEnvelope(ed, { keys: { 'phone-1': Buffer.from('shared') }, now: NOW }),
    (e) => e.code === 'alg_key_mismatch');
});

test('envelope lifetime is bounded on sign and verify', () => {
  assert.throws(() => signEnvelope({}, { kid: 'k', key: 's', ttlMs: 24 * 3600_000 }),
    /ttlMs/);
  assert.throws(() => signEnvelope({}, { kid: 'k', key: 's', ttlMs: -1 }), /ttlMs/);
  assert.throws(() => signEnvelope({}, { kid: 'k', key: 's', nonce: 'short' }), /nonce/);
  const env = signEnvelope({ kind: 'approve' }, { kid: 'k', key: 's', now: NOW, ttlMs: 300_000 });
  const stretched = { ...env, exp: env.iat + 86_400 };
  assert.throws(() => verifyEnvelope(stretched, { keys: { k: 's' }, now: NOW }),
    (e) => e.code === 'lifetime_too_long');
  assert.throws(() => verifyEnvelope({ ...env, nonce: 'x'.repeat(500) }, { keys: { k: 's' }, now: NOW }),
    (e) => e.code === 'malformed');
});

test('redaction covers secret values under innocuous keys and free text', () => {
  const out = redactParams({
    command: "curl -H 'Authorization: Bearer abcdefgh12345678' https://user:hunter2@example.com/x",
    env: 'AWS_SECRET_ACCESS_KEY=AKIAIOSFODNN7EXAMPLE OTHER=1',
    path: '/Users/meteor/.ssh/id_ed25519',
    nested: [{ note: 'key is sk-1234567890abcdefghij' }],
    plain: 'limit=5 dryRun=true',
  });
  const text = JSON.stringify(out);
  for (const leaked of ['abcdefgh12345678', 'hunter2', 'AKIAIOSFODNN7EXAMPLE', '/Users/meteor', 'sk-1234567890']) {
    assert.ok(!text.includes(leaked), `leaked: ${leaked} in ${text}`);
  }
  assert.equal(out.plain, 'limit=5 dryRun=true');
  assert.ok(!redactText('token=supersecretvalue').includes('supersecretvalue'));
});

test('wechat push redacts title/action, not just params', () => {
  const r = createApprovalRequest({
    ...base, id: 'req-push-1',
    title: 'run with Bearer abcdefgh12345678',
    action: 'deploy /Users/meteor/project token=supersecretvalue',
    params: { command: 'echo ok' },
  });
  const push = formatApprovalPush(r);
  assert.ok(!push.includes('abcdefgh12345678'));
  assert.ok(!push.includes('supersecretvalue'));
  assert.ok(!push.includes('/Users/meteor'));
});

test('approval short code is random, not derivable from the request id', () => {
  const a = createApprovalRequest({ ...base, id: 'same-id' });
  const b = createApprovalRequest({ ...base, id: 'same-id' });
  assert.match(a.code, /^[A-HJ-KM-NP-Z2-9]{6}$/);
  // Same id must not reproduce the code (legacy derivation would).
  assert.notEqual(a.code, shortCodeFor('same-id'));
  assert.notEqual(a.code, b.code);
});
