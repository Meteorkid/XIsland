import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import {
  ApprovalRegistry, ReplayGuard, SnapshotGenerator, applyDecision, buildExampleSnapshot,
  canonicalize, createApprovalRequest, createMutePolicy, createWeChatPusher, digestOf,
  evaluateMute, expireIfNeeded, formatApprovalPush, normalizePhase, parseWeChatReply,
  redactParams, signEnvelope, toCompanionCommand, toCompanionCommandV2, verifyEnvelope,
} from '../src/index.mjs';

const NOW = new Date('2026-12-18T01:00:00Z');
const makeRequest = (over = {}) => createApprovalRequest({
  id: 'req-001', sessionId: 'sess-1', agent: 'Claude Code', title: '删除旧构建产物',
  project: 'XIsland', action: 'rm -rf build/', risk: 'high',
  params: { limit: 10, dryRun: false, apiToken: 'should-not-leak' },
  editableParams: { limit: { type: 'number', min: 1, max: 100 }, dryRun: { type: 'boolean' } },
  createdAt: NOW, expiresAt: new Date(NOW.getTime() + 600_000), ...over,
});

test('phase: unknown degrades to idle, known passes through', () => {
  assert.equal(normalizePhase('waitingApproval'), 'waitingApproval');
  assert.equal(normalizePhase('compacting'), 'idle');
  assert.equal(normalizePhase(undefined), 'idle');
});

test('request: defaults, code shape, secret editable key rejected', () => {
  const r = makeRequest();
  assert.equal(r.status, 'pending');
  assert.match(r.code, /^[A-HJ-KM-NP-Z2-9]{6}$/);
  assert.throws(() => makeRequest({ editableParams: { apiToken: { type: 'string' } } }), /secret/);
  assert.throws(() => makeRequest({ category: 'spam' }), /category/);
  assert.throws(() => makeRequest({ expiresAt: NOW }), /expiresAt/);
});

test('redactParams hides secret-looking values at any depth', () => {
  assert.deepEqual(redactParams({ a: 1, nested: { password: 'x' } }), { a: 1, nested: { password: '•••' } });
});

test('decision: approve is one-shot and session-bound', () => {
  const r = makeRequest();
  const decided = applyDecision(r, { kind: 'approve', sessionId: 'sess-1', actor: 'owner', channel: 'wechat' }, NOW);
  assert.equal(decided.status, 'approved');
  assert.equal(r.status, 'pending'); // original untouched
  assert.throws(() => applyDecision(decided, { kind: 'deny', sessionId: 'sess-1' }, NOW), /one-shot/);
  assert.throws(() => applyDecision(r, { kind: 'approve', sessionId: 'other' }, NOW), /sessionId/);
});

test('decision: modify validates allowlist, type, range; merges effective params', () => {
  const r = makeRequest();
  const decided = applyDecision(r, { kind: 'modify', sessionId: 'sess-1', params: { limit: 5, dryRun: true } }, NOW);
  assert.equal(decided.status, 'modified');
  assert.equal(decided.decision.effectiveParams.limit, 5);
  assert.throws(() => applyDecision(r, { kind: 'modify', sessionId: 'sess-1', params: { path: '/etc' } }, NOW), /not an editable/);
  assert.throws(() => applyDecision(r, { kind: 'modify', sessionId: 'sess-1', params: { limit: 999 } }, NOW), /max/);
  assert.throws(() => applyDecision(r, { kind: 'modify', sessionId: 'sess-1', params: { limit: '5' } }, NOW), /number/);
});

test('decision: expired request cannot be decided; expireIfNeeded flips status', () => {
  const r = makeRequest();
  const later = new Date(NOW.getTime() + 601_000);
  assert.throws(() => applyDecision(r, { kind: 'approve', sessionId: 'sess-1' }, later), /expired/);
  assert.equal(expireIfNeeded(r, later).status, 'expired');
  assert.equal(expireIfNeeded(r, NOW).status, 'pending');
});

test('command mapping: v1 shapes and modify-over-answer, v2 native modify', () => {
  const r = makeRequest();
  assert.deepEqual(toCompanionCommand(r, { kind: 'approve' }), { kind: 'approve', sessionId: 'sess-1' });
  const v1 = toCompanionCommand(r, { kind: 'modify', params: { limit: 5 } });
  assert.equal(v1.kind, 'answer');
  assert.deepEqual(JSON.parse(v1.text), { v: 1, modify: { limit: 5 }, requestId: 'req-001' });
  assert.deepEqual(toCompanionCommandV2(r, { kind: 'modify', params: { limit: 5 } }),
    { kind: 'modify', sessionId: 'sess-1', requestId: 'req-001', params: { limit: 5 } });
});

test('registry: decide by code, unknown code and duplicates rejected', () => {
  const reg = new ApprovalRegistry();
  const r = reg.add(makeRequest());
  assert.throws(() => reg.add(makeRequest()), /duplicate/);
  const decided = reg.decideByCode(r.code.toLowerCase(), { kind: 'deny', reason: '先别删' }, NOW);
  assert.equal(decided.status, 'denied');
  assert.equal(reg.pending(NOW).length, 0);
  assert.throws(() => reg.decideByCode('ZZZZZZ', { kind: 'approve' }, NOW), /unknown approval code/);
});

