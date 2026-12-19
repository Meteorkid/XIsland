// Category muting: decide whether an event may interrupt the user.
//
// Rules, in order (first match wins):
//   1. critical-risk approvals bypass muting by default — silencing the one
//      message that can stop a destructive action defeats the channel.
//      (Configurable: criticalBypass=false, for users who really mean it.)
//   2. muted category          -> suppress
//   3. inside quiet hours      -> suppress (approval/question included;
//                                 they stay pending and visible in snapshot)
//   4. per-category rate limit -> suppress (digest-style categories)
//   5. otherwise               -> deliver
// Suppressed != dropped: callers keep the request pending; only the push is
// withheld, and the reason is returned for audit/UI ("已静音：夜间时段").

import { CATEGORIES } from './model.mjs';

export function createMutePolicy({
  mutedCategories = [],
  quietHours = null, // { start: '23:00', end: '08:00', tzOffsetMinutes: 480 }
  minIntervalMsByCategory = {},
  criticalBypass = true,
} = {}) {
  for (const c of mutedCategories) {
    if (!CATEGORIES.includes(c)) throw new TypeError(`unknown category ${c}`);
  }
  if (quietHours) {
    for (const f of ['start', 'end']) {
      if (!/^\d{2}:\d{2}$/.test(quietHours[f] ?? '')) throw new TypeError(`quietHours.${f} must be HH:MM`);
    }
  }
  return Object.freeze({
    mutedCategories: [...mutedCategories],
    quietHours,
    minIntervalMsByCategory: { ...minIntervalMsByCategory },
    criticalBypass,
  });
}

function minutesOfDay(now, tzOffsetMinutes = 0) {
  const shifted = new Date(now.getTime() + tzOffsetMinutes * 60_000);
  return shifted.getUTCHours() * 60 + shifted.getUTCMinutes();
}
const parseHM = (s) => Number(s.slice(0, 2)) * 60 + Number(s.slice(3, 5));

export function inQuietHours(quietHours, now) {
  if (!quietHours) return false;
  const t = minutesOfDay(now, quietHours.tzOffsetMinutes ?? 0);
  const start = parseHM(quietHours.start);
  const end = parseHM(quietHours.end);
  if (start === end) return false;
  return start < end ? t >= start && t < end : t >= start || t < end; // wraps midnight
}

/**
 * @param event { category, risk }
 * @param lastSentAtByCategory { [category]: Date|number } for rate limiting
 * @returns { deliver: boolean, reason: string }
 */
export function evaluateMute(policy, event, { now = new Date(), lastSentAtByCategory = {} } = {}) {
  if (!CATEGORIES.includes(event.category)) throw new TypeError(`unknown category ${event.category}`);
  if (policy.criticalBypass && event.category === 'approval' && event.risk === 'critical') {
    return { deliver: true, reason: 'critical_bypass' };
  }
  if (policy.mutedCategories.includes(event.category)) return { deliver: false, reason: 'category_muted' };
  if (inQuietHours(policy.quietHours, now)) return { deliver: false, reason: 'quiet_hours' };
  const minInterval = policy.minIntervalMsByCategory[event.category];
  const last = lastSentAtByCategory[event.category];
  if (minInterval && last !== undefined && now.getTime() - new Date(last).getTime() < minInterval) {
    return { deliver: false, reason: 'rate_limited' };
  }
  return { deliver: true, reason: 'ok' };
}
