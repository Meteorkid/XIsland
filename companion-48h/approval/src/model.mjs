// Structured approval event model.
//
// Semantics mirror Sources/CompanionShared/CompanionProtocol.swift (read-only
// reference): same phase names/priorities, decisions always carry the exact
// sessionId the user saw, and decision rights default to closed. This module
// adds what the wire protocol deliberately does not carry yet: a rich
// approval request (risk, editable parameters), a one-shot state machine,
// and a "modify parameters" decision kind proposed for protocol v2.

import { createHash, randomBytes } from 'node:crypto';

export const PHASES = ['idle', 'processing', 'running', 'waitingApproval', 'waitingQuestion'];
export const PHASE_PRIORITY = { waitingApproval: 4, waitingQuestion: 3, running: 2, processing: 1, idle: 0 };

/** Unknown phases from a newer peer degrade to idle, never throw (mirrors Swift). */
export function normalizePhase(raw) {
  return PHASES.includes(raw) ? raw : 'idle';
}
export function needsUser(phase) {
  return phase === 'waitingApproval' || phase === 'waitingQuestion';
}

export const CATEGORIES = ['approval', 'question', 'alert', 'info'];
export const RISK_LEVELS = ['low', 'medium', 'high', 'critical'];
export const DECISION_KINDS = ['approve', 'deny', 'modify', 'answer'];
export const REQUEST_STATUSES = ['pending', 'approved', 'denied', 'modified', 'answered', 'expired', 'cancelled'];

const SECRET_KEY = /(secret|token|password|passwd|api[_-]?key|credential|private|authorization|cookie|session)/i;

// Value-level patterns: secrets hide inside commands/URLs/env dumps under
// innocuous keys ({command: "curl -H 'Authorization: Bearer …'"}), so key
// names alone are not enough for push/display text.
const SECRET_VALUE_PATTERNS = [
  [/-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)/g, '•••'],
  [/(\bBearer\s+)[A-Za-z0-9._~+/=-]{8,}/gi, '$1•••'],
  [/(\b(?:secret|token|password|passwd|api[_-]?key|credential|authorization)\b\s*[:=]\s*)[^\s,;'"&]+/gi, '$1•••'],
  [/\b(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,})\b/g, '•••'],
  [/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b/g, '•••'], // JWT
  [/(\b[a-z][a-z0-9+.-]*:\/\/)[^/@\s:]+:[^/@\s]+@/gi, '$1•••@'], // URL credentials
  [/\/(?:Users|home)\/[^/\s'"]+/g, '~'], // home paths leak the account name
];

/** Redact secret-looking substrings from free text (title/action/params). */
export function redactText(text) {
  let out = String(text ?? '');
  for (const [pattern, replacement] of SECRET_VALUE_PATTERNS) out = out.replace(pattern, replacement);
  return out;
}

/** Deep-copy params with secret-looking keys AND values replaced, for display/push text. */
export function redactParams(value) {
  if (typeof value === 'string') return redactText(value);
  if (Array.isArray(value)) return value.map(redactParams);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, SECRET_KEY.test(k) ? '•••' : redactParams(v)]));
  }
  return value;
}

function requireString(obj, field) {
  if (typeof obj[field] !== 'string' || obj[field].trim() === '') {
    throw new TypeError(`approval request: "${field}" must be a non-empty string`);
  }
}

/**
 * Validate an editable-parameter schema:
 *   { key: { type: 'string'|'number'|'boolean', enum?: [...], min?: n, max?: n, maxLength?: n } }
 * Only keys listed here may be changed by a "modify" decision. Anything else
 * is rejected, so a chat reply can never smuggle in a new parameter.
 */
export function validateEditableSchema(schema = {}) {
  if (schema === null || typeof schema !== 'object' || Array.isArray(schema)) {
    throw new TypeError('editableParams must be an object');
  }
  for (const [key, rule] of Object.entries(schema)) {
    if (!rule || !['string', 'number', 'boolean'].includes(rule.type)) {
      throw new TypeError(`editableParams.${key}.type must be string|number|boolean`);
    }
    if (SECRET_KEY.test(key)) throw new TypeError(`editableParams.${key}: secret-looking keys are never editable remotely`);
  }
  return schema;
}

