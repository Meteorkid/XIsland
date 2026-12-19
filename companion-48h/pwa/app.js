/* XIsland 手机查看端（PWA）— clean-room 单页实现。
   Bridge Protocol v2（../docs/bridge-protocol-v2.md）：审批决定签名信封、
   frame-chunk 重组 + 统一 ack、注入带 sessionId、Mixed Content 防护，
   纯逻辑在 bridge-v2.mjs。信令约定见 README.md：WebSocket 房间转发 SDP / ICE，
   应用消息（状态 / 审批 / 文字 / 帧）优先走 DataChannel，
   打不通时降级走信令通道的 app 信封（状态模式）。
   连接进度只报阶段与路径类型，绝不显示 IP / 端口 / candidate 原文。 */
import {
  signDecisionEnvelope, generateEd25519Identity, deriveHs256KeyBytes,
  probeSigningCapability, randomBytes,
  b64Encode, b64urlEncode, b64DecodeToBytes,
  FrameChunkReassembler, parseBinaryFrame,
  buildFrameAck, mixedContentGuard, MIXED_CONTENT_HINT, sameOriginWsUrl,
  normalizeGuestScopes, hasGuestScope, requiredScopesForDecision,
  describeGuestScopes, GUEST_SCOPE_LABELS, LEGACY_GUEST_SCOPES,
  makeHs256Record, readHs256KeyB64url, stripLegacySigningSecrets,
  createSigningKeyStore, loadStoredEd25519Identity,
  migrateLegacySigningIdentity,
} from './bridge-v2.mjs';
import { PathSelector, classifyCandidate, DEFAULT_STUN_SERVERS, PATH_LABELS as PROBE_LABELS } from './path-probe.mjs';
import {
  SETTINGS_KEY, QUALITY_PRESETS, PUSH_CATEGORIES, normalizeSettings, qualityPreset,
  shouldNotify, normalizeWindows, filterWindows, identityView, clampView, zoomAt,
  panBy, doubleTapView, KEY_ROWS, MODIFIER_KEYS, buildKeyEvent, interpretPadGesture,
} from './ui-logic.mjs';
import { initCompanionFeatures } from './features-ui.mjs';

const $ = (id) => document.getElementById(id);
const els = {
  pill: $('connPill'), pillText: $('connPillText'), dot: $('connDot'),
  stage: $('stage'), video: $('remoteVideo'), frameImg: $('frameImg'),
  stageEmpty: $('stageEmpty'), stageTitle: $('stageTitle'), stageHint: $('stageHint'),
  hud: $('stageHud'), chipMode: $('chipMode'), chipQuality: $('chipQuality'), chipPath: $('chipPath'),
  degraded: $('degradedBanner'), degradedText: $('degradedText'),
  progress: $('progress'),
  approvalList: $('approvalList'), approvalCount: $('approvalCount'),
  statusList: $('statusList'), statusUpdated: $('statusUpdated'),
  msgLog: $('msgLog'), composer: $('composer'), textInput: $('textInput'), sendHint: $('sendHint'),
  pairForm: $('pairForm'), inRoom: $('inRoom'), inToken: $('inToken'), inSignal: $('inSignal'),
  inRemember: $('inRemember'), btnDisconnect: $('btnDisconnect'),
  btnToggleFrame: $('btnToggleFrame'), btnMute: $('btnMute'),
  scanOverlay: $('scanOverlay'), scanVideo: $('scanVideo'), scanHint: $('scanHint'),
  toast: $('toast'), btnInstall: $('btnInstall'),
  stageMedia: $('stageMedia'), hudBottom: $('stageHudBottom'), chipWindow: $('chipWindow'),
  progressDetail: $('progressDetail'), gestureHint: $('gestureHint'),
  btnZoomIn: $('btnZoomIn'), btnZoomOut: $('btnZoomOut'), btnZoomReset: $('btnZoomReset'),
  windowGrid: $('windowGrid'), windowsNote: $('windowsNote'), windowSearch: $('windowSearch'),
  btnRefreshWindows: $('btnRefreshWindows'),
  touchpadCard: $('touchpadCard'), touchpad: $('touchpad'), touchpadDot: $('touchpadDot'),
  touchpadNote: $('touchpadNote'), padCursor: $('padCursor'),
  vkeyboard: $('vkeyboard'), vkMods: $('vkMods'), vkRows: $('vkRows'), vkNote: $('vkNote'),
  btnToggleKeyboard: $('btnToggleKeyboard'),
  vkModeDirect: $('vkModeDirect'), vkModeComposer: $('vkModeComposer'),
  setTouchpad: $('setTouchpad'), setHaptics: $('setHaptics'),
  qualitySeg: $('qualitySeg'), qualityHint: $('qualityHint'),
  pushMuteRows: $('pushMuteRows'), btnNotifyPerm: $('btnNotifyPerm'), notifyState: $('notifyState'),
  glassTint: $('glassTint'), glassTintValue: $('glassTintValue'),
  glassTintNote: $('glassTintNote'), btnGlassReset: $('btnGlassReset'),
  tabApprovalBadge: $('tabApprovalBadge'),
};

const LS_KEY = 'xisland-pwa-pairing-v1';
// 签名材料仅存本机，绝不发送（协议 v2.1）：Ed25519 私钥是不可导出
// CryptoKey，存 IndexedDB；这里只放 HS256 降级记录（带 downgrade
// 标注，且仅在确需降级时写）。旧版明文 PKCS8 在启动时迁移并清除。
const LS_SIGNING = 'xisland-pwa-signing-v1';
const PATH_LABELS = PROBE_LABELS; // lan/ipv6/stun/relay-chunk/state，只露类型+RTT
const pathSelector = new PathSelector(); // 首帧优先：state 起步，分片先出帧，直连通了再切
const STATE_META = {
  approval: { label: '待审批', icon: '✋', order: 0 },
  running: { label: '进行中', icon: '●', order: 1 },
  waiting: { label: '等待中', icon: '◐', order: 2 },
  failed: { label: '失败', icon: '✕', order: 3 },
  completed: { label: '已完成', icon: '✓', order: 4 },
  idle: { label: '空闲', icon: '○', order: 5 },
};

const S = {
  mode: 'idle', // idle | connecting | live | degraded | demo | error
  room: '', token: '', signal: '', iceServers: null,
  // companion-48h/signaling 约定：一次性令牌兑换 guestToken 后进 WS 房间
  pairingId: '', server: '', redeemPath: '', guestToken: '', wsPath: '',
  // guest token scope（v2.1）：null=本地直连不限；数组=房间配对授权
  // （view/approve/inject），redeem/welcome 以服务端下发为准，
  // 旧服务端无此字段时降级 ['view']。UI 与发送双重门禁，服务端与
  // mac-host 还会再验一遍，改这里骗不过它们。
  guestScopes: null,
  signalingMode: 'generic', // 'room' = signaling 服务约定；'generic' = 通用 join 房间兜底
  deviceFingerprint: '', hostFingerprint: '',
  // 本次配对注册的签名方式：'EdDSA'（公钥已随 redeem 注册）| 'HS256'（配对 token 派生）
  signingAlg: '', hs256KeyB64url: '',
  ws: null, wsOpen: false, joined: false, peerPresent: false,
  pc: null, dc: null, makingOffer: false, ignoreOffer: false,
  pendingIce: [], hasRemote: false, gotOffer: false,
  // host hello 上报的 WebRTC 能力：null=未知（旧 host），true=host 会主动
  // offer（查看端等它、别抢），false=host 未开启（别 offer，直接帧流降级）
  hostWebRTC: null,
  frameMode: false, lastFrameAt: 0, lastFrameUrl: '', frameSeq: -1,
  lastVideoTime: -1, lastVideoAdvanceAt: 0, videoLive: false,
  approvals: new Map(), statuses: new Map(),
  timers: {}, wsRetries: 0, manualClose: false, pathType: '',
  confirmArm: new Map(),
  // v2：最近活跃的代理会话（状态/审批/hello 上报），注入消息默认带它；
  // 审批决定永远用审批项自己的 sessionId，不用这个兜底值。
  activeSessionId: '',
  chunkReassembler: new FrameChunkReassembler({ timeoutMs: 3000 }),
  windows: [], selectedCaptureId: null, windowsLoading: false, lastWindowReqAt: 0,
  view: identityView(), stickyMods: new Set(),
  unsupported: { key: false, pointer: false },
  prevStatusStates: new Map(), padCursorPos: { x: .5, y: .5 },
};
/* v2.2 功能（口述草稿/附件/关注推送/设备管理）：UI 注入与消息路由
   在 features-ui.mjs，纯逻辑在 features-v22.mjs。 */
const companionFeatures = initCompanionFeatures({
  S, els, toast, addMessage, uid,
  sendControl: (kind, fields) => sendControl(kind, fields),
  sendControlLarge: (kind, payload) => sendControlLarge(kind, payload),
  hasScope: (scope) => hasGuestScope(S.guestScopes, scope),
  describeScopes: () => describeGuestScopes(S.guestScopes),
  upsertStatus: (item) => upsertStatus(item),
  renderStatuses: () => renderStatuses(),
});

let toastTimer = 0;
function toast(text, ms = 3200) {
  els.toast.textContent = text;
  els.toast.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { els.toast.hidden = true; }, ms);
}
function nowTime() {
  return new Date().toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit' });
}
function uid(prefix) {
  return prefix + '-' + Math.random().toString(36).slice(2, 9);
}

/* ---------- 设置（本机持久化；触控板默认关） ---------- */
const settings = (() => {
  try { return normalizeSettings(JSON.parse(localStorage.getItem(SETTINGS_KEY) || 'null')); }
  catch { return normalizeSettings(null); }
})();
function saveSettings() {
  try { localStorage.setItem(SETTINGS_KEY, JSON.stringify(settings)); } catch { /* 私密模式忽略 */ }
}
function buzz(ms = 40) {
  if (settings.haptics && navigator.vibrate) navigator.vibrate(ms);
}
/* 分类静音只关提醒（震动/系统通知），内容永远照常渲染。 */
function notify(category, title, body) {
  if (!shouldNotify(settings, category)) return;
  buzz(category === 'approval' ? 70 : 35);
  if (document.hidden && 'Notification' in window && Notification.permission === 'granted') {
    try { new Notification(title, { body, tag: 'xisland-' + category }); } catch { /* iOS 需主屏 App */ }
  }
}

/* ---------- 连接进度（只报阶段 + 路径类型） ---------- */
function setStep(step, cls) {
  const li = els.progress.querySelector(`[data-step="${step}"]`);
  if (!li) return;
  li.classList.remove('is-active', 'is-done', 'is-failed');
  if (cls) li.classList.add(cls);
  if (cls === 'is-active') li.setAttribute('aria-current', 'step');
  else li.removeAttribute('aria-current');
  if (cls === 'is-active' && STEP_DETAIL[step]) setProgressDetail(STEP_DETAIL[step]);
}
const STEP_DETAIL = {
  pair: '正在兑换配对…', signal: '正在进信令房间…',
  negotiate: '正在协商画面通道…', media: '等第一帧画面…',
};
function setProgressDetail(text) { els.progressDetail.textContent = text; }
function resetProgress() {
  ['pair', 'signal', 'negotiate', 'media', 'path'].forEach((s) => setStep(s, ''));
  els.chipPath.textContent = '路径 · 未知';
  setProgressDetail('尚未连接。进度只显示阶段、路径类型与延迟，不显示地址或编号。');
  S.pathType = '';
}
function setPill(kind, text) {
  els.dot.className = 'dot dot-' + kind;
  els.pillText.textContent = text;
}
function setPathType(type, rttMs = null) {
  if (!type) return;
  const cur = pathSelector.report(type, rttMs);
  S.pathType = cur.kind;
  const ui = pathSelector.uiState(); // 只有类型与 RTT，绝无 IP/编号
  els.chipPath.textContent = '路径 · ' + ui.text;
  setProgressDetail('当前路径：' + ui.text + '（只显示类型与延迟）');
  setStep('path', cur.kind === 'state' ? 'is-active' : 'is-done');
}
function failPathType(type) {
  const cur = pathSelector.fail(type);
  S.pathType = cur.kind;
  const ui = pathSelector.uiState();
  els.chipPath.textContent = '路径 · ' + ui.text;
  setProgressDetail('当前路径：' + ui.text + '（只显示类型与延迟）');
}

