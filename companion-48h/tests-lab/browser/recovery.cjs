'use strict';
const { hostFor, until } = require('./fixtures.cjs');

// 仅在本测试页替换传输，用确定性的短计时检查 2/4/8/15/30 秒退避分支和次数。
// 首个 socket 打开后断线，后续重试都模拟握手一直未建立。
async function testBackoff(browser, base, check) {
  const page = await browser.newPage();
  try {
    await page.addInitScript(() => {
      const schedule = window.setTimeout.bind(window);
      window.retryLog = [];
      window.setTimeout = (fn, delay, ...args) => {
        if ([2000, 4000, 8000, 10000, 15000, 30000].includes(delay)) {
          window.retryLog.push(delay);
          return schedule(fn, 40, ...args);
        }
        return schedule(fn, delay, ...args);
      };
      window.connections = 0;
      window.WebSocket = class {
        static OPEN = 1;
        constructor() {
          if (++window.connections > 1) return;
          schedule(() => {
            this.readyState = 1;
            this.onopen();
            if (window.editingTarget) document.querySelector('#inSignal').value += 'other';
            this.close();
          }, 0);
        }
        close() {
          this.readyState = 3;
          schedule(() => this.onclose?.({ code: 1006 }), 0);
        }
        send() {}
      };
    });
    await page.goto(base);
    await page.fill('#inRoom', 'local-test');
    await page.fill('#inToken', await page.evaluate(() => crypto.randomUUID()));
    await page.fill('#inSignal', base.replace('http:', 'ws:'));
    await page.click('#btnConnect');
    await page.waitForFunction(() => document.querySelector('#connPillText').textContent === '连接失败',
      null, { timeout: 4000 });
    check('retry/five-handshake-timeouts', await page.evaluate(() => connections === 6 &&
      retryLog.filter(ms => ms !== 10000).join() === '15000,2000,4000,8000,15000,30000'));
    await page.evaluate(() => { window.editingTarget = true; window.connections = 0; });
    await page.click('#btnConnect');
    await page.waitForFunction(() => document.querySelector('#connPillText').textContent === '连接失败',
      null, { timeout: 4000 });
    check('retry/edited-destination-stopped', await page.evaluate(() => connections === 1 &&
      document.querySelector('#stageHint').textContent.includes('更改')));
  } finally { await page.close(); }
}