test('canonicalize: key order independent, rejects non-finite', () => {
  assert.equal(canonicalize({ b: 1, a: [2, { d: 4, c: 3 }] }), canonicalize({ a: [2, { c: 3, d: 4 }], b: 1 }));
  assert.throws(() => canonicalize({ x: NaN }), /non-finite/);
});

test('signing HS256: roundtrip, tamper, wrong key, expiry, unknown kid', () => {
  const key = 'paired-device-secret-for-test-only';
  const env = signEnvelope({ kind: 'approve', sessionId: 'sess-1' }, { kid: 'dev-1', key, now: NOW });
  assert.deepEqual(verifyEnvelope(env, { keys: { 'dev-1': key }, now: NOW }), { kind: 'approve', sessionId: 'sess-1' });
  const tampered = { ...env, payload: { kind: 'approve', sessionId: 'sess-2' } };
  assert.throws(() => verifyEnvelope(tampered, { keys: { 'dev-1': key }, now: NOW }), (e) => e.code === 'bad_signature');
  assert.throws(() => verifyEnvelope(env, { keys: { 'dev-1': 'wrong' }, now: NOW }), (e) => e.code === 'bad_signature');
  assert.throws(() => verifyEnvelope(env, { keys: {}, now: NOW }), (e) => e.code === 'unknown_kid');
  assert.throws(() => verifyEnvelope(env, { keys: { 'dev-1': key }, now: new Date(NOW.getTime() + 400_000) }), (e) => e.code === 'expired');
});

test('signing EdDSA: private signs, public verifies, forged payload fails', () => {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const env = signEnvelope({ kind: 'deny', sessionId: 's' }, { alg: 'EdDSA', kid: 'phone-1', key: privateKey, now: NOW });
  assert.equal(verifyEnvelope(env, { keys: { 'phone-1': publicKey }, now: NOW }).kind, 'deny');
  // Extending exp breaks the signature AND exceeds the lifetime bound;
  // either way it is rejected (lifetime is checked first).
  assert.throws(() => verifyEnvelope({ ...env, exp: env.exp + 9999 }, { keys: { 'phone-1': publicKey }, now: NOW }),
    (e) => e.code === 'lifetime_too_long');
});

test('replay guard: second use of same envelope is rejected', () => {
  const key = 'k';
  const guard = new ReplayGuard();
  const env = signEnvelope({ kind: 'approve' }, { kid: 'd', key, now: NOW });
  verifyEnvelope(env, { keys: { d: key }, now: NOW, replayGuard: guard });
  assert.throws(() => verifyEnvelope(env, { keys: { d: key }, now: NOW, replayGuard: guard }), (e) => e.code === 'replay');
});

test('mute: category, quiet hours wrap, rate limit, critical bypass', () => {
  const policy = createMutePolicy({
    mutedCategories: ['info'],
    quietHours: { start: '23:00', end: '08:00', tzOffsetMinutes: 480 },
    minIntervalMsByCategory: { alert: 60_000 },
  });
  const daytime = new Date('2026-12-18T04:00:00Z'); // 12:00 +08
  const night = new Date('2026-12-18T16:30:00Z');   // 00:30 +08
  assert.deepEqual(evaluateMute(policy, { category: 'info', risk: 'low' }, { now: daytime }), { deliver: false, reason: 'category_muted' });
  assert.equal(evaluateMute(policy, { category: 'approval', risk: 'high' }, { now: night }).reason, 'quiet_hours');
  assert.equal(evaluateMute(policy, { category: 'approval', risk: 'critical' }, { now: night }).reason, 'critical_bypass');
  assert.equal(evaluateMute(policy, { category: 'alert', risk: 'low' },
    { now: daytime, lastSentAtByCategory: { alert: new Date(daytime.getTime() - 1000) } }).reason, 'rate_limited');
  assert.equal(evaluateMute(policy, { category: 'approval', risk: 'medium' }, { now: daytime }).deliver, true);
});

test('snapshot: ordering, pending count, monotonic sequence, safe default', () => {
  const { snapshot, digest } = buildExampleSnapshot(NOW);
  assert.equal(snapshot.protocolVersion, 1);
  assert.equal(snapshot.pendingCount, 2);
  assert.deepEqual(snapshot.sessions.map((s) => s.phase),
    ['waitingApproval', 'waitingQuestion', 'running', 'idle']);
  assert.equal(digest.focus.id, 'sess-appr-1');
  assert.equal(digest.totalCount, 4);
  const gen = new SnapshotGenerator();
  assert.equal(gen.next([], NOW).allowsDecisions, false);
  assert.equal(gen.next([], NOW).sequence, 2);
});

test('digest: stays within 512-byte budget with long CJK title', () => {
  const gen = new SnapshotGenerator({ allowsDecisions: true });
  const snap = gen.next([{ id: 's1', agent: 'Claude Code', title: '很长的中文标题'.repeat(60), project: '项目'.repeat(40), phase: 'waitingApproval', updatedAt: NOW }], NOW);
  const digest = digestOf(snap);
  assert.ok(Buffer.byteLength(JSON.stringify(digest), 'utf8') <= 512);
  assert.equal(digest.focus.phase, 'waitingApproval');
});