/* ---------- 配对解析：URL / xisland:// / JSON / 查询串 ---------- */
function parsePairingText(raw) {
  const text = String(raw || '').trim();
  if (!text) return null;
  if (text.startsWith('{')) {
    try {
      const j = JSON.parse(text);
      return normalizePairing(j);
    } catch { return null; }
  }
  try {
    const url = new URL(text.replace(/^xisland:\/\//i, 'https://pair.local/'));
    const q = new URLSearchParams(url.search);
    const h = new URLSearchParams(url.hash.replace(/^#/, ''));
    const get = (k) => q.get(k) || h.get(k) || '';
    const out = normalizePairing({
      room: get('room') || get('roomId'),
      pairingId: get('pairingId'),
      token: get('token') || get('code'),
      signal: get('signal') || get('ws') || get('signaling'),
      server: get('server'),
      redeemPath: get('redeemPath'),
    });
    if (out.room || out.token || out.pairingId) return out;
  } catch { /* fall through */ }
  if (text.includes('=')) {
    const q = new URLSearchParams(text.replace(/^[#?]/, ''));
    const out = normalizePairing({
      room: q.get('room') || q.get('roomId') || '',
      token: q.get('token') || q.get('code') || '',
      signal: q.get('signal') || q.get('ws') || '',
    });
    if (out.room || out.token) return out;
  }
  // 形如 room:token 的短码
  const m = text.match(/^([A-Za-z0-9_-]{3,64})[:：]([A-Za-z0-9._~-]{4,256})$/);
  if (m) return { room: m[1], token: m[2], signal: '' };
  return null;
}
function normalizePairing(j) {
  const out = {
    room: String(j.room || j.roomId || '').trim(),
    pairingId: String(j.pairingId || '').trim(),
    token: String(j.token || j.code || '').trim(),
    signal: String(j.signal || j.ws || j.signaling || j.signalingUrl || '').trim(),
    server: String(j.server || '').trim(),
    redeemPath: String(j.redeemPath || '').trim(),
    guestToken: String(j.guestToken || '').trim(),
    wsPath: String(j.wsPath || '').trim(),
    deviceFingerprint: String(j.deviceFingerprint || '').trim(),
    signingAlg: String(j.signingAlg || '').trim(),
    hs256KeyB64url: String(j.hs256KeyB64url || '').trim(),
    guestScopes: Array.isArray(j.guestScopes) ? j.guestScopes : undefined,
  };
  if (Array.isArray(j.iceServers)) out.iceServers = j.iceServers;
  return out;
}
function applyPairing(p) {
  if (!p) return false;
  if (p.pairingId) { S.pairingId = p.pairingId; els.inRoom.value = p.pairingId; }
  else if (p.room) els.inRoom.value = p.room;
  if (p.token) els.inToken.value = p.token;
  if (p.server) { S.server = p.server; els.inSignal.value = p.server; }
  else if (p.signal) els.inSignal.value = p.signal;
  if (p.redeemPath) S.redeemPath = p.redeemPath;
  if (p.guestToken) S.guestToken = p.guestToken;
  if (p.wsPath) S.wsPath = p.wsPath;
  if (p.deviceFingerprint) S.deviceFingerprint = p.deviceFingerprint;
  if (p.signingAlg) S.signingAlg = p.signingAlg;
  if (p.hs256KeyB64url) S.hs256KeyB64url = p.hs256KeyB64url;
  if (Array.isArray(p.guestScopes)) {
    S.guestScopes = normalizeGuestScopes(p.guestScopes) || [...LEGACY_GUEST_SCOPES];
  }
  if (p.iceServers) S.iceServers = p.iceServers;
  return Boolean(p.room || p.token || p.pairingId);
}
function savePairing() {
  if (!els.inRemember.checked) { localStorage.removeItem(LS_KEY); return; }
  try {
    localStorage.setItem(LS_KEY, JSON.stringify({
      room: S.room || els.inRoom.value.trim(),
      // 一次性令牌兑换后即失效，只存 guestToken 以便 24h 内重连
      token: S.guestToken ? '' : els.inToken.value.trim(),
      signal: els.inSignal.value.trim(),
      server: S.server, guestToken: S.guestToken, wsPath: S.wsPath,
      pairingId: S.pairingId, // v2.2 设备列表标本机用，非密钥
      // 指纹不是密钥，存下来保证重连后签名 kid 不变（kid=指纹前 16 位）
      deviceFingerprint: S.deviceFingerprint,
      signingAlg: S.signingAlg,
      // HS256 降级密钥不再进配对记录（最小暴露）：只在确需降级时
      // 带标注存签名记录，见 redeemPairing。scope 不是密钥，可存。
      ...(Array.isArray(S.guestScopes) ? { guestScopes: S.guestScopes } : {}),
    }));
  } catch { /* 私密模式下忽略 */ }
}
function loadSavedPairing() {
  try {
    const raw = localStorage.getItem(LS_KEY);
    if (!raw) return false;
    const p = JSON.parse(raw);
    // 旧版把 HS256 派生密钥明文存在配对记录里：搬到带降级标注的
    // 签名记录，并把配对记录重写干净（私钥字段同理，一并剔除）。
    if (p.hs256KeyB64url || p.edPrivatePkcs8) {
      if (p.hs256KeyB64url && !S.hs256KeyB64url) S.hs256KeyB64url = p.hs256KeyB64url;
      try {
        const saved = readSigningRecord() || {};
        if (p.hs256KeyB64url && !readHs256KeyB64url(saved)) {
          saved.hs256 = makeHs256Record(p.hs256KeyB64url);
          // 已存配对即勾过记住：直接写 local，不走 signingStorage()
          // （此时复选框还没恢复勾选，会误写 session 并删 local 记录）
          localStorage.setItem(LS_SIGNING,
            JSON.stringify(stripLegacySigningSecrets(saved)));
        }
        const { hs256KeyB64url, edPrivatePkcs8, edPublicSpki, ...clean } = p;
        localStorage.setItem(LS_KEY, JSON.stringify(clean));
      } catch { /* 清理尽力而为 */ }
    }
    if (applyPairing(p)) { els.inRemember.checked = true; return true; }
  } catch { /* ignore */ }
  return false;
}
function defaultSignalUrl() {
  // 同源模式（mac-host 托管）默认连 location.host 的 /ws，协议随页面
  return sameOriginWsUrl(location);
}
// Mixed Content 防护：HTTPS 页面禁止 ws:// / http:// 局域网直连，
// 拦截并提示改用 mac-host 同源入口或 wss 信令（不回显地址）。
function guardTargetUrl(url) {
  const verdict = mixedContentGuard(location.protocol, url);
  if (verdict.ok) return true;
  failConnect(verdict.reason === 'mixed-content'
    ? MIXED_CONTENT_HINT
    : '信令地址不对，检查一下 signal 那一栏');
  return false;
}
function normalizeSignalUrl(raw) {
  let s = String(raw || '').trim();
  if (!s) return defaultSignalUrl();
  if (/^https:\/\//i.test(s)) s = 'wss://' + s.slice(8);
  else if (/^http:\/\//i.test(s)) s = 'ws://' + s.slice(7);
  else if (!/^wss?:\/\//i.test(s)) s = (location.protocol === 'https:' ? 'wss://' : 'ws://') + s;
  return s;
}

/* ---------- 发送：信令 / 应用消息 ---------- */
function wsSend(obj) {
  if (S.ws && S.ws.readyState === WebSocket.OPEN) {
    S.ws.send(JSON.stringify(obj));
    return true;
  }
  return false;
}
function sendSignal(type, fields) {
  if (S.signalingMode === 'room') {
    // companion-48h/signaling 约定：{type:'signal', kind, id, payload}
    const kind = type === 'offer' ? 'sdp-offer'
      : type === 'answer' ? 'sdp-answer' : 'ice-candidate';
    const payload = type === 'ice' ? (fields.candidate || {}) : (fields.sdp || {});
    return wsSend({ type: 'signal', kind, id: uid(kind), payload });
  }
  // 通用兜底：type 用 offer/answer/ice，kind 做镜像字段。
  return wsSend(Object.assign({
    type, kind: type === 'ice' ? 'ice' : 'sdp',
    room: S.room, roomId: S.room, from: 'viewer', to: 'host', role: 'viewer',
  }, fields));
}
function sendApp(payload) {
  const sessionId = payload.sessionId || S.activeSessionId || undefined;
  const body = Object.assign({}, payload, {
    type: payload.kind, ts: payload.ts || Date.now(),
    ...(sessionId ? { sessionId } : {}),
  });
  if (S.dc && S.dc.readyState === 'open') {
    try { S.dc.send(JSON.stringify(body)); return 'datachannel'; } catch { /* fall back */ }
  }
  if (S.signalingMode === 'room') {
    // signaling 状态降级通道：{type:'status', kind, id, payload}，payload 上限 8KB。
    // 服务端转发时会剥掉顶层字段，sessionId 必须留在 payload 里（body 已带）。
    const p = Object.assign({}, body);
    if (new Blob([JSON.stringify(p)]).size > 7500) {
      toast('这条太长，状态通道发不出去，缩短一点');
      return '';
    }
    if (wsSend({ v: 2, type: 'status', kind: 'notice', id: uid('notice'), sessionId, ts: body.ts, payload: p })) {
      return 'signaling';
    }
    return '';
  }
  if (wsSend({ type: 'app', room: S.room, roomId: S.room, from: 'viewer', to: 'host', payload: body })) {
    return 'signaling';
  }
  return '';
}
/* v2 统一信封发送：DataChannel / 本地 WS 直连发原生 {v:2,type,kind,id,sessionId,ts,payload}；
   经 signaling 房间降级时服务端只放行 status 且剥顶层字段，故包成
   {type:'status',kind:roomKind,payload:<完整 v2 消息或其 payload>}，
   sessionId 与签名信封都在 payload 内，host 解包即得 v2 原文。 */
function sendV2(msg, roomKind = 'notice', roomPayload = null) {
  if (S.dc && S.dc.readyState === 'open') {
    try { S.dc.send(JSON.stringify(msg)); return 'datachannel'; } catch { /* fall back */ }
  }
  if (S.signalingMode === 'room') {
    const p = roomPayload || msg;
    if (new Blob([JSON.stringify(p)]).size > 7500) {
      toast('这条太长，状态通道发不出去，缩短一点');
      return '';
    }
    if (wsSend({
      v: 2, type: 'status', kind: roomKind, id: msg.id,
      sessionId: msg.sessionId, ts: msg.ts, payload: p,
    })) return 'signaling';
    return '';
  }
  // 本地 WS（mac-host 同源直连）/ 通用房间：原生 v2 信封
  if (wsSend(msg)) return 'signaling';
  return '';
}
/* v2.2 大载荷 control（附件分片 ~44KB/片）：绕过状态通道 8KB 上限，
   房间模式直发 control 信封（signaling 已白名单 + 独立速率桶），
   DataChannel/本地 WS 发原生 v2 信封。 */
function sendControlLarge(kind, payload) {
  const msg = {
    v: 2, type: 'control', kind, id: uid(kind),
    sessionId: (payload && payload.sessionId) || S.activeSessionId || undefined,
    ts: Date.now(), payload,
  };
  if (S.dc && S.dc.readyState === 'open') {
    try { S.dc.send(JSON.stringify(msg)); return 'datachannel'; } catch { /* fall back */ }
  }
  if (wsSend(msg)) return 'signaling';
  return '';
}
function sendFrameAck(meta) {
  if (!meta || (meta.seq == null && !meta.id)) return '';
  const ack = buildFrameAck(meta);
  // ack 本身即统一形状；房间降级时整包进 notice payload，不丢字段
  return sendV2(ack, 'notice', ack);
}
async function sendApprovalDecision(approval, kind, extra = {}) {
  // scope 门禁（v2.1）：approve 必备，带 text 的 answer/modify 还要
  // inject。本地直连 guestScopes=null 不限；房间配对按授权拦截，
  // 服务端与 mac-host 还会再验，这里只是不让用户白点。
  for (const scope of requiredScopesForDecision(kind, extra)) {
    if (!hasGuestScope(S.guestScopes, scope)) {
      throw new Error('这次配对没有「' + (GUEST_SCOPE_LABELS[scope] || scope)
        + '」权限（当前：' + describeGuestScopes(S.guestScopes)
        + '），在 Mac 上重新配对并授权后再试');
    }
  }
  // payload 原样回传 requestId/sessionId，决定不得落到别的会话
  const payload = {
    requestId: approval.requestId,
    ...(approval.sessionId ? { sessionId: approval.sessionId } : {}),
    kind,
    ...(extra.params !== undefined ? { params: extra.params } : {}),
    ...(extra.text !== undefined ? { text: extra.text } : {}),
  };
  // 签名材料：优先已注册的 Ed25519 私钥（公钥随 redeem 注册，host 从配对状态取）；
  // 兜底 HS256 密钥由配对二维码 token 派生（host 创建配对时已知）。
  // guestToken 不作派生材料：host 从不见 guestToken（服务端只存哈希）。
  const identity = S.signingAlg === 'EdDSA' ? await loadSigningIdentity() : null;
  // 私钥必须是配对时注册公钥对应的那把（存量或本次 redeem 注册的），
  // 新生成的身份没注册过，签了 host 也验不过——直接提示重新配对。
  // 非安全上下文（局域网 HTTP）无 WebCrypto：Ed 私钥在手也签不了，
  // 自动落 HS256（纯 JS，host 侧 HS256 路径始终可用）。
  // HS256 降级密钥：内存优先，其次带标注的签名记录（旧扁平字段兼容读）
  if (!S.hs256KeyB64url) S.hs256KeyB64url = readHs256KeyB64url(readSigningRecord());
  const hs256KeyBytes = S.hs256KeyB64url ? b64DecodeToBytes(S.hs256KeyB64url) : undefined;
  const useEd = S.signingAlg === 'EdDSA' && identity && identity.privateKey
    && (identity.fromStorage || identity.registered)
    && Boolean(globalThis.crypto?.subtle);
  if (S.signingAlg === 'EdDSA' && !useEd && !hs256KeyBytes && !S.token) {
    throw new Error('本机签名私钥丢了，重新扫码配对后再审批');
  }
  if (!useEd && !hs256KeyBytes && !S.token) {
    throw new Error('没有可用的签名材料，重新扫码配对后再审批');
  }
  const { envelope } = await signDecisionEnvelope(payload, {
    deviceFingerprint: S.deviceFingerprint,
    forceAlg: useEd ? 'EdDSA' : 'HS256',
    // 不可导出 CryptoKey 直接签名，私钥字节从不出现在 JS 里
    ed25519PrivateKey: useEd ? identity.privateKey : undefined,
    hs256KeyBytes,
    pairingToken: S.token || undefined,
  });
  const msg = {
    v: 2, type: 'approval', kind: 'decision', id: uid('decision'),
    sessionId: approval.sessionId || undefined, ts: Date.now(),
    payload: envelope,
  };
  // 房间降级 payload：签名信封 + 明文字段镜像（host 验签后以信封 payload 为准）
  const roomPayload = {
    requestId: payload.requestId,
    ...(payload.sessionId ? { sessionId: payload.sessionId } : {}),
    kind,
    decision: kind === 'approve' ? 'approved' : kind === 'deny' ? 'denied' : kind,
    envelope,
  };
  return sendV2(msg, 'approval-result', roomPayload);
}
/* 窗口/画质/按键/指针等 control：v2 信封，房间降级整包进
   status/control，signaling 按 nested kind 做 scope 门禁。 */
function sendControl(kind, fields = {}) {
  const msg = {
    v: 2, type: 'control', kind, id: uid(kind),
    sessionId: S.activeSessionId || undefined, ts: Date.now(),
    payload: { ...fields },
  };
  return sendV2(msg, 'control', msg);
}
function sendInjectText(text, opts = {}) {
  if (!hasGuestScope(S.guestScopes, 'inject')) {
    toast('这次配对没有「注入」权限（当前：' + describeGuestScopes(S.guestScopes)
      + '），在 Mac 上重新配对并授权后再发', 4500);
    return '';
  }
  const sessionId = S.activeSessionId || undefined;
  const extra = {
    ...(opts.mode ? { mode: opts.mode } : {}),
    ...(opts.submit != null ? { submit: opts.submit } : {}),
  };
  const msg = {
    v: 2, type: 'control', kind: 'injectText', id: uid('inject'),
    sessionId, ts: Date.now(),
    payload: { text, ...extra, ...(sessionId ? { sessionId } : {}) },
  };
  return sendV2(msg, 'notice', {
    v: 2, type: 'control', kind: 'injectText', id: msg.id, ts: msg.ts,
    text, ...extra, ...(sessionId ? { sessionId } : {}),
  });
}

/* ---------- 窗口列表 / 画质 ---------- */
function requestWindows(force = false) {
  if (S.mode === 'demo') { renderWindows(); return; }
  if (!hasGuestScope(S.guestScopes, 'view')) return;
  const now = Date.now();
  if (!force && now - S.lastWindowReqAt < 1500) return; // hello 已触发一次，别叠发
  S.lastWindowReqAt = now;
  S.windowsLoading = true;
  renderWindows();
  if (!sendControl('listWindows')) S.windowsLoading = false;
}
function applyQuality(send = true) {
  const q = qualityPreset(settings);
  els.qualityHint.textContent = q.label + '：' + q.hint + '。帧率立即生效，宽度在下次选窗时生效。';
  els.qualitySeg.querySelectorAll('[data-quality]').forEach((b) =>
    b.setAttribute('aria-pressed', String(b.dataset.quality === settings.quality)));
  if (send && S.mode !== 'demo' && hasGuestScope(S.guestScopes, 'view')) {
    sendControl('setQuality', { fps: q.fps });
  }
}
function selectWindow(win) {
  S.selectedCaptureId = win.captureId;
  renderWindows();
  updateWindowChip();
  buzz(25);
  if (S.mode === 'demo') { drawDemoFrame(win); toast('演示：已切到「' + win.title + '」'); return; }
  if (!hasGuestScope(S.guestScopes, 'view')) { toast('这次配对没有「查看」权限'); return; }
  const q = qualityPreset(settings);
  const via = sendControl('startCapture', {
    windowID: win.captureId, maxWidth: q.maxWidth, fps: q.fps,
  });
  toast(via ? '正在切到「' + win.title + '」…' : '还没连上，先配对连接');
}
function updateWindowChip() {
  const win = S.windows.find((w) => String(w.captureId) === String(S.selectedCaptureId));
  els.chipWindow.hidden = !win;
  if (win) els.chipWindow.textContent = win.appName + ' · ' + win.title;
}
/* 缩略图占位 tone：按 appName+title 确定性 hash 分 6 种（v3.7），
   同一窗口每次同色、四卡不雷同；真实截图覆盖后无影响 */
function thumbToneClass(win) {
  const s = String(win.appName || '') + '\n' + String(win.title || '');
  let h = 0;
  for (let i = 0; i < s.length; i += 1) h = (h * 31 + s.charCodeAt(i)) >>> 0;
  return 'thumb-tone-' + (h % 6);
}
function renderWindows() {
  const list = filterWindows(S.windows, els.windowSearch.value);
  els.windowsNote.textContent = S.windows.length
    ? S.windows.length + ' 个窗口' + (S.mode === 'demo' ? '（演示）' : '') : '';
  els.windowGrid.innerHTML = '';
  if (S.windowsLoading && !S.windows.length) {
    for (let i = 0; i < 4; i += 1) {
      const sk = document.createElement('div');
      sk.className = 'window-skeleton';
      els.windowGrid.appendChild(sk);
    }
    return;
  }
  if (!list.length) {
    const note = document.createElement('p');
    note.className = 'empty-note';
    note.textContent = S.windows.length
      ? '没有匹配的窗口，换个关键词试试。'
      : (S.mode === 'idle' || S.mode === 'error')
        ? '配对后，Mac 上可看的窗口会列在这里，点一个就切过去看。'
        : '暂时没拿到窗口列表。确认 Mac 已给屏幕录制权限，再点刷新。';
    els.windowGrid.appendChild(note);
    return;
  }
  for (const win of list) {
    const card = document.createElement('button');
    card.type = 'button';
    card.className = 'window-card'
      + (String(win.captureId) === String(S.selectedCaptureId) ? ' is-selected' : '');
    const selected = String(win.captureId) === String(S.selectedCaptureId);
    card.setAttribute('aria-pressed', selected ? 'true' : 'false');
    card.setAttribute('aria-label', (selected ? '正在看：' : '查看窗口：') + win.appName + ' ' + win.title);
    const thumb = document.createElement('div');
    thumb.className = 'window-thumb ' + thumbToneClass(win);
    thumb.style.aspectRatio = String(win.aspect);
    const dots = document.createElement('span');
    dots.className = 'window-dots';
    dots.innerHTML = '<i></i><i></i><i></i>';
    const ini = document.createElement('span');
    ini.className = 'window-initials';
    ini.textContent = win.initials;
    thumb.append(dots, ini);
    if (String(win.captureId) === String(S.selectedCaptureId)) {
      const live = document.createElement('span');
      live.className = 'window-live';
      live.textContent = '正在看';
      thumb.appendChild(live);
    }
    const title = document.createElement('div');
    title.className = 'window-title';
    title.textContent = win.title;
    const meta = document.createElement('div');
    meta.className = 'window-meta';
    meta.textContent = win.appName + ' · ' + win.width + '×' + win.height
      + (win.onScreen ? '' : ' · 不在当前屏');
    card.append(thumb, title, meta);
    card.addEventListener('click', () => selectWindow(win));
    els.windowGrid.appendChild(card);
  }
}
function handleWindows(list) {
  S.windowsLoading = false;
  S.windows = normalizeWindows(list);
  if (S.selectedCaptureId != null
      && !S.windows.some((w) => String(w.captureId) === String(S.selectedCaptureId))) {
    S.selectedCaptureId = null;
  }
  renderWindows();
  updateWindowChip();
}

/* ---------- 虚拟键盘 / 触控板发送 ---------- */
function markUnsupported(kind) {
  if (S.unsupported[kind]) return;
  S.unsupported[kind] = true;
  const note = kind === 'key' ? els.vkNote : els.touchpadNote;
  note.hidden = false;
  note.textContent = kind === 'key'
    ? '当前 Mac 端还不支持特殊按键注入，文本键和下方发送照常可用。'
    : '当前 Mac 端还不支持指针注入，触控板先留作界面预览。';
}
function sendKeyEvent(ev, label) {
  buzz(18);
  if (S.mode === 'demo') { addMessage('sys', '演示按键：' + label); return; }
  if (!hasGuestScope(S.guestScopes, 'inject')) {
    toast('这次配对没有「注入」权限（当前：' + describeGuestScopes(S.guestScopes) + '）', 4000);
    return;
  }
  if (ev.kind === 'text') {
    if (!settings.keyboardDirect) {
      els.textInput.value += ev.text;
      els.textInput.focus();
      return;
    }
    if (!sendInjectText(ev.text, { mode: 'type', submit: false })) toast('还没连上，先配对连接');
    return;
  }
  if (!settings.keyboardDirect && !ev.modifiers.length && ev.key.length === 1) {
    els.textInput.value += ev.key;
    return;
  }
  if (S.unsupported.key) { toast('当前 Mac 端还不支持特殊按键注入', 3200); return; }
  if (!sendControl('injectKey', { key: ev.key, modifiers: ev.modifiers })) {
    toast('还没连上，先配对连接');
  }
}
function sendPointer(action) {
  if (S.mode === 'demo') return; // 演示光标本地动，不发任何地方
  if (!hasGuestScope(S.guestScopes, 'inject')) return;
  if (S.unsupported.pointer) return;
  sendControl('pointer', action);
}

/* ---------- 连接主流程 ---------- */
/* 签名身份（协议 v2.1）：Ed25519 私钥不可导出，以 CryptoKey 存
   IndexedDB；公钥 SPKI 经 redeem 的 devicePublicKey 注册，host 从
   配对状态取公钥验签，kid=deviceFingerprint 前 16 位。旧版
   localStorage 明文 PKCS8 启动即迁移进 IndexedDB 并清除明文。
   IndexedDB 不可用（非安全上下文等）时身份只留内存，绝不回退
   明文落盘；Ed25519 不可用返回 null，落 HS256 降级。 */
let signingIdentityPromise = null;
const signingKeyStore = createSigningKeyStore();
function safeStorage(name) {
  try { return window[name]; } catch { return null; }
}
/* HS256 降级记录与配对同待遇：勾了「记住」才落 localStorage，
   否则只进 sessionStorage，关标签页即清。读时两处都查。 */
function signingStorage() {
  return els.inRemember && els.inRemember.checked ? localStorage : sessionStorage;
}
function readSigningRecord() {
  try {
    const raw = localStorage.getItem(LS_SIGNING) || sessionStorage.getItem(LS_SIGNING);
    const parsed = raw ? JSON.parse(raw) : null;
    return parsed && typeof parsed === 'object' ? parsed : null;
  } catch { return null; }
}
function writeSigningRecord(record) {
  const cleaned = stripLegacySigningSecrets(record);
  if (Object.keys(cleaned).length) {
    signingStorage().setItem(LS_SIGNING, JSON.stringify(cleaned));
  } else {
    signingStorage().removeItem(LS_SIGNING);
  }
  if (signingStorage() === sessionStorage) {
    try { localStorage.removeItem(LS_SIGNING); } catch { /* ignore */ }
  }
}
let signingMigrationPromise = null;
function ensureSigningMigration() {
  if (!signingMigrationPromise) {
    signingMigrationPromise = migrateLegacySigningIdentity({
      local: safeStorage('localStorage'),
      session: safeStorage('sessionStorage'),
      storageKey: LS_SIGNING,
      keyStore: signingKeyStore,
    }).catch(() => null);
  }
  return signingMigrationPromise;
}
function loadSigningIdentity() {
  if (!signingIdentityPromise) {
    signingIdentityPromise = (async () => {
      const migration = await ensureSigningMigration();
      const stored = await loadStoredEd25519Identity(signingKeyStore);
      if (stored) return stored;
      if (migration && migration.identity) return migration.identity;
      try {
        const identity = await generateEd25519Identity();
        // 勾了记住才持久化到 IndexedDB；没勾只留内存，关页即弃，
        // 下次配对重新生成并注册新公钥。
        if (els.inRemember && els.inRemember.checked) {
          try {
            await signingKeyStore.put(identity);
            identity.storedIn = 'indexeddb';
          } catch { /* 私密模式存不下：本次会话内仍可用，重连需重新配对 */ }
        }
        return identity;
      } catch {
        return null; // WebCrypto 无 Ed25519 / 非安全上下文
      }
    })();
  }
  return signingIdentityPromise;
}
async function generateDevicePublicKey(identity) {
  // Ed25519 公钥 SPKI DER，标准 base64（沿用 devicePublicKey 既有格式）
  if (identity) return b64Encode(identity.publicSpki);
  try {
    const pair = await crypto.subtle.generateKey(
      { name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
    return b64Encode(new Uint8Array(await crypto.subtle.exportKey('spki', pair.publicKey)));
  } catch {
    // 非安全上下文拿不到 WebCrypto：退化为不透明设备标识（服务只登记不验真）
    return b64Encode(randomBytes(32));
  }
}
async function redeemPairing() {
  const base = (S.server || location.origin).replace(/\/+$/, '');
  const path = S.redeemPath || ('/v1/pairings/' + encodeURIComponent(S.pairingId) + '/redeem');
  // 先探测签名能力、预派生 HS256 密钥，再兑换一次性令牌：
  // 局域网 HTTP 非安全上下文无 WebCrypto 时走纯 JS HS256；
  // 探测不过直接中止，令牌不烧，用户换入口还能再扫同一码。
  const probe = await probeSigningCapability();
  if (!probe.ok) {
    throw new Error('这台手机当前浏览器签不了名（配对码还没用，不用换新码）：换系统浏览器打开本页，或改走 HTTPS 入口再扫');
  }
  const hs256KeyB64url = b64urlEncode(await deriveHs256KeyBytes(S.token));
  // Ed25519 只在探测确认可用时才注册公钥；否则注册了也签不了
  const identity = probe.ed25519 ? await loadSigningIdentity() : null;
  const devicePublicKey = await generateDevicePublicKey(identity);
  let res;
  try {
    res = await fetch(base + path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ token: S.token, deviceName: 'XIsland PWA', devicePublicKey }),
    });
  } catch {
    throw new Error('配对服务连不上：确认信令服务地址可达');
  }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const code = data && data.error && data.error.code;
    const friendly = {
      expired: '配对码已过期，在 Mac 上重新生成再扫',
      already_redeemed: '这个配对码已经用过了，在 Mac 上重新生成再扫',
      cancelled: '这次配对已被取消，在 Mac 上重新生成再扫',
      invalid_token: '令牌不对，重新扫码试试',
      rate_limited: '尝试太频繁，稍等一分钟再试',
    }[code];
    throw new Error(friendly || ('配对失败（' + res.status + '）'));
  }
  S.room = String(data.roomId || '');
  S.guestToken = String(data.guestToken || '');
  S.wsPath = String(data.wsPath || '');
  S.deviceFingerprint = (data.device && data.device.fingerprint) || '';
  S.hostFingerprint = (data.host && data.host.fingerprint) || '';
  if (!S.room || !S.guestToken) throw new Error('配对响应不完整，重新扫码试试');
  // scope 以 redeem 下发为准（host 建配对时授权）；旧服务端不下发
  // 时降级最小权限 view，不默认全权。
  S.guestScopes = normalizeGuestScopes(data.guestScopes) || [...LEGACY_GUEST_SCOPES];
  // 记录本次配对注册的签名方式：Ed25519 公钥已注册；否则 HS256 降级。
  // HS256 派生密钥最小暴露：安全上下文且 Ed 身份可用时只留内存、
  // 不落盘（同源脚本偷不到对称密钥）；非安全上下文/无 Ed 时才带
  // downgrade 标注落签名记录，否则重连后签不了名。
  // token 本身一次性兑换后即失效，不落盘。
  S.signingAlg = identity ? 'EdDSA' : 'HS256';
  if (identity) identity.registered = true;
  S.hs256KeyB64url = hs256KeyB64url;
  try {
    const saved = readSigningRecord() || {};
    if (!identity || !globalThis.crypto?.subtle) {
      saved.hs256 = makeHs256Record(hs256KeyB64url);
    } else {
      delete saved.hs256;
    }
    writeSigningRecord(saved);
  } catch { /* 存不下则仅本次会话可用 */ }
  addMessage('sys', '本次配对权限：' + describeGuestScopes(S.guestScopes)
    + (S.signingAlg === 'HS256' ? '；签名走 HS256 降级（当前入口不支持 Ed25519）' : ''));
  // 指纹不进 UI（进度/消息不露编号）；配对信任靠扫码当面完成。
}
function roomWsUrl() {
  const base = (S.server || location.origin)
    .replace(/^https:\/\//i, 'wss://').replace(/^http:\/\//i, 'ws://').replace(/\/+$/, '');
  const path = S.wsPath || ('/v1/rooms/' + encodeURIComponent(S.room) + '/ws');
  const sep = path.includes('?') ? '&' : '?';
  return base + path + sep + 'token=' + encodeURIComponent(S.guestToken);
}
async function connect() {
  const roomInput = els.inRoom.value.trim();
  const token = els.inToken.value.trim();
  const signalInput = els.inSignal.value.trim();
  const looksLikeServer = /^https?:\/\//i.test(signalInput) && !/\/ws(\?|$)/.test(signalInput);
  const useRoom = Boolean(S.guestToken || S.pairingId || looksLikeServer);
  if (!roomInput || (!token && !S.guestToken)) { toast('先扫码，或填配对 ID 和令牌'); return; }
  disconnect(false);
  S.manualClose = false;
  S.token = token;
  S.signalingMode = useRoom ? 'room' : 'generic';
  if (useRoom) {
    if (looksLikeServer) S.server = signalInput;
    if (!S.server) S.server = location.origin;
    if (!S.guestToken && !S.pairingId) S.pairingId = roomInput;
    if (S.guestToken && !S.room) S.room = roomInput;
    // 已存 guestToken 重连且本地没存 scope（旧版配对）：先按最小
    // 权限 view 门禁 UI，welcome 下发真实授权后再更新。
    if (S.guestToken && !Array.isArray(S.guestScopes)) {
      S.guestScopes = [...LEGACY_GUEST_SCOPES];
    }
  } else {
    S.room = roomInput;
    S.guestScopes = null; // 本地直连 / 通用房间：非 guest token，不限
  }
  S.mode = 'connecting';
  resetProgress();
  setStep('pair', 'is-active');
  setPill('connecting', useRoom && !S.guestToken ? '兑换配对中…' : '连接信令中…');
  els.btnDisconnect.hidden = false;
  els.stageEmpty.hidden = false;
  els.stageTitle.textContent = '正在连接 Mac…';
  els.stageHint.textContent = '先配对进信令房间，再协商画面。进度只显示路径类型，不显示地址。';

  // Mixed Content：HTTPS 页面先拦 http:// 配对服务 / ws:// 局域网信令，不发请求
  if (useRoom && S.server && !guardTargetUrl(S.server)) return;
  if (!useRoom && signalInput && !guardTargetUrl(normalizeSignalUrl(signalInput))) return;

  if (useRoom && !S.guestToken) {
    try {
      await redeemPairing();
    } catch (err) {
      failConnect(err.message || '配对失败');
      return;
    }
    if (S.manualClose) return;
  }
  setStep('pair', 'is-done');
  setStep('signal', 'is-active');
  setPill('connecting', '连接信令中…');
  S.signal = useRoom ? roomWsUrl() : normalizeSignalUrl(signalInput);
  if (!guardTargetUrl(S.signal)) return; // 兑换回来的 ws 地址同样过 Mixed Content 闸
  savePairing();

  let ws;
  try { ws = new WebSocket(S.signal); } catch {
    return failConnect('信令地址不对，检查一下 signal 那一栏');
  }
  S.ws = ws;
  clearTimeout(S.timers.wsOpen);
  S.timers.wsOpen = setTimeout(() => {
    if (!S.wsOpen) { try { ws.close(); } catch { /* noop */ } failConnect('信令连不上：确认 Mac 端在运行、地址可达'); }
  }, 10000);

  ws.onopen = () => {
    S.wsOpen = true; S.wsRetries = 0;
    clearTimeout(S.timers.wsOpen);
    if (S.signalingMode !== 'room') {
      wsSend({
        type: 'join', room: S.room, roomId: S.room, token: S.token,
        role: 'viewer', client: 'xisland-pwa', v: 1, peerId: uid('viewer'),
      });
    }
    clearInterval(S.timers.ping);
    S.timers.ping = setInterval(() => wsSend({ type: 'ping', id: uid('p') }), 25000);
    setPill('connecting', '已进信令房间，等 Mac…');
    armMediaTimeout();
    // host 是 offerer（它有画面轨 + DataChannel）。hello 若已明确 host
    // 未开 WebRTC，就不 offer、直接帧流；未知时等 6 秒给 host 先 offer，
    // 还没等到再由查看端发起（recvonly，host 会 answer）。
    clearTimeout(S.timers.offerFallback);
    if (S.hostWebRTC !== false) {
      S.timers.offerFallback = setTimeout(() => {
        if (!S.gotOffer && S.mode === 'connecting') makeOffer(false);
      }, 6000);
    }
  };
  ws.binaryType = 'arraybuffer';
  ws.onmessage = (ev) => {
    if (typeof ev.data !== 'string') {
      // 本地 WS 二进制帧：XI 头 + JPEG（旧裸 JPEG 兼容），显示后统一 ack
      handleBinaryFrame(ev.data);
      return;
    }
    let msg;
    try { msg = JSON.parse(ev.data); } catch { return; }
    handleSignalMessage(msg).catch(() => { /* 单条坏消息不拖垮连接 */ });
  };
  ws.onerror = () => { /* onclose 统一处理 */ };
  ws.onclose = (ev) => {
    const wasOpen = S.wsOpen;
    S.wsOpen = false; S.joined = false;
    clearInterval(S.timers.ping);
    if (S.manualClose || S.mode === 'demo') return;
    if (ev && (ev.code === 4002 || ev.code === 4003 || ev.code === 4004)) {
      // signaling 约定：4002 会话过期，4003 配对取消，4004 设备被撤销
      S.guestToken = ''; S.wsPath = ''; S.pairingId = '';
      failConnect(ev.code === 4002 ? '会话已过期，在 Mac 上重新生成配对码再扫'
        : ev.code === 4004 ? '这台设备的配对已被撤销，在 Mac 上重新生成配对码再扫'
          : '这次配对已被取消，重新扫码');
      return;
    }
    if (wasOpen && S.wsRetries < 3) {
      S.wsRetries += 1;
      const wait = [2000, 4000, 8000][S.wsRetries - 1];
      setPill('connecting', '信令断开，自动重连中…');
      toast('信令断开，' + Math.round(wait / 1000) + ' 秒后重连');
      clearTimeout(S.timers.reconnect);
      S.timers.reconnect = setTimeout(() => { if (!S.manualClose) connect(); }, wait);
    } else if (S.mode !== 'idle') {
      failConnect('信令连接已断开');
    }
  };
}
function failConnect(text) {
  S.mode = 'error';
  setPill('error', '连接失败');
  setStep('signal', 'is-failed');
  els.stageTitle.textContent = '没连上';
  els.stageHint.textContent = text + '。可以改好配对信息再点连接，或先预览界面。';
  els.stageEmpty.hidden = false;
  toast(text, 4500);
}
function armMediaTimeout() {
  clearTimeout(S.timers.media);
  S.timers.media = setTimeout(() => {
    if (S.wsOpen && S.mode === 'connecting') enterDegraded('画面通道超时没打通');
  }, 16000);
}
function disconnect(notify = true) {
  S.manualClose = true;
  Object.values(S.timers).forEach(clearTimeout);
  S.timers = {};
  if (S.dc) { try { S.dc.close(); } catch { /* noop */ } S.dc = null; }
  if (S.pc) { try { S.pc.close(); } catch { /* noop */ } S.pc = null; }
  if (S.ws) { try { S.ws.close(); } catch { /* noop */ } S.ws = null; }
  S.wsOpen = false; S.joined = false; S.peerPresent = false;
  S.hasRemote = false; S.gotOffer = false; S.pendingIce = [];
  S.hostWebRTC = null;
  S.videoLive = false;
  els.video.srcObject = null;
  if (notify) {
    S.mode = 'idle';
    setPill('idle', '未配对');
    resetProgress();
    els.degraded.hidden = true;
    document.body.classList.remove('is-degraded');
    els.hud.hidden = true;
    els.hudBottom.hidden = true;
    els.gestureHint.hidden = true;
    resetView();
    S.windows = []; S.selectedCaptureId = null; S.windowsLoading = false;
    renderWindows(); updateWindowChip();
    els.btnDisconnect.hidden = true;
    els.frameImg.hidden = true;
    els.stageEmpty.hidden = false;
    els.stageTitle.textContent = '扫码配对，手机上看住 Mac';
    els.stageHint.textContent = '画面、审批、状态与文字输入都在这一页。连不上画面时会自动切到状态模式，审批照样能点。';
    updateSendHint();
  }
}

/* ---------- WebRTC ---------- */
function ensurePeer() {
  if (S.pc) return S.pc;
  const iceServers = S.iceServers && S.iceServers.length
    ? S.iceServers
    : DEFAULT_STUN_SERVERS; // 公共 STUN 只回显映射地址，可由配对 iceServers 覆盖/关闭
  const pc = new RTCPeerConnection({ iceServers, bundlePolicy: 'max-bundle' });
  S.pc = pc;
  pc.ontrack = (ev) => {
    const [stream] = ev.streams;
    if (stream && els.video.srcObject !== stream) els.video.srcObject = stream;
    if (ev.track.kind === 'video') {
      S.videoLive = true;
      S.lastVideoAdvanceAt = Date.now();
      ev.track.onended = () => { S.videoLive = false; };
      ev.track.onmute = () => { /* 帧流/状态模式兜底 */ };
    }
    els.video.play().catch(() => { /* 静音自动播放一般可过 */ });
    onMediaLive();
  };
  pc.ondatachannel = (ev) => bindDataChannel(ev.channel);
  pc.onicecandidate = (ev) => {
    if (ev.candidate) {
      sendSignal('ice', { candidate: ev.candidate.toJSON ? ev.candidate.toJSON() : ev.candidate });
    }
  };
  pc.oniceconnectionstatechange = () => {
    const st = pc.iceConnectionState;
    if (st === 'connected' || st === 'completed') {
      setStep('negotiate', 'is-done');
      refreshPathType();
      if (S.mode === 'degraded' && (S.videoLive || (S.dc && S.dc.readyState === 'open'))) exitDegraded();
    } else if (st === 'disconnected') {
      clearTimeout(S.timers.iceGrace);
      S.timers.iceGrace = setTimeout(() => {
        if (pc.iceConnectionState === 'disconnected' || pc.iceConnectionState === 'failed') {
          enterDegraded('画面通道中断');
        }
      }, 6000);
    } else if (st === 'failed') {
      ['lan', 'ipv6', 'stun'].forEach(failPathType);
      enterDegraded('直连没打通，已降级（零中转）');
    }
  };
  pc.onconnectionstatechange = () => {
    if (pc.connectionState === 'connected') { setStep('negotiate', 'is-done'); refreshPathType(); }
    if (pc.connectionState === 'failed') { ['lan', 'ipv6', 'stun'].forEach(failPathType); enterDegraded('直连没打通，已降级（零中转）'); }
  };
  return pc;
}
function bindDataChannel(dc) {
  S.dc = dc;
  dc.binaryType = 'arraybuffer';
  dc.onopen = () => {
    setStep('media', 'is-done');
    sendHelloAndStatus();
    requestWindows();
    applyQuality();
    if (S.mode === 'connecting') onMediaLive();
    else if (S.mode === 'degraded') exitDegraded();
  };
  dc.onmessage = (ev) => {
    if (typeof ev.data === 'string') {
      try { handleAppMessage(JSON.parse(ev.data)); } catch { /* ignore */ }
    } else {
      // 二进制帧：XI 头 + JPEG（旧裸 JPEG 兼容），显示后统一 ack
      handleBinaryFrame(ev.data);
    }
  };
  dc.onclose = () => { if (S.dc === dc) S.dc = null; };
}
async function makeOffer(iceRestart) {
  if (!S.wsOpen) return;
  if (!hasGuestScope(S.guestScopes, 'view')) return; // 无查看权限不协商画面
  // 非安全上下文可能无 RTCPeerConnection：不抛未捕获异常，状态模式兜底
  if (typeof RTCPeerConnection === 'undefined') {
    enterDegraded('当前入口不支持 WebRTC 画面通道');
    return;
  }
  let pc;
  try {
    pc = ensurePeer();
  } catch {
    enterDegraded('当前入口不支持 WebRTC 画面通道');
    return;
  }
  try {
    S.makingOffer = true;
    if (!pc.getTransceivers().some((t) => t.receiver && t.receiver.track && t.receiver.track.kind === 'video')
        && !S.hasRemote) {
      // 只收视频：host 没有音频轨，多一条 m=audio 只会协商出 rejected
      // 段，还可能让 Safari 的自动播放策略更难过。
      pc.addTransceiver('video', { direction: 'recvonly' });
    }
    if (!S.dc) bindDataChannel(pc.createDataChannel('companion'));
    setStep('negotiate', 'is-active');
    const offer = await pc.createOffer(iceRestart ? { iceRestart: true } : undefined);
    if (pc.signalingState !== 'stable') return;
    await pc.setLocalDescription(offer);
    sendSignal('offer', { sdp: pc.localDescription.toJSON ? pc.localDescription.toJSON() : pc.localDescription });
  } catch {
    enterDegraded('协商没走通');
  } finally {
    S.makingOffer = false;
  }
}
async function handleOffer(sdp) {
  const pc = ensurePeer();
  S.gotOffer = true;
  clearTimeout(S.timers.offerFallback);
  setStep('negotiate', 'is-active');
  // 礼貌端：与自己 offer 撞车时回滚，让 host 的 offer 赢。
  const collision = S.makingOffer || pc.signalingState !== 'stable';
  S.ignoreOffer = false;
  if (collision) {
    try { await pc.setLocalDescription({ type: 'rollback' }); } catch { S.ignoreOffer = true; return; }
  }
  await pc.setRemoteDescription(sdp);
  S.hasRemote = true;
  await flushPendingIce();
  const answer = await pc.createAnswer();
  await pc.setLocalDescription(answer);
  sendSignal('answer', { sdp: pc.localDescription.toJSON ? pc.localDescription.toJSON() : pc.localDescription });
}
async function handleAnswer(sdp) {
  const pc = ensurePeer();
  if (pc.signalingState !== 'have-local-offer') return;
  await pc.setRemoteDescription(sdp);
  S.hasRemote = true;
  await flushPendingIce();
}
async function handleIce(candidate) {
  if (!candidate) return;
  const pc = ensurePeer();
  const init = typeof candidate === 'string'
    ? { candidate, sdpMid: '0' }
    : candidate;
  if (!S.hasRemote) { S.pendingIce.push(init); return; }
  try { await pc.addIceCandidate(init); } catch { if (!S.ignoreOffer) { /* 单条失败忽略 */ } }
}
async function flushPendingIce() {
  const queued = S.pendingIce.splice(0);
  for (const c of queued) {
    try { await S.pc.addIceCandidate(c); } catch { /* ignore */ }
  }
}
async function refreshPathType() {
  if (!S.pc) return;
  try {
    const stats = await S.pc.getStats();
    let pair = null;
    stats.forEach((r) => {
      if (r.type === 'transport' && r.selectedCandidatePairId) pair = stats.get(r.selectedCandidatePairId);
    });
    if (!pair) {
      stats.forEach((r) => {
        if (r.type === 'candidate-pair' && (r.nominated || r.state === 'succeeded') && r.state !== 'failed') pair = r;
      });
    }
    if (pair && pair.localCandidateId) {
      const local = stats.get(pair.localCandidateId);
      if (local) {
        // 地址只进 classify 判类别，出参只有 lan/ipv6/stun；RTT 取 pair 统计
        const rtt = typeof pair.currentRoundTripTime === 'number'
          ? pair.currentRoundTripTime * 1000 : null;
        setPathType(classifyCandidate(local), rtt);
      }
    }
  } catch { /* stats 不可用时路径保持未知 */ }
}
function onMediaLive() {
  clearTimeout(S.timers.media);
  setStep('signal', 'is-done');
  setStep('negotiate', 'is-done');
  setStep('media', 'is-done');
  if (S.mode !== 'demo') {
    S.mode = 'live';
    setPill('live', '已连接');
  }
  els.degraded.hidden = true;
  document.body.classList.remove('is-degraded');
  els.stageEmpty.hidden = true;
  els.hud.hidden = false;
  els.hudBottom.hidden = false;
  els.gestureHint.hidden = false;
  els.chipMode.textContent = S.frameMode ? '帧流显示' : '实时画面';
  updateSendHint();
  refreshPathType();
}

/* ---------- 降级：状态模式 ---------- */
function enterDegraded(reason) {
  if (S.mode === 'demo' || S.mode === 'idle' || !S.wsOpen) return;
  const first = S.mode !== 'degraded';
  S.mode = 'degraded';
  document.body.classList.add('is-degraded');
  if (first) notify('system', 'XIsland · 状态模式', reason);
  setPill('degraded', '状态模式');
  setStep('signal', 'is-done');
  setStep('media', 'is-failed');
  els.degraded.hidden = false;
  els.degradedText.textContent = reason + '。状态、审批和文字仍走信令通道，可以继续用；有快照帧时会在上方显示。';
  els.hud.hidden = false;
  els.hudBottom.hidden = false;
  els.gestureHint.hidden = false;
  els.chipMode.textContent = '状态模式';
  if (!S.lastFrameAt) {
    els.stageEmpty.hidden = false;
    els.stageTitle.textContent = '状态模式';
    els.stageHint.textContent = '画面暂时过不来，但下面的审批、状态和文字都能用。点「重试画面」再协商一次。';
  } else {
    els.stageEmpty.hidden = true;
    showFrameMode(true);
  }
  if (first) {
    toast('已切到状态模式：审批和文字仍可用', 4200);
    if (hasGuestScope(S.guestScopes, 'view')) {
      sendApp({ kind: 'request-status' });
      sendApp({ kind: 'request-snapshot' });
    }
  }
  updateSendHint();
}
function exitDegraded() {
  if (S.mode !== 'degraded') return;
  onMediaLive();
  toast('画面通道恢复');
}

/* ---------- 信令消息路由（容错解析多种信封） ---------- */
/* hello/request-status 是 view scope 流量：approve-only 配对不发，
   免得吃 forbidden_scope；审批卡由 host 主动推送/重放。 */
function sendHelloAndStatus() {
  if (!hasGuestScope(S.guestScopes, 'view')) return;
  sendApp({ kind: 'hello', role: 'viewer', caps: ['video', 'frame', 'approval', 'status', 'text', 'attachment', 'task-follow', 'device-list'] });
  sendApp({ kind: 'request-status' });
  companionFeatures.onConnected();
}
async function handleSignalMessage(msg) {
  // companion-48h/signaling 房间信封优先
  if (msg && msg.type === 'welcome') {
    S.joined = true;
    S.peerPresent = Boolean(msg.peerPresent);
    // scope 以服务端 welcome 下发为准；旧服务端无此字段降级 view
    S.guestScopes = normalizeGuestScopes(msg.guestScopes) || [...LEGACY_GUEST_SCOPES];
    updateSendHint();
    renderApprovals();
    setStep('signal', 'is-done');
    setStep('negotiate', 'is-active');
    setPill('connecting', S.peerPresent ? 'Mac 在房间里，协商中…' : '已进房间，等 Mac…');
    sendHelloAndStatus();
    // 首帧优先：不等直连探测，先要一张分片帧/状态，永不黑屏
    setPathType('state');
    if (hasGuestScope(S.guestScopes, 'view')) {
      sendApp({ kind: 'request-snapshot' });
      requestWindows();
      applyQuality();
    }
    return;
  }
  if (msg && (msg.type === 'ack' || msg.type === 'pong')) return;
  // v2 统一信封（本地 WS 直连 / host 信令桥）：帧分片、审批、状态
  if (msg && msg.v === 2 && msg.payload && typeof msg.payload === 'object') {
    const p = Object.assign({}, msg.payload, {
      id: msg.payload.id != null ? msg.payload.id : msg.id,
      sessionId: msg.payload.sessionId != null ? msg.payload.sessionId : msg.sessionId,
      ts: msg.payload.ts != null ? msg.payload.ts : msg.ts,
    });
    if (msg.type === 'frame' && msg.kind === 'frame-chunk') { handleFrameChunk(p); return; }
    if (msg.type === 'frame') { showFrameData(p); return; }
    if (msg.type === 'control') { handleAppMessage(Object.assign({ kind: msg.kind }, p)); return; }
    if (msg.type === 'approval') { upsertApproval(p); return; }
    if (msg.type === 'status') { handleAppMessage(Object.assign({ kind: 'status' }, p)); return; }
    if (msg.type === 'error') { toast('Mac 提示：' + String(p.message || msg.kind || '出错了'), 4000); return; }
  }
  if (msg && msg.type === 'frame' && msg.kind === 'frame-chunk' && msg.payload) {
    handleFrameChunk(Object.assign({}, msg.payload, {
      id: msg.payload.id != null ? msg.payload.id : msg.id,
      sessionId: msg.payload.sessionId != null ? msg.payload.sessionId : msg.sessionId,
    }));
    return;
  }
  if (msg && msg.type === 'signal' && msg.payload && typeof msg.payload === 'object') {
    if (msg.kind === 'sdp-offer') { await handleOffer(msg.payload); return; }
    if (msg.kind === 'sdp-answer') { await handleAnswer(msg.payload); return; }
    if (msg.kind === 'ice-candidate') { await handleIce(msg.payload); return; }
    if (msg.kind === 'ice-restart' || msg.kind === 'renegotiate') {
      S.gotOffer = false;
      clearTimeout(S.timers.offerFallback);
      S.timers.offerFallback = setTimeout(() => { if (!S.gotOffer) makeOffer(true); }, 2500);
      return;
    }
    return;
  }
  if (msg && msg.type === 'control' && msg.payload && typeof msg.payload === 'object') {
    handleAppMessage(Object.assign({ kind: msg.kind }, msg.payload));
    return;
  }
  if (msg && msg.type === 'status' && msg.payload && typeof msg.payload === 'object') {
    const p = msg.payload;
    if (msg.kind === 'frame-chunk') {
      handleFrameChunk(Object.assign({}, p, {
        id: p.id != null ? p.id : msg.id,
        sessionId: p.sessionId != null ? p.sessionId : msg.sessionId,
      }));
      return;
    }
    if (msg.kind === 'approval-request') { upsertApproval(p); return; }
    if (msg.kind === 'progress') {
      const pct = typeof p.percent === 'number' ? Math.round(p.percent) : null;
      upsertStatus({
        id: p.id || p.requestId || 'progress',
        title: p.title || p.label || '任务进度',
        detail: p.detail || (pct !== null ? pct + '%' : ''),
        state: pct !== null && pct >= 100 ? 'completed' : 'running',
      });
      renderStatuses();
      return;
    }
    if (msg.kind === 'state') {
      if (Array.isArray(p.items) || Array.isArray(p.statuses)) {
        handleAppMessage(Object.assign({ kind: 'status' }, p));
      } else {
        upsertStatus(p);
        renderStatuses();
      }
      return;
    }
    // notice 及其余：payload 自带 kind（text/frame/approval…）时按应用消息走
    handleAppMessage(p.kind || p.type ? p : Object.assign({ kind: 'text' }, p));
    return;
  }
  if (msg && msg.type === 'error') {
    const code = String(msg.code || '');
    if (code === 'peer_offline') {
      // host 还没进房间：不是失败，等它上线（peer-joined 后再协商）
      S.peerPresent = false;
      setPill('degraded', '等 Mac 进房间…');
      if (S.mode === 'live') enterDegraded('Mac 端暂时不在房间');
      return;
    }
    if (code === 'forbidden_scope') {
      // 越权被服务端拒绝并留痕：提示权限不足，不断开连接
      toast('权限不足：这次配对是「' + describeGuestScopes(S.guestScopes)
        + '」，该操作不在授权内。在 Mac 上重新配对并授权。', 4500);
      return;
    }
    if (code === 'rate_limited' || code === 'invalid_kind' || code === 'payload_too_large'
        || code === 'forbidden_direction') {
      toast('信令提示：' + (msg.message || code), 3600);
      return;
    }
    failConnect(msg.message ? String(msg.message) : '配对被拒：令牌可能已过期，重新扫码');
    return;
  }

  const body = (msg && (msg.payload || msg.data)) && typeof (msg.payload || msg.data) === 'object'
    ? Object.assign({}, msg, msg.payload || msg.data)
    : msg;
  const type = String(body.type || body.kind || '').toLowerCase();

  if (type === 'joined' || type === 'join-ok' || type === 'welcome') {
    S.joined = true;
    setStep('signal', 'is-done');
    setStep('negotiate', 'is-active');
    if (Array.isArray(body.iceServers) && body.iceServers.length) S.iceServers = body.iceServers;
    sendHelloAndStatus();
    return;
  }
  if (type === 'peer-joined' || type === 'peer' || type === 'host-joined') {
    if (body.role && body.role !== 'host') return;
    S.peerPresent = true;
    setPill('connecting', 'Mac 已进房间，协商中…');
    sendHelloAndStatus();
    if (!S.gotOffer && S.mode !== 'live') {
      clearTimeout(S.timers.offerFallback);
      S.timers.offerFallback = setTimeout(() => {
        if (!S.gotOffer && S.mode === 'connecting') makeOffer(false);
      }, 4000);
    }
    return;
  }
  if (type === 'peer-left' || type === 'host-left') {
    S.peerPresent = false;
    if (S.mode === 'live') enterDegraded('Mac 端暂时离开了房间');
    setPill('degraded', '等 Mac 回来…');
    return;
  }
  if (type === 'error' || type === 'join-error' || type === 'unauthorized') {
    failConnect(body.message ? String(body.message) : '配对被拒：令牌可能已过期，重新扫码');
    return;
  }
  if (type === 'offer' || (type === 'sdp' && body.sdp && body.sdp.type === 'offer')) {
    await handleOffer(typeof body.sdp === 'string' ? { type: 'offer', sdp: body.sdp } : body.sdp);
    return;
  }
  if (type === 'answer' || (type === 'sdp' && body.sdp && body.sdp.type === 'answer')) {
    await handleAnswer(typeof body.sdp === 'string' ? { type: 'answer', sdp: body.sdp } : body.sdp);
    return;
  }
  if (type === 'ice' || type === 'candidate' || body.candidate || body.ice) {
    await handleIce(body.candidate || body.ice);
    return;
  }
  // 其余按应用消息处理（状态模式下审批/状态/文字/帧都从这里进来）
  handleAppMessage(body);
}

/* ---------- 应用消息：状态 / 审批 / 文字 / 帧 ---------- */
function handleAppMessage(msg) {
  if (!msg || typeof msg !== 'object') return;
  if (companionFeatures.handleMessage(msg)) return; // v2.2 kinds
  const kind = String(msg.kind || msg.type || '').toLowerCase();
  if (kind === 'status' || kind === 'status-list' || kind === 'tasks' || kind === 'state') {
    const items = msg.items || msg.statuses || msg.tasks || (msg.item ? [msg.item] : []);
    if (msg.replace !== false && Array.isArray(items) && items.length) S.statuses.clear();
    (Array.isArray(items) ? items : []).forEach(upsertStatus);
    renderStatuses();
  } else if (kind === 'status-item' || kind === 'task') {
    upsertStatus(msg.item || msg);
    renderStatuses();
  } else if (kind === 'approval' || kind === 'approval-request' || kind === 'approve-request') {
    upsertApproval(msg.approval || msg);
  } else if (kind === 'approval-resolved' || kind === 'approval-cancel' || kind === 'approval-expired') {
    if (msg.ok === false) { addMessage('host', '审批未生效：' + (msg.code || msg.message || '被拒绝')); return; }
    const rid = String(msg.requestId || (msg.approval && msg.approval.requestId) || msg.id || '');
    let removed = rid && S.approvals.delete(rid);
    if (!removed && rid) {
      for (const [key, a] of S.approvals) {
        if (a.requestId === rid || a.id === rid) { S.approvals.delete(key); removed = true; break; }
      }
    }
    if (removed) renderApprovals();
  } else if (kind === 'windows' || kind === 'window-list') {
    handleWindows(msg.windows || msg.items || []);
  } else if (kind === 'capturestarted' || kind === 'capture-started') {
    if (msg.windowID != null) S.selectedCaptureId = msg.windowID;
    if (msg.sessionId) S.activeSessionId = String(msg.sessionId);
    renderWindows(); updateWindowChip();
    setProgressDetail('画面已切到所选窗口');
  } else if (kind === 'capturestopped' || kind === 'capture-stopped') {
    S.selectedCaptureId = null;
    renderWindows(); updateWindowChip();
  } else if (kind === 'quality') {
    if (typeof msg.fps === 'number') {
      els.chipQuality.textContent = Math.round(msg.fps) + ' fps · ' + qualityPreset(settings).label;
    }
  } else if (kind === 'error') {
    const code = String(msg.code || '');
    const message = String(msg.message || '');
    if (code === 'unknown_control' && /injectKey/.test(message)) markUnsupported('key');
    else if (code === 'unknown_control' && /pointer/.test(message)) markUnsupported('pointer');
    else if (code === 'listwindowsfailed' || /listWindows/i.test(message)) {
      S.windowsLoading = false; renderWindows();
      toast('窗口列表没拿到：确认 Mac 屏幕录制权限', 4200);
    } else if (message) toast('Mac 提示：' + message, 4000);
  } else if (kind === 'injected') {
    if (msg.ok === false) toast('文字没注入成功，确认 Mac 辅助功能权限', 4200);
  } else if (kind === 'text' || kind === 'message' || kind === 'chat') {
    const text = String(msg.text || msg.message || '').trim();
    if (text && msg.from !== 'viewer') addMessage('host', text);
  } else if (kind === 'frame-chunk') {
    handleFrameChunk(msg.payload && typeof msg.payload === 'object'
      ? Object.assign({}, msg.payload, { id: msg.id, sessionId: msg.sessionId })
      : msg);
  } else if (kind === 'frame' || kind === 'snapshot' || kind === 'image') {
    showFrameData(msg.payload && typeof msg.payload === 'object'
      ? Object.assign({}, msg.payload, { id: msg.id, sessionId: msg.sessionId })
      : msg);
  } else if (kind === 'stats') {
    // 画面通道自适应回执：帧率/码率/首帧延迟/静帧心跳，如实显示
    const bits = [];
    if (typeof msg.fps === 'number') bits.push(Math.round(msg.fps) + ' fps');
    if (typeof msg.estBitrateKbps === 'number') {
      bits.push(msg.estBitrateKbps >= 1000
        ? (msg.estBitrateKbps / 1000).toFixed(1) + ' Mbps'
        : Math.round(msg.estBitrateKbps) + ' kbps');
    }
    if (typeof msg.firstFrameLatencyMs === 'number') {
      bits.push('首帧 ' + Math.round(msg.firstFrameLatencyMs) + 'ms');
    }
    if (msg.heartbeat) bits.push('静帧心跳');
    if (bits.length) setPill('live', '已连接 · ' + bits.join(' · '));
  } else if (kind === 'hello' || kind === 'host-info') {
    if (msg.sessionId) S.activeSessionId = String(msg.sessionId);
    S.peerPresent = true;
    // host WebRTC 能力位：关着就别等 offer、别自己 offer，立刻帧流降级；
    // 开着就安心等 host 的 offer（查看端是礼貌端，撞车回滚）。
    if (msg.webrtc && typeof msg.webrtc.enabled === 'boolean') {
      S.hostWebRTC = msg.webrtc.enabled;
      if (!S.hostWebRTC) {
        clearTimeout(S.timers.offerFallback);
        if (S.mode === 'connecting') {
          enterDegraded('Mac 端未开启 WebRTC 画面通道，先用帧流显示');
        }
      }
    }
    if (msg.name) setPill(S.mode === 'live' ? 'live' : 'connecting',
      (S.mode === 'live' ? '已连接 · ' : '协商中 · ') + String(msg.name).slice(0, 24));
  } else if (kind === 'webrtc-unsupported') {
    // 旧 host / 未开 WebRTC 的明确回执：不等媒体超时，立刻帧流降级。
    S.hostWebRTC = false;
    clearTimeout(S.timers.offerFallback);
    if (S.mode === 'connecting') {
      enterDegraded('Mac 端未开启 WebRTC 画面通道，先用帧流显示');
    }
  }
}
function normalizeState(raw) {
  const s = String(raw || 'idle').toLowerCase();
  if (['running', 'working', 'active', 'in-progress', 'in_progress'].includes(s)) return 'running';
  if (['waiting', 'queued', 'pending', 'paused'].includes(s)) return 'waiting';
  if (['approval', 'needs-approval', 'awaiting-approval', 'confirm'].includes(s)) return 'approval';
  if (['completed', 'done', 'success', 'succeeded', 'finished'].includes(s)) return 'completed';
  if (['failed', 'error', 'cancelled', 'canceled'].includes(s)) return 'failed';
  return 'idle';
}
function upsertStatus(item) {
  if (!item || typeof item !== 'object') return;
  const id = String(item.id || item.title || item.label || uid('st'));
  if (item.sessionId) S.activeSessionId = String(item.sessionId);
  S.statuses.set(id, {
    id,
    windowID: item.windowID != null ? item.windowID : null,
    sessionId: item.sessionId != null ? String(item.sessionId) : '',
    title: String(item.title || item.label || item.name || '未命名任务'),
    detail: String(item.detail || item.description || item.note || ''),
    state: normalizeState(item.state || item.status),
    updatedAt: item.updatedAt || item.ts || Date.now(),
  });
}
function renderStatuses() {
  for (const it of S.statuses.values()) {
    const prev = S.prevStatusStates.get(it.id);
    if (prev && prev !== it.state && S.mode !== 'demo') {
      if (it.state === 'completed') notify('completion', 'XIsland · 已完成', it.title);
      else if (it.state === 'failed' || it.state === 'approval') {
        notify('status', 'XIsland · ' + STATE_META[it.state].label, it.title);
      }
    }
    S.prevStatusStates.set(it.id, it.state);
  }
  const items = [...S.statuses.values()].sort((a, b) =>
    (STATE_META[a.state].order - STATE_META[b.state].order) || (b.updatedAt - a.updatedAt));
  els.statusUpdated.textContent = items.length ? '更新于 ' + nowTime() : '';
  if (!items.length) {
    els.statusList.innerHTML = '<li class="empty-note">Mac 那边暂时没有上报状态。</li>';
    return;
  }
  els.statusList.innerHTML = '';
  for (const it of items) {
    const meta = STATE_META[it.state];
    const li = document.createElement('li');
    li.className = 'status-item';
    const ico = document.createElement('span');
    ico.className = 'status-ico state-' + it.state;
    ico.textContent = meta.icon;
    const body = document.createElement('div');
    body.className = 'status-body';
    const title = document.createElement('div');
    title.className = 'status-title';
    title.textContent = it.title;
    body.appendChild(title);
    if (it.detail) {
      const d = document.createElement('div');
      d.className = 'status-detail';
      d.textContent = it.detail;
      body.appendChild(d);
    }
    const st = document.createElement('span');
    st.className = 'status-state state-' + it.state;
    st.textContent = meta.label;
    li.append(ico, body, st);
    els.statusList.appendChild(li);
  }
  companionFeatures.decorateStatuses(items);
}

/* ---------- 审批大按钮 ---------- */
function upsertApproval(a) {
  if (!a || typeof a !== 'object') return;
  // requestId / sessionId 原样保留，签名决定时原样回传，不改写不串会话
  const requestId = String(a.requestId || a.id || uid('ap'));
  const id = requestId;
  const sessionId = a.sessionId != null ? String(a.sessionId) : '';
  if (sessionId) S.activeSessionId = sessionId;
  pathSelector.trackApproval(requestId); // 路径切换不丢审批
  S.approvals.set(id, {
    id,
    requestId,
    sessionId,
    params: (a.params && typeof a.params === 'object') ? a.params : undefined,
    answerable: Boolean(a.answerable || a.kind === 'answer' || a.kind === 'question' || a.prompt),
    title: String(a.title || a.action || '需要你确认'),
    detail: String(a.detail || a.description || a.command || a.summary || ''),
    risk: ['low', 'medium', 'high'].includes(String(a.risk || '').toLowerCase())
      ? String(a.risk).toLowerCase() : 'medium',
    source: String(a.source || a.app || a.client || ''),
    expiresAt: (typeof a.expiresAt === 'string' ? Date.parse(a.expiresAt) : a.expiresAt)
      || (a.deadline ? Date.parse(a.deadline) : 0)
      || (a.timeoutSec ? Date.now() + a.timeoutSec * 1000 : 0),
    sent: '', createdAt: Date.now(),
  });
  renderApprovals();
  notify('approval', 'XIsland · 待审批', S.approvals.get(id)?.title || '有新的待审批');
  toast('有新的待审批', 2600);
}
function renderApprovals() {
  const items = [...S.approvals.values()];
  els.approvalCount.hidden = items.length === 0;
  els.approvalCount.textContent = String(items.length);
  els.tabApprovalBadge.hidden = items.length === 0;
  els.tabApprovalBadge.textContent = String(items.length);
  els.approvalList.innerHTML = '';
  if (!items.length) {
    els.approvalList.innerHTML =
      '<p class="empty-note">暂时没有需要你拍板的事。有审批进来时，这里会出现大按钮。</p>';
    return;
  }
  const riskLabel = { low: '低风险', medium: '中风险', high: '高风险' };
  for (const a of items) {
    const card = document.createElement('article');
    card.className = 'approval risk-' + a.risk + '-card';
    const top = document.createElement('div');
    top.className = 'approval-top';
    const h = document.createElement('h3');
    h.textContent = a.title;
    const risk = document.createElement('span');
    risk.className = 'risk risk-' + a.risk;
    risk.textContent = riskLabel[a.risk];
    top.append(h, risk);
    card.appendChild(top);
    if (a.detail) {
      const d = document.createElement('p');
      d.className = 'approval-detail';
      d.textContent = a.detail;
      card.appendChild(d);
    }
    const meta = document.createElement('div');
    meta.className = 'approval-meta';
    if (a.source) meta.appendChild(spanText('来自 ' + a.source));
    if (a.expiresAt) meta.appendChild(spanText('', 'data-expires', a.id));
    if (meta.childNodes.length) card.appendChild(meta);
    if (a.expiresAt && !a.sent) {
      const bar = document.createElement('div');
      bar.className = 'approval-countdown';
      const fill = document.createElement('i');
      fill.setAttribute('data-countdown', a.id);
      bar.appendChild(fill);
      card.appendChild(bar);
    }

    if (a.sent) {
      const p = document.createElement('p');
      p.className = 'approval-sent';
      p.textContent = a.sent === 'approve' ? '已批准，等待 Mac 执行…'
        : a.sent === 'deny' ? '已拒绝，已通知 Mac。'
          : a.sent === 'modify' ? '已按修改后的参数批准，等待 Mac 执行…'
            : '回答已发送，等待 Mac 继续…';
      card.appendChild(p);
    } else {
      const canApprove = hasGuestScope(S.guestScopes, 'approve');
      const canInject = hasGuestScope(S.guestScopes, 'inject');
      const actions = document.createElement('div');
      actions.className = 'approval-actions';
      const approve = document.createElement('button');
      approve.type = 'button';
      approve.className = 'btn btn-approve';
      const armed = S.confirmArm.get(a.id);
      approve.textContent = armed ? '再点一次确认批准' : '批准';
      if (armed) approve.classList.add('is-confirming');
      approve.disabled = !canApprove;
      approve.addEventListener('click', () => decideApproval(a, 'approve'));
      const deny = document.createElement('button');
      deny.type = 'button';
      deny.className = 'btn btn-deny';
      deny.textContent = '拒绝';
      deny.disabled = !canApprove;
      deny.addEventListener('click', () => decideApproval(a, 'deny'));
      actions.append(approve, deny);
      card.appendChild(actions);
      if (!canApprove) {
        const note = document.createElement('p');
        note.className = 'fine-print';
        note.textContent = '这次配对没有「审批」权限（当前：'
          + describeGuestScopes(S.guestScopes) + '），只能看不能拍板。';
        card.appendChild(note);
      }
      if (a.answerable) {
        const row = document.createElement('div');
        row.className = 'approval-answer';
        const input = document.createElement('input');
        input.type = 'text';
        input.maxLength = 2000;
        // 回答带 text 会在 Mac 上注入，需要 approve+inject 双权限
        input.placeholder = canInject ? '输入回答…' : '无注入权限，不能文字回答';
        input.disabled = !canApprove || !canInject;
        input.setAttribute('aria-label', '回答内容');
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'btn btn-answer';
        btn.textContent = '回答';
        btn.disabled = !canApprove || !canInject;
        btn.addEventListener('click', () => {
          const text = input.value.trim();
          if (!text) { toast('先写回答再发送'); return; }
          decideApproval(a, 'answer', { text });
        });
        row.append(input, btn);
        card.appendChild(row);
      }
      if (a.params !== undefined) {
        const row = document.createElement('div');
        row.className = 'approval-answer';
        const input = document.createElement('input');
        input.type = 'text';
        input.value = JSON.stringify(a.params);
        input.setAttribute('aria-label', '修改后的参数 JSON');
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = 'btn btn-answer';
        btn.textContent = '改参数批准';
        btn.disabled = !canApprove;
        btn.addEventListener('click', () => {
          let params;
          try { params = JSON.parse(input.value); } catch { toast('参数不是合法 JSON'); return; }
          decideApproval(a, 'modify', { params });
        });
        row.append(input, btn);
        card.appendChild(row);
      }
      if (a.risk === 'high' && !armed) {
        const hint = document.createElement('p');
        hint.className = 'fine-print';
        hint.textContent = '高风险操作：点批准后还要再确认一次，防误触。';
        card.appendChild(hint);
      }
    }
    els.approvalList.appendChild(card);
  }
  tickApprovalExpiry();
}
function spanText(text, attr, val) {
  const s = document.createElement('span');
  s.textContent = text;
  if (attr) s.setAttribute(attr, val);
  return s;
}
async function decideApproval(a, decision, extra = {}) {
  if (decision === 'approve' && a.risk === 'high' && !S.confirmArm.get(a.id)) {
    S.confirmArm.set(a.id, true);
    renderApprovals();
    setTimeout(() => { S.confirmArm.delete(a.id); renderApprovals(); }, 5000);
    return;
  }
  S.confirmArm.delete(a.id);
  let via = 'demo';
  if (S.mode !== 'demo') {
    try {
      // 签名信封发送：kind=approve|deny|modify|answer，params/text 按需进 payload
      via = await sendApprovalDecision(a, decision, extra);
    } catch (err) {
      toast('决定没发出去：' + (err.message || '签名失败'), 4500);
      return;
    }
  }
  if (!via) { toast('还没连上，决定没发出去'); return; }
  a.sent = decision;
  renderApprovals();
  toast(decision === 'approve' ? '已批准' : decision === 'deny' ? '已拒绝' : '已发送');
  setTimeout(() => { S.approvals.delete(a.id); renderApprovals(); }, 4000);
}
function tickApprovalExpiry() {
  let changed = false;
  for (const a of S.approvals.values()) {
    if (a.expiresAt && !a.sent && Date.now() > a.expiresAt) {
      S.approvals.delete(a.id);
      changed = true;
      toast('一条审批已超时，未做决定');
    }
  }
  if (changed) { renderApprovals(); return; }
  document.querySelectorAll('[data-expires]').forEach((node) => {
    const a = S.approvals.get(node.getAttribute('data-expires'));
    if (!a || !a.expiresAt) return;
    const sec = Math.max(0, Math.round((a.expiresAt - Date.now()) / 1000));
    node.textContent = sec > 90 ? '约 ' + Math.round(sec / 60) + ' 分钟后超时' : sec + ' 秒后超时';
  });
  document.querySelectorAll('[data-countdown]').forEach((node) => {
    const a = S.approvals.get(node.getAttribute('data-countdown'));
    if (!a || !a.expiresAt) return;
    const total = Math.max(1, a.expiresAt - (a.createdAt || a.expiresAt - 60000));
    node.style.width = Math.max(0, Math.min(100, ((a.expiresAt - Date.now()) / total) * 100)) + '%';
  });
}
setInterval(tickApprovalExpiry, 1000);

/* ---------- 帧流降级显示 ---------- */
function showFrameMode(on) {
  S.frameMode = on;
  els.btnToggleFrame.setAttribute('aria-pressed', String(on));
  els.frameImg.hidden = !on || !S.lastFrameAt;
  els.video.style.visibility = on && S.lastFrameAt ? 'hidden' : 'visible';
  if (S.mode === 'live' || S.mode === 'degraded' || S.mode === 'demo') {
    els.chipMode.textContent = S.mode === 'degraded' ? '状态模式 · 快照帧'
      : on ? '帧流显示' : '实时画面';
  }
}
function showFrameBlob(blob, meta) {
  const url = URL.createObjectURL(blob);
  if (S.lastFrameUrl) URL.revokeObjectURL(S.lastFrameUrl);
  S.lastFrameUrl = url;
  S.lastFrameAt = Date.now();
  // 帧真正显示（img load）后才 ack，host 用它算 RTT；解码失败不 ack
  if (meta && (meta.seq != null || meta.id)) {
    els.frameImg.onload = () => { els.frameImg.onload = null; sendFrameAck(meta); };
  }
  els.frameImg.src = url;
  els.stageEmpty.hidden = true;
  els.hud.hidden = false;
  els.hudBottom.hidden = false;
  els.gestureHint.hidden = false;
  if (S.frameMode || S.mode === 'degraded' || !S.videoLive) showFrameMode(true);
}
function acceptFrameSeq(seq) {
  if (typeof seq !== 'number') return true;
  if (seq < S.frameSeq) return false; // 丢弃乱序旧帧（不显示不 ack）
  S.frameSeq = seq;
  return true;
}
function showFrameData(msg) {
  if (!acceptFrameSeq(msg.seq)) return;
  const meta = { id: msg.id, sessionId: msg.sessionId, seq: msg.seq };
  const data = String(msg.data || msg.image || '');
  if (!data) return;
  if (data.startsWith('data:image/')) {
    S.lastFrameAt = Date.now();
    if (meta.seq != null || meta.id) {
      els.frameImg.onload = () => { els.frameImg.onload = null; sendFrameAck(meta); };
    }
    els.frameImg.src = data;
    els.stageEmpty.hidden = true;
    els.hud.hidden = false;
    if (S.frameMode || S.mode === 'degraded' || !S.videoLive) showFrameMode(true);
    return;
  }
  try {
    const mime = String(msg.mime || 'image/jpeg');
    const bin = atob(data);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i += 1) bytes[i] = bin.charCodeAt(i);
    showFrameBlob(new Blob([bytes], { type: mime }), meta);
  } catch { /* 坏帧忽略 */ }
}
// frame-chunk 重组：按 seq/index/count 收齐拼 JPEG，超时丢弃（重组器内部），显示后 ack
function handleFrameChunk(chunk) {
  setPathType('relay-chunk');
  const done = S.chunkReassembler.add(chunk);
  if (!done) return;
  if (!acceptFrameSeq(done.seq)) return;
  showFrameBlob(new Blob([done.bytes], { type: 'image/jpeg' }), done);
}
// 本地 WS / DataChannel 二进制帧：XI 头带 id/sessionId/seq，显示后 ack；裸 JPEG 兼容旧 host
function handleBinaryFrame(data) {
  const parsed = parseBinaryFrame(data);
  if (!parsed) {
    showFrameBlob(new Blob([data], { type: 'image/jpeg' }));
    return;
  }
  const { header, jpeg } = parsed;
  if (header.sessionId) S.activeSessionId = String(header.sessionId);
  if (!acceptFrameSeq(header.seq)) return;
  showFrameBlob(new Blob([jpeg], { type: 'image/jpeg' }), header);
}
// 画面卡住检测：视频时间不前进且有帧可用时自动切帧流；恢复后切回。
setInterval(() => {
  if (S.mode !== 'live') return;
  const t = els.video.currentTime;
  if (t !== S.lastVideoTime) { S.lastVideoTime = t; S.lastVideoAdvanceAt = Date.now(); }
  const stalled = S.videoLive && Date.now() - S.lastVideoAdvanceAt > 4000;
  if (stalled && S.lastFrameAt && !S.frameMode) {
    showFrameMode(true);
    toast('画面卡住了，先用帧流显示');
  } else if (!stalled && S.frameMode && S.videoLive && els.btnToggleFrame.dataset.manual !== '1') {
    showFrameMode(false);
  }
  const w = els.video.videoWidth, h = els.video.videoHeight;
  els.chipQuality.textContent = S.frameMode
    ? (S.lastFrameAt ? '帧 · ' + Math.max(0, Math.round((Date.now() - S.lastFrameAt) / 1000)) + ' 秒前' : '')
    : (w && h ? w + '×' + h : '');
  refreshPathType();
}, 2000);

/* ---------- 文字输入 ---------- */
function addMessage(who, text) {
  const div = document.createElement('div');
  div.className = 'msg msg-' + who;
  div.textContent = text;
  els.msgLog.appendChild(div);
  els.msgLog.scrollTop = els.msgLog.scrollHeight;
}
function updateSendHint() {
  companionFeatures.refreshGates();
  if (Array.isArray(S.guestScopes) && !hasGuestScope(S.guestScopes, 'inject')
      && S.mode !== 'demo') {
    els.sendHint.textContent = '这次配对没有「注入」权限（当前：'
      + describeGuestScopes(S.guestScopes) + '），文字发不出去。';
    return;
  }
  els.sendHint.textContent = S.mode === 'live'
    ? '回车发送，Shift+回车换行。文字直达 Mac。'
    : S.mode === 'degraded'
      ? '状态模式下文字走信令通道，照样能发。'
      : S.mode === 'demo'
        ? '演示模式：发送只会显示在本页，不会发到任何地方。'
        : '回车发送，Shift+回车换行。未连接时先配对。';
}
els.composer.addEventListener('submit', (ev) => {
  ev.preventDefault();
  const text = els.textInput.value.trim();
  if (!text) return;
  if (S.mode === 'demo') {
    addMessage('me', text);
    els.textInput.value = '';
    setTimeout(() => addMessage('host', '（演示回复）收到：' + text), 500);
    return;
  }
  // 注入消息带 sessionId（最近活跃会话），host 据此注入对应代理会话
  const via = sendInjectText(text);
  if (!via) {
    if (hasGuestScope(S.guestScopes, 'inject')) toast('还没连上，先配对连接');
    return; // 无注入权限时 sendInjectText 已提示，不叠第二条
  }
  addMessage('me', text);
  els.textInput.value = '';
});
els.textInput.addEventListener('keydown', (ev) => {
  if (ev.key === 'Enter' && !ev.shiftKey && !ev.isComposing) {
    ev.preventDefault();
    els.composer.requestSubmit();
  }
});

/* ---------- 扫码 ---------- */
let scanStream = null, scanTimer = 0;
async function startScan() {
  if (!('BarcodeDetector' in window) || !navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    toast('这台手机的浏览器不支持网页扫码，改用粘贴配对链接', 4500);
    document.getElementById('btnPaste').focus();
    return;
  }
  try {
    scanStream = await navigator.mediaDevices.getUserMedia({
      video: { facingMode: 'environment' }, audio: false,
    });
  } catch {
    toast('相机没打开：检查浏览器相机权限，或粘贴配对链接', 4500);
    return;
  }
  els.scanOverlay.hidden = false;
  els.stageEmpty.hidden = true;
  els.scanVideo.srcObject = scanStream;
  await els.scanVideo.play().catch(() => {});
  const detector = new BarcodeDetector({ formats: ['qr_code'] });
  const tick = async () => {
    if (!scanStream) return;
    try {
      const codes = await detector.detect(els.scanVideo);
      if (codes.length && codes[0].rawValue) {
        const p = parsePairingText(codes[0].rawValue);
        stopScan();
        if (p && applyPairing(p)) {
          toast('配对信息已填好，正在连接');
          connect();
        } else {
          toast('这个二维码不是配对码', 4000);
        }
        return;
      }
    } catch { /* 单帧识别失败继续 */ }
    scanTimer = setTimeout(tick, 220);
  };
  tick();
}
function stopScan() {
  clearTimeout(scanTimer);
  if (scanStream) { scanStream.getTracks().forEach((t) => t.stop()); scanStream = null; }
  els.scanVideo.srcObject = null;
  els.scanOverlay.hidden = true;
  if (S.mode === 'idle' || S.mode === 'error') els.stageEmpty.hidden = false;
}

/* ---------- 演示模式（只看界面，不冒充已连接） ---------- */
function drawDemoFrame(win) {
  // 本地生成的演示帧（非真实画面），标题随所选演示窗口变
  const c = document.createElement('canvas');
  c.width = 960; c.height = 600;
  const g = c.getContext('2d');
  const grad = g.createLinearGradient(0, 0, 960, 600);
  grad.addColorStop(0, '#fdfcfa'); grad.addColorStop(1, '#e9eff4');
  g.fillStyle = grad; g.fillRect(0, 0, 960, 600);
  g.fillStyle = 'rgba(255,255,255,.75)';
  g.beginPath(); g.roundRect(70, 80, 820, 440, 36); g.fill();
  g.fillStyle = 'rgba(27,27,27,.05)';
  g.beginPath(); g.roundRect(70, 80, 820, 64, 32); g.fill();
  ['#ff5f57', '#febc2e', '#28c840'].forEach((col, i) => {
    g.fillStyle = col; g.beginPath(); g.arc(116 + i * 40, 112, 11, 0, 7); g.fill();
  });
  g.fillStyle = '#1b1b1b'; g.font = '600 40px -apple-system, sans-serif';
  g.fillText(win ? win.title.slice(0, 26) : '演示画面', 120, 230);
  g.font = '29px -apple-system, sans-serif'; g.fillStyle = 'rgba(27,27,27,.55)';
  g.fillText('演示画面 · 配对真实 Mac 后这里是实时画面；', 120, 300);
  g.fillText('双指捏合试试缩放，打不通时自动降级状态模式。', 120, 352);
  els.frameImg.src = c.toDataURL('image/png');
  S.lastFrameAt = Date.now();
}
function startDemo() {
  disconnect(false);
  S.mode = 'demo';
  S.manualClose = true;
  setPill('degraded', '演示模式');
  resetProgress();
  setStep('pair', 'is-done'); setStep('signal', 'is-done');
  setStep('negotiate', 'is-done'); setStep('media', 'is-done');
  setProgressDetail('演示模式：无真实连接，路径与延迟均为示意。');
  els.chipPath.textContent = '路径 · 演示 · 18ms';
  els.btnDisconnect.hidden = false;
  els.degraded.hidden = true;
  document.body.classList.remove('is-degraded');
  els.stageEmpty.hidden = true;
  els.hud.hidden = false;
  els.hudBottom.hidden = false;
  els.gestureHint.hidden = false;
  els.chipMode.textContent = '演示画面';
  els.chipQuality.textContent = '帧流预览';
  S.windows = normalizeWindows([
    { id: 1, title: 'XIsland — companion-48h', appName: 'Code', width: 1512, height: 945 },
    { id: 2, title: 'zsh — Mac', appName: '终端', width: 980, height: 640 },
    { id: 3, title: '予安的博客 · 技术', appName: 'Safari', width: 1280, height: 800 },
    { id: 4, title: '备忘录', appName: '备忘录', width: 760, height: 920 },
  ]);
  S.selectedCaptureId = S.windows[0]?.captureId ?? null;
  renderWindows(); updateWindowChip();
  drawDemoFrame(S.windows[0]);
  showFrameMode(true);
  S.statuses.clear();
  [
    { id: 'd1', title: '（演示）长任务运行中', detail: '状态列表来自 Mac 上报', state: 'running' },
    { id: 'd2', title: '（演示）等待你审批', detail: '审批大按钮在画面下方', state: 'approval' },
    { id: 'd3', title: '（演示）上一项已完成', detail: '', state: 'completed' },
  ].forEach(upsertStatus);
  renderStatuses();
  upsertApproval({
    id: 'demo-approval', title: '（演示）允许执行这一步吗？',
    detail: '真实审批会写清动作、来源与风险等级；高风险要二次确认。',
    risk: 'high', source: '演示', timeoutSec: 300,
  });
  addMessage('sys', '演示模式：以下内容均为本地示例');
  updateSendHint();
  toast('演示模式：没有连接任何设备');
}

/* ---------- 画面手势：捏合缩放 / 平移 / 双击 ---------- */
function applyView() {
  const r = els.stage.getBoundingClientRect();
  S.view = clampView(S.view, r.width, r.height);
  els.stageMedia.style.transform =
    'translate(' + S.view.x + 'px,' + S.view.y + 'px) scale(' + S.view.scale + ')';
  els.stage.classList.toggle('is-zoomed', S.view.scale > 1.01);
  els.btnZoomReset.textContent = Math.round(S.view.scale * 100) + '%';
}
function resetView() { S.view = identityView(); applyView(); }
function stagePoint(ev) {
  const r = els.stage.getBoundingClientRect();
  return { x: ev.clientX - r.left - r.width / 2, y: ev.clientY - r.top - r.height / 2, r };
}
(function initGestures() {
  const pointers = new Map();
  let pinch = null, lastTap = 0, lastTapPos = null;
  els.stage.addEventListener('pointerdown', (ev) => {
    if (ev.target.closest('button, a, input, textarea, .scan-overlay, .stage-empty')) return;
    pointers.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });
    if (pointers.size === 2) {
      const [a, b] = [...pointers.values()];
      pinch = { dist: Math.hypot(a.x - b.x, a.y - b.y), view: { ...S.view } };
    }
    if (S.view.scale > 1.01) els.stage.setPointerCapture?.(ev.pointerId);
  });
  els.stage.addEventListener('pointermove', (ev) => {
    if (!pointers.has(ev.pointerId)) return;
    const prev = pointers.get(ev.pointerId);
    pointers.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });
    const r = els.stage.getBoundingClientRect();
    if (pointers.size === 2 && pinch) {
      const [a, b] = [...pointers.values()];
      const dist = Math.hypot(a.x - b.x, a.y - b.y);
      const mid = { x: (a.x + b.x) / 2 - r.left - r.width / 2, y: (a.y + b.y) / 2 - r.top - r.height / 2 };
      S.view = zoomAt(pinch.view, pinch.view.scale * (dist / Math.max(1, pinch.dist)),
        mid.x, mid.y, r.width, r.height);
      applyView();
    } else if (pointers.size === 1 && S.view.scale > 1.01) {
      S.view = panBy(S.view, ev.clientX - prev.x, ev.clientY - prev.y, r.width, r.height);
      applyView();
    }
  });
  const endPointer = (ev) => {
    const wasPinch = pointers.size >= 2;
    pointers.delete(ev.pointerId);
    if (pointers.size < 2) pinch = null;
    if (wasPinch || ev.type === 'pointercancel') return;
    // 双击/双点：放大到锚点或回全图
    const now = Date.now();
    const pos = stagePoint(ev);
    if (now - lastTap < 320 && lastTapPos
        && Math.hypot(pos.x - lastTapPos.x, pos.y - lastTapPos.y) < 48) {
      S.view = doubleTapView(S.view, pos.x, pos.y, pos.r.width, pos.r.height);
      applyView(); buzz(20);
      lastTap = 0; lastTapPos = null;
    } else { lastTap = now; lastTapPos = pos; }
  };
  els.stage.addEventListener('pointerup', endPointer);
  els.stage.addEventListener('pointercancel', endPointer);
  els.stage.addEventListener('wheel', (ev) => {
    if (!ev.ctrlKey && !ev.metaKey) return; // 普通滚动仍滚页面
    ev.preventDefault();
    const pos = stagePoint(ev);
    S.view = zoomAt(S.view, S.view.scale * (ev.deltaY < 0 ? 1.12 : 0.89),
      pos.x, pos.y, pos.r.width, pos.r.height);
    applyView();
  }, { passive: false });
  els.btnZoomIn.addEventListener('click', () => {
    const r = els.stage.getBoundingClientRect();
    S.view = zoomAt(S.view, S.view.scale * 1.4, 0, 0, r.width, r.height); applyView();
  });
  els.btnZoomOut.addEventListener('click', () => {
    const r = els.stage.getBoundingClientRect();
    S.view = zoomAt(S.view, S.view.scale / 1.4, 0, 0, r.width, r.height); applyView();
  });
  els.btnZoomReset.addEventListener('click', resetView);
  window.addEventListener('resize', applyView);
})();

/* ---------- 虚拟键盘构建 ---------- */
(function buildKeyboard() {
  for (const mod of MODIFIER_KEYS) {
    const b = document.createElement('button');
    b.type = 'button'; b.className = 'vk-key'; b.textContent = mod.label;
    b.setAttribute('aria-pressed', 'false');
    b.setAttribute('aria-label', '修饰键 ' + mod.id);
    b.addEventListener('click', () => {
      const on = !S.stickyMods.has(mod.id);
      if (on) S.stickyMods.add(mod.id); else S.stickyMods.delete(mod.id);
      b.classList.toggle('is-armed', on);
      b.setAttribute('aria-pressed', String(on));
      buzz(15);
    });
    els.vkMods.appendChild(b);
  }
  for (const row of KEY_ROWS) {
    const div = document.createElement('div');
    div.className = 'vk-row';
    for (const keyDef of row) {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'vk-key' + (keyDef.wide ? ' is-wide' : '');
      b.textContent = keyDef.label;
      b.addEventListener('click', () => {
        sendKeyEvent(buildKeyEvent(keyDef, [...S.stickyMods]), keyDef.label);
        S.stickyMods.clear();
        els.vkMods.querySelectorAll('.vk-key').forEach((n) => {
          n.classList.remove('is-armed'); n.setAttribute('aria-pressed', 'false');
        });
      });
      div.appendChild(b);
    }
    els.vkRows.appendChild(div);
  }
  const syncMode = () => {
    els.vkModeDirect.setAttribute('aria-pressed', String(settings.keyboardDirect));
    els.vkModeComposer.setAttribute('aria-pressed', String(!settings.keyboardDirect));
  };
  els.vkModeDirect.addEventListener('click', () => {
    settings.keyboardDirect = true; saveSettings(); syncMode();
  });
  els.vkModeComposer.addEventListener('click', () => {
    settings.keyboardDirect = false; saveSettings(); syncMode();
  });
  syncMode();
  els.btnToggleKeyboard.addEventListener('click', () => {
    const open = els.vkeyboard.hidden;
    els.vkeyboard.hidden = !open;
    els.btnToggleKeyboard.setAttribute('aria-expanded', String(open));
    els.btnToggleKeyboard.textContent = open ? '收起键盘' : '虚拟键盘';
  });
})();

/* ---------- 虚拟触控板（开关打开才出现） ---------- */
function applyTouchpadSetting() {
  els.touchpadCard.hidden = !settings.touchpad;
  els.setTouchpad.setAttribute('aria-checked', String(settings.touchpad));
  els.padCursor.hidden = !settings.touchpad || els.hud.hidden;
}
(function initTouchpad() {
  const active = new Map();
  let start = null, lastSend = 0, pending = { dx: 0, dy: 0 };
  const moveCursor = (dx, dy) => {
    S.padCursorPos.x = Math.min(.97, Math.max(.03, S.padCursorPos.x + dx / 900));
    S.padCursorPos.y = Math.min(.94, Math.max(.06, S.padCursorPos.y + dy / 620));
    els.padCursor.style.left = (S.padCursorPos.x * 100) + '%';
    els.padCursor.style.top = (S.padCursorPos.y * 100) + '%';
    els.padCursor.hidden = !settings.touchpad;
  };
  els.touchpad.addEventListener('pointerdown', (ev) => {
    active.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });
    if (!start) start = { at: Date.now(), moved: 0, pointers: active.size };
    start.pointers = Math.max(start.pointers, active.size);
    els.touchpad.setPointerCapture?.(ev.pointerId);
    const r = els.touchpad.getBoundingClientRect();
    els.touchpadDot.style.left = (ev.clientX - r.left) + 'px';
    els.touchpadDot.style.top = (ev.clientY - r.top) + 'px';
  });
  els.touchpad.addEventListener('pointermove', (ev) => {
    if (!active.has(ev.pointerId) || !start) return;
    const prev = active.get(ev.pointerId);
    const dx = ev.clientX - prev.x, dy = ev.clientY - prev.y;
    active.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });
    start.moved += Math.hypot(dx, dy);
    const r = els.touchpad.getBoundingClientRect();
    els.touchpadDot.style.left = (ev.clientX - r.left) + 'px';
    els.touchpadDot.style.top = (ev.clientY - r.top) + 'px';
    const action = interpretPadGesture({
      pointers: active.size, dx, dy, durationMs: 999, movedPx: 999,
    });
    if (action.kind === 'move') moveCursor(action.dx, action.dy);
    pending.dx += action.dx || 0; pending.dy += action.dy || 0;
    const now = Date.now();
    if (now - lastSend > 50 && (pending.dx || pending.dy)) { // 20Hz 节流
      sendPointer({ kind: action.kind, dx: pending.dx, dy: pending.dy });
      pending = { dx: 0, dy: 0 }; lastSend = now;
    }
  });
  const end = (ev) => {
    active.delete(ev.pointerId);
    if (active.size || !start) return;
    const action = interpretPadGesture({
      pointers: start.pointers, durationMs: Date.now() - start.at, movedPx: start.moved,
    });
    if (action.kind === 'click') { buzz(25); sendPointer(action); }
    if (pending.dx || pending.dy) {
      sendPointer({ kind: start.pointers >= 2 ? 'scroll' : 'move', ...pending });
      pending = { dx: 0, dy: 0 };
    }
    start = null;
  };
  els.touchpad.addEventListener('pointerup', end);
  els.touchpad.addEventListener('pointercancel', end);
  $('btnPadLeft').addEventListener('click', () => { buzz(25); sendPointer({ kind: 'click', button: 'left' }); });
  $('btnPadRight').addEventListener('click', () => { buzz(25); sendPointer({ kind: 'click', button: 'right' }); });
})();

