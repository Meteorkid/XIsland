/* shell-bridge 自测：node test-shell-bridge.mjs
   覆盖原生壳桥的纯逻辑：平台识别、信封、语音插入、事件解析、能力降级、通知去重。 */
import assert from 'node:assert/strict';
import {
  detectPlatform, buildEnvelope, speechInsert, parseNativeEvent,
  normalizeShellInfo, notifyGate, shouldReconnectOnVisible, recordShellEvent,
  normalizeFoldState, reconnectBackoffMs, MAX_WS_RETRIES, formatShellDiagnostics,
  describeShell, installShell, SHELL_METHODS,
} from './shell-bridge.mjs';

// 平台识别：Android 注入 post、iOS 走 messageHandlers，其余一律 web
assert.equal(detectPlatform(null), 'web');
assert.equal(detectPlatform({}), 'web');
assert.equal(detectPlatform({ XIslandNative: { post() {} } }), 'android');
assert.equal(detectPlatform({ webkit: { messageHandlers: { xislandNative: { postMessage() {} } } } }), 'ios');
// 同名但不可调用的桩不能误判成原生壳
assert.equal(detectPlatform({ XIslandNative: {} }), 'web');
assert.equal(detectPlatform({ webkit: { messageHandlers: { xislandNative: {} } } }), 'web');

// 信封：固定 v1，方法名必填，args 非对象降级成空对象
const envelope = JSON.parse(buildEnvelope(SHELL_METHODS.SPEAK, null));
assert.equal(envelope.v, 1);
assert.equal(envelope.method, 'speak');
assert.deepEqual(envelope.args, {});
assert.equal(JSON.parse(buildEnvelope('notify', { title: '审批' })).args.title, '审批');
assert.throws(() => buildEnvelope(''), TypeError);
assert.throws(() => buildEnvelope(null), TypeError);

// 语音插入：光标处插入、补空格、末尾追加、空识别不改动
assert.deepEqual(speechInsert('', '先停一下', 0), { value: '先停一下', caret: 4, changed: true });
assert.deepEqual(speechInsert('你好', '帮我看下日志', 2), { value: '你好 帮我看下日志', caret: 9, changed: true });
assert.deepEqual(speechInsert('你好 ', '帮我看下日志', 3), { value: '你好 帮我看下日志', caret: 9, changed: true });
assert.deepEqual(speechInsert('abc', '继续', 3), { value: 'abc 继续', caret: 6, changed: true });
// 光标在中间且后面紧跟文字：两边都要留空格，避免粘连
assert.deepEqual(speechInsert('abcdef', 'X', 3), { value: 'abc X def', caret: 5, changed: true });
// 空白识别结果 / 非字符串：原样返回，光标不跳
assert.deepEqual(speechInsert('abc', '   ', 1), { value: 'abc', caret: 1, changed: false });
assert.deepEqual(speechInsert('abc', null, 1), { value: 'abc', caret: 1, changed: false });
// 非法光标回退末尾
assert.deepEqual(speechInsert('abc', 'd', 99), { value: 'abc d', caret: 5, changed: true });
assert.deepEqual(speechInsert(null, 'd', 0), { value: 'd', caret: 1, changed: true });
// 连续空格压缩成一个
assert.deepEqual(speechInsert('', '先  停一下\n', 0).value, '先 停一下');

// 事件解析：坏 JSON 不抛
assert.deepEqual(parseNativeEvent('{"ok":true}'), { ok: true });
assert.equal(parseNativeEvent('{oops'), null);
assert.equal(parseNativeEvent(''), null);
assert.deepEqual(parseNativeEvent({ a: 1 }), { a: 1 });

// 壳能力：版本与开关缺省时的降级
const bare = normalizeShellInfo(null);
assert.equal(bare.version, 0);
assert.equal(bare.supports.speak, false, '无版本老壳不开语音');
assert.equal(bare.supports.notify, true);
assert.equal(bare.supports.keepAlive, false);
assert.equal(bare.supports.scan, false, '老壳不宣称能扫码');
const current = normalizeShellInfo({ platform: 'ios', version: 1, supportsSpeak: true, supportsKeepAlive: false });
assert.equal(current.platform, 'ios');
assert.equal(current.supports.speak, true);
assert.equal(current.supports.keepAlive, false, 'iOS 壳没有前台服务保活');