export function validateModifiedParams(schema, params) {
  if (!params || typeof params !== 'object' || Array.isArray(params) || Object.keys(params).length === 0) {
    throw new TypeError('modify decision requires a non-empty params object');
  }
  for (const [key, value] of Object.entries(params)) {
    const rule = schema[key];
    if (!rule) throw new TypeError(`modify: "${key}" is not an editable parameter`);
    if (typeof value !== rule.type || (rule.type === 'number' && !Number.isFinite(value))) {
      throw new TypeError(`modify: "${key}" must be a ${rule.type}`);
    }
    if (rule.enum && !rule.enum.includes(value)) throw new TypeError(`modify: "${key}" must be one of ${rule.enum.join('/')}`);
    if (rule.min !== undefined && value < rule.min) throw new TypeError(`modify: "${key}" < min ${rule.min}`);
    if (rule.max !== undefined && value > rule.max) throw new TypeError(`modify: "${key}" > max ${rule.max}`);
    if (rule.maxLength !== undefined && typeof value === 'string' && value.length > rule.maxLength) {
      throw new TypeError(`modify: "${key}" exceeds maxLength ${rule.maxLength}`);
    }
  }
  return params;
}

const CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; // no 0/O/1/I/L look-alikes

/**
 * Short human-typable code for chat replies. This code is a bearer
 * credential for decideByCode, so it MUST be random: deriving it from the
 * request id let anyone who saw the id (phone, relay, logs) recompute it.
 */
export function randomShortCode() {
  let code = '';
  while (code.length < 6) {
    for (const b of randomBytes(8)) {
      if (b >= 248) continue; // rejection sampling: 248 = 31*8, unbiased
      code += CODE_ALPHABET[b % CODE_ALPHABET.length];
      if (code.length === 6) break;
    }
  }
  return code;
}

/** @deprecated Deterministic legacy derivation; never use for authorization. */
export function shortCodeFor(id) {
  const digest = createHash('sha256').update(String(id)).digest();
  return [...digest.subarray(0, 6)].map((b) => CODE_ALPHABET[b % CODE_ALPHABET.length]).join('');
}

export function createApprovalRequest(input) {
  if (!input || typeof input !== 'object') throw new TypeError('approval request must be an object');
  for (const f of ['id', 'sessionId', 'agent', 'title']) requireString(input, f);
  const category = input.category ?? 'approval';
  if (!CATEGORIES.includes(category)) throw new TypeError(`category must be one of ${CATEGORIES.join('/')}`);
  const risk = input.risk ?? 'medium';
  if (!RISK_LEVELS.includes(risk)) throw new TypeError(`risk must be one of ${RISK_LEVELS.join('/')}`);
  const createdAt = input.createdAt ? new Date(input.createdAt) : new Date();
  if (input.ttlMs !== undefined && (!Number.isFinite(input.ttlMs) || input.ttlMs <= 0)) {
    throw new TypeError('ttlMs must be a positive number');
  }
  const expiresAt = input.expiresAt
    ? new Date(input.expiresAt)
    : new Date(createdAt.getTime() + (input.ttlMs ?? 15 * 60_000));
  if (Number.isNaN(createdAt) || Number.isNaN(expiresAt) || expiresAt <= createdAt) {
    throw new TypeError('expiresAt must be after createdAt');
  }
  return Object.freeze({
    id: input.id,
    sessionId: input.sessionId,
    agent: input.agent,
    title: input.title,
    project: input.project ?? '',
    category,
    risk,
    action: input.action ?? '',
    params: structuredClone(input.params ?? {}),
    editableParams: validateEditableSchema(structuredClone(input.editableParams ?? {})),
    status: 'pending',
    code: randomShortCode(),
    createdAt: createdAt.toISOString(),
    expiresAt: expiresAt.toISOString(),
    decision: null,
  });
}

const STATUS_BY_KIND = { approve: 'approved', deny: 'denied', modify: 'modified', answer: 'answered' };

/**
 * Apply a decision exactly once. Returns a new frozen request; the original
 * is untouched. Throws on: already decided, expired, session mismatch,
 * invalid modified params, empty answer text.
 */