/* ---------- 设置页构建 ---------- */
(function buildSettings() {
  /* 外观 · 液态玻璃无极调节（v3.6）：单一 0–100 值连续映射，
     glass.js 已在首屏绘制前应用；这里负责滑杆同步/持久化/跨标签。 */
  const Glass = window.XIslandGlass;
  let glassValue = Glass ? Glass.read() : 50;
  const syncGlassUI = (applyVars = true) => {
    if (!Glass) return;
    const { opts } = applyVars ? Glass.apply(glassValue) : { opts: Glass.mediaOpts() };
    const pct = Math.round(glassValue);
    els.glassTint.value = String(glassValue);
    els.glassTint.style.setProperty('--glass-fill', glassValue + '%');
    els.glassTint.setAttribute('aria-valuetext', pct + '%');
    els.glassTintValue.textContent = pct + '%';
    const blocked = opts.reducedTransparency || opts.contrastMore;
    els.glassTint.disabled = blocked;
    els.btnGlassReset.disabled = blocked;
    els.glassTintNote.textContent = opts.reducedTransparency
      ? '系统已开启「减少透明度」，玻璃按无障碍设置显示为实色，滑杆暂不生效。'
      : opts.contrastMore
        ? '系统已开启「增加对比度」，玻璃按无障碍设置加深，滑杆暂不生效。'
        : '连续调节，不分档；双击恢复默认。';
  };
  if (Glass && els.glassTint) {
    syncGlassUI();
    els.glassTint.addEventListener('input', () => {
      glassValue = Glass.clamp(parseFloat(els.glassTint.value));
      Glass.apply(glassValue);
      Glass.save(glassValue);
      const pct = Math.round(glassValue);
      els.glassTint.style.setProperty('--glass-fill', glassValue + '%');
      els.glassTint.setAttribute('aria-valuetext', pct + '%');
      els.glassTintValue.textContent = pct + '%';
    });
    const resetGlass = () => {
      glassValue = Glass.DEFAULT;
      Glass.save(glassValue);
      syncGlassUI();
      buzz(20);
      toast('液态玻璃已恢复默认');
    };
    els.btnGlassReset.addEventListener('click', resetGlass);
    els.glassTint.addEventListener('dblclick', resetGlass);
    window.addEventListener('storage', (e) => {
      if (e.key !== Glass.KEY) return;
      glassValue = Glass.clamp(e.newValue);
      syncGlassUI();
    });
    for (const q of ['(prefers-color-scheme: dark)',
                     '(prefers-reduced-transparency: reduce)',
                     '(prefers-contrast: more)']) {
      const mq = window.matchMedia(q);
      if (mq.addEventListener) mq.addEventListener('change', () => syncGlassUI());
    }
  }

  els.setTouchpad.addEventListener('click', () => {
    settings.touchpad = !settings.touchpad;
    saveSettings(); applyTouchpadSetting(); buzz(20);
    toast(settings.touchpad ? '虚拟触控板已打开，在画面下方' : '虚拟触控板已关闭');
    if (settings.touchpad) els.touchpadCard.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
  });
  els.setHaptics.setAttribute('aria-checked', String(settings.haptics));
  els.setHaptics.addEventListener('click', () => {
    settings.haptics = !settings.haptics;
    saveSettings();
    els.setHaptics.setAttribute('aria-checked', String(settings.haptics));
    buzz(30);
  });
  els.qualitySeg.querySelectorAll('[data-quality]').forEach((b) => {
    b.addEventListener('click', () => {
      settings.quality = b.dataset.quality;
      saveSettings(); applyQuality(); buzz(20);
      toast('画质：' + QUALITY_PRESETS[settings.quality].label);
    });
  });
  for (const cat of PUSH_CATEGORIES) {
    const row = document.createElement('div');
    row.className = 'push-row';
    const text = document.createElement('div');
    text.className = 'setting-text';
    const strong = document.createElement('strong');
    strong.textContent = cat.label + '静音';
    const hint = document.createElement('span');
    hint.textContent = cat.hint;
    text.append(strong, hint);
    const sw = document.createElement('button');
    sw.type = 'button'; sw.className = 'switch';
    sw.setAttribute('role', 'switch');
    sw.setAttribute('aria-label', cat.label + '静音');
    sw.setAttribute('aria-checked', String(settings.pushMute[cat.id]));
    sw.innerHTML = '<span class="switch-knob"></span>';
    sw.addEventListener('click', () => {
      settings.pushMute[cat.id] = !settings.pushMute[cat.id];
      saveSettings();
      sw.setAttribute('aria-checked', String(settings.pushMute[cat.id]));
      buzz(18);
    });
    row.append(text, sw);
    els.pushMuteRows.appendChild(row);
  }
  const syncNotify = () => {
    if (!('Notification' in window)) {
      els.notifyState.textContent = '此浏览器不支持系统通知';
      els.btnNotifyPerm.disabled = true;
      return;
    }
    const map = { granted: '系统通知已开启', denied: '系统通知被浏览器拒绝', default: '系统通知未开启' };
    els.notifyState.textContent = map[Notification.permission] || '';
    els.btnNotifyPerm.hidden = Notification.permission === 'granted';
  };
  els.btnNotifyPerm.addEventListener('click', async () => {
    try { await Notification.requestPermission(); } catch { /* ignore */ }
    syncNotify();
  });
  syncNotify();
  applyTouchpadSetting();
  applyQuality(false);
})();

