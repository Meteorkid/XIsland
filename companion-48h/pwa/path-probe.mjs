/* 三路路径探测与选择（clean-room 纯逻辑，浏览器/Node 共用）。
   路径梯队（零中转，无 TURN）：
     lan         局域网 host 直连（私网 IPv4 / mDNS / 链路本地）
     ipv6        公网 IPv6 host 直连（无 NAT，跨网也直达）
     stun        STUN 辅助 NAT 打洞（srflx/prflx）
     relay-chunk 信令通道 frame-chunk 分片降级（先出帧，非媒体中转）
     state       状态模式兜底（审批/状态/文字，永不黑屏）
   隐私铁律：本模块只输出路径类型与 RTT，绝不保存/返回 IP、端口、
   candidate 原文。classify 只在函数内看地址判类别，出参无地址。
   STUN 隐私：公共 STUN 只回显本机公网映射地址给本机浏览器，
   不传画面/审批内容；但 STUN 服务器能看到请求来源 IP 与时间。
   可用 pairing 的 iceServers 覆盖/关闭（stunEnabled=false 时不打洞，
   直接走 relay-chunk/state）。 */

export const PATH_KINDS = ['lan', 'ipv6', 'stun', 'relay-chunk', 'state'];
export const PATH_LABELS = {
  lan: '直连（局域网）',
  ipv6: '直连（IPv6）',
  stun: 'NAT 穿透',
  'relay-chunk': '信令分片',
  state: '状态模式',
};
// 基础分：梯队差足够大，RTT 只在同梯队/相邻梯队间微调，不跨级翻盘
const BASE_SCORE = { lan: 400, ipv6: 350, stun: 300, 'relay-chunk': 150, state: 50 };

