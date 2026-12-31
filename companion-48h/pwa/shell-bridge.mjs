/* XIsland 手机原生壳桥（clean-room 独立实现）

   目的：同一份 PWA 同时跑在浏览器和 Android / iOS 原生壳里。
   - 壳 → 页面：window.XIslandShellNative（speech / insets / back / ready）
   - 页面 → 壳：Android 走 XIslandNative.post(json)，iOS 走
     webkit.messageHandlers.xislandNative.postMessage(object)
   信封固定 {v:1, method, args}，方法名见 SHELL_METHODS。
   本文件上半部分是纯函数（可 Node 单测），下半部分才碰 DOM。 */

export const SHELL_ENVELOPE_VERSION = 1;

export const SHELL_METHODS = Object.freeze({
  READY: 'ready',
  NOTIFY: 'notify',
  ENABLE_NOTIFICATIONS: 'enableNotifications',
  SPEAK: 'speak',
  CANCEL_SPEECH: 'cancelSpeech',
  VIBRATE: 'vibrate',
  SESSION: 'session',
  OPEN_EXTERNAL: 'openExternal',
  SET_INSETS: 'setInsets',
  SET_THEME: 'setTheme',
  SCAN: 'scan',
  LOG: 'log',
  GET_UPDATE_STATE: 'getUpdateState',
  CHECK_UPDATES: 'checkUpdates',
  DOWNLOAD_UPDATE: 'downloadUpdate',
  INSTALL_UPDATE: 'installUpdate',
  SET_UPDATE_PREFS: 'setUpdatePrefs',
});

/* 平台识别：Android 壳注入同步 JS 接口，iOS 壳注入 messageHandlers。 */
export function detectPlatform(win) {
  try {
    const android = win && win.XIslandNative;
    if (android && typeof android.post === 'function') return 'android';
    const handlers = win && win.webkit && win.webkit.messageHandlers;
    if (handlers && handlers.xislandNative && typeof handlers.xislandNative.postMessage === 'function') return 'ios';
  } catch { /* 跨域窗口等异常一律当浏览器 */ }
  return 'web';
}

/* 信封序列化：Android 只收字符串，iOS 只收对象，这里只产出字符串。 */
export function buildEnvelope(method, args) {
  const name = typeof method === 'string' ? method : '';
  if (!name) throw new TypeError('method required');
  return JSON.stringify({ v: SHELL_ENVELOPE_VERSION, method: name, args: args && typeof args === 'object' ? args : {} });
}

/* 语音结果插入输入框：有光标就插在光标处，没光标追加到末尾；
   前后都不硬塞换行，只补一个空格，避免把用户的句子粘成一坨。 */
export function speechInsert(existing, text, caret) {
  const base = typeof existing === 'string' ? existing : '';
  const clean = typeof text === 'string' ? text.replace(/\s+/g, ' ').trim() : '';
  const fallbackCaret = base.length;
  const at = typeof caret === 'number' && Number.isFinite(caret) && caret >= 0 && caret <= base.length
    ? caret : fallbackCaret;
  if (!clean) return { value: base, caret: at, changed: false };
  const before = base.slice(0, at);
  const after = base.slice(at);
  const glue = before && !/\s$/.test(before) ? ' ' : '';
  const inserted = glue + clean;
  // 后面紧跟文字且没有空格时也补一个，否则「首尾」会粘成「首尾尾」
  const tail = after && !/^\s/.test(after) ? ' ' : '';
  const value = before + inserted + tail + after;
  return { value, caret: (before + inserted).length, changed: true };
}

export function parseNativeEvent(raw) {
  if (typeof raw === 'object' && raw) return raw;
  if (typeof raw !== 'string' || !raw) return null;
  try { return JSON.parse(raw); } catch { return null; }
}

/* 壳版本兼容门：壳 version < 1 或字段缺失时按「只会通知」的老壳处理，
   语音等能力逐个降级，不在页面上抛错。 */
