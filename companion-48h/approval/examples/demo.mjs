// Runnable demo: snapshot + digest, a WeChat push plan (dry-run, sends
// nothing), a parsed chat reply, and a signed modify decision applied once.
//   node examples/demo.mjs
import {
  ApprovalRegistry, ReplayGuard, buildExampleSnapshot, createApprovalRequest,
  createMutePolicy, createWeChatPusher, evaluateMute, parseWeChatReply,
  signEnvelope, toCompanionCommandV2, verifyEnvelope,
} from '../src/index.mjs';

const now = new Date();
const { snapshot, digest } = buildExampleSnapshot(now);
console.log('== CompanionSnapshot ==');
console.log(JSON.stringify(snapshot, null, 2));
console.log('== CompanionDigest (bytes:', Buffer.byteLength(JSON.stringify(digest)), '/ 512) ==');
console.log(JSON.stringify(digest, null, 2));

const registry = new ApprovalRegistry();
const request = registry.add(createApprovalRequest({
  id: 'demo-req-1', sessionId: 'sess-appr-1', agent: 'Claude Code',
  title: '删除旧构建产物', project: 'XIsland', action: 'rm -rf build/', risk: 'high',
  params: { limit: 10, dryRun: false },
  editableParams: { limit: { type: 'number', min: 1, max: 100 }, dryRun: { type: 'boolean' } },
  createdAt: now,
}));

const policy = createMutePolicy({ mutedCategories: ['info'], quietHours: { start: '23:00', end: '08:00', tzOffsetMinutes: 480 } });
console.log('== mute verdict ==', evaluateMute(policy, request, { now }));

const pusher = createWeChatPusher({ to: '<owner-ilink-user-id>', ilinkPath: '<bridge>/ilink.py' }); // dry-run
const planned = await pusher.push(request, now);
console.log('== wechat push plan (dry-run, nothing sent) ==');
console.log('argv:', JSON.stringify(planned.argv.slice(0, 4)), '… --key', planned.key);
console.log(planned.argv[4]);

const reply = parseWeChatReply(`改 ${request.code} limit=5 dryRun=true`);
console.log('== parsed chat reply ==', reply);

const demoKey = 'demo-only-paired-secret-not-for-production';
const envelope = signEnvelope({ ...reply, actor: 'owner', channel: 'wechat' }, { kid: 'bridge-1', key: demoKey, now });
const verified = verifyEnvelope(envelope, { keys: { 'bridge-1': demoKey }, now, replayGuard: new ReplayGuard() });
const decided = registry.decideByCode(verified.code, verified, now);
console.log('== decided ==', decided.status, decided.decision);
console.log('== companion command v2 ==', toCompanionCommandV2(decided, decided.decision));