test('snapshot from requests: pending only, question category maps phase', () => {
  const gen = new SnapshotGenerator({ allowsDecisions: true });
  const snap = gen.fromRequests([makeRequest(), makeRequest({ id: 'req-002', sessionId: 'sess-2', category: 'question' })], [], NOW);
  assert.equal(snap.pendingCount, 2);
  assert.deepEqual(snap.sessions.map((s) => s.phase), ['waitingApproval', 'waitingQuestion']);
});

test('wechat format: code + reply hints present, secret param redacted', () => {
  const r = makeRequest();
  const text = formatApprovalPush(r);
  assert.ok(text.includes(`批准 ${r.code}`));
  assert.ok(text.includes('可改参数：limit、dryRun'));
  assert.ok(!text.includes('should-not-leak'));
});

test('wechat reply parsing: approve/deny/modify/answer and junk', () => {
  assert.deepEqual(parseWeChatReply('批准 k7qx2m'), { kind: 'approve', code: 'K7QX2M' });
  assert.deepEqual(parseWeChatReply('拒绝 K7QX2M 先别删'), { kind: 'deny', code: 'K7QX2M', reason: '先别删' });
  assert.deepEqual(parseWeChatReply('改 K7QX2M limit=5 dryRun=true name="a b"'.replace(' name="a b"', '')),
    { kind: 'modify', code: 'K7QX2M', params: { limit: 5, dryRun: true } });
  assert.deepEqual(parseWeChatReply('回答 K7QX2M 用方案 B'), { kind: 'answer', code: 'K7QX2M', text: '用方案 B' });
  assert.equal(parseWeChatReply('随便聊聊'), null);
  assert.equal(parseWeChatReply('批准'), null);
});

test('pusher dry-run: builds bridge argv, never calls runner', async () => {
  let called = false;
  const pusher = createWeChatPusher({ to: 'owner-id', ilinkPath: '/opt/bridge/ilink.py', runner: async () => { called = true; } });
  const res = await pusher.push(makeRequest(), NOW);
  assert.equal(called, false);
  assert.equal(res.reason, 'dry_run');
  assert.deepEqual(res.argv.slice(0, 4), ['python3', '/opt/bridge/ilink.py', 'proactive', 'owner-id']);
  assert.equal(res.argv.at(-2), '--key');
  assert.equal(res.argv.at(-1), 'approval-req-001');
});

test('pusher live: delivers once, dedupes key, mute suppresses, bridge error surfaces', async () => {
  const calls = [];
  const pusher = createWeChatPusher({
    to: 'owner-id', ilinkPath: '/opt/bridge/ilink.py', dryRun: false,
    runner: async (argv) => { calls.push(argv); return { code: 0, stdout: 'PROACTIVE_OK' }; },
  });
  assert.equal((await pusher.push(makeRequest(), NOW)).delivered, true);
  assert.equal((await pusher.push(makeRequest(), NOW)).reason, 'duplicate_key');
  assert.equal(calls.length, 1);

  const muted = createWeChatPusher({
    to: 'o', ilinkPath: '/x/ilink.py', dryRun: false,
    mutePolicy: createMutePolicy({ mutedCategories: ['approval'] }),
    runner: async () => ({ code: 0 }),
  });
  assert.equal((await muted.push(makeRequest(), NOW)).reason, 'category_muted');
  assert.equal((await muted.push(makeRequest({ id: 'req-crit', risk: 'critical' }), NOW)).delivered, true);

  const failing = createWeChatPusher({
    to: 'o', ilinkPath: '/x/ilink.py', dryRun: false, runner: async () => ({ code: 1, stdout: 'ERR' }),
  });
  assert.equal((await failing.push(makeRequest(), NOW)).reason, 'bridge_error');
});

test('end-to-end: request -> push text -> chat reply -> signed envelope -> applied decision', async () => {
  const reg = new ApprovalRegistry();
  const request = reg.add(makeRequest());
  const pusher = createWeChatPusher({ to: 'owner-id', ilinkPath: '/opt/bridge/ilink.py' });
  const planned = await pusher.push(request, NOW);
  assert.ok(planned.argv[4].includes(request.code));

  const reply = parseWeChatReply(`改 ${request.code} limit=5 dryRun=true`);
  const key = 'paired-secret-for-test';
  const guard = new ReplayGuard();
  const env = signEnvelope(
    { kind: reply.kind, code: reply.code, params: reply.params, actor: 'owner', channel: 'wechat' },
    { kid: 'bridge-1', key, now: NOW });
  const verified = verifyEnvelope(env, { keys: { 'bridge-1': key }, now: NOW, replayGuard: guard });
  const decided = reg.decideByCode(verified.code, verified, NOW);
  assert.equal(decided.status, 'modified');
  assert.equal(decided.decision.effectiveParams.limit, 5);
  assert.equal(toCompanionCommandV2(decided, decided.decision).kind, 'modify');
});
