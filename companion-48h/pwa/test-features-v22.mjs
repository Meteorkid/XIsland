/* 协议 v2.2 纯逻辑自测：node test-features-v22.mjs
   口述草稿（不自动发送/不支持诚实降级）、附件分片（大小/类型限流）、
   任务关注分类推送（静音/24h 过期）、设备列表脱敏模型。 */
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import {
  speechRecognitionCtor, DictationDraft, appendDictationDraft,
  dictationErrorHint, DICTATION_UNSUPPORTED_HINT,
  validateAttachmentMeta, buildAttachmentMessages, sha256Hex,
  ATTACHMENT_MAX_BYTES, ATTACHMENT_CHUNK_RAW_BYTES,
  makeFollow, pruneFollows, upsertFollow, evaluateFollowPush,
  normalizeFollowCategories, FOLLOW_TTL_MS,
  normalizeDeviceList,
} from './features-v22.mjs';

let passed = 0;
const ok = (name) => { passed += 1; console.log('ok -', name); };

/* 口述：支持探测与诚实降级 */
assert.equal(speechRecognitionCtor({}), null);
assert.equal(speechRecognitionCtor({ webkitSpeechRecognition: class {} }) !== null, true);
assert.match(DICTATION_UNSUPPORTED_HINT, /不支持语音口述/);
assert.match(dictationErrorHint('not-allowed'), /麦克风权限/);
assert.match(dictationErrorHint('network'), /联网/);
{
  const states = [];
  const d = new DictationDraft({
    createRecognition: () => null,
    onState: (s, hint) => states.push([s, hint]),
  });
  assert.equal(d.supported, false);
  assert.equal(d.start(), false);
  assert.equal(states[0][0], 'unsupported');
  ok('口述不支持时诚实降级（不假装能听）');
}

/* 口述：定稿进草稿、临时结果只展示、全程无发送 */
{
  const drafts = [];
  const interims = [];
  let rec;
  const d = new DictationDraft({
    createRecognition: () => {
      rec = { start() {}, stop() { this.onend && this.onend(); } };
      return rec;
    },
    onDraft: (t) => drafts.push(t),
    onInterim: (t) => interims.push(t),
  });
  assert.equal(d.start(), true);
  assert.equal(rec.lang, 'zh-CN');
  assert.equal(rec.interimResults, true);
  rec.onresult({
    resultIndex: 0,
    results: [
      Object.assign([{ transcript: '先停一下' }], { isFinal: false }),
    ],
  });
  assert.deepEqual(drafts, [], '临时结果不得进草稿');
  assert.deepEqual(interims, ['先停一下']);
  rec.onresult({
    resultIndex: 0,
    results: [
      Object.assign([{ transcript: '先停一下，我马上回来。' }], { isFinal: true }),
    ],
  });
  assert.deepEqual(drafts, ['先停一下，我马上回来。']);
  d.stop();
  assert.equal(d.listening, false);
  ok('口述定稿只进草稿（审后发送，无自动发送路径）');
}
{
  const states = [], drafts = [];
  const d = new DictationDraft({
    createRecognition: () => ({ start() {} }),
    onState: (state, hint) => states.push([state, hint]),
    onDraft: text => drafts.push(text),
  });
  d.start();
  const denied = d.recognition;
  denied.onerror({ error: 'not-allowed' });
  denied.onend();
  assert.match(states.at(-1)[1], /麦克风权限/);
  assert.equal(d.listening, false);
  d.start();
  denied.onresult({ results: [Object.assign([{ transcript: '旧内容' }], { isFinal: true })] });
  denied.onend();
  assert.equal(d.listening, true);
  assert.deepEqual(drafts, []);
  d.recognition.onend();
  assert.equal(states.at(-1)[0], 'idle');
  ok('拒绝麦克风时保留说明，重试不受旧回调干扰');
}
assert.equal(appendDictationDraft('', '你好'), '你好');
assert.equal(appendDictationDraft('你好', '世界'), '你好世界');
assert.equal(appendDictationDraft('hello', 'world'), 'hello world');
assert.equal(appendDictationDraft('好的。', '继续'), '好的。继续');
ok('口述草稿拼接（中英空格/标点）');

/* 附件：校验与分片 */
assert.equal(validateAttachmentMeta({ mime: 'image/png', totalBytes: 100 }).ok, true);
assert.equal(validateAttachmentMeta({ mime: 'application/pdf', totalBytes: 100 }).code,
  'unsupported_mime');
assert.equal(validateAttachmentMeta(
  { mime: 'image/png', totalBytes: ATTACHMENT_MAX_BYTES + 1 }).code, 'too_large');
