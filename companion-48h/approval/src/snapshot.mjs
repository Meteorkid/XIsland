// Status snapshot generator, wire-compatible with CompanionProtocol.swift:
// CompanionSnapshot { protocolVersion, sequence, generatedAt, allowsDecisions,
// sessions[] } and CompanionDigest (focus + counts, 512-byte budget).
// Dates are ISO-8601 strings, matching the Swift codec's .iso8601 strategy.

import { PHASE_PRIORITY, needsUser, normalizePhase } from './model.mjs';

export const PROTOCOL_VERSION = 1;
export const DIGEST_BYTE_BUDGET = 512;

export function normalizeSession(session) {
  if (!session?.id || !session?.agent) throw new TypeError('session requires id and agent');
  return {
    id: String(session.id),
    agent: String(session.agent),
    title: String(session.title ?? ''),
    project: String(session.project ?? ''),
    phase: normalizePhase(session.phase),
    updatedAt: (session.updatedAt ? new Date(session.updatedAt) : new Date()).toISOString(),
  };
}

/** Priority desc, then newest, then id — same total order as Swift `ordered`. */
export function orderSessions(sessions) {
  return [...sessions].sort((a, b) =>
    PHASE_PRIORITY[b.phase] - PHASE_PRIORITY[a.phase]
    || b.updatedAt.localeCompare(a.updatedAt)
    || a.id.localeCompare(b.id));
}

/**
 * Stateful generator: sequence is monotonic per instance so companions can
 * drop late/old packets. allowsDecisions defaults to false (safe side) and
 * must be opted into by the Mac host, never by the companion.
 */
export class SnapshotGenerator {
  #sequence = 0;
  constructor({ allowsDecisions = false } = {}) { this.allowsDecisions = allowsDecisions; }
  get sequence() { return this.#sequence; }

  next(sessions, now = new Date()) {
    const normalized = sessions.map(normalizeSession);
    this.#sequence += 1;
    return {
      protocolVersion: PROTOCOL_VERSION,
      sequence: this.#sequence,
      generatedAt: now.toISOString(),
      allowsDecisions: this.allowsDecisions,
      sessions: orderSessions(normalized),
      pendingCount: normalized.filter((s) => needsUser(s.phase)).length,
    };
  }

  /** Derive sessions from approval requests + background sessions in one call. */
  fromRequests(requests, backgroundSessions = [], now = new Date()) {
    const fromRequests = requests
      .filter((r) => r.status === 'pending')
      .map((r) => ({
        id: r.sessionId, agent: r.agent, title: r.title, project: r.project,
        phase: r.category === 'question' ? 'waitingQuestion' : 'waitingApproval',
        updatedAt: r.createdAt,
      }));
    return this.next([...fromRequests, ...backgroundSessions], now);
  }
}

const byteLength = (s) => Buffer.byteLength(s, 'utf8');

/**
 * CompanionDigest: only the focus session + counts. If the encoded digest
 * exceeds the 512-byte Bluetooth budget, shrink title/project (by code point,
 * never splitting a character) until it fits.
 */
export function digestOf(snapshot) {
  const ordered = orderSessions(snapshot.sessions.map(normalizeSession));
  let focus = ordered[0] ?? null;
  const build = (f) => ({
    protocolVersion: PROTOCOL_VERSION,
    sequence: snapshot.sequence,
    focus: f,
    totalCount: ordered.length,
    pendingCount: ordered.filter((s) => needsUser(s.phase)).length,
    allowsDecisions: snapshot.allowsDecisions ?? false,
  });
  let digest = build(focus);
  while (focus && byteLength(JSON.stringify(digest)) > DIGEST_BYTE_BUDGET
         && (focus.title.length > 0 || focus.project.length > 0)) {
    focus = focus.title.length >= focus.project.length
      ? { ...focus, title: [...focus.title].slice(0, -4).join('') }
      : { ...focus, project: [...focus.project].slice(0, -4).join('') };
    digest = build(focus);
  }
  return digest;
}

/** Example snapshot used by the demo and tests: one approval, one question, one running. */
export function buildExampleSnapshot(now = new Date()) {
  const gen = new SnapshotGenerator({ allowsDecisions: true });
  const t = (offsetSec) => new Date(now.getTime() - offsetSec * 1000).toISOString();
  const snapshot = gen.next([
    { id: 'sess-run-1', agent: 'Codex', title: '跑全量测试', project: 'XIsland', phase: 'running', updatedAt: t(30) },
    { id: 'sess-ask-1', agent: 'Claude Code', title: '用哪种缓存策略？', project: 'meteor-store', phase: 'waitingQuestion', updatedAt: t(120) },
    { id: 'sess-appr-1', agent: 'Claude Code', title: '删除旧构建产物', project: 'XIsland', phase: 'waitingApproval', updatedAt: t(60) },
    { id: 'sess-idle-1', agent: 'Codex', title: '已完成', project: 'XIsland', phase: 'idle', updatedAt: t(3600) },
  ], now);
  return { snapshot, digest: digestOf(snapshot) };
}