// 通知去重：2s 窗口内同 key 只放一次，不同分类互不影响
let s0 = { now: 1000, last: {} };
let g1 = notifyGate(s0, 'approval', '待审批');
assert.equal(g1.fire, true);
let g2 = notifyGate({ ...g1.state, now: 1500 }, 'approval', '待审批');
assert.equal(g2.fire, false);
let g3 = notifyGate({ ...g1.state, now: 3200 }, 'approval', '待审批');
assert.equal(g3.fire, true);
let g4 = notifyGate({ ...g1.state, now: 1200 }, 'system', '待审批');
assert.equal(g4.fire, true, '分类不同不算重复');

// 描述文案：浏览器/壳两条路径都要能说人话
assert.match(describeShell(null), /浏览器模式/);
assert.match(describeShell({ available: true, info: normalizeShellInfo({ platform: 'android', version: 1 }) }), /android v1/);

// installShell：浏览器里不碰壳，Android/iOS 里能发信封并接回调
const fakeDoc = () => ({
  title: 'XIsland',
  documentElement: {
    attrs: {}, style: { props: {}, setProperty(k, v) { this.props[k] = v; } },
    setAttribute(k, v) { this.attrs[k] = v; },
    classList: { add() {} },
  },
});
const sent = [];
const androidWin = { XIslandNative: { post(raw) { sent.push(JSON.parse(raw)); } } };
const androidApi = installShell({ win: androidWin, doc: fakeDoc(), handlers: {} });
assert.equal(androidApi.platform, 'android');
assert.equal(sent[0].method, 'ready', '装上就先握手');
assert.equal(androidApi.vibrate(50), true);
assert.equal(sent.at(-1).method, 'vibrate');
assert.equal(sent.at(-1).args.ms, 50);
assert.equal(androidApi.scan(), true);
assert.equal(sent.at(-1).method, 'scan', '扫码走原生相机');
assert.equal(androidApi.openExternal('javascript:alert(1)'), false, '非 http(s) 不外开');
assert.equal(androidApi.openExternal('https://example.com'), true);
// 壳回调：ready 写入 capability，speechResult 转给 onSpeech，back 转给 onBack
const got = [];
const iosWindow = { webkit: { messageHandlers: { xislandNative: { postMessage() {} } } } };
const doc2 = fakeDoc();
installShell({
  win: iosWindow,
  doc: doc2,
  handlers: {
    onSpeech: (t) => got.push('speech:' + t),
    onBack: () => { got.push('back'); return true; },
    onToast: (t) => got.push('toast:' + t),
  },
});
assert.equal(typeof iosWindow.XIslandShellNative.speechResult, 'function');
iosWindow.XIslandShellNative.speechResult('{"ok":true,"text":"看下构建日志"}');
iosWindow.XIslandShellNative.speechResult('{"ok":false}');
assert.equal(iosWindow.XIslandShellNative.back('{}'), true);
iosWindow.XIslandShellNative.insets('{"top":59,"bottom":34}');
assert.equal(doc2.documentElement.style.props['--shell-inset-top'], '59px');
assert.equal(doc2.documentElement.style.props['--shell-inset-bottom'], '34px');
const info = iosWindow.XIslandShellNative.ready('{"platform":"ios","version":1,"supportsSpeak":true}');
assert.equal(info.supports.speak, true);
assert.equal(doc2.documentElement.attrs['data-shell'], 'ios');
assert.deepEqual(got, ['speech:看下构建日志', 'toast:没听清，再说一次', 'back']);

// 扫码回投：有码交给 onScan，出错优先报 error，取消给一句人话
const scanGot = [];
const scanWindow = { webkit: { messageHandlers: { xislandNative: { postMessage() {} } } } };
installShell({
  win: scanWindow,
  doc: fakeDoc(),
  handlers: { onScan: (t) => scanGot.push('scan:' + t), onToast: (t) => scanGot.push('toast:' + t) },
});
scanWindow.XIslandShellNative.scanResult('{"text":"xisland://pair?room=r1"}');
scanWindow.XIslandShellNative.scanResult('{"text":"","error":"没有相机权限"}');
scanWindow.XIslandShellNative.scanResult('{}');
assert.deepEqual(scanGot, ['scan:xisland://pair?room=r1', 'toast:没有相机权限', 'toast:没扫到码，再对准一点']);