export const DEFAULT_STUN_SERVERS = [
  { urls: ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'] },
  { urls: ['stun:stun.cloudflare.com:3478'] },
];
export const STUN_PRIVACY_NOTE =
  '公共 STUN 只回显公网映射地址，不传画面与审批；服务器可见请求来源 IP 与时间，可在配对配置里关闭。';

const isV6 = (a) => typeof a === 'string' && a.includes(':');
function isPrivateV4(a) {
  const m = /^(\d{1,3})\.(\d{1,3})\./.exec(a || '');
  if (!m) return false;
  const [x, y] = [+m[1], +m[2]];
  return x === 10 || x === 127 || (x === 172 && y >= 16 && y <= 31) ||
    (x === 192 && y === 168) || (x === 169 && y === 254) || (x === 100 && y >= 64 && y <= 127);
}
function isGlobalV6(a) {
  const s = String(a || '').toLowerCase();
  return isV6(s) && !s.startsWith('fe8') && !s.startsWith('fe9') &&
    !s.startsWith('fea') && !s.startsWith('feb') && // fe80::/10 链路本地
    !s.startsWith('fc') && !s.startsWith('fd') &&   // fc00::/7 ULA
    s !== '::1';
}

/** ICE candidate（对象或字符串）→ 路径类型。地址只进不出。 */
export function classifyCandidate(input) {
  let type = '', address = '';
  if (typeof input === 'string') {
    const parts = input.replace(/^candidate:/, '').split(/\s+/);
    address = parts[4] || '';
    const ti = parts.indexOf('typ');
    type = ti >= 0 ? parts[ti + 1] || '' : '';
  } else if (input && typeof input === 'object') {
    type = input.candidateType || input.type || '';
    address = input.address || input.ip || '';
  }
  if (type === 'srflx' || type === 'prflx') return 'stun';
  if (type === 'relay') return 'state'; // 零中转：不该出现，出现也不用
  if (type === 'host') {
    if (/\.local$/i.test(address)) return 'lan'; // mDNS 隐藏地址
    if (isGlobalV6(address)) return 'ipv6';
    if (isV6(address) || isPrivateV4(address) || !address) return 'lan';
    return 'stun'; // 公网 IPv4 host：按公网直连梯队
  }
  return 'state';
}

export function scorePath(kind, rttMs) {
  const base = BASE_SCORE[kind] ?? 0;
  const rtt = Number.isFinite(rttMs) ? Math.max(0, Math.min(rttMs, 2000)) : 300;
  return base - rtt / 10; // RTT 最多扣 200 分，不跨两级
}

/** 探测计划：分片/状态立即并行出首帧，直连三路错峰探测后切换。 */
export function probePlan({ stunEnabled = true, ipv6Hint = true } = {}) {
  const plan = [
    { kind: 'state', delayMs: 0, role: 'first-frame' },
    { kind: 'relay-chunk', delayMs: 0, role: 'first-frame' },
    { kind: 'lan', delayMs: 0, role: 'probe' },
  ];
  if (ipv6Hint) plan.push({ kind: 'ipv6', delayMs: 150, role: 'probe' });
  if (stunEnabled) plan.push({ kind: 'stun', delayMs: 300, role: 'probe' });
  return plan;
}

/** 只留 kind/rtt/at 的报告，剥掉任何地址类字段（纵深防御）。 */
export function sanitizePathReport(report) {
  if (!report || !PATH_KINDS.includes(report.kind)) return null;
  return {
    kind: report.kind,
    label: PATH_LABELS[report.kind],
    rttMs: Number.isFinite(report.rttMs) ? Math.round(report.rttMs) : null,
    at: Number.isFinite(report.at) ? report.at : null,
  };
}

/**
 * 首帧优先选择器：
 * - 初始即 state（有状态/审批 UI，永不黑屏），relay-chunk 帧到即升级；
 * - 直连探测成功且分数高出当前 margin 才切换（防抖动）；
 * - 当前路径失败立即降到已知最好存活路径，无则 state；
 * - 审批在途集合跨切换保留，ack 才移除——切换不丢审批。
 */
export class PathSelector {
  constructor({ upgradeMargin = 20, now = () => Date.now() } = {}) {
    this.upgradeMargin = upgradeMargin;
    this.now = now;
    this.current = { kind: 'state', rttMs: null, since: now() };
    this.alive = new Map([['state', { kind: 'state', rttMs: null }]]);
    this.pendingApprovals = new Set();
    this.events = []; // {from,to,rttMs,at,reason} 无地址
    this.firstFrameAt = null;
    this.firstFrameKind = null;
  }
  report(kind, rttMs = null) {
    if (!PATH_KINDS.includes(kind)) return this.current;
    this.alive.set(kind, { kind, rttMs });
    if (this.firstFrameAt === null && kind !== 'state') {
      this.firstFrameAt = this.now(); this.firstFrameKind = kind;
    }
    const cur = scorePath(this.current.kind, this.current.rttMs);
    const next = scorePath(kind, rttMs);
    if (kind === this.current.kind) { this.current.rttMs = rttMs; return this.current; }
    if (next > cur + this.upgradeMargin) this._switch(kind, rttMs, 'upgrade');
    return this.current;
  }
  fail(kind) {
    this.alive.delete(kind);
    if (kind !== this.current.kind) return this.current;
    let best = { kind: 'state', rttMs: null };
    for (const p of this.alive.values())
      if (scorePath(p.kind, p.rttMs) > scorePath(best.kind, best.rttMs)) best = p;
    this._switch(best.kind, best.rttMs, 'fallback');
    return this.current;
  }
  _switch(kind, rttMs, reason) {
    const from = this.current.kind;
    this.current = { kind, rttMs, since: this.now() };
    this.events.push({ from, to: kind, rttMs, at: this.now(), reason });
  }
  trackApproval(id) { if (id) this.pendingApprovals.add(String(id)); }
  ackApproval(id) { this.pendingApprovals.delete(String(id)); }
  /** 切换后需在新路径重发的审批 id（原样保留，不丢不重造）。 */
  approvalsToReplay() { return [...this.pendingApprovals]; }
  uiState() {
    const r = sanitizePathReport({ ...this.current, at: this.current.since });
    return { ...r, text: r.rttMs == null ? r.label : `${r.label} · ${r.rttMs}ms` };
  }
}