export function applyDecision(request, decision, now = new Date()) {
  if (request.status !== 'pending') throw new Error(`request ${request.id} already ${request.status}; decisions are one-shot`);
  if (!decision || !DECISION_KINDS.includes(decision.kind)) throw new TypeError(`decision.kind must be one of ${DECISION_KINDS.join('/')}`);
  // The user decided on the item they saw; never let it land on another session.
  if (decision.sessionId !== request.sessionId) throw new Error('decision sessionId does not match request sessionId');
  if (decision.requestId !== undefined && decision.requestId !== request.id) throw new Error('decision requestId does not match request id');
  if (now > new Date(request.expiresAt)) throw new Error(`request ${request.id} expired at ${request.expiresAt}`);

  const recorded = {
    kind: decision.kind,
    actor: decision.actor ?? 'unknown',
    channel: decision.channel ?? 'unknown',
    decidedAt: (decision.decidedAt ? new Date(decision.decidedAt) : now).toISOString(),
  };
  if (decision.kind === 'modify') {
    recorded.params = structuredClone(validateModifiedParams(request.editableParams, decision.params));
    recorded.effectiveParams = { ...structuredClone(request.params), ...structuredClone(recorded.params) };
  }
  if (decision.kind === 'answer') {
    if (typeof decision.text !== 'string' || decision.text.trim() === '') throw new TypeError('answer decision requires non-empty text');
    recorded.text = decision.text;
  }
  if (decision.reason) recorded.reason = String(decision.reason);
  return Object.freeze({ ...request, status: STATUS_BY_KIND[decision.kind], decision: Object.freeze(recorded) });
}

export function expireIfNeeded(request, now = new Date()) {
  return request.status === 'pending' && now > new Date(request.expiresAt)
    ? Object.freeze({ ...request, status: 'expired' })
    : request;
}

/**
 * Map a decision onto the current CompanionProtocol.swift v1 command JSON
 * ({kind, sessionId, text?}). v1 has no "modify", so modify is carried as an
 * answer whose text is a versioned JSON payload the Mac side can recognise;
 * see toCompanionCommandV2 for the proposed native shape.
 */
export function toCompanionCommand(request, decision) {
  if (decision.kind === 'modify') {
    return { kind: 'answer', sessionId: request.sessionId, text: JSON.stringify({ v: 1, modify: decision.params, requestId: request.id }) };
  }
  if (decision.kind === 'answer') return { kind: 'answer', sessionId: request.sessionId, text: decision.text };
  return { kind: decision.kind, sessionId: request.sessionId };
}

/** Proposed protocol-v2 command: modify becomes a first-class kind. */
export function toCompanionCommandV2(request, decision) {
  // v2 always carries requestId: decisions route to the exact request the
  // user saw, never to whatever happens to be pending in the session.
  if (decision.kind === 'modify') return { kind: 'modify', sessionId: request.sessionId, requestId: request.id, params: decision.params };
  return { ...toCompanionCommand(request, decision), requestId: request.id };
}

/** In-memory registry: dedupes ids/codes, resolves chat short codes, enforces one-shot. */
export class ApprovalRegistry {
  #byId = new Map();
  #byCode = new Map();

  add(request) {
    if (this.#byId.has(request.id)) throw new Error(`duplicate request id ${request.id}`);
    const clash = this.#byCode.get(request.code);
    if (clash && clash.status === 'pending') throw new Error('short code collision; recreate the request for a fresh code');
    this.#byId.set(request.id, request);
    this.#byCode.set(request.code, request);
    return request;
  }
  get(id) { return this.#byId.get(id); }
  getByCode(code) { return this.#byCode.get(String(code).toUpperCase()); }
  pending(now = new Date()) {
    return [...this.#byId.values()].map((r) => expireIfNeeded(r, now)).filter((r) => r.status === 'pending');
  }
  decideByCode(code, decision, now = new Date()) {
    const request = this.getByCode(code);
    if (!request) throw new Error(`unknown approval code ${code}`);
    const decided = applyDecision(request, { ...decision, sessionId: request.sessionId, requestId: request.id }, now);
    this.#byId.set(decided.id, decided);
    this.#byCode.set(decided.code, decided);
    return decided;
  }
}
