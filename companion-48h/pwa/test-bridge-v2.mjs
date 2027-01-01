/* bridge-v2.mjs 逻辑自测：node test-bridge-v2.mjs
   重点互验：PWA 签出的信封能被 ../approval/src/signing.mjs verifyEnvelope 验过。 */
import assert from 'node:assert/strict';
import { createHash, createPublicKey } from 'node:crypto';
import {
  canonicalize, signDecisionEnvelope, deriveHs256KeyBytes, deriveKid,
  generateEd25519Identity, b64Encode,
  FrameChunkReassembler, parseBinaryFrame, buildFrameAck,
  mixedContentGuard, sameOriginWsUrl, b64urlEncode,
  sha256Pure, hmacSha256Pure, probeSigningCapability, randomBytes,
  normalizeGuestScopes, hasGuestScope, requiredScopesForDecision,
  makeHs256Record, readHs256KeyB64url, stripLegacySigningSecrets,
} from './bridge-v2.mjs';
import {
  canonicalize as approvalCanonicalize, verifyEnvelope, ReplayGuard,
} from '../approval/src/signing.mjs';

let passed = 0;
const ok = (name) => { passed += 1; console.log('ok -', name); };

// canonicalize 与 approval 一致（含嵌套/数组/中文/转义）
for (const v of [
  { b: 1, a: [3, { z: '中文"x"', y: null }], c: true },
  { requestId: 'r1', sessionId: 's1', kind: 'modify', params: { n: 1.5, list: [] } },
  'str', 42, null, [1, 'a'],
]) {
  assert.equal(canonicalize(v), approvalCanonicalize(v));
}
assert.throws(() => canonicalize({ a: undefined }), TypeError);
ok('canonicalize 与 approval 一致');

const pairingToken = 'pairing-qr-token-for-test-0123456789';
const deviceFingerprint = 'abcdef0123456789fedcba9876543210';
const payload = { requestId: 'req-1', sessionId: 'sess-9', kind: 'approve' };

// HS256 兜底：密钥 = SHA-256(配对二维码 token)，kid = 指纹前 16 位，approval 可验
// （host 创建配对时已知 token；guestToken 不参与派生）
{
  const { envelope } = await signDecisionEnvelope(payload, {
    pairingToken, deviceFingerprint, forceAlg: 'HS256',
  });
  assert.equal(envelope.alg, 'HS256');
  assert.equal(envelope.kid, deviceFingerprint.slice(0, 16));
  assert.equal(envelope.v, 1);
  assert.ok(envelope.exp > envelope.iat && envelope.nonce);
  assert.deepEqual(envelope.payload, payload);
  const key = createHash('sha256').update(pairingToken, 'utf8').digest();
  assert.deepEqual(Buffer.from(await deriveHs256KeyBytes(pairingToken)), key);
  const verified = verifyEnvelope(envelope, {
    keys: { [envelope.kid]: key }, replayGuard: new ReplayGuard(),
  });
  assert.deepEqual(verified, payload);
  // 预派生密钥字节（localStorage 存的派生材料）签出来一致可验
  const again = await signDecisionEnvelope(payload, {
    hs256KeyBytes: await deriveHs256KeyBytes(pairingToken), deviceFingerprint,
  });
  assert.equal(again.envelope.alg, 'HS256');
  verifyEnvelope(again.envelope, { keys: { [again.envelope.kid]: key } });
  // 篡改 payload 必被拒
  const tampered = { ...envelope, payload: { ...payload, kind: 'deny' } };
  assert.throws(
    () => verifyEnvelope(tampered, { keys: { [envelope.kid]: key } }),
    (e) => e.code === 'bad_signature',
  );
  ok('HS256（SHA-256(配对 token)）与 approval verifyEnvelope 互验（篡改被拒）');
}