module.exports = async function recovery({ browser, base, endpoint, check, snap }) {
  await testBackoff(browser, base, check);
  const page = await browser.newPage({ viewport: { width: 390, height: 844 }, isMobile: true,
    hasTouch: true, locale: 'zh-CN', colorScheme: 'dark', reducedMotion: 'reduce' });
  const errors = [];
  page.on('pageerror', error => errors.push(error.name));
  page.setDefaultTimeout(4500);
  const $ = selector => page.locator(selector);
  const sayApproval = () => $('.approval').textContent();
  const pair = async host => {
    const previous = host.received.filter(m => m.type === 'peer-joined').length;
    await page.evaluate(raw => {
      const event = new Event('paste', { cancelable: true });
      Object.defineProperty(event, 'clipboardData', { value: { getData: () => raw } });
      document.querySelector('#inRoom').dispatchEvent(event);
    }, host.qr);
    await $('#btnConnect').click();
    await until(() => host.received.filter(m => m.type === 'peer-joined').length > previous);
  };
  const guestScopes = ['view', 'approve', 'inject'];
  const host = await hostFor(endpoint, guestScopes);
  let second;
  try {
    await page.goto(base);
    await $('#inRemember').check();
    await pair(host);
    const request = { requestId: 'verify', sessionId: 'pair-a', title: '复核参数', risk: 'critical',
      params: { count: 2 }, timeoutSec: 90 };
    const decisions = () => host.received.filter(m => m.kind === 'approval-result');
    host.send('approval-request', request);
    await $('.btn-approve').click();
    await page.waitForTimeout(125);
    const gated = await $('.btn-approve').isVisible() && !decisions().length;
    check('critical/second-tap', gated && (await $('.risk').textContent()).includes('极高'));
    if (gated) {
      await $('.approval-answer button').click();
      check('critical/modify-separate', await $('.approval-answer button').isVisible() &&
        (await $('.approval-answer button').textContent()).includes('确认'));
      await snap(page, 'critical', '#approvalCard');
      await $('.approval-answer button').click();
    }
    await until(() => decisions().length === 1);
    host.send('approval-resolved', { requestId: request.requestId, sessionId: request.sessionId,
      ok: false, code: 'approval_already_decided' });
    await page.waitForTimeout(160);
    check('approval/terminal', !await $('.approval').isVisible() && (await $('#msgLog').textContent()).includes('已处理'));
    if (await $('.approval').isVisible()) {
      host.send('approval-resolved', { requestId: request.requestId, ok: true });
      await $('.approval').waitFor({ state: 'hidden' });
    }

    // 复用主程序适配器发出的形状。权限元数据不属于用户可编辑参数。
    const permission = { requestId: 'permission', sessionId: 'pair-a', agent: '示例客户端',
      category: 'approval', title: '写入文件', risk: 'high', action: '保存审核摘要',
      params: { tool: 'Write', filePath: 'summary.md', canApprove: 'false' } };
    host.send('approval-request', permission);
    await $('.btn-deny').waitFor();
    check('permission/identity-action', (await sayApproval()).includes('示例客户端')
      && (await sayApproval()).includes(permission.action) && (await sayApproval()).includes('summary.md'));
    check('permission/native-only', await $('.btn-approve').isDisabled() && !await $('.btn-deny').isDisabled()
      && !await $('.approval-params').count());
    await snap(page, 'permission', '#approvalCard');
    host.send('approval-resolved', { requestId: 'permission', ok: false, code: 'approval_expired' });
    await page.waitForTimeout(120);
    check('permission/expired-closed', !await $('.approval').isVisible());
    if (await $('.approval').isVisible()) {
      host.send('approval-resolved', { requestId: 'permission', ok: true });
      await $('.approval').waitFor({ state: 'hidden' });
    }
    host.send('approval-request', { ...permission, requestId: 'supported',
      params: { ...permission.params, canApprove: 'true' } });
    await $('.btn-approve').waitFor();
    check('permission/approve-only', !await $('.btn-approve').isDisabled() && !await $('.approval-params').count());
    host.send('approval-resolved', { requestId: 'supported', ok: true });
    await $('.approval').waitFor({ state: 'hidden' });

    const interrupted = { ...request, requestId: 'interrupted', risk: 'low' };
    host.send('approval-request', interrupted);
    await $('.btn-deny').waitFor();
    host.close();
    await page.waitForFunction(() => /等 Mac/.test(document.querySelector('#connPillText').textContent));
    await $('.btn-deny').click();
    await page.waitForTimeout(225);
    check('approval/offline-no-false-success', !await $('.approval-sent').isVisible() &&
      await $('.approval-failure').isVisible());
    await host.join();
    host.send('approval-request', interrupted);
    await page.waitForTimeout(150);
    check('approval/replayed-no-auto-send', await $('.btn-deny').isVisible() && decisions().length === 1);
    if (await $('.btn-deny').isVisible()) {
      await $('.btn-deny').click();
      await until(() => decisions().length === 2);
      check('approval/explicit-resend', decisions()[1].payload.requestId === 'interrupted');
    }
    // 同一错误名在 error 和 approval-resolved 中分别表示签名过期与请求到期。
    const refusal = { v: 2, type: 'error', kind: 'error', requestId: 'interrupted', sessionId: 'other',
      code: 'approval_expired', message: 'expired', payload: { code: 'approval_expired' } };
    host.send('notice', refusal);
    await page.waitForTimeout(90);
    check('approval/ignore-unrelated-error', await $('.approval-sent').isVisible());
    host.send('notice', { ...refusal, sessionId: request.sessionId });
    await page.waitForTimeout(120);
    check('approval/signature-retry', await $('.approval-failure').isVisible() &&
      await $('.btn-deny').isEnabled() && decisions().length === 2);
    host.send('approval-resolved', { requestId: 'interrupted', sessionId: request.sessionId, ok: true });

    host.send('notice', { kind: 'hello', webrtc: { enabled: false } });
    await $('#degradedBanner').waitFor();
    host.send('state', { kind: 'stats', fps: 2, heartbeat: true });
    host.send('state', { items: [{ id: 'follow-a', sessionId: 'pair-a', state: 'running', title: '检查 A' }] });
    await $('.btn-follow').click();
    check('fallback/heartbeat', await $('#connPillText').textContent() === '状态模式');
    const followed = m => m.kind === 'follow-task' || m.payload?.kind === 'follow-task';
    await until(() => host.received.some(followed));
    await page.reload();
    await $('#btnConnect').click();
    await until(() => host.received.filter(followed).length >= 2);
    check('device/same-pairing-restored', host.received.filter(followed).at(-1)?.payload?.sessionId === 'pair-a');
    host.send('state', { items: [
      { id: 'chat', sessionId: 'other', state: 'running', title: '会话 A' },
      { id: 'window', windowID: 18, state: 'running', title: '窗口 B' },
    ] });
    const windowRow = $('.status-item').filter({ hasText: '窗口 B' });
    await windowRow.locator('.btn-follow').click();
    await page.waitForTimeout(150);
    const win = host.received.find(m => m.kind === 'follow-task' && m.payload?.windowID === 18);
    check('device/window-no-ambient-session', !!win && !win.sessionId && !win.payload.sessionId);
    await windowRow.locator('.btn-follow').click();
    await page.waitForTimeout(150);
    const removed = host.received.find(m => m.kind === 'unfollow-task' && m.payload?.windowID === 18);
    check('device/unfollow-same-window', !!removed && !removed.sessionId && !removed.payload.sessionId);
    await $('#btnToggleKeyboard').click();
    await $('#vkMods button').first().click();
    host.send('notice', { kind: 'error', code: 'unknown_control', message: 'injectKey' });
    await $('#vkNote').waitFor();
    second = await hostFor(endpoint, guestScopes);
    await pair(second);
    await until(() => second.received.some(m => m.payload?.kind === 'set-follow-prefs'));
    await page.waitForTimeout(150);
    check('device/follows-isolated', !second.received.some(followed));
    check('device/modifiers-cleared', !await $('#vkMods .is-armed').count() && await $('#vkNote').isHidden());
    check('recovery/no-page-errors', !errors.length);
  } finally {
    host.close(); second?.close();
    await page.close();
  }
};