/* ---------- 事件绑定 ---------- */
$('btnScan').addEventListener('click', startScan);
els.btnRefreshWindows.addEventListener('click', () => {
  if (S.mode === 'demo') { toast('演示窗口已是最新'); return; }
  if (!S.wsOpen && !S.dc) { toast('还没连上，先配对连接'); return; }
  requestWindows(true);
});
els.windowSearch.addEventListener('input', renderWindows);
$('btnScanHero').addEventListener('click', startScan);
$('btnScanStop').addEventListener('click', stopScan);
$('btnDemo').addEventListener('click', startDemo);
$('btnPaste').addEventListener('click', async () => {
  let text = '';
  try { text = await navigator.clipboard.readText(); } catch { /* 无权限时手动粘贴 */ }
  const p = parsePairingText(text);
  if (p && applyPairing(p)) { toast('配对信息已填好，正在连接'); connect(); return; }
  toast('剪贴板里没有配对链接，把链接粘到下面任意一栏也行', 4500);
  els.inRoom.focus();
});
[els.inRoom, els.inToken, els.inSignal].forEach((input) => {
  input.addEventListener('paste', (ev) => {
    const text = (ev.clipboardData || window.clipboardData).getData('text');
    const p = parsePairingText(text);
    if (p && (p.room || p.signal)) {
      ev.preventDefault();
      applyPairing(p);
      toast('已识别配对链接');
    }
  });
});
els.pairForm.addEventListener('submit', (ev) => { ev.preventDefault(); connect(); });
$('btnForget').addEventListener('click', () => {
  localStorage.removeItem(LS_KEY);
  localStorage.removeItem(LS_SIGNING); // HS256 降级记录一并清
  try { sessionStorage.removeItem(LS_SIGNING); } catch { /* ignore */ }
  // IndexedDB 里的不可导出私钥也删，下次配对重新生成身份
  signingKeyStore.delete().catch(() => { /* ignore */ });
  signingIdentityPromise = null;
  S.signingAlg = ''; S.hs256KeyB64url = ''; S.deviceFingerprint = '';
  S.guestScopes = null; S.guestToken = '';
  els.inRemember.checked = false;
  els.inToken.value = '';
  toast('已清除这台手机上存的配对');
});
els.btnDisconnect.addEventListener('click', () => { disconnect(true); toast('已断开'); });
$('btnRetryMedia').addEventListener('click', async () => {
  if (!hasGuestScope(S.guestScopes, 'view')) {
    toast('这次配对没有「查看」权限，没有画面可重试', 4000);
    return;
  }
  if (!S.wsOpen) { connect(); return; }
  toast('重新协商画面…');
  sendApp({ kind: 'request-media' });
  S.gotOffer = false;
  clearTimeout(S.timers.offerFallback);
  // host 开了 WebRTC 就等它重新 offer（ICE restart 在 host 侧做）；
  // 没开就只靠帧流，不再往空气里 offer。
  if (S.hostWebRTC !== false) {
    S.timers.offerFallback = setTimeout(() => { if (!S.gotOffer) makeOffer(true); }, 6000);
  }
  armMediaTimeout();
});
els.btnToggleFrame.addEventListener('click', () => {
  const on = !S.frameMode;
  els.btnToggleFrame.dataset.manual = on ? '1' : '';
  if (on && !S.lastFrameAt) {
    sendApp({ kind: 'request-snapshot' });
    toast('已向 Mac 要一帧，回来就切帧流显示');
  }
  showFrameMode(on);
});
els.btnMute.addEventListener('click', () => {
  els.video.muted = !els.video.muted;
  els.btnMute.textContent = els.video.muted ? '声音关' : '声音开';
  els.btnMute.setAttribute('aria-pressed', String(els.video.muted));
  if (!els.video.muted) els.video.play().catch(() => {});
});
$('btnFullscreen').addEventListener('click', () => {
  const target = els.stage;
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
  else if (target.requestFullscreen) target.requestFullscreen().catch(() => toast('这个浏览器不支持全屏'));
  else toast('这个浏览器不支持全屏');
});
document.addEventListener('visibilitychange', () => {
  if (!document.hidden && S.mode === 'live') refreshPathType();
});