// Ed25519 优先（v2.1）：私钥不可导出、无 PKCS8 明文，公钥 SPKI 经
// redeem devicePublicKey 注册（标准 base64）；host 取注册公钥验签。
// IndexedDB 存取与旧明文迁移在 test-signing-storage.mjs。
{
  try {
    const identity = await generateEd25519Identity();
    assert.equal(identity.privateKey.extractable, false);
    assert.equal(identity.privatePkcs8, null, '不得再产出明文私钥字节');
    await assert.rejects(
      () => crypto.subtle.exportKey('pkcs8', identity.privateKey),
      '不可导出私钥必须拒绝 exportKey');
    const { envelope } = await signDecisionEnvelope(
      { ...payload, kind: 'answer', text: '好的，继续' },
      { ed25519PrivateKey: identity.privateKey, pairingToken, deviceFingerprint },
    );
    assert.equal(envelope.alg, 'EdDSA'); // 两材料齐备时优先 Ed25519
    assert.equal(envelope.kid, deviceFingerprint.slice(0, 16));
    // host 侧：devicePublicKey 是标准 base64 的 SPKI DER
    const pub = createPublicKey({
      key: Buffer.from(b64Encode(identity.publicSpki), 'base64'), format: 'der', type: 'spki',
    });
    const verified = verifyEnvelope(envelope, { keys: { [envelope.kid]: pub } });
    assert.equal(verified.text, '好的，继续');
    ok('Ed25519 不可导出私钥生成/签名与 approval verifyEnvelope 互验');
  } catch (err) {
    if (err instanceof assert.AssertionError) throw err;
    console.log('skip - Ed25519 在此 Node 不可用:', err.message);
  }
}

// guest scope（v2.1）：规范化、旧 token 降级最小权限、决定 scope 表
{
  assert.deepEqual(normalizeGuestScopes(['inject', 'view', 'view']), ['view', 'inject']);
  assert.deepEqual(normalizeGuestScopes('approve view'), ['view', 'approve']);
  assert.deepEqual(normalizeGuestScopes([]), []);
  assert.equal(normalizeGuestScopes(['root']), null);
  assert.equal(normalizeGuestScopes(42), null);
  assert.deepEqual(normalizeGuestScopes(undefined), ['view'], '旧 token 降级最小权限');
  assert.deepEqual(normalizeGuestScopes(null), ['view']);
  assert.equal(hasGuestScope(null, 'inject'), true, '本地直连不限');
  assert.equal(hasGuestScope(['view'], 'inject'), false);
  assert.equal(hasGuestScope([], 'view'), false);
  assert.deepEqual(requiredScopesForDecision('approve'), ['approve']);
  assert.deepEqual(requiredScopesForDecision('answer', { text: '好' }), ['approve', 'inject']);
  assert.deepEqual(requiredScopesForDecision('modify', { params: { text: 'x' } }),
    ['approve', 'inject']);
  assert.deepEqual(requiredScopesForDecision('modify', { params: { n: 1 } }), ['approve']);
  ok('guest scope 规范化 / 旧 token 降级 / 决定 scope 表');
}

// HS256 降级记录：标注、旧扁平字段兼容、明文私钥清除
{
  const record = makeHs256Record('abc123', 1234);
  assert.equal(record.downgrade, true);
  assert.equal(record.alg, 'HS256');
  assert.match(record.warning, /冒充审批/);
  assert.equal(readHs256KeyB64url({ hs256: record }), 'abc123');
  assert.equal(readHs256KeyB64url({ hs256KeyB64url: 'old' }), 'old');
  assert.equal(readHs256KeyB64url({}), '');
  const cleaned = stripLegacySigningSecrets({
    edPrivatePkcs8: 'SECRET', edPublicSpki: 'pub', hs256KeyB64url: 'old', keep: 1,
  });
  assert.equal(cleaned.edPrivatePkcs8, undefined);
  assert.equal(cleaned.edPublicSpki, undefined);
  assert.equal(cleaned.hs256KeyB64url, undefined);
  assert.equal(cleaned.hs256.keyB64url, 'old');
  assert.equal(cleaned.hs256.downgrade, true);
  assert.equal(cleaned.keep, 1);
  ok('HS256 降级标注记录 / 旧字段兼容 / 明文清除');
}

// Ed25519 材料损坏时落 HS256；无材料直接报错；无指纹 kid 退化派生
{
  const { envelope } = await signDecisionEnvelope(payload, {
    ed25519PrivatePkcs8: new Uint8Array([1, 2, 3]), pairingToken, deviceFingerprint,
  });
  assert.equal(envelope.alg, 'HS256');
  await assert.rejects(() => signDecisionEnvelope(payload, { deviceFingerprint }), TypeError);
  const kid = await deriveKid({ secret: pairingToken });
  assert.equal(kid.length, 16);
  ok('Ed25519 不可用落 HS256 + 无材料报错 + kid 退化派生');
}

