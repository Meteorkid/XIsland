// Agent-session bridge: submit an approval request to mac-host and wait
// for the phone's signed decision receipt (stage-3 closed loop).
//
//   agent -> POST /api/approval-request        (host broadcasts to phone)
//   phone -> signed decision -> host router    (one-shot, session-bound)
//   agent -> GET  /api/approval-requests/<id>  (poll until terminal)
//
// No relay server: the agent talks to the Mac host on loopback/LAN with
// the host token; the phone decision arrives over local WS or the
// signaling room and is verified on the host before it lands here.

import { createApprovalRequest, toCompanionCommandV2 } from './model.mjs';

const TERMINAL = new Set(['approved', 'denied', 'modified', 'answered', 'expired', 'cancelled']);

async function httpJson(fetchImpl, url, { method = 'GET', token, body } = {}) {
  const res = await fetchImpl(url, {
    method,
    headers: {
      ...(body !== undefined ? { 'content-type': 'application/json' } : {}),
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch { /* keep null */ }
  return { status: res.status, json };
}

/**
 * Submit one approval request and resolve with the terminal receipt:
 *   { request, command } where command is the CompanionProtocol v2 shape
 *   ({kind, sessionId, requestId, params?/text?}) the agent session
 *   applies, or null when expired/cancelled (agent must not proceed).
 *
 * Options: hostBase (http://127.0.0.1:48765), token, pollMs, timeoutMs,
 * fetchImpl (tests), sleepImpl (tests).
 */
export async function requestApproval(input, options = {}) {
  const {
    hostBase = 'http://127.0.0.1:48765',
    token,
    pollMs = 500,
    timeoutMs = 15 * 60_000,
    fetchImpl = fetch,
    sleepImpl = (ms) => new Promise((r) => setTimeout(r, ms)),
  } = options;
  // Validate locally first so a malformed request fails before any I/O.
  const local = createApprovalRequest({
    ...input,
    id: input.id ?? globalThis.crypto.randomUUID(),
  });
  const submitted = await httpJson(fetchImpl, `${hostBase}/api/approval-request`, {
    method: 'POST',
    token,
    body: {
      id: local.id,
      sessionId: local.sessionId,
      agent: local.agent,
      title: local.title,
      category: local.category,
      risk: local.risk,
      action: local.action,
      params: local.params,
      ttlMs: Math.max(1_000, Date.parse(local.expiresAt) - Date.parse(local.createdAt)),
    },
  });
  if (submitted.status !== 202) {
    throw new Error(`approval submit failed: HTTP ${submitted.status} ${submitted.json?.message ?? ''}`.trim());
  }

  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const got = await httpJson(
      fetchImpl,
      `${hostBase}/api/approval-requests/${encodeURIComponent(local.id)}`,
      { token },
    );
    if (got.status !== 200 || !got.json?.request) {
      throw new Error(`approval poll failed: HTTP ${got.status}`);
    }
    const request = got.json.request;
    if (TERMINAL.has(request.status)) {
      const decision = request.decision
        ? { kind: request.decision, text: request.decisionText ?? undefined }
        : null;
      return {
        request,
        command: decision && request.status !== 'expired' && request.status !== 'cancelled'
          ? toCompanionCommandV2(local, decision)
          : null,
      };
    }
    if (Date.now() >= deadline) {
      // Best-effort cancel so the phone card does not linger.
      await httpJson(
        fetchImpl,
        `${hostBase}/api/approval-requests/${encodeURIComponent(local.id)}/cancel`,
        { method: 'POST', token },
      ).catch(() => {});
      throw new Error(`approval request ${local.id} timed out after ${timeoutMs}ms`);
    }
    await sleepImpl(pollMs);
  }
}
