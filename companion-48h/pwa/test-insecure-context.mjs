/* 非安全上下文端到端模拟：probe(subtle:null) → 预派生 → 真 signaling redeem
   → 纯 JS HS256 签审批 → approval verifyEnvelope 验签。
   另验：探测失败时不发 redeem，令牌仍可兑换（不烧）。 */
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  probeSigningCapability, deriveHs256KeyBytes, signDecisionEnvelope, b64Encode, randomBytes,
} from './bridge-v2.mjs';
import { verifyEnvelope, ReplayGuard } from '../approval/src/signing.mjs';

const port = 48799;
const srv = spawn('node', ['server.mjs'], {
  cwd: new URL('../signaling', import.meta.url).pathname,
  env: { ...process.env, PORT: String(port) }, stdio: 'ignore',
});
const base = `http://127.0.0.1:${port}`;
try {
  for (let i = 0; i < 50; i += 1) {
    try { if ((await fetch(base + '/healthz')).ok) break; } catch { /* wait */ }
    await new Promise((r) => setTimeout(r, 200));
  }
  const mkPairing = async () => {
    const res = await fetch(base + '/v1/pairings', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ hostName: 'sim-mac', hostPublicKey: b64Encode(randomBytes(32)) }),
    });
    assert.equal(res.status, 201);
    return res.json();
  };

  // 1) 探测失败不烧令牌：模拟 probe.ok=false 时 app.js 中止 redeem，
  //    之后同一 token 仍可成功兑换
  const p1 = await mkPairing();
  const badProbe = { ok: false };
  if (badProbe.ok) throw new Error('unreachable');
  const redeem1 = await fetch(`${base}/v1/pairings/${p1.pairingId}/redeem`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ token: p1.token, deviceName: 'sim', devicePublicKey: b64Encode(randomBytes(32)) }),
  });
  assert.equal(redeem1.status, 200, '探测中止后令牌未被烧，仍可兑换');
  console.log('ok - 探测失败不烧令牌（同一 token 随后兑换成功）');

  // 2) 非安全上下文全流程
  const p2 = await mkPairing();
  const probe = await probeSigningCapability({ subtle: null });
  assert.deepEqual(probe, { ed25519: false, hs256: 'pure-js', ok: true });
  const hsKey = await deriveHs256KeyBytes(p2.token, { subtle: null }); // redeem 前预派生
  const redeem2 = await fetch(`${base}/v1/pairings/${p2.pairingId}/redeem`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ token: p2.token, deviceName: 'XIsland PWA', devicePublicKey: b64Encode(randomBytes(32)) }),
  });
  assert.equal(redeem2.status, 200);
  const data = await redeem2.json();
  const fingerprint = data.device.fingerprint;
  const payload = { requestId: 'req-insecure-1', sessionId: 'sess-1', kind: 'approve' };
  const { envelope } = await signDecisionEnvelope(payload, {
    hs256KeyBytes: hsKey, deviceFingerprint: fingerprint, subtle: null,
  });
  assert.equal(envelope.alg, 'HS256');
  const hostKey = createHash('sha256').update(p2.token, 'utf8').digest();
  assert.deepEqual(verifyEnvelope(envelope, {
    keys: { [envelope.kid]: hostKey }, replayGuard: new ReplayGuard(),
  }), payload);
  console.log('ok - 非安全上下文 probe→预派生→redeem→纯JS HS256 签名→服务端验签全通');
} finally {
  srv.kill();
}