// frame-chunk 重组：乱序、重复片、整帧 base64 切串
{
  const jpeg = Buffer.from(Array.from({ length: 5000 }, (_, i) => (i * 37) % 256));
  const b64 = jpeg.toString('base64');
  const count = 4;
  const size = Math.ceil(b64.length / count);
  const parts = Array.from({ length: count }, (_, i) => b64.slice(i * size, (i + 1) * size));
  const r = new FrameChunkReassembler({ timeoutMs: 1000 });
  const meta = { id: 'f1', sessionId: 'sess-9', seq: 7, count };
  assert.equal(r.add({ ...meta, index: 2, data: parts[2] }, 0), null);
  assert.equal(r.add({ ...meta, index: 0, data: parts[0] }, 10), null);
  assert.equal(r.add({ ...meta, index: 0, data: parts[0] }, 20), null); // 重复
  assert.equal(r.add({ ...meta, index: 3, data: parts[3] }, 30), null);
  const done = r.add({ ...meta, index: 1, data: parts[1] }, 40);
  assert.deepEqual(Buffer.from(done.bytes), jpeg);
  assert.equal(done.seq, 7);
  assert.equal(done.sessionId, 'sess-9');
  assert.equal(done.id, 'f1');
  ok('frame-chunk 乱序重组（base64 切串）');
}

// frame-chunk：逐片原始字节 base64（带 padding）+ 超时丢弃 + 坏片
{
  const jpeg = Buffer.from('fake-jpeg-bytes-0123456789');
  const slices = [jpeg.subarray(0, 10), jpeg.subarray(10, 20), jpeg.subarray(20)];
  const r = new FrameChunkReassembler({ timeoutMs: 1000 });
  const meta = { sessionId: 's', seq: 1, count: 3 };
  r.add({ ...meta, index: 0, data: slices[0].toString('base64') }, 0);
  r.add({ ...meta, index: 1, data: slices[1].toString('base64') }, 10);
  const done = r.add({ ...meta, index: 2, data: slices[2].toString('base64') }, 20);
  assert.deepEqual(Buffer.from(done.bytes), jpeg);

  const r2 = new FrameChunkReassembler({ timeoutMs: 1000 });
  r2.add({ sessionId: 's', seq: 2, count: 2, index: 0, data: 'AAAA' }, 0);
  assert.equal(r2.add({ sessionId: 's', seq: 2, count: 2, index: 1, data: 'AAAA' }, 2000), null);
  assert.equal(r2.size, 1); // 过期帧已丢，只剩刚到的半帧
  assert.equal(r2.add({ seq: 'x', index: 0, count: 1, data: 'AAAA' }), null);
  assert.equal(r2.add({ seq: 3, index: 5, count: 2, data: 'AAAA' }), null);
  ok('frame-chunk 逐片 base64 / 超时丢弃 / 坏片拒绝');
}

// 二进制帧 XI 头解析 + 裸 JPEG 返回 null
{
  const header = { v: 2, type: 'frame', kind: 'jpeg', id: 'f9', sessionId: 'sess-9', seq: 42, ts: 1 };
  const headerBytes = Buffer.from(JSON.stringify(header), 'utf8');
  const jpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
  const frame = Buffer.concat([
    Buffer.from([0x58, 0x49, 2, headerBytes.length >> 8, headerBytes.length & 0xff]),
    headerBytes, jpeg,
  ]);
  const parsed = parseBinaryFrame(frame.buffer.slice(frame.byteOffset, frame.byteOffset + frame.length));
  assert.deepEqual(parsed.header, header);
  assert.deepEqual(Buffer.from(parsed.jpeg), jpeg);
  assert.equal(parseBinaryFrame(jpeg), null);
  assert.equal(parseBinaryFrame(new Uint8Array([0x58, 0x49, 2, 0xff, 0xff, 1])), null);
  ok('二进制帧 XI 头解析');
}

// ack 形状精确
{
  assert.deepEqual(
    buildFrameAck({ id: 'f9', sessionId: 'sess-9', seq: 42 }, 123),
    { v: 2, type: 'ack', kind: 'frame', id: 'f9', sessionId: 'sess-9', seq: 42, ts: 123 },
  );
  assert.deepEqual(buildFrameAck({ seq: 1 }, 5), { v: 2, type: 'ack', kind: 'frame', seq: 1, ts: 5 });
  ok('统一 ack 形状');
}