// 通知回跳 + meta 透传 + 诊断环缓冲 + 前后台重连判定
const tapGot = [];
const tapSent = [];
const tapWin = { XIslandNative: { post(raw) { tapSent.push(JSON.parse(raw)); } } };
const tapApi = installShell({
  win: tapWin,
  doc: fakeDoc(),
  handlers: {
    onNotifyTap: (d) => tapGot.push(d),
    onToast: (t) => tapGot.push('toast:' + t),
  },
});
assert.equal(tapApi.notify('XIsland · 待审批', 'npm test', 'approval', { requestId: 'req-1', sessionId: 'ses-9' }), true);
assert.equal(tapSent.at(-1).method, 'notify');
assert.equal(tapSent.at(-1).args.requestId, 'req-1');
assert.equal(tapSent.at(-1).args.sessionId, 'ses-9');
assert.equal(tapApi.notify('XIsland · 待审批', 'git status', 'approval', { requestId: 'req-2' }), true, '不同 requestId 不误去重');
tapWin.XIslandShellNative.notifyTap('{"category":"approval","title":"待审批","body":"npm test","requestId":"req-1","sessionId":"ses-9"}');
assert.deepEqual(tapGot[0], { category: 'approval', title: '待审批', body: 'npm test', requestId: 'req-1', sessionId: 'ses-9' });
assert.equal(tapApi.log('warn', 'ws', 'disconnect'), true);
assert.equal(tapSent.at(-1).method, 'log');
assert.equal(tapSent.at(-1).args.level, 'warn');
assert.equal(tapSent.at(-1).args.tag, 'ws');
assert.equal(tapApi.refreshInfo(), true);
assert.equal(tapSent.at(-1).method, 'ready');
assert.equal(tapSent.at(-1).args.refresh, true);
assert.ok(tapApi.events.length >= 3, '诊断事件应记入环缓冲');

// 环缓冲上限
let buf = [];
for (let i = 0; i < 25; i++) buf = recordShellEvent(buf, { i }, 20);
assert.equal(buf.length, 20);
assert.equal(buf[0].i, 5);
assert.equal(buf[19].i, 24);

// 前后台恢复重连判定
assert.equal(shouldReconnectOnVisible({ mode: 'error', hasPairing: true, wsOpen: false, manualClose: false }), true);
assert.equal(shouldReconnectOnVisible({ mode: 'degraded', hasPairing: true, wsOpen: false, manualClose: false }), true);
assert.equal(shouldReconnectOnVisible({ mode: 'live', hasPairing: true, wsOpen: false, manualClose: false }), true);
assert.equal(shouldReconnectOnVisible({ mode: 'live', hasPairing: true, wsOpen: true, manualClose: false }), false, '已连上不重连');
assert.equal(shouldReconnectOnVisible({ mode: 'error', hasPairing: true, wsOpen: false, manualClose: true }), false, '手动断开不自动重连');
assert.equal(shouldReconnectOnVisible({ mode: 'demo', hasPairing: true, wsOpen: false, manualClose: false }), false, '演示模式不重连');
assert.equal(shouldReconnectOnVisible({ mode: 'idle', hasPairing: true, wsOpen: false, manualClose: false }), false);
assert.equal(shouldReconnectOnVisible({ mode: 'error', hasPairing: false, wsOpen: false, manualClose: false }), false);

// 指数退避序列
assert.equal(MAX_WS_RETRIES, 5);
assert.equal(reconnectBackoffMs(1), 2000);
assert.equal(reconnectBackoffMs(2), 4000);
assert.equal(reconnectBackoffMs(3), 8000);
assert.equal(reconnectBackoffMs(4), 15000);
assert.equal(reconnectBackoffMs(5), 30000);
assert.equal(reconnectBackoffMs(99), 30000, '超过上限封顶 30s');