/* ---------- 安装提示 + Service Worker ---------- */
let installPrompt = null;
window.addEventListener('beforeinstallprompt', (ev) => {
  ev.preventDefault();
  installPrompt = ev;
  els.btnInstall.hidden = false;
});
els.btnInstall.addEventListener('click', async () => {
  if (!installPrompt) return;
  installPrompt.prompt();
  await installPrompt.userChoice.catch(() => {});
  installPrompt = null;
  els.btnInstall.hidden = true;
});
if ('serviceWorker' in navigator && (location.protocol === 'https:' || location.hostname === 'localhost' || location.hostname === '127.0.0.1')) {
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('./sw.js').catch(() => { /* 离线壳注册失败不影响使用 */ });
  });
}

/* ---------- 启动：链接配对优先，其次已存配对 ---------- */
(function init() {
  resetProgress();
  updateSendHint();
  renderWindows();
  applyView();
  // 旧版明文私钥不等配对、启动即迁移进 IndexedDB 并清除明文
  ensureSigningMigration();
  const fromUrl = parsePairingText(location.href);
  const hasUrlPairing = fromUrl && fromUrl.token && (fromUrl.room || fromUrl.pairingId);
  // 只要地址里带令牌类参数就立刻抹掉（配对 ID 链接、guestToken 链接
  // 以前会留在地址栏/历史/Referer 里），demo 等无害参数保留。
  if (/[?#&](token|code|guestToken|pairingId)=/.test(location.href)) {
    const keep = new URLSearchParams(location.search).get('demo') === '1' ? '?demo=1' : '';
    history.replaceState(null, '', location.pathname + keep);
  }
  if (hasUrlPairing) {
    applyPairing(fromUrl);
    connect();
  } else if (loadSavedPairing()) {
    setPill('idle', '已存配对，点连接');
    toast('已填好上次的配对，点「连接」即可');
  }
  if (new URLSearchParams(location.search).get('demo') === '1') startDemo();
})();

/* ---------- 底部导航选中态 ---------- */
(function initTabbar() {
  const links = [...document.querySelectorAll('.tabbar a[data-tab]')];
  if (!links.length || !('IntersectionObserver' in window)) return;
  const byId = new Map(links.map((a) => [a.getAttribute('href').slice(1), a]));
  const seen = new Map();
  const io = new IntersectionObserver((entries) => {
    for (const e of entries) seen.set(e.target.id, e.intersectionRatio);
    let best = null, bestRatio = 0;
    for (const [id, r] of seen) if (r > bestRatio) { bestRatio = r; best = id; }
    if (!best) return;
    for (const a of links) {
      const on = a === byId.get(best);
      a.classList.toggle('is-active', on);
      if (on) a.setAttribute('aria-current', 'location'); else a.removeAttribute('aria-current');
    }
  }, { threshold: [0, .25, .5, .75] });
  for (const id of byId.keys()) { const el = document.getElementById(id); if (el) io.observe(el); }
  links[0].classList.add('is-active');
})();