// Mixed Content 防护 + 同源默认
{
  assert.equal(mixedContentGuard('https:', 'ws://192.168.1.8:8765/ws').ok, false);
  assert.equal(mixedContentGuard('https:', 'http://192.168.1.8:8765/').ok, false);
  assert.equal(mixedContentGuard('https:', 'http://192.168.2.7:48720', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'ws://192.168.2.7:48720/v1/rooms/r/ws', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'http://10.0.0.5:48720', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'http://172.16.8.1:48720', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'http://100.64.0.9:48720', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'http://169.254.1.2:48720', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'http://macbook.local:48720', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'ws://[fd00::1]:48720/ws', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'ws://[fe80::1]:48720/ws', { allowCleartextLan: true }).ok, true);
  assert.equal(mixedContentGuard('https:', 'http://evil.example:48720', { allowCleartextLan: true }).ok, false);
  assert.equal(mixedContentGuard('https:', 'ws://evil.example/ws', { allowCleartextLan: true }).ok, false);
  assert.equal(mixedContentGuard('https:', 'http://172.32.0.1:48720', { allowCleartextLan: true }).ok, false);
  assert.equal(mixedContentGuard('https:', 'http://100.128.0.1:48720', { allowCleartextLan: true }).ok, false);
  assert.equal(mixedContentGuard('https:', 'wss://signal.example/ws').ok, true);
  assert.equal(mixedContentGuard('https:', 'ws://localhost:8765/ws').ok, true);
  assert.equal(mixedContentGuard('http:', 'ws://192.168.1.8:8765/ws').ok, true);
  assert.equal(mixedContentGuard('https:', 'not a url').ok, false);
  assert.equal(sameOriginWsUrl({ protocol: 'https:', host: 'x.example' }), 'wss://x.example/ws');
  assert.equal(sameOriginWsUrl({ protocol: 'http:', host: '192.168.1.8:8765' }), 'ws://192.168.1.8:8765/ws');
  ok('Mixed Content 防护 + 同源 /ws');
}

// 纯 JS SHA-256 / HMAC 标准向量（FIPS 180-4 / RFC 4231）
{
  const hex = (b) => Buffer.from(b).toString('hex');
  assert.equal(hex(sha256Pure('')),
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
  assert.equal(hex(sha256Pure('abc')),
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
  assert.equal(hex(sha256Pure('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq')),
    '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1');
  // 多块 + 中文与 Node crypto 对照
  const long = '中文长文本'.repeat(200);
  assert.equal(hex(sha256Pure(long)), createHash('sha256').update(long, 'utf8').digest('hex'));
  // RFC 4231 case 1 / 2 / 6（长密钥先哈希）
  assert.equal(hex(hmacSha256Pure(new Uint8Array(20).fill(0x0b), 'Hi There')),
    'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7');
  assert.equal(hex(hmacSha256Pure(new TextEncoder().encode('Jefe'), 'what do ya want for nothing?')),
    '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843');
  assert.equal(hex(hmacSha256Pure(new Uint8Array(131).fill(0xaa),
    'Test Using Larger Than Block-Size Key - Hash Key First')),
    '60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54');
  ok('纯 JS SHA-256/HMAC 标准向量');
}

// 非安全上下文模拟（subtle:null，局域网 HTTP 真机形态）：
// 探测 ok 且走 pure-js；HS256 派生/签名与 approval verifyEnvelope 互验；
// Ed 材料在场也自动落 HS256；kid 退化派生不依赖 WebCrypto
{
  const probe = await probeSigningCapability({ subtle: null });
  assert.deepEqual(probe, { ed25519: false, hs256: 'pure-js', ok: true });
  const key = createHash('sha256').update(pairingToken, 'utf8').digest();
  assert.deepEqual(Buffer.from(await deriveHs256KeyBytes(pairingToken, { subtle: null })), key);
  const { envelope } = await signDecisionEnvelope(payload, {
    pairingToken, deviceFingerprint, subtle: null,
    ed25519PrivatePkcs8: new Uint8Array([1, 2, 3]), // 非安全上下文用不了，必须落 HS256
  });
  assert.equal(envelope.alg, 'HS256');
  assert.deepEqual(verifyEnvelope(envelope, {
    keys: { [envelope.kid]: key }, replayGuard: new ReplayGuard(),
  }), payload);
  const tampered = { ...envelope, payload: { ...payload, kind: 'deny' } };
  assert.throws(() => verifyEnvelope(tampered, { keys: { [envelope.kid]: key } }),
    (e) => e.code === 'bad_signature');
  assert.equal((await deriveKid({ secret: pairingToken }, { subtle: null })).length, 16);
  assert.equal(randomBytes(16).length, 16);
  // 安全上下文探测：HS256 走 webcrypto 且与纯 JS 交叉一致
  const probeSecure = await probeSigningCapability();
  assert.equal(probeSecure.ok, true);
  assert.equal(probeSecure.hs256, 'webcrypto');
  ok('非安全上下文（subtle:null）探测 + 纯 JS HS256 与 approval 互验');
}

assert.equal(b64urlEncode(new Uint8Array([251, 255])), '-_8');
console.log(`\n全部通过：${passed} 组`);