export function normalizeShellInfo(info) {
  const src = info && typeof info === 'object' ? info : {};
  const version = Number.isFinite(Number(src.version)) ? Number(src.version) : 0;
  const platform = typeof src.platform === 'string' && src.platform ? src.platform : 'native';
  return {
    platform,
    version,
    model: typeof src.model === 'string' ? src.model : '',
    osVersion: typeof src.osVersion === 'string' ? src.osVersion : '',
    notificationAction: src.supportsNotify === false &&
      ['pending', 'request', 'settings'].includes(src.notificationAction) ? src.notificationAction : '',
    supports: {
      notify: src.supportsNotify !== false,
      speak: src.supportsSpeak !== false && version >= 1,
      vibrate: src.supportsVibrate !== false,
      keepAlive: src.supportsKeepAlive === true,
      scan: src.supportsScan === true,
    },
  };
}

/* 通知去重：同一 category+标题 在 2s 内只发一次，避免壳和页面各弹一条。 */
export function notifyGate(state, category, title, ttlMs = 2000) {
  const key = String(category) + '|' + String(title);
  const now = state && Number.isFinite(state.now) ? state.now : 0;
  const recent = state?.last || {};
  const last = Object.fromEntries(Object.entries(recent).filter(([, time]) => now - time < ttlMs));
  if (last[key] != null && now - last[key] < ttlMs) return { fire: false, state: { ...state, last } };
  return { fire: true, state: { ...state, now, last: { ...last, [key]: now } } };
}

/* 前台恢复是否该自动重连：只针对非手动断开、非演示、有配对凭证且 WS 没连着的情况。 */
export function shouldReconnectOnVisible(state) {
  const s = state && typeof state === 'object' ? state : {};
  if (s.manualClose || s.mode === 'demo' || s.mode === 'idle') return false;
  if (!s.hasPairing) return false;
  if (s.wsOpen) return false;
  return s.mode === 'error' || s.mode === 'degraded' || s.mode === 'connecting' || s.mode === 'live';
}

/* 壳事件环缓冲：保留最近 limit 条诊断记录，便于真机/CDP 自检排查。 */
export function recordShellEvent(events, entry, limit = 20) {
  const list = Array.isArray(events) ? events : [];
  const next = list.concat([entry]);
  return next.length > limit ? next.slice(next.length - limit) : next;
}

/* 折叠屏姿态归一化：支持 flat / half-opened / folded / unknown，
   半折时系统可能只给一条零宽的分隔线。 */
export function normalizeFoldState(raw) {
  const src = raw && typeof raw === 'object' ? raw : {};
  const postureRaw = typeof src.posture === 'string' ? src.posture.toLowerCase() : 'unknown';
  const posture = ['flat', 'half-opened', 'folded', 'unknown'].includes(postureRaw) ? postureRaw : 'unknown';
  const orientRaw = typeof src.orientation === 'string' ? src.orientation.toLowerCase() : 'none';
  const orientation = ['vertical', 'horizontal', 'none'].includes(orientRaw) ? orientRaw : 'none';
  const h = src.hinge && typeof src.hinge === 'object' ? src.hinge : {};
  const num = (v) => (Number.isFinite(Number(v)) && Number(v) >= 0 ? Math.round(Number(v)) : 0);
  const hinge = {
    left: num(h.left),
    top: num(h.top),
    right: num(h.right),
    bottom: num(h.bottom),
    width: num(h.width),
    height: num(h.height),
  };
  return {
    posture,
    orientation,
    hinge,
    hasHinge: orientation !== 'none' && (src.separating === true || posture === 'half-opened' ||
      (orientation === 'vertical' ? hinge.width > 0 : hinge.height > 0)),
  };
}

export const MAX_WS_RETRIES = 5;
const BACKOFF_STEPS_MS = Object.freeze([2000, 4000, 8000, 15000, 30000]);

/* 断线重连指数退避：1..5 次依次 2s/4s/8s/15s/30s，超过上限仍封顶 30s。 */
export function reconnectBackoffMs(attempt) {
  const n = Math.max(1, Math.floor(Number(attempt) || 1));
  return BACKOFF_STEPS_MS[Math.min(n - 1, BACKOFF_STEPS_MS.length - 1)];
}

