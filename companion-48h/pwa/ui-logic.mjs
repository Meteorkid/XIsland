/* XIsland PWA UI 纯逻辑（无 DOM，Node 可测）：设置、窗口列表模型、
   画面手势变换、虚拟键盘、推送分类、画质档位、触控板手势解释。
   隐私口径：窗口模型只保留渲染与选窗必需字段；pid / bundleID 不进
   模型，windowID 只作不透明 captureId 内部使用、绝不渲染。 */

export const SETTINGS_KEY = 'xisland-pwa-settings-v1';

export const QUALITY_PRESETS = {
  smooth: { id: 'smooth', label: '流畅', fps: 10, maxWidth: 960, hint: '弱网优先，帧率与宽度都收一点' },
  balanced: { id: 'balanced', label: '均衡', fps: 15, maxWidth: 1280, hint: '默认档，清晰度和流畅度兼顾' },
  sharp: { id: 'sharp', label: '清晰', fps: 20, maxWidth: 1920, hint: '局域网推荐，看小字更清楚' },
};

export const PUSH_CATEGORIES = [
  { id: 'approval', label: '审批提醒', hint: '有待拍板事项时震动 / 通知' },
  { id: 'status', label: '状态变化', hint: '任务开始、等待、失败时提醒' },
  { id: 'completion', label: '完成提醒', hint: '任务完成时提醒' },
  { id: 'system', label: '连接提醒', hint: '断开、降级到状态模式时提醒' },
];

export function defaultSettings() {
  return {
    // Meteorkid 定：虚拟触控板不常驻，做可选开关、默认关。
    touchpad: false,
    quality: 'balanced',
    haptics: true,
    keyboardDirect: true,
    pushMute: { approval: false, status: false, completion: false, system: false },
  };
}

/** 容错归一化：旧版本/手改过的 localStorage 不得让 UI 崩或把触控板
    误开——touchpad 只认严格 true。 */
export function normalizeSettings(raw) {
  const d = defaultSettings();
  if (!raw || typeof raw !== 'object') return d;
  const mute = (raw.pushMute && typeof raw.pushMute === 'object') ? raw.pushMute : {};
  return {
    touchpad: raw.touchpad === true,
    quality: QUALITY_PRESETS[raw.quality] ? raw.quality : d.quality,
    haptics: raw.haptics !== false,
    keyboardDirect: raw.keyboardDirect !== false,
    pushMute: Object.fromEntries(
      PUSH_CATEGORIES.map(({ id }) => [id, mute[id] === true])),
  };
}

export function qualityPreset(settings) {
  return QUALITY_PRESETS[settings?.quality] || QUALITY_PRESETS.balanced;
}

/** 该分类现在能不能提醒（震动/系统通知）。审批卡本身永远渲染，
    静音只关提醒、不藏内容。 */
export function shouldNotify(settings, category) {
  if (!PUSH_CATEGORIES.some((c) => c.id === category)) return false;
  return !(settings?.pushMute?.[category] === true);
}

/* ---------- 窗口列表模型 ---------- */

function hueOf(text) {
  let h = 0;
  for (const ch of String(text || '')) h = (h * 31 + ch.codePointAt(0)) % 360;
  return h;
}
export function appInitials(appName, title) {
  const src = String(appName || title || '?').trim();
  const cjk = src.match(/[\u3400-\u9fff]/g);
  if (cjk && cjk.length) return cjk.slice(0, 2).join('');
  const words = src.split(/[\s_-]+/).filter(Boolean);
  if (!words.length) return '?';
  return words.slice(0, 2).map((w) => w[0].toUpperCase()).join('');
}

/** host windows[] → 渲染模型。captureId 不透明、只用于 startCapture；
    pid/bundleID/坐标一律丢弃，界面上无任何 ID 可露。 */
export function normalizeWindows(list) {
  if (!Array.isArray(list)) return [];
  const seen = new Set();
  const out = [];
  for (const w of list) {
    if (!w || typeof w !== 'object') continue;
    const captureId = w.id ?? w.windowID ?? w.windowId;
    if (captureId == null || seen.has(String(captureId))) continue;
    const width = Number(w.width) || 0;
    const height = Number(w.height) || 0;
    if (width < 80 || height < 60) continue; // 工具条/小浮窗不值得选
    seen.add(String(captureId));
    const appName = String(w.appName || w.app || '').trim() || '未知应用';
    const title = String(w.title || '').trim() || appName;
    out.push({
      captureId,
      appName,
      title,
      width: Math.round(width),
      height: Math.round(height),
      aspect: Math.min(2.4, Math.max(0.6, width / height)),
      onScreen: w.isOnScreen !== false,
      initials: appInitials(appName, title),
      hue: hueOf(appName),
    });
  }
  // 在屏优先、大窗口优先——手机上第一眼就能认出要看的那个。
  return out.sort((a, b) =>
    (Number(b.onScreen) - Number(a.onScreen))
    || (b.width * b.height - a.width * a.height));
}

export function filterWindows(windows, query) {
  const q = String(query || '').trim().toLowerCase();
  if (!q) return windows;
  return windows.filter((w) =>
    w.title.toLowerCase().includes(q) || w.appName.toLowerCase().includes(q));
}

