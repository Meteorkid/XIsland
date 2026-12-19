// WeChat bridge push adapter.
//
// Bridge contract (muse-wechat-bridge, read-only reference): proactive push is
//   ilink.py proactive <to> <text> [--key <id>]
// using the cached context_token; --key is the idempotency key, so retries
// with the same key do not double-deliver. This adapter only *builds* that
// argv and hands it to an injected runner — it never spawns a process itself,
// never reads bridge credentials, and defaults to dry-run. The host wires a
// runner (execFile with an argv array, never a shell string) when ready.
//
// Inbound: the owner replies in chat with a short code, e.g.
//   批准 K7QX2M            拒绝 K7QX2M            改 K7QX2M limit=5 dryRun=true
// parseWeChatReply turns that into a structured decision; the host must still
// check the sender is the bound owner (bridge whitelist) and sign/verify the
// decision envelope before applying it. A chat message alone is not authority.

import { redactParams, redactText } from './model.mjs';
import { evaluateMute } from './mute.mjs';

const RISK_MARK = { low: '🟢', medium: '🟡', high: '🟠', critical: '🔴' };
const CATEGORY_LABEL = { approval: '待审批', question: '待回答', alert: '提醒', info: '通知' };

export function formatApprovalPush(request) {
  const lines = [
    `${RISK_MARK[request.risk]} ${CATEGORY_LABEL[request.category]} · ${redactText(request.agent)}`,
    redactText(request.title),
  ];
  if (request.project) lines.push(`项目：${redactText(request.project)}`);
  if (request.action) lines.push(`动作：${redactText(request.action)}`);
  const params = redactParams(request.params);
  if (Object.keys(params).length) lines.push(`参数：${JSON.stringify(params)}`);
  const editable = Object.keys(request.editableParams);
  if (editable.length) lines.push(`可改参数：${editable.join('、')}`);
  lines.push(`风险：${request.risk} · ${new Date(request.expiresAt).toISOString().slice(11, 16)} UTC 前有效`);
  lines.push('');
  lines.push(`批准 ${request.code}`);
  lines.push(`拒绝 ${request.code}`);
  if (editable.length) lines.push(`改 ${request.code} ${editable[0]}=<新值>`);
  return lines.join('\n');
}

function coerceValue(raw) {
  if (raw === 'true') return true;
  if (raw === 'false') return false;
  if (/^-?\d+(\.\d+)?$/.test(raw)) return Number(raw);
  return raw.replace(/^["']|["']$/g, '');
}

/** Parse an owner chat reply into { kind, code, params? , text? } or null. */
export function parseWeChatReply(text) {
  if (typeof text !== 'string') return null;
  const trimmed = text.trim();
  let m = trimmed.match(/^(批准|同意|approve|yes)\s+([A-Za-z0-9]{6})$/i);
  if (m) return { kind: 'approve', code: m[2].toUpperCase() };
  m = trimmed.match(/^(拒绝|否决|deny|no)\s+([A-Za-z0-9]{6})(?:\s+(.+))?$/i);
  if (m) return { kind: 'deny', code: m[2].toUpperCase(), ...(m[3] ? { reason: m[3] } : {}) };
  m = trimmed.match(/^(改|修改|modify)\s+([A-Za-z0-9]{6})\s+(.+)$/i);
  if (m) {
    const params = {};
    for (const pair of m[3].trim().split(/\s+/)) {
      const eq = pair.indexOf('=');
      if (eq <= 0) return null;
      params[pair.slice(0, eq)] = coerceValue(pair.slice(eq + 1));
    }
    return { kind: 'modify', code: m[2].toUpperCase(), params };
  }
  m = trimmed.match(/^(回答|answer)\s+([A-Za-z0-9]{6})\s+(.+)$/is);
  if (m) return { kind: 'answer', code: m[2].toUpperCase(), text: m[3].trim() };
  return null;
}

/** Build the bridge argv. Text travels as one argv element, never via shell. */
export function buildProactiveArgv({ python = 'python3', ilinkPath, to, text, key }) {
  if (!ilinkPath || !to || !text || !key) throw new TypeError('buildProactiveArgv requires ilinkPath, to, text, key');
  if (text.length > 4000) throw new TypeError('push text too long for a single proactive message; summarise or use send-segments');
  return [python, ilinkPath, 'proactive', to, text, '--key', key];
}

/**
 * Pusher with muting + idempotency. dryRun (default) returns the planned argv
 * without calling the runner. In live mode the runner receives argv and must
 * resolve to { code, stdout } (e.g. promisified execFile(argv[0], argv.slice(1))).
 */
export function createWeChatPusher({ to, ilinkPath, python, runner, dryRun = true, mutePolicy = null }) {
  if (!to || !ilinkPath) throw new TypeError('createWeChatPusher requires to and ilinkPath');
  if (!dryRun && typeof runner !== 'function') throw new TypeError('live mode requires an injected runner function');
  const lastSentAtByCategory = {};
  const sentKeys = new Set();

  return {
    async push(request, now = new Date()) {
      const key = `approval-${request.id}`;
      if (sentKeys.has(key)) return { delivered: false, reason: 'duplicate_key', key };
      if (mutePolicy) {
        const verdict = evaluateMute(mutePolicy, request, { now, lastSentAtByCategory });
        if (!verdict.deliver) return { delivered: false, reason: verdict.reason, key };
      }
      const argv = buildProactiveArgv({ python, ilinkPath, to, text: formatApprovalPush(request), key });
      if (dryRun) return { delivered: false, reason: 'dry_run', key, argv };
      const result = await runner(argv);
      if (result?.code !== 0) return { delivered: false, reason: 'bridge_error', key, argv, result };
      sentKeys.add(key);
      lastSentAtByCategory[request.category] = now;
      return { delivered: true, reason: 'ok', key, argv };
    },
  };
}