/* 自检面板摘要与时间线（纯函数，无 DOM 依赖）。 */
export function formatShellDiagnostics(api, conn = {}) {
  const available = Boolean(api && api.available);
  const info = (api && api.info) || normalizeShellInfo(null);
  const insets = (api && api.insets) || null;
  const events = (api && Array.isArray(api.events)) ? api.events : [];
  const lines = [
    `运行环境：${available ? `${info.platform} 原生壳 v${info.version || 0}` : '浏览器模式'}`,
  ];
  if (available) {
    if (info.model || info.osVersion) lines.push(`设备系统：${[info.model, info.osVersion].filter(Boolean).join(' · ')}`);
    lines.push(
      `能力权限：通知 ${info.notificationAction === 'pending' ? '检查中' : info.supports.notify ? '开' : '关'} · 语音 ${info.supports.speak ? '开' : '关'} · 扫码 ${info.supports.scan ? '开' : '关'} · 保活 ${info.supports.keepAlive ? '开' : '关'}`,
    );
  }
  if (Number.isFinite(conn.width) && Number.isFinite(conn.height)) {
    const zoom = insets?.textZoom ? ' · 字体 ' + insets.textZoom + '%' : '';
    lines.push('可用区域：' + conn.width + ' × ' + conn.height + ' CSS px' + zoom);
  }
  if (insets) {
    const raw = `top ${insets.rawTop ?? insets.top ?? 0} / right ${insets.rawRight ?? insets.right ?? 0} / bottom ${insets.rawBottom ?? insets.bottom ?? 0} / left ${insets.rawLeft ?? insets.left ?? 0} dp`;
    lines.push(`安全区：${raw}${insets.appliedByNative ? '（原生让位）' : '（CSS 补偿）'}`);
  }
  const fold = api && api.fold;
  if (fold && fold.posture && fold.posture !== 'unknown') {
    const hingeInfo = !fold.hasHinge ? '' : fold.orientation === 'vertical'
      ? ' · 铰链 x=' + fold.hinge.left + ' w=' + fold.hinge.width + 'dp'
      : ' · 铰链 y=' + fold.hinge.top + ' h=' + fold.hinge.height + 'dp';
    lines.push(`折叠姿态：${fold.posture}${fold.orientation !== 'none' ? ' (' + fold.orientation + ')' : ''}${hingeInfo}`);
  }
  const mode = conn.mode || 'idle';
  const ws = conn.wsOpen ? '已连' : '未连';
  const retries = Number.isFinite(conn.wsRetries) ? conn.wsRetries : 0;
  const path = conn.pathType ? ` · ${conn.pathType}` : '';
  lines.push(`连接状态：${mode} · 信令 ${ws} · 重试 ${retries}/${MAX_WS_RETRIES}${path}`);
  const eventLines = events.slice().reverse().map((e) => {
    const d = new Date(Number(e.ts) || 0);
    const pad = (x) => String(x).padStart(2, '0');
    const clock = `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
    return `${clock}  ${e.kind}  ${e.detail || ''}`.trimEnd();
  });
  return { summary: lines.join('\n'), events: eventLines, eventCount: events.length };
}

/* ---------- 以下进入 DOM 集成 ---------- */

export function installShell({ win = typeof window !== 'undefined' ? window : null, doc = typeof document !== 'undefined' ? document : null, handlers = {} } = {}) {
  if (!win || !doc) return null;
  const platform = detectPlatform(win);
  const onSpeech = typeof handlers.onSpeech === 'function' ? handlers.onSpeech : () => {};
  const onBack = typeof handlers.onBack === 'function' ? handlers.onBack : () => false;
  const onInsets = typeof handlers.onInsets === 'function' ? handlers.onInsets : () => {};
  const onToast = typeof handlers.onToast === 'function' ? handlers.onToast : () => {};
  const onScan = typeof handlers.onScan === 'function' ? handlers.onScan : () => {};
  const onReady = typeof handlers.onReady === 'function' ? handlers.onReady : () => {};
  const onNotifyTap = typeof handlers.onNotifyTap === 'function' ? handlers.onNotifyTap : null;
  const onFold = typeof handlers.onFold === 'function' ? handlers.onFold : () => {};
  const onUpdateState = typeof handlers.onUpdateState === 'function' ? handlers.onUpdateState : () => {};

  const state = { platform, info: null, insets: null, fold: null, update: null, notifyState: { now: 0, last: {} }, events: [] };

  function track(kind, detail) {
    state.events = recordShellEvent(state.events, { ts: Date.now(), kind: String(kind), detail: String(detail || '') });
  }

  function send(method, args) {
    if (platform === 'web') return false;
    try {
      const envelope = buildEnvelope(method, args);
      if (platform === 'android') win.XIslandNative.post(envelope);
      else win.webkit.messageHandlers.xislandNative.postMessage(JSON.parse(envelope));
      return true;
    } catch { return false; }
  }

  const api = {
    platform,
    get available() { return platform !== 'web'; },
    get info() { return state.info; },
    get insets() { return state.insets; },
    get fold() { return state.fold; },
    get update() { return state.update; },
    get events() { return state.events.slice(); },
    clearEvents() { state.events = []; },
    send,
    refreshInfo() { return send(SHELL_METHODS.READY, { title: doc.title, refresh: true }); },
    log(level, tag, message) {
      const lvl = typeof level === 'string' && level ? level : 'info';
      const t = typeof tag === 'string' && tag ? tag : 'pwa';
      const msg = String(message || '');
      track('log:' + lvl, t + ': ' + msg);
      return send(SHELL_METHODS.LOG, { level: lvl, tag: t, message: msg });
    },
    notify(title, body, category, meta = {}) {
      const cat = String(category || 'system');
      const keyTitle = meta?.requestId ? `${title || ''}#${meta.requestId}` : (title || '');
      const gate = notifyGate({ ...state.notifyState, now: Date.now() }, cat, keyTitle, 2000);
      state.notifyState = gate.state;
      if (!gate.fire) return false;
      const payload = {
        title: String(title || ''),
        body: String(body || ''),
        category: cat,
      };
      if (meta && meta.requestId) payload.requestId = String(meta.requestId);
      if (meta && meta.sessionId) payload.sessionId = String(meta.sessionId);
      track('notify', cat);
      return send(SHELL_METHODS.NOTIFY, payload);
    },
    enableNotifications() {
      return ['request', 'settings'].includes(state.info?.notificationAction) && send(SHELL_METHODS.ENABLE_NOTIFICATIONS, {});
    },
    speak(id) { return send(SHELL_METHODS.SPEAK, { id }); },
    cancelSpeech() { return send(SHELL_METHODS.CANCEL_SPEECH, {}); },
    scan() { return send(SHELL_METHODS.SCAN, {}); },
    vibrate(ms = 40) {
      if (send(SHELL_METHODS.VIBRATE, { ms: Number(ms) || 40 })) return true;
      try { if (win.navigator && win.navigator.vibrate) { win.navigator.vibrate(ms); return true; } } catch { /* noop */ }
      return false;
    },
    setSessionState(mode) { return send(SHELL_METHODS.SESSION, { mode: String(mode || 'idle') }); },
    /** 同步深浅外观与环境底色给 Android/iOS 原生状态栏、导航条与冷启动底色 */
    setTheme(info = {}) {
      const dark = info.dark === true;
      const bg = typeof info.bg === 'string' && /^#[0-9a-f]{6}$/i.test(info.bg) ? info.bg : (dark ? '#0d1926' : '#edf4fa');
      const palette = typeof info.palette === 'string' ? info.palette : 'sky';
      return send(SHELL_METHODS.SET_THEME, { dark, bg, palette });
    },
    openExternal(url) {
      if (typeof url !== 'string' || !/^https?:\/\//i.test(url)) return false;
      return send(SHELL_METHODS.OPEN_EXTERNAL, { url });
    },
    /** 键盘弹起时把可视高度报给壳（iOS 壳据此收 WKWebView 安全区） */
    reportInsets() {
      const vv = win.visualViewport;
      const height = vv ? Math.round(vv.height) : 0;
      return send(SHELL_METHODS.SET_INSETS, { viewportHeight: height });
    },
    getUpdateState() { return send(SHELL_METHODS.GET_UPDATE_STATE, {}); },
    checkUpdates() { return send(SHELL_METHODS.CHECK_UPDATES, {}); },
    downloadUpdate() { return send(SHELL_METHODS.DOWNLOAD_UPDATE, {}); },
    installUpdate() { return send(SHELL_METHODS.INSTALL_UPDATE, {}); },
    setUpdatePrefs(prefs = {}) {
      const out = {};
      if (typeof prefs.autoCheck === 'boolean') out.autoCheck = prefs.autoCheck;
      if (typeof prefs.autoDownload === 'boolean') out.autoDownload = prefs.autoDownload;
      if (typeof prefs.autoInstall === 'boolean') out.autoInstall = prefs.autoInstall;
      return send(SHELL_METHODS.SET_UPDATE_PREFS, out);
    },
  };

  // WindowLayoutInfo 给出窗口坐标。原生已让出的边距和居中容器起点各扣一次。
  function placeFold() {
    const fold = state.fold;
    if (!fold) return;
    const root = doc.documentElement;
    const put = (k, v) => root.style.setProperty('--fold-' + k, v + 'px');
    const edge = state.insets?.appliedByNative ? state.insets : null;
    const h = fold.hinge;
    const pad = 8;
    let axis = '';
    if (fold.hasHinge && fold.orientation === 'vertical') {
      const layout = doc.querySelector?.('.layout')?.getBoundingClientRect();
      const x = h.left - (edge?.rawLeft || 0);
      const start = layout?.left ?? 0;
      const end = layout?.right ?? win.innerWidth;
      // 离屏或旋转过渡期的旧折痕不可让内容列缩成零宽。
      if (x > start && (end == null || x + h.width < end)) {
        axis = 'vertical';
        const inset = layout ? pad : 0;
        put('left-w', Math.max(0, x - start - inset));
        put('hinge-w', h.width + 2 * inset);
        if (end != null) put('right-w', end - x - h.width - inset);
      }
    } else if (fold.hasHinge && fold.orientation === 'horizontal') {
      const y = h.top - (edge?.rawTop || 0);
      if (y > 140 && y + h.height + 140 < win.innerHeight) {
        axis = 'horizontal';
        put('top', y - pad);
        put('bottom', y + h.height + pad);
      }
    }
    if (axis) root.setAttribute('data-fold-hinge', axis);
    else {
      root.removeAttribute?.('data-fold-hinge');
      put('left-w', 0);
      put('hinge-w', 0);
    }
  }
  win.addEventListener?.('resize', placeFold);

  // 壳 → 页面回调表
  win.XIslandShellNative = {
    ready(raw) {
      const payload = parseNativeEvent(raw);
      state.info = normalizeShellInfo(payload);
      doc.documentElement.setAttribute('data-shell', state.info.platform);
      doc.documentElement.setAttribute('data-shell-version', String(state.info.version));
      track('ready', `${state.info.platform} v${state.info.version} notify=${state.info.supports.notify}`);
      onReady(state.info);
      return state.info;
    },
    speechResult(raw) {
      const payload = parseNativeEvent(raw) || {};
      const text = typeof payload.text === 'string' ? payload.text : '';
      track('speechResult', payload.ok ? 'ok' : (payload.error || 'empty'));
      const error = payload.ok && text ? '' : payload.error || '没听清，再说一次';
      if (error && !payload.id) return onToast(error);
      return onSpeech(text, payload.id, error);
    },
    insets(raw) {
      const payload = parseNativeEvent(raw) || {};
      const root = doc.documentElement;
      const numeric = value => Number.isFinite(Number(value)) && Number(value) >= 0 ? Number(value) : 0;
      state.insets = { appliedByNative: payload.appliedByNative === true };
      if (typeof payload.imeVisible === 'boolean') state.insets.imeVisible = payload.imeVisible;
      if (Number.isFinite(payload.textZoom) && payload.textZoom > 0) state.insets.textZoom = payload.textZoom;
      root.setAttribute('data-large-text', String(state.insets.textZoom >= 120));
      for (const side of ['top', 'right', 'bottom', 'left']) {
        const rawKey = 'raw' + side[0].toUpperCase() + side.slice(1);
        state.insets[side] = state.insets.appliedByNative ? 0 : numeric(payload[side]);
        state.insets[rawKey] = numeric(payload[rawKey] ?? payload[side]);
        root.style.setProperty('--shell-inset-' + side, state.insets[side] + 'px');
      }
      track('insets', `raw ${state.insets.rawTop ?? state.insets.top}/${state.insets.rawBottom ?? state.insets.bottom} native=${state.insets.appliedByNative}`);
      placeFold();
      return onInsets(state.insets);
    },
    back(raw) { return onBack(parseNativeEvent(raw) || {}); },
    scanResult(raw) {
      const payload = parseNativeEvent(raw) || {};
      if (typeof payload.error === 'string' && payload.error) {
        track('scanResult', 'error:' + payload.error);
        return onToast(payload.error);
      }
      const text = typeof payload.text === 'string' ? payload.text : '';
      track('scanResult', text ? 'ok' : 'empty');
      if (!text) return onToast('没扫到码，再对准一点');
      return onScan(text);
    },
    notifyTap(raw) {
      const payload = parseNativeEvent(raw) || {};
      const detail = {
        category: typeof payload.category === 'string' ? payload.category : 'system',
        title: typeof payload.title === 'string' ? payload.title : '',
        body: typeof payload.body === 'string' ? payload.body : '',
        requestId: typeof payload.requestId === 'string' ? payload.requestId : '',
        sessionId: typeof payload.sessionId === 'string' ? payload.sessionId : '',
      };
      track('notifyTap', detail.category);
      if (onNotifyTap) { onNotifyTap(detail); return true; }
      onToast(detail.body || detail.title || '来自 Mac 的提醒');
      return true;
    },
    log(raw) {
      const payload = parseNativeEvent(raw) || {};
      if (payload.message) {
        track('shellLog', String(payload.message));
        onToast(String(payload.message));
      }
      return true;
    },
    fold(raw) {
      const next = normalizeFoldState(parseNativeEvent(raw));
      state.fold = next;
      const root = doc.documentElement;
      root.setAttribute('data-fold-posture', next.posture);
      placeFold();
      track('fold', `${next.posture} ${next.orientation}${next.hasHinge ? ' w=' + next.hinge.width : ''}`);
      onFold(next);
      return next;
    },
    updateState(raw) {
      const payload = parseNativeEvent(raw) || {};
      state.update = payload;
      onUpdateState(payload);
      return payload;
    },
  };

  // 早期 WebKit 页面可能先发出 ready，随后才完成导航提交。握手是幂等查询。
  const intervals = [300, 900, 2500];
  function handshake(attempt) {
    if (state.info) return;
    send(SHELL_METHODS.READY, { title: doc.title });
    if (platform === 'ios' && attempt < intervals.length) {
      win.setTimeout?.(() => handshake(attempt + 1), intervals[attempt]);
    }
  }
  handshake(0);
  return api;
}

/** 可测的纯入口：给页面和单测共用一句话能力判断 */
export function describeShell(api) {
  if (!api || !api.available) return '浏览器模式：语音与后台通知按网页能力降级';
  const info = api.info || normalizeShellInfo(null);
  const caps = [
    info.supports.notify ? '通知开' : '通知关',
    info.supports.speak ? '语音' : '无语音',
    info.supports.scan ? '扫码' : '无扫码',
    info.supports.keepAlive ? '保活' : '仅常亮',
  ];
  return `原生 App · ${info.platform}${info.version ? ' v' + info.version : ''}（${caps.join(' · ')}）`;
}