// insets raw* 与 appliedByNative + 自检格式化 + 清空日志
const insetWin = { XIslandNative: { post() {} } };
const insetDoc = fakeDoc();
const insetApi = installShell({ win: insetWin, doc: insetDoc, handlers: {} });
insetWin.XIslandShellNative.ready('{"platform":"android","version":1,"model":"Pixel 7","osVersion":"Android 15","supportsNotify":false,"supportsSpeak":true,"supportsScan":true,"supportsKeepAlive":true}');
insetWin.XIslandShellNative.insets('{"top":0,"right":0,"bottom":0,"left":0,"rawTop":48,"rawRight":0,"rawBottom":24,"rawLeft":0,"appliedByNative":true}');
assert.equal(insetDoc.documentElement.style.props['--shell-inset-top'], '0px', '原生已让位时 CSS 补偿为 0');
assert.equal(insetApi.insets.rawTop, 48);
assert.equal(insetApi.insets.appliedByNative, true);
const diag = formatShellDiagnostics(insetApi, { mode: 'connecting', wsOpen: false, wsRetries: 2, pathType: 'relay' });
assert.match(diag.summary, /android 原生壳 v1/);
assert.match(diag.summary, /rawTop|top 48/);
assert.match(diag.summary, /原生让位/);
assert.match(diag.summary, /重试 2\/5/);
assert.ok(diag.eventCount >= 2);
// 系统字体与输入法是动态的。Android 壳改变字号时复用页面，旧壳和 iOS 不携带这两项。
const setInsets = insetWin.XIslandShellNative.insets;
setInsets({ textZoom: 200, imeVisible: true, appliedByNative: true });
assert.equal(insetApi.insets.imeVisible, true);
assert.equal(insetDoc.documentElement.attrs['data-large-text'], 'true');
assert.match(formatShellDiagnostics(insetApi, { width: 359, height: 741 }).summary, /359 × 741.*200%/);
setInsets({ textZoom: 100, imeVisible: false });
assert.equal(insetApi.insets.imeVisible, false);
assert.notEqual(insetDoc.documentElement.attrs['data-large-text'], 'true');
setInsets({ textZoom: 'invalid', imeVisible: 'false' });
assert.equal(insetApi.insets.imeVisible, undefined);
assert.equal(insetApi.insets.textZoom, undefined);
insetApi.clearEvents();
assert.equal(insetApi.events.length, 0);

// 折叠姿态归一化与垂直铰链避让
assert.deepEqual(normalizeFoldState(null), {
  posture: 'unknown', orientation: 'none',
  hinge: { left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 },
  hasHinge: false,
});
const foldWin = { XIslandNative: { post() {} } };
const foldDoc = fakeDoc();
foldDoc.documentElement.removeAttribute = function (k) { delete this.attrs[k]; };
const foldApi = installShell({ win: foldWin, doc: foldDoc, handlers: {} });
const f1 = foldWin.XIslandShellNative.fold('{"posture":"half-opened","orientation":"vertical","hinge":{"left":360,"width":24,"height":800}}');
assert.equal(f1.hasHinge, true);
assert.equal(foldDoc.documentElement.attrs['data-fold-posture'], 'half-opened');
assert.equal(foldDoc.documentElement.attrs['data-fold-hinge'], 'vertical');
assert.equal(foldDoc.documentElement.style.props['--fold-left-w'], '360px');
assert.equal(foldDoc.documentElement.style.props['--fold-hinge-w'], '24px');
assert.match(formatShellDiagnostics(foldApi, {}).summary, /折叠姿态：half-opened \(vertical\)/);
const f2 = foldWin.XIslandShellNative.fold('{"posture":"flat","orientation":"none"}');
assert.equal(f2.hasHinge, false);
assert.equal(foldDoc.documentElement.attrs['data-fold-hinge'], undefined);

console.log('shell-bridge 自测通过：平台识别/信封/语音插入/事件解析/能力降级/通知去重/回跳/重连判定/退避/安全区/折叠姿态/自检日志 全部符合预期');

