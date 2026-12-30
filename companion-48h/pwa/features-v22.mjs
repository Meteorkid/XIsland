/* XIsland Companion 协议 v2.2 增量功能 — PWA 侧纯逻辑（无 DOM，Node 可测）。
   约定见 ../docs/bridge-protocol-v2.md §十。全部为新增 kind/字段，
   v2 信封与旧 kind 不变，旧客户端忽略不认识的消息即可。
   四块：语音口述草稿、截图附件分片、任务关注与分类推送、设备列表模型。 */
import { b64Encode, sha256Pure } from './bridge-v2.mjs';

/* ---------- 1. 语音口述草稿（SpeechRecognition） ----------
   铁律：识别结果只进草稿（输入框），绝不自动发送；用户审改后点
   「发送」才走既有 injectText 注入。不支持/无权限时诚实降级为打字，
   不假装能听。 */
export function speechRecognitionCtor(scope = globalThis) {
  if (!scope || typeof scope !== 'object') return null;
  const ctor = scope.SpeechRecognition || scope.webkitSpeechRecognition;
  return typeof ctor === 'function' ? ctor : null;
}

export const DICTATION_UNSUPPORTED_HINT =
  '这台手机的浏览器不支持语音口述（SpeechRecognition），请打字输入；'
  + '换系统浏览器或 HTTPS 入口打开本页可能可用。';

const DICTATION_ERROR_HINTS = {
  'not-allowed': '麦克风权限被拒绝：到浏览器设置里允许本站用麦克风，或改打字。',
  'service-not-allowed': '浏览器拒绝了语音识别服务，改打字输入。',
  'no-speech': '没听到声音，再试一次或改打字。',
  'audio-capture': '麦克风打不开：检查权限与占用，或改打字。',
  network: '语音识别需要联网，当前网络不可用，改打字输入。',
  aborted: '口述已取消，草稿保留。',
};

export function dictationErrorHint(code) {
  return DICTATION_ERROR_HINTS[String(code || '')]
    || '语音口述出错（' + String(code || 'unknown') + '），草稿保留，可改打字。';
}

/** 把一段识别定稿拼进已有草稿：中文不加空格，英文词间补一个空格，
    已有句末标点/空白时不重复补。纯函数，审稿前只改草稿不发送。 */
export function appendDictationDraft(draft, finalText) {
  const add = String(finalText || '').trim();
  const base = String(draft || '');
  if (!add) return base;
  if (!base.trim()) return add;
  const needsSpace = !/[\s，。！？；：、,.!?;:]$/.test(base)
    && /^[A-Za-z0-9]/.test(add) && /[A-Za-z0-9]$/.test(base.trimEnd());
  return base.trimEnd() + (needsSpace ? ' ' : '') + add;
}

/**
 * 口述控制器：注入 recognition 工厂便于测试。
 * onDraft(finalText) 只在定稿时回调（调用方拼进输入框）；
 * onInterim(text) 临时结果只展示、不进草稿；onState(state, hint)。
 * 本类没有任何发送能力——发送永远由用户点发送按钮触发。
 */
export class DictationDraft {
  constructor({ createRecognition, lang = 'zh-CN', onDraft, onInterim, onState } = {}) {
    this.createRecognition = createRecognition
      || (() => { const C = speechRecognitionCtor(); return C ? new C() : null; });
    this.lang = lang;
    this.onDraft = onDraft || (() => {});
    this.onInterim = onInterim || (() => {});
    this.onState = onState || (() => {});
    this.recognition = null;
    this.listening = false;
  }

  get supported() {
    try { return Boolean(this.createRecognition()); } catch { return false; }
  }

