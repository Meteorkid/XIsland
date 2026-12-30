/* ui-logic 自测：node test-ui-logic.mjs */
import assert from 'node:assert/strict';
import {
  defaultSettings, normalizeSettings, qualityPreset, shouldNotify,
  normalizeWindows, filterWindows, filterTasks, appInitials,
  clampView, zoomAt, panBy, doubleTapView, identityView,
  buildKeyEvent, interpretPadGesture, formatRtt, rttQuality,
} from './ui-logic.mjs';

// 设置：触控板默认关、只认严格 true；坏数据回默认
assert.equal(defaultSettings().touchpad, false);
assert.equal(normalizeSettings(null).touchpad, false);
assert.equal(normalizeSettings({ touchpad: 'yes' }).touchpad, false);
assert.equal(normalizeSettings({ touchpad: true }).touchpad, true);
assert.equal(normalizeSettings({ quality: 'ultra' }).quality, 'balanced');
assert.equal(qualityPreset(normalizeSettings({ quality: 'sharp' })).maxWidth, 1920);
assert.equal(normalizeSettings({ pushMute: { approval: true, bogus: true } }).pushMute.approval, true);
assert.equal(shouldNotify(normalizeSettings({ pushMute: { approval: true } }), 'approval'), false);
assert.equal(shouldNotify(defaultSettings(), 'approval'), true);
assert.equal(shouldNotify(defaultSettings(), 'nope'), false);

// 窗口：丢 pid/bundle/坐标，去重、滤小窗、在屏大窗优先，模型里无 ID 字段可渲染
const wins = normalizeWindows([
  { id: 11, title: '小浮窗', appName: 'X', pid: 99, bundleID: 'com.x', x: 1, y: 2, width: 60, height: 40 },
  { id: 12, title: '项目 — 编辑器', appName: 'Code', pid: 100, bundleID: 'com.code', width: 1440, height: 900, isOnScreen: true },
  { id: 12, title: '重复', appName: 'Code', width: 1440, height: 900 },
  { id: 13, title: '', appName: '终端', width: 900, height: 600, isOnScreen: false },
  { title: '无 id', appName: 'Y', width: 800, height: 600 },
  'garbage',
]);
assert.equal(wins.length, 2);
assert.equal(wins[0].title, '项目 — 编辑器');
assert.equal(wins[1].title, '终端'); // 标题空回退应用名
for (const w of wins) {
  assert.equal('pid' in w, false);
  assert.equal('bundleID' in w, false);
  assert.equal('x' in w, false);
  assert.ok(w.aspect >= 0.6 && w.aspect <= 2.4);
}
assert.equal(filterWindows(wins, 'code').length, 1);
assert.equal(filterWindows(wins, '').length, 2);
assert.equal(appInitials('Visual Studio Code'), 'VS');
assert.equal(appInitials('终端'), '终端');

// 手势：缩放钳制、锚点不动、平移不露边、双击往返
assert.deepEqual(clampView({ scale: 9, x: 9999, y: -9999 }, 400, 300),
  { scale: 4, x: 600, y: -450 });
assert.deepEqual(clampView({ scale: 1, x: 50, y: 50 }, 400, 300),
  { scale: 1, x: 0, y: 0 });
const z = zoomAt(identityView(), 2, 100, 0, 400, 300);
assert.equal(z.scale, 2);
assert.equal(z.x, -100); // 锚点右侧画面被拉向中心，锚点不动
assert.equal(panBy(z, 9999, 0, 400, 300).x, 200);
assert.equal(doubleTapView(identityView(), 0, 0, 400, 300).scale, 2.5);
assert.deepEqual(doubleTapView(z, 0, 0, 400, 300), identityView());

// 虚拟键盘：文本键直达、修饰键合并去重、带修饰的文本键变按键
assert.deepEqual(buildKeyEvent({ label: '空格', text: ' ' }), { kind: 'text', text: ' ' });
assert.deepEqual(buildKeyEvent({ label: '⌘C', key: 'c', modifiers: ['command'] }, ['shift', 'command']),
  { kind: 'key', key: 'c', modifiers: ['command', 'shift'] });
assert.deepEqual(buildKeyEvent({ label: '空格', text: ' ' }, ['command']),
  { kind: 'key', key: ' ', modifiers: ['command'] });

// 触控板：轻点/双指右键/双指滚动/单指加速移动
assert.deepEqual(interpretPadGesture({ pointers: 1, durationMs: 120, movedPx: 3 }),
  { kind: 'click', button: 'left' });
assert.deepEqual(interpretPadGesture({ pointers: 2, durationMs: 120, movedPx: 3 }),
  { kind: 'click', button: 'right' });
assert.equal(interpretPadGesture({ pointers: 2, dx: 4, dy: -30, durationMs: 400, movedPx: 30 }).kind, 'scroll');
const mv = interpretPadGesture({ pointers: 1, dx: 40, dy: 0, durationMs: 400, movedPx: 40 });
assert.equal(mv.kind, 'move');
assert.ok(mv.dx > 40, 'fast move accelerates');

// RTT 文案
assert.equal(formatRtt(42.6), '43ms');
assert.equal(formatRtt(null), '');
assert.equal(rttQuality(30), 'good');
assert.equal(rttQuality(120), 'fair');
assert.equal(rttQuality(400), 'poor');
assert.equal(rttQuality(null), 'unknown');

console.log('test-ui-logic: all assertions passed');

const tasks = [
  { title: '构建', project: 'X Island', source: 'Codex', state: 'running' },
  { title: '注册回调', project: 'X Nook', state: 'approval', sessionId: 'private-keyword' },
  { title: '等待回复', source: 'WorkBuddy', state: 'waiting' },
];
assert.deepEqual(filterTasks(tasks, '  CODEX  island ', 'all'), [tasks[0]]);
assert.deepEqual(filterTasks(tasks, '', 'pending'), tasks.slice(1));
assert.deepEqual(filterTasks(tasks, '注册', 'running'), []);
assert.deepEqual(filterTasks(tasks, 'private-keyword', 'all'), []);