assert.equal(validateAttachmentMeta({ mime: 'image/png', totalBytes: 0 }).code, 'empty');
{
  const bytes = new Uint8Array(ATTACHMENT_CHUNK_RAW_BYTES * 2 + 17);
  for (let i = 0; i < bytes.length; i += 1) bytes[i] = i % 251;
  const { begin, chunks, complete } = buildAttachmentMessages({
    attachmentId: 'att-1', name: '截图.png', mime: 'image/png', bytes,
    delivery: 'path', caption: '看这里', sessionId: 'sess-1',
  });
  assert.equal(begin.count, 3);
  assert.equal(begin.totalBytes, bytes.length);
  assert.equal(begin.sha256, createHash('sha256').update(bytes).digest('hex'));
  assert.equal(begin.sha256, sha256Hex(bytes));
  assert.equal(chunks.length, 3);
  const joined = Buffer.concat(chunks.map((c) => Buffer.from(c.data, 'base64')));
  assert.deepEqual(new Uint8Array(joined), bytes, '分片拼回必须逐字节一致');
  for (const c of chunks) assert.ok(c.data.length <= 48 * 1024, '单片 base64 ≤48KB');
  assert.equal(complete.attachmentId, 'att-1');
  assert.throws(() => buildAttachmentMessages({
    attachmentId: 'x', mime: 'image/png',
    bytes: new Uint8Array(ATTACHMENT_MAX_BYTES + 1),
  }), TypeError);
  ok('附件分片：32KB/片、sha256、拼回逐字节一致、超限拒绝');
}

/* 关注：分类、静音、24h 过期 */
{
  const t0 = 1_700_000_000_000;
  assert.deepEqual(normalizeFollowCategories('approval,completion'),
    ['approval', 'completion']);
  assert.equal(normalizeFollowCategories(['nope']), null);
  const f = makeFollow({ windowID: 42, sessionId: 's1', title: '长任务' }, t0);
  assert.equal(f.expiresAt - f.createdAt, FOLLOW_TTL_MS);
  let follows = upsertFollow([], f, t0);
  const ev = { category: 'completion', windowID: 42 };
  assert.equal(evaluateFollowPush(follows, {}, ev, t0 + 1000).deliver, true);
  assert.equal(evaluateFollowPush(follows, { muted: true }, ev, t0 + 1000).reason, 'muted');
  assert.equal(evaluateFollowPush(follows,
    { mutedCategories: ['completion'] }, ev, t0 + 1000).reason, 'category_muted');
  assert.equal(evaluateFollowPush(follows, {},
    { category: 'supplement', windowID: 99 }, t0 + 1000).reason, 'not_followed');
  const onlyApproval = makeFollow(
    { sessionId: 's2', categories: ['approval'] }, t0);
  follows = upsertFollow(follows, onlyApproval, t0);
  assert.equal(evaluateFollowPush(follows, {},
    { category: 'completion', sessionId: 's2' }, t0 + 1000).reason,
    'category_not_followed');
  assert.equal(evaluateFollowPush(follows, {}, ev, t0 + FOLLOW_TTL_MS + 1).reason,
    'follow_expired');
  assert.equal(pruneFollows(follows, t0 + FOLLOW_TTL_MS + 1).length, 0);
  // 重复关注续期不重复
  const renewed = upsertFollow(follows, makeFollow({ windowID: 42 }, t0 + 5000), t0 + 5000);
  assert.equal(renewed.filter((x) => x.key === 'window:42').length, 1);
  ok('任务关注：三分类/全局与分类静音/24h 过期/续期去重');
}

/* 设备列表：脱敏与规范化 */
{
  const devices = normalizeDeviceList([
    {
      pairingId: 'p1', name: 'iPhone', fingerprint: 'abcdef0123456789ffff',
      guestScopes: ['view', 'inject', 'bogus'], status: 'redeemed',
      isCurrent: true, guestToken: 'must-not-survive', publicKey: 'must-not-survive',
    },
    { pairingId: 'p2', name: 'iPad', guestScopes: ['view'], status: 'revoked' },
    { name: '无 id 的坏条目' },
  ]);
  assert.equal(devices.length, 2);
  assert.equal(devices[0].fingerprintShort, 'abcdef0123456789');
  assert.deepEqual(devices[0].guestScopes, ['view', 'inject']);
  assert.equal('guestToken' in devices[0], false);
  assert.equal('publicKey' in devices[0], false);
  assert.equal(devices[1].status, 'revoked');
  ok('设备列表模型：只留名称/指纹短码/scope/状态，令牌与公钥不进模型');
}

console.log(`\n全部通过：${passed} 组`);