// 折痕来自原生窗口。布局在扣过系统边距的 WebView 内，还可能居中或有留白。
const layoutDoc = fakeDoc();
layoutDoc.documentElement.removeAttribute = function (k) { delete this.attrs[k]; };
let left = 16;
layoutDoc.querySelector = () => ({ getBoundingClientRect: () => ({ left, right: 657 }) });
const resize = {};
const layoutWin = { innerWidth: 673, innerHeight: 841, XIslandNative: { post() {} },
  addEventListener(name, fn) { resize[name] = fn; } };
installShell({ win: layoutWin, doc: layoutDoc });
const native = layoutWin.XIslandShellNative;
const style = layoutDoc.documentElement.style.props;
native.fold({ posture: 'half-opened', orientation: 'vertical', hinge: { left: 323, width: 26 } });
assert.equal(style['--fold-left-w'], '299px');
assert.equal(style['--fold-hinge-w'], '42px');
native.insets({ rawLeft: 10, rawTop: 24, appliedByNative: true });
assert.equal(style['--fold-left-w'], '289px');
left = 32;
resize.resize();
assert.equal(style['--fold-left-w'], '273px');
native.fold({ posture: 'half-opened', orientation: 'vertical', hinge: { left: 330, width: 0 } });
assert.equal(style['--fold-hinge-w'], '16px', '零宽分隔折痕也留缝');
native.fold({ posture: 'half-opened', orientation: 'horizontal', hinge: { top: 400, height: 12 } });
assert.equal(layoutDoc.documentElement.attrs['data-fold-hinge'], 'horizontal');
assert.equal(style['--fold-top'], '368px');
assert.equal(style['--fold-bottom'], '396px');
native.fold({ posture: 'flat', orientation: 'vertical', hinge: { left: 900, width: 14 } });
assert.equal(layoutDoc.documentElement.attrs['data-fold-hinge'], undefined, '旋转后不沿用视口外的折痕');
native.fold({ posture: 'flat', orientation: 'vertical', hinge: { left: 332, width: 0 } });
assert.equal(layoutDoc.documentElement.attrs['data-fold-hinge'], undefined, '展开的无缝屏无需分栏');

const actions = [];
const notifyWin = { XIslandNative: { post: s => actions.push(JSON.parse(s).method) } };
const notifyApi = installShell({ win: notifyWin, doc: fakeDoc() });
assert.deepEqual(actions, ['ready']);
assert.equal(notifyApi.enableNotifications(), false);
notifyWin.XIslandShellNative.ready({ platform: 'ios', version: 1, supportsNotify: false, notificationAction: 'pending' });
assert.equal(notifyApi.enableNotifications(), false);
assert.match(formatShellDiagnostics(notifyApi).summary, /通知 检查中/);
notifyWin.XIslandShellNative.ready({ platform: 'android', version: 1, supportsNotify: false, notificationAction: 'request' });
assert.deepEqual(actions, ['ready'], '握手不触发系统授权');
assert.equal(notifyApi.enableNotifications(), true);
assert.equal(actions.at(-1), 'enableNotifications');
notifyWin.XIslandShellNative.ready({ platform: 'ios', version: 1, supportsNotify: true, notificationAction: 'request' });
assert.equal(notifyApi.enableNotifications(), false);
console.log('test-shell-bridge 折痕坐标、旋转与通知入口通过');

// 冷启动时桥可能尚未接收第一次 ready。重试只重发能力查询，不触发授权或其他业务。
const timers = [], attempts = [];
const cold = {
  webkit: { messageHandlers: { xislandNative: { postMessage(message) { attempts.push(message.method); } } } },
  setTimeout(callback) { timers.push(callback); },
};
installShell({ win: cold, doc: fakeDoc() });
assert.deepEqual(attempts, ['ready']);
assert.ok(timers.length > 0);
timers.shift()();
assert.deepEqual(attempts, ['ready','ready']);
cold.XIslandShellNative.ready({ platform: 'ios', version: 1 });
while (timers.length) timers.shift()();
assert.equal(attempts.length, 2, '首次握手成功后停止重试');
const silent = { ...cold };
installShell({ win: silent, doc: fakeDoc() });
for (let n = 0; timers.length && n < 10; n++) timers.shift()();
assert.equal(timers.length, 0);
assert.equal(attempts.length, 6, '原生无响应时总共最多尝试四次');
assert.ok(attempts.every(method => method === 'ready'));