// 只索引界面可见字段，切换筛选条件不改变消息路由或关注对象。
export function filterTasks(tasks, query, state) {
  const words = String(query || '').trim().toLowerCase().split(/\s+/);
  return tasks.filter(task => {
    const matches = state === 'pending' ? ['approval', 'waiting'].includes(task.state)
      : !state || state === 'all' || task.state === state;
    const label = [task.title, task.detail, task.project, task.source].join(' ').toLowerCase();
    return matches && words.every(word => label.includes(word));
  });
}

/* ---------- 画面手势变换（中心原点：translate 后 scale） ---------- */

export const VIEW_MIN_SCALE = 1;
export const VIEW_MAX_SCALE = 4;
export const identityView = () => ({ scale: 1, x: 0, y: 0 });

export function clampView(view, w, h) {
  const scale = Math.min(VIEW_MAX_SCALE, Math.max(VIEW_MIN_SCALE, view.scale || 1));
  if (scale <= 1 || !(w > 0) || !(h > 0)) return { scale, x: 0, y: 0 };
  const maxX = (w * (scale - 1)) / 2;
  const maxY = (h * (scale - 1)) / 2;
  return {
    scale,
    x: Math.min(maxX, Math.max(-maxX, view.x || 0)),
    y: Math.min(maxY, Math.max(-maxY, view.y || 0)),
  };
}

/** 以舞台内一点 (cx,cy)（相对中心）为锚缩放，锚点下的画面不动。 */
export function zoomAt(view, nextScale, cx, cy, w, h) {
  const scale = Math.min(VIEW_MAX_SCALE, Math.max(VIEW_MIN_SCALE, nextScale));
  const ratio = scale / (view.scale || 1);
  return clampView({
    scale,
    x: cx - (cx - (view.x || 0)) * ratio,
    y: cy - (cy - (view.y || 0)) * ratio,
  }, w, h);
}

export function panBy(view, dx, dy, w, h) {
  return clampView({ scale: view.scale, x: (view.x || 0) + dx, y: (view.y || 0) + dy }, w, h);
}

/** 双击：未放大 → 放大到 2.5 倍看锚点；已放大 → 回全图。 */
export function doubleTapView(view, cx, cy, w, h) {
  return view.scale > 1.05 ? identityView() : zoomAt(view, 2.5, cx, cy, w, h);
}

/* ---------- 虚拟键盘 ---------- */

/* action: text=可经 injectText 直达；key=需 host 按键注入
   （injectKey 协议就绪，旧 host 会明确回 unknown_control）；
   submit=回车提交。modifiers 为一次性粘滞修饰键。 */
export const KEY_ROWS = [
  [
    { label: 'esc', key: 'escape' }, { label: 'tab', key: 'tab' },
    { label: '⌫', key: 'backspace' }, { label: '⏎', key: 'return', wide: true },
  ],
  [
    { label: '←', key: 'left' }, { label: '↑', key: 'up' },
    { label: '↓', key: 'down' }, { label: '→', key: 'right' },
    { label: '空格', text: ' ', wide: true },
  ],
  [
    { label: '⌘C', key: 'c', modifiers: ['command'] },
    { label: '⌘V', key: 'v', modifiers: ['command'] },
    { label: '⌘X', key: 'x', modifiers: ['command'] },
    { label: '⌘Z', key: 'z', modifiers: ['command'] },
    { label: '⌘A', key: 'a', modifiers: ['command'] },
    { label: '⌘S', key: 's', modifiers: ['command'] },
  ],
];
export const MODIFIER_KEYS = [
  { id: 'command', label: '⌘' }, { id: 'option', label: '⌥' },
  { id: 'control', label: '⌃' }, { id: 'shift', label: '⇧' },
];

/** 组装一次按键发送：粘滞修饰键 + 键自身修饰键去重合并。 */
export function buildKeyEvent(keyDef, stickyModifiers = []) {
  const modifiers = [...new Set([...(keyDef.modifiers || []), ...stickyModifiers])];
  if (keyDef.text != null && !modifiers.length) {
    return { kind: 'text', text: keyDef.text };
  }
  return { kind: 'key', key: keyDef.key || keyDef.text || '', modifiers };
}

/* ---------- 虚拟触控板手势解释 ---------- */

/** 一次触控序列 → 指针动作。单指移动=移动光标，轻点=左键，
    双指轻点=右键，双指移动=滚动。位移带加速曲线，慢移精准。 */
export function interpretPadGesture({ pointers = 1, dx = 0, dy = 0, durationMs = 0, movedPx = 0 } = {}) {
  const tap = durationMs < 260 && movedPx < 10;
  if (tap) return { kind: 'click', button: pointers >= 2 ? 'right' : 'left' };
  if (pointers >= 2) return { kind: 'scroll', dx: Math.round(dx), dy: Math.round(dy) };
  const gain = 1 + Math.min(2.2, Math.hypot(dx, dy) / 26);
  return { kind: 'move', dx: Math.round(dx * gain), dy: Math.round(dy * gain) };
}

/* ---------- 连接进度文案（只报类型与 RTT） ---------- */

export function formatRtt(rttMs) {
  return Number.isFinite(rttMs) ? `${Math.max(0, Math.round(rttMs))}ms` : '';
}
export function rttQuality(rttMs) {
  if (!Number.isFinite(rttMs)) return 'unknown';
  if (rttMs < 60) return 'good';
  if (rttMs < 180) return 'fair';
  return 'poor';
}