  start() {
    if (this.listening) return true;
    let rec = null;
    try { rec = this.createRecognition(); } catch { rec = null; }
    if (!rec) {
      this.onState('unsupported', DICTATION_UNSUPPORTED_HINT);
      return false;
    }
    this.recognition = rec;
    let failed = false;
    rec.lang = this.lang;
    rec.interimResults = true;
    rec.continuous = true;
    rec.maxAlternatives = 1;
    rec.onresult = (ev) => {
      if (this.recognition !== rec || failed) return;
      let interim = '';
      const results = ev && ev.results ? ev.results : [];
      for (let i = (ev && ev.resultIndex) || 0; i < results.length; i += 1) {
        const alt = results[i] && results[i][0];
        const text = alt ? String(alt.transcript || '') : '';
        if (!text) continue;
        if (results[i].isFinal) this.onDraft(text.trim());
        else interim += text;
      }
      this.onInterim(interim.trim());
    };
    rec.onerror = (ev) => {
      if (this.recognition !== rec) return;
      failed = true;
      this.listening = false;
      const code = ev && ev.error ? String(ev.error) : 'unknown';
      this.onState('error', dictationErrorHint(code));
    };
    rec.onend = () => {
      if (this.recognition !== rec) return;
      this.recognition = null;
      this.listening = false;
      this.onInterim('');
      // 浏览器通常在 onerror 后紧接着发 onend，不能冲掉权限提示。
      if (!failed) this.onState('idle', '');
    };
    try {
      rec.start();
    } catch {
      this.onState('error', dictationErrorHint('audio-capture'));
      return false;
    }
    this.listening = true;
    this.onState('listening', '正在听…说完点「停止口述」，文字先进草稿、不会自动发送。');
    return true;
  }

  cancel() {
    const rec = this.recognition;
    this.recognition = null;
    this.listening = false;
    try { rec?.abort?.(); } catch { /* 已结束 */ }
    this.onInterim('');
    this.onState('idle', '');
  }

  stop() {
    if (this.recognition && this.listening) {
      try { this.recognition.stop(); } catch { /* 已结束 */ }
    }
    this.listening = false;
  }
}

/* ---------- 2. 截图附件分片 ----------
   手机选图/拍照 → attachment-begin + attachment-chunk×N +
   attachment-complete，经信令房间或 DataChannel/本地 WS 直连。
   原始字节每片 32KB（base64 ≈43.7KB，落在信令 64KB 载荷上限内），
   单图 ≤8MiB、≤256 片；Mac 侧落临时文件后粘贴图片或注入路径。
   scope=inject（与文字注入同级），大小/速率双限流见 signaling。 */
export const ATTACHMENT_MAX_BYTES = 8 * 1024 * 1024;
export const ATTACHMENT_CHUNK_RAW_BYTES = 32 * 1024;
export const ATTACHMENT_MAX_CHUNKS = Math.ceil(ATTACHMENT_MAX_BYTES / ATTACHMENT_CHUNK_RAW_BYTES);
export const ATTACHMENT_MIME_TYPES = [
  'image/png', 'image/jpeg', 'image/webp', 'image/gif', 'image/heic', 'image/heif',
];
export const ATTACHMENT_DELIVERIES = ['paste', 'path'];

export function validateAttachmentMeta({ name, mime, totalBytes, delivery } = {}) {
  if (!ATTACHMENT_MIME_TYPES.includes(String(mime || '').toLowerCase())) {
    return { ok: false, code: 'unsupported_mime', message: '只支持 PNG/JPEG/WebP/GIF/HEIC 图片附件' };
  }
  if (!Number.isInteger(totalBytes) || totalBytes <= 0) {
    return { ok: false, code: 'empty', message: '图片是空的，换一张试试' };
  }
  if (totalBytes > ATTACHMENT_MAX_BYTES) {
    return {
      ok: false, code: 'too_large',
      message: '图片超过 ' + Math.round(ATTACHMENT_MAX_BYTES / 1024 / 1024)
        + 'MB 上限，先压缩或裁剪再发',
    };
  }
  if (delivery !== undefined && !ATTACHMENT_DELIVERIES.includes(delivery)) {
    return { ok: false, code: 'bad_delivery', message: '投递方式只能是粘贴图片或注入路径' };
  }
  if (name !== undefined && (typeof name !== 'string' || name.length > 200)) {
    return { ok: false, code: 'bad_name', message: '文件名太长' };
  }
  return { ok: true, count: Math.ceil(totalBytes / ATTACHMENT_CHUNK_RAW_BYTES) };
}

