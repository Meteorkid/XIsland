'use strict';

const { hostFor, fakeSensors, until } = require('./fixtures.cjs');

// 页面内只替换不可在 CI 获取的传感器。所有权限和房间状态均由本机测试信令下发。
module.exports = async function flows({ browser, base, endpoint, check, snap }) {
  const page = await browser.newPage({
    viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, locale: 'zh-CN',
  });
  page.setDefaultTimeout(4000);
  const faults = [];
  page.on('pageerror', e => faults.push(e.name));
  const $ = s => page.locator(s);
  const click = s => $(s).click();
  const visible = s => $(s).isVisible();
  const say = s => $(s).textContent();
  await page.addInitScript(fakeSensors);
  await page.goto(base);
  const host = await hostFor(endpoint, ['view', 'approve', 'inject']);
  try {
    await page.evaluate(() => { sensors.deny = true; });
    await click('#btnScanHero');
    check('scan/denied', !(await visible('#scanOverlay')) && (await say('#toast')).includes('粘贴'));
    await page.evaluate(() => { sensors.deny = false; sensors.unsupported = true; });
    await click('#btnScanHero');
    await page.waitForTimeout(100);
    check('scan/unsupported-format', !await visible('#scanOverlay'));
    if (await visible('#btnScanStop')) await click('#btnScanStop');
    await page.evaluate(() => { sensors.unsupported = false; sensors.delayCamera = true; });
    await click('#btnScanHero');
    await page.waitForFunction(() => !!sensors.grant);
    await page.keyboard.press('Escape');
    await page.evaluate(() => { sensors.grant(); sensors.delayCamera = false; });
    await page.waitForTimeout(80);
    check('scan/cancel-permission', !await visible('#scanOverlay') &&
      await page.evaluate(() => sensors.opens === sensors.stops));
    await page.evaluate(() => { sensors.slow = true; });
    await click('#btnScan');
    await page.waitForFunction(() => !!sensors.finish);
    check('scan/focus', await page.evaluate(() => document.activeElement.id === 'btnScanStop'));
    await snap(page, 'scan');
    await click('#btnScanStop');
    await page.evaluate(() => {
      sensors.code = 'not-a-pairing'; sensors.finish(); sensors.slow = false;
    });
    await page.waitForTimeout(100);
    check('scan/cancel-late-result', await $('#toast').isHidden() &&
      await page.evaluate(() => sensors.opens === sensors.stops));
    await page.evaluate(() => { sensors.code = null; });
    await $('#inRemember').check();
    await click('#btnScanHero');
    await $('#scanOverlay').waitFor();
    await page.evaluate(code => { sensors.code = code; }, host.qr);
    await until(() => host.received.some(m => m.type === 'peer-joined'));
    check('room/redeemed', !await visible('#scanOverlay'));
    await snap(page, 'connecting');
    await page.reload();
    check('room/remembered', await $('#inRemember').isChecked() && await $('#inToken').inputValue() === '');
    await click('#btnConnect');
    await until(() => host.received.filter(m => m.type === 'peer-joined').length === 2);

    // 与独立信令协议相同，kind 允许只放在外层。
    host.send('state', { items: [{ id: 'local', title: '文档检查', state: 'running' }] });
    await page.getByText('文档检查', { exact: true }).waitFor();
    host.send('notice', { kind: 'hello', name: '测试 Mac', webrtc: { enabled: false } });
    await $('#degradedBanner').waitFor();
    check('fallback/pill', await say('#connPillText') === '状态模式');
    check('fallback/no-stale-actions', await $('#btnToggleFrame').isHidden() &&
      await $('#btnFullscreen').isHidden() && await $('#btnDisconnect').isVisible());
    check('fallback/no-empty-hud', !await visible('#stageHudBottom') && !await visible('#btnDemo'));
    await snap(page, 'state');

    const request = { requestId: 'r1', sessionId: 's1', title: '确认调整测试范围', risk: 'high',
      params: { scope: 'summary' }, timeoutSec: 120 };
    host.send('approval-request', request);
    await $('.btn-approve').waitFor();
    check('approval/outer-kind', await visible('.btn-approve'));
    const input = page.getByLabel('修改后的参数 JSON');
    await input.fill('invalid');
    await click('.approval-answer button');
    check('approval/invalid-json', (await say('#toast')).includes('JSON'));
    await input.fill('{"scope":"overview"}');
    await snap(page, 'edit', '#approvalCard');
    const decisions = () => host.received.filter(m => m.kind === 'approval-result');
    await click('.approval-answer button');
    await page.waitForTimeout(180);
    check('approval/modify-confirm', decisions().length === 0 &&
      await input.isVisible() && (await input.inputValue()).includes('overview'));
    await input.fill('{"scope":"changes"}');
    await click('.approval-answer button');
    check('approval/changed-needs-confirm', !decisions().length && await input.isVisible());
    await click('.approval-answer button');
    await until(() => decisions().length);
    const data = decisions()[0].payload;
    check('approval/modify-envelope', decisions().length === 1 && data.requestId === 'r1'
      && data.sessionId === 's1' && data.kind === 'modify' && data.envelope?.payload?.params?.scope === 'changes');
    host.send('approval-resolved', { requestId: 'r1', sessionId: 'other', ok: true });
    await page.waitForTimeout(100);
    check('approval/other-session-ignored', await visible('.approval-sent'));
    host.send('approval-resolved', { requestId: 'r1', ok: false, code: 'not_applied' });
    await $('.approval-failure').waitFor();
    check('approval/rejected-retry', await visible('.btn-deny') && (await say('#msgLog')).includes('未生效'));
    await click('.btn-deny');
    await until(() => decisions().length === 2);
    check('approval/retry-deny', decisions()[1].payload.kind === 'deny');
    host.send('approval-resolved', { requestId: 'r1', ok: true });
    await $('.approval').waitFor({ state: 'hidden' });
    check('approval/receipt', (await say('#msgLog')).includes('已确认审批决定'));
    const sample = await page.evaluate(() => {
      const c = document.createElement('canvas');
      c.width = 600; c.height = 320;
      const ctx = c.getContext('2d');
      ctx.fillStyle = '#18283a'; ctx.fillRect(0, 0, c.width, c.height);
      ctx.fillStyle = '#baf6cc'; ctx.font = '28px sans-serif'; ctx.fillText('本机测试帧 · JPEG', 140, 170);
      return c.toDataURL('image/jpeg').split(',')[1];
    });
    host.send('frame-chunk', { seq: 9, index: 0, count: 1, sessionId: 's1', data: 'c2FtcGxl' });
    await page.waitForTimeout(150);
    check('fallback/invalid-frame-hidden', await visible('#stageEmpty') && !await visible('#frameImg'));
    host.send('frame-chunk', { seq: 1, index: 0, count: 1, data: sample, sessionId: 's1' });
    await page.waitForFunction(() => document.querySelector('#frameImg').naturalWidth > 0);
    check('fallback/decoded-frame', await page.evaluate(() => document.querySelector('#frameImg').naturalWidth === 600));
    check('fallback/first-decode', (await say('#connPillText')).includes('帧流') &&
      await page.locator('[data-step="media"].is-done').count() === 1);
    const first = await $('#frameImg').getAttribute('src');
    host.send('frame-chunk', { seq: 2, index: 0, count: 1, data: sample, sessionId: 'stale' });
    host.send('frame-chunk', { seq: 3, index: 0, count: 1, data: 'c2FtcGxl', sessionId: 's1' });
    await page.waitForTimeout(120);
    check('fallback/stale-and-broken-ignored', first === await $('#frameImg').getAttribute('src'));
    host.send('notice', {kind:'error', code:'windowNotFound', sessionId:'previous-window'});
    await page.waitForTimeout(100);
    check('capture/late-error-ignored', await visible('#frameImg') && first === await $('#frameImg').getAttribute('src'));
    await snap(page, 'frame');
    host.send('device-list', { devices: [{ pairingId: 'fixture', isCurrent: true,
      name: '本机测试', status: 'redeemed', guestScopes: ['view', 'approve', 'inject'] }] }, 'control');
    await page.getByRole('button', { name: '撤销本机' }).click();
    check('device/confirm', await page.getByText('再点一次撤销本机').isVisible());
    await snap(page, 'device', '[aria-label="设备管理"]');
    host.send('approval-request', { ...request, requestId: 'r2', kind: 'approval-request' });
    await $('.btn-approve').waitFor();
    await click('.btn-approve');
    check('approval/high-confirm', await say('.btn-approve') === '确认批准' && decisions().length === 2);
    await host.revoke();
    await page.getByText(/已被撤销/, { exact: false }).first().waitFor();
    check('device/revoked', !(await visible('#degradedBanner')) && !(await visible('#frameImg')) &&
      !await visible('#stageHud') && !(await visible('.approval')) &&
      !await page.evaluate(() => !!localStorage.getItem('xisland-pwa-pairing-v1')));
    await snap(page, 'revoked');
    await page.reload();
    check('device/no-stale-reconnect', !await $('#inRemember').isChecked());
  } finally { host.close(); }

  const viewer = await hostFor(endpoint, ['view']);
  try {
    // 没有网页扫码能力的入口，手动粘贴信令生成的配对 JSON。
    await page.evaluate(raw => {
      const event = new Event('paste', { cancelable: true });
      Object.defineProperty(event, 'clipboardData', { value: { getData: () => raw } });
      document.querySelector('#inRoom').dispatchEvent(event);
    }, viewer.qr);
    check('room/manual-paste', !!await $('#inRoom').inputValue());
    await click('#btnConnect');
    await until(() => viewer.received.some(m => m.type === 'peer-joined'));
    await page.getByText(/这次配对没有「注入」/).first().waitFor();
    check('view-only/gates', await $('#btnSend').isDisabled() && await page.getByText('选图').isDisabled());
    await snap(page, 'view-only', '[aria-label="文字输入"]');
    await click('#btnForget');
    check('forget/disconnected', await $('#btnConnect').isVisible() && !await visible('#btnDisconnect') &&
      !(await $('#inRoom').inputValue()) && !(await $('#inToken').inputValue()) && await $('#btnSend').isDisabled());
    check('disconnect/clean', !(await visible('#stageHud')) && !await visible('#degradedBanner'));
  } finally { viewer.close(); }

  await page.goto(base + '?demo=1');
  await page.getByText('语音口述', { exact: true }).click();
  await page.evaluate(() => {
    sensors.speech.onerror({ error: 'not-allowed' });
    sensors.speech.onend();
  });
  check('voice/denial-visible', await page.locator('#composer ~ p[role="status"]').filter({hasText: '麦克风权限被拒绝'}).isVisible());
  await page.getByText('语音口述', { exact: true }).click();
  await page.evaluate(() => {
    const result = [{ transcript: '只生成草稿' }];
    result.isFinal = true;
    sensors.speech.onresult({ results: [result] });
    sensors.speech.onend();
  });
  check('voice/draft-only', await $('#textInput').inputValue() === '只生成草稿' && !(await say('#msgLog')).includes('只生成草稿'));
  await click('#btnDisconnect');
  check('demo/no-residue', !await visible('.approval') && !(await say('#statusList')).includes('演示'));
  check('runtime/no-page-errors', faults.length === 0);
  await page.close();
};
