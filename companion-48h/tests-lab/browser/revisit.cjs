'use strict';
const { hostFor, until } = require('./fixtures.cjs');

// 同一份本地配对在第二个页面恢复。旧页切回前台不能自动顶掉新页。
module.exports = async function revisit({ browser, base, endpoint, check }) {
  const host = await hostFor(endpoint, ['view', 'approve']);
  const context = await browser.newContext({ isMobile: true, viewport: { width: 390, height: 844 } });
  const joins = () => host.received.filter(m => m.type === 'peer-joined').length;
  try {
    await context.addInitScript(() => {
      window.XIslandNative = { post(value) {
        if (JSON.parse(value).method === 'ready') {
          setTimeout(() => XIslandShellNative.ready({ platform: 'android', version: 1, supportsNotify: true }));
        }
      }};
    });
    const old = await context.newPage();
    old.setDefaultTimeout(5000);
    await old.goto(base);
    await old.locator('#inRemember').check();
    await old.evaluate(text => XIslandShellNative.scanResult({text}), host.qr);
    await until(() => joins() === 1);
    const current = await context.newPage();
    current.setDefaultTimeout(5000);
    await current.goto(base);
    await current.evaluate(() => XIslandShellNative.notifyTap({
      category: 'approval', requestId: 'pending-id', sessionId: 'session-b',
    }));
    await current.locator('#btnConnect').click();
    await until(() => joins() === 2);
    await old.waitForFunction(() => document.getElementById('connPillText').textContent === '连接失败');
    host.send('approval-request', { requestId:'pending-id',sessionId:'session-b',title:'核对变更',risk:'low' });
    await current.locator('.approval.is-focused[data-session-id="session-b"]').waitFor();
    check('cold/request-focused-after-replay', await current.locator('.approval.is-focused').count() === 1);
    await old.bringToFront();
    await old.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
    await old.waitForTimeout(450);
    check('replaced/no-automatic-takeover', joins() === 2 &&
      await old.locator('#connPillText').innerText() === '连接失败');
    check('cold/no-silent-approval', !host.received.some(m => m.kind === 'approval-result'));
    await old.locator('#btnConnect').click();
    await until(() => joins() === 3);
    check('replaced/explicit-reconnect', joins() === 3);
    host.send('state', { items: [{ id:'previous',title:'旧主机任务',state:'running' }] });
    await old.getByText('旧主机任务', {exact:true}).waitFor();
    await old.locator('#textInput').fill('上一台主机草稿');
    await host.join();
    await old.getByText('旧主机任务',{exact:true}).waitFor({state:'hidden'});
    check('replaced/host-state-cleared', !(await old.locator('#textInput').inputValue()));
  } finally {
    await context.close();
    host.close();
  }
};