export function sha256Hex(bytes) {
  return [...sha256Pure(bytes)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/** 生成 begin/chunk/complete 三段消息的 payload 序列（纯函数）。
    bytes 为 Uint8Array；caption 可选，Mac 粘贴图片后另行注入说明文字。 */
export function buildAttachmentMessages({
  attachmentId, name, mime, bytes, delivery = 'paste', caption, sessionId,
} = {}) {
  const data = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes || []);
  const verdict = validateAttachmentMeta({ name, mime, totalBytes: data.length, delivery });
  if (!verdict.ok) throw new TypeError('attachment: ' + verdict.message);
  if (!attachmentId) throw new TypeError('attachment: attachmentId 必填');
  const count = verdict.count;
  const begin = {
    attachmentId, name: String(name || 'screenshot'), mime: String(mime).toLowerCase(),
    totalBytes: data.length, count, chunkRawBytes: ATTACHMENT_CHUNK_RAW_BYTES,
    sha256: sha256Hex(data), delivery,
    ...(caption ? { caption: String(caption).slice(0, 2000) } : {}),
    ...(sessionId ? { sessionId } : {}),
  };
  const chunks = [];
  for (let index = 0; index < count; index += 1) {
    const slice = data.subarray(index * ATTACHMENT_CHUNK_RAW_BYTES,
      Math.min((index + 1) * ATTACHMENT_CHUNK_RAW_BYTES, data.length));
    chunks.push({
      attachmentId, index, count, data: b64Encode(slice),
      ...(sessionId ? { sessionId } : {}),
    });
  }
  const complete = { attachmentId, count, ...(sessionId ? { sessionId } : {}) };
  return { begin, chunks, complete };
}

/* ---------- 3. 任务关注与分类推送 ----------
   关注某个窗口/会话，之后 supplement（补充信息）/ approval（审批）/
   completion（完成）三类事件才推送；全局静音或分类静音时只留列表、
   不震动不弹。关注 24 小时过期，过期自动失效需重新关注。 */
export const FOLLOW_CATEGORIES = ['supplement', 'approval', 'completion'];
export const FOLLOW_CATEGORY_LABELS = {
  supplement: '补充', approval: '审批', completion: '完成',
};
export const FOLLOW_TTL_MS = 24 * 60 * 60 * 1000;

export function normalizeFollowCategories(input) {
  if (input === undefined || input === null) return [...FOLLOW_CATEGORIES];
  const list = Array.isArray(input) ? input
    : typeof input === 'string' ? input.split(/[\s,]+/).filter(Boolean) : null;
  if (!list) return null;
  const wanted = new Set();
  for (const entry of list) {
    if (!FOLLOW_CATEGORIES.includes(entry)) return null;
    wanted.add(entry);
  }
  return FOLLOW_CATEGORIES.filter((c) => wanted.has(c));
}

/** 一条关注记录：{key, windowID?, sessionId?, title, categories,
    createdAt, expiresAt}。key 由 window/session 派生，重复关注即续期。 */
export function makeFollow({ windowID, sessionId, title, categories } = {}, nowMs = Date.now()) {
  const cats = normalizeFollowCategories(categories);
  if (!cats) throw new TypeError('follow: 未知推送分类');
  if (windowID === undefined && !sessionId) {
    throw new TypeError('follow: windowID 或 sessionId 至少给一个');
  }
  const key = windowID !== undefined && windowID !== null
    ? 'window:' + windowID : 'session:' + sessionId;
  return {
    key,
    ...(windowID !== undefined && windowID !== null ? { windowID } : {}),
    ...(sessionId ? { sessionId: String(sessionId) } : {}),
    title: String(title || '未命名任务').slice(0, 120),
    categories: cats,
    createdAt: nowMs,
    expiresAt: nowMs + FOLLOW_TTL_MS,
  };
}

export function pruneFollows(follows, nowMs = Date.now()) {
  return (Array.isArray(follows) ? follows : [])
    .filter((f) => f && typeof f === 'object' && Number.isFinite(f.expiresAt)
      && f.expiresAt > nowMs && Array.isArray(f.categories));
}

export function upsertFollow(follows, follow, nowMs = Date.now()) {
  const kept = pruneFollows(follows, nowMs).filter((f) => f.key !== follow.key);
  kept.push(follow);
  return kept;
}

/**
 * 分类推送判定：事件 {category, windowID?, sessionId?} 是否该打扰用户。
 * prefs = {muted: 全局静音, mutedCategories: []}。
 * 返回 {deliver, reason}；deliver=false 时调用方只更新列表不震动/不弹，
 * 与 approval 静音策略同口径（静音≠丢弃）。
 */
export function evaluateFollowPush(follows, prefs, event, nowMs = Date.now()) {
  const category = event && event.category;
  if (!FOLLOW_CATEGORIES.includes(category)) {
    return { deliver: false, reason: 'unknown_category' };
  }
  const live = pruneFollows(follows, nowMs);
  const match = live.find((f) =>
    (event.windowID !== undefined && event.windowID !== null
      && String(f.windowID) === String(event.windowID))
    || (event.sessionId && f.sessionId === String(event.sessionId)));
  if (!match) {
    const expired = (Array.isArray(follows) ? follows : []).some((f) => f
      && ((event.windowID != null && String(f.windowID) === String(event.windowID))
        || (event.sessionId && f.sessionId === String(event.sessionId))));
    return { deliver: false, reason: expired ? 'follow_expired' : 'not_followed' };
  }
  if (!match.categories.includes(category)) {
    return { deliver: false, reason: 'category_not_followed' };
  }
  if (prefs && prefs.muted) return { deliver: false, reason: 'muted' };
  if (prefs && Array.isArray(prefs.mutedCategories)
      && prefs.mutedCategories.includes(category)) {
    return { deliver: false, reason: 'category_muted' };
  }
  return { deliver: true, reason: 'ok', follow: match };
}

/* ---------- 4. 设备管理列表模型 ----------
   host 经信令拉取同 host 公钥下的全部配对设备，脱敏后推给 PWA：
   只含名称/指纹短码/scope/状态/时间，绝不含任何令牌与公钥全文。
   撤销：手机只能撤销本机（isCurrent），其它设备在 Mac 上撤销。 */
export function normalizeDeviceList(input) {
  const list = Array.isArray(input) ? input
    : input && Array.isArray(input.devices) ? input.devices : [];
  return list
    .filter((d) => d && typeof d === 'object' && d.pairingId)
    .map((d) => ({
      pairingId: String(d.pairingId),
      name: String(d.name || '未命名设备').slice(0, 64),
      fingerprintShort: String(d.fingerprintShort
        || (d.fingerprint ? String(d.fingerprint).slice(0, 16) : '')).slice(0, 16),
      guestScopes: Array.isArray(d.guestScopes)
        ? d.guestScopes.filter((s) => ['view', 'approve', 'inject'].includes(s)) : [],
      status: ['pending', 'redeemed', 'revoked', 'expired', 'cancelled'].includes(d.status)
        ? d.status : 'redeemed',
      isCurrent: Boolean(d.isCurrent),
      registeredAt: d.registeredAt || null,
      lastSeenAt: d.lastSeenAt || null,
      sessionExpiresAt: d.sessionExpiresAt || null,
    }));
}

export const DEVICE_STATUS_LABELS = {
  pending: '待配对', redeemed: '已配对', revoked: '已撤销',
  expired: '已过期', cancelled: '已取消',
};
