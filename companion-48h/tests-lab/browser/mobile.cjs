'use strict';
// 两种引擎都跑同一套布局。注入的是原生事件格式，不把注入当作设备实测。
module.exports = async function mobile({ browser, base, check, report, snap }) {
  const page = await browser.newPage({ viewport: { width: 390, height: 844 },
    isMobile: true, hasTouch: true, deviceScaleFactor: 1, reducedMotion: 'reduce' });
  page.setDefaultTimeout(4000);
  const faults = [];
  page.on('pageerror', error => faults.push(error.name));
  try {
    await page.addInitScript(() => {
      window.sentMethods = [];
      window.XIslandNative = { post(text) {
        const { method } = JSON.parse(text);
        window.sentMethods.push(method);
        if (method === 'speak') window.lastSpeechID = JSON.parse(text).args.id;
        if (method === 'ready') setTimeout(() => window.XIslandShellNative.ready({
          platform: 'android', version: 1, supportsNotify: false, notificationAction: 'request',
        }));
      } };
      Object.defineProperty(Element.prototype, 'requestFullscreen', { value: undefined });
    });
    await page.goto(base + '?demo=1');
    await page.locator('.approval').waitFor({ state: 'attached' });
    await page.waitForFunction(() => document.documentElement.dataset.shell === 'android');
    check('shell/no-prompt-on-boot', !await page.evaluate(() => sentMethods.includes('enableNotifications')));
    await page.locator('[data-tab="settings"]').click();
    await page.locator('#btnNotifyPerm').click();
    check('shell/prompt-on-tap', await page.evaluate(() => sentMethods.filter(x => x === 'enableNotifications').length === 1));
    await page.evaluate(() => XIslandShellNative.ready({ platform: 'android', version: 1,
      supportsNotify: false, notificationAction: 'settings' }));
    check('shell/denied-retry', await page.locator('#btnNotifyPerm').innerText() === '打开通知设置');
    await page.locator('[data-tab="stage"]').click();
    await page.locator('#btnFullscreen').click();
    check('viewer/expanded', await page.locator('#btnExitViewer').isVisible());
    check('viewer/no-pad-by-default', await page.locator('#viewerPad').isHidden());
    await page.locator('#viewerInput').click();
    await page.locator('#textInput').fill('未发出的草稿');
    await page.locator('#btnToggleKeyboard').click();
    check('viewer/keyboard', await page.locator('#viewerPanel #vkeyboard').isVisible());
    await page.locator('#btnToggleKeyboard').click();
    check('viewer/first-back-panel', await page.evaluate(() => XIslandShellNative.back({})) &&
      await page.locator('#viewerPanel').isHidden() && await page.locator('#btnExitViewer').isVisible());
    await page.locator('#viewerApprovals').click();
    check('viewer/request', await page.locator('#viewerPanel .btn-approve').isVisible() &&
      await page.locator('#viewerPanel .btn-deny').isVisible());
    await page.locator('#viewerApprovals').click();
    check('viewer/back', await page.evaluate(() => XIslandShellNative.back({})) &&
      await page.locator('#btnExitViewer').isHidden() && await page.locator('#frameImg').isVisible());
    check('viewer/kept-draft', await page.inputValue('#textInput') === '未发出的草稿' &&
      await page.locator('#textInput').count() === 1);
    await page.locator('[data-tab="settings"]').click();
    await page.locator('#setTouchpad').click();
    await page.locator('[data-tab="stage"]').click();
    await page.locator('#btnFullscreen').click();
    await page.locator('#viewerPad').click();
    check('viewer/pad-opt-in', await page.locator('#viewerPanel #touchpad').isVisible());
    await page.locator('#btnExitViewer').click();
    await page.locator('[data-tab="settings"]').click();
    await page.locator('#setTouchpad').click();
    await page.locator('[data-tab="approval"]').click();
    await page.locator('#statusSearch').fill('长任务');
    check('tasks/search', await page.locator('.status-item').count() === 1);
    await page.selectOption('#statusFilter', 'completed');
    check('tasks/intersection', await page.locator('.status-item').count() === 0);
    await page.locator('#statusSearch').fill('');
    check('tasks/completed', await page.locator('.status-item').count() === 1);
    await page.selectOption('#statusFilter', 'all');
    await page.locator('#statusSearch').fill('island claude');
    check('tasks/by-project-agent', await page.locator('.status-item').count() === 1);
    await page.locator('[data-task-approval]').click();
    check('task/route', await page.locator('.approval.is-focused').count() === 1);
    await page.evaluate(() => {
      document.querySelector('.approval')?.classList.remove('is-focused');
      XIslandShellNative.notifyTap({requestId:'demo-approval',sessionId:'other-session',category:'approval'});
    });
    check('approval/mismatched-notification', await page.locator('.approval.is-focused').count() === 0);

    await page.locator('[data-tab="settings"]').click();
    await page.locator('[data-palette-choice="kraft"]').click();
    await page.reload();
    await page.locator('.approval').waitFor({ state: 'attached' });
    check('appearance/persistent', await page.getAttribute('html', 'data-palette') === 'kraft');
    check('appearance/default-pad-off', await page.locator('#touchpadCard').isHidden());
    await page.locator('[data-tab="settings"]').click();
    await page.locator('[data-palette-choice="sky"]').click();
    await page.locator('[data-tab="stage"]').click();
    await page.evaluate(() => { document.querySelector('#toast').hidden = true; });
    report.mobile = {};
    const viewports = [[180,830],[206,892],[240,900],[281,650],[320,568],[344,882],[360,740],
      [375,667],[390,844],[402,874],[412,915],[430,932],[507,834],[568,320],[667,375],
      [673,841],[678,700],[720,1080],[744,1133],[768,1024],[820,1180],[834,1194],[844,390],
      [884,1104],[932,430],[1024,1366],[1194,834],[1366,1024],[320,320],[390,400],[412,420],
      [359,741],[387,801],[419,872],[457,956],[920,371],[850,328],[1016,405],
      [280,600],[320,490],[359,316],[600,360],[680,420],[720,480],[740,360],
      [599,895],[600,900],[743,1120],[744,501],[839,1180],[840,1180],[899,480],
      [900,480],[960,600],[1023,700],[1024,700],[1199,720],[1200,800],
      [1280,800],[1366,768],[1440,960],[1599,980],[1600,960],[1920,1080]];
    for (const [width, height] of viewports) {
      await page.setViewportSize({ width, height });
      await page.waitForFunction(w => Math.abs(innerWidth - w) <= 1, width);
      const isTabs = width < 744 || height <= 500;
      if (isTabs) await page.evaluate(() => { window.location.hash = '#page-stage'; });
      await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
      const measure = await page.evaluate(() => {
        const box = key => document.querySelector(key).getBoundingClientRect();
        const b = box('.brand strong');
        const brand = b.width ? b : box('.brand img');
        const pill = box('#connPill');
        const hits = ['#btnMic', '#btnSend'].map(key => {
          const r = box(key); return [r.width, r.height];
        });
        const x = document.querySelector('.layout').getBoundingClientRect();
        const clipped = [...document.querySelectorAll('.card,.stage-toolbar,.composer,.glass-slider-row,.brand strong,.tabbar a,.stage-empty')].filter(el =>
          el.clientWidth && el.scrollWidth > el.clientWidth + 1).map(el => el.id || el.className || el.tagName);
        return { width: innerWidth, micIcon: Math.round(box('#btnMic svg').width), navVisible: box('.tabbar').height > 0, overflow: document.documentElement.scrollWidth - innerWidth,
          gap: Math.round(pill.left - brand.right), clipped, content: Math.round(x.width),
          hit: Math.min(...hits.flat()) };
      });
      let approvalCheck = { overlap: false, hit: 50 };
      if (isTabs) await page.evaluate(() => { window.location.hash = '#page-approval'; });
      await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
      approvalCheck = await page.evaluate(() => {
        const box = key => document.querySelector(key).getBoundingClientRect();
        const yes = box('.btn-approve'), no = box('.btn-deny');
        const hits = [yes, no].map(r => [r.width, r.height]);
        return {
          overlap: yes.left < no.right && yes.right > no.left && yes.top < no.bottom && yes.bottom > no.top,
          hit: Math.min(...hits.flat()),
          overflow: document.documentElement.scrollWidth - innerWidth,
        };
      });
      if (isTabs) await page.evaluate(() => { window.location.hash = '#page-stage'; });
      const name = width + 'x' + height;
      report.mobile[name] = { ...measure, overlap: approvalCheck.overlap, hit: Math.min(measure.hit, approvalCheck.hit) };
      check('mobile/' + name, measure.micIcon >= 21 && measure.gap >= 4 && measure.overflow === 0 &&
        approvalCheck.overflow === 0 && !approvalCheck.overlap &&
        !measure.clipped.length && Math.min(measure.hit, approvalCheck.hit) >= 48 && measure.content <= 921 &&
        (width < 744 || height <= 500 || !measure.navVisible));
      if ([180, 744, 1024].includes(width)) await snap(page, 'mobile-' + name);
    }
    // 原生回调只负责布局选择。实际 WebView 字号缩放由 android-matrix.cjs 在 AVD 验证。
    await page.setViewportSize({ width: 359, height: 741 });
    await page.evaluate(() => XIslandShellNative.insets({ textZoom: 200, appliedByNative: true }));
    check('mobile/large-text', await page.locator('.brand-name').isHidden() &&
      await page.locator('#btnMute').isVisible() && await page.locator('#stage').isVisible());
    await page.locator('#btnFullscreen').click();
    await page.locator('#viewerInput').click();
    await page.locator('#textInput').fill('本地键盘测试');
    await page.evaluate(() => XIslandShellNative.insets({ textZoom: 100, imeVisible: true, appliedByNative: true }));
    await page.setViewportSize({width:920,height:134});
    await page.waitForFunction(() => document.documentElement.classList.contains('is-keyboard-open'));
    await page.waitForTimeout(200);
    check('mobile/landscape-ime', await page.evaluate(() => {
      const panel = document.querySelector('#viewerPanel').getBoundingClientRect();
      return ['#textInput','#btnSend','#btnMic'].every(id => {
        const r = document.querySelector(id).getBoundingClientRect();
        return r.top >= panel.top && r.bottom <= panel.bottom && r.width >= 48 && r.height >= 48;
      });
    }));
    for (const [width, height] of [[206,134],[320,182],[419,234]]) {
      await page.setViewportSize({width,height});
      await page.waitForTimeout(180);
      check('mobile/compact-ime-' + width, await page.evaluate(() => {
        const editor = document.querySelector('#textInput');
        return editor.getBoundingClientRect().width >= 100 &&
          [editor, ...document.querySelectorAll('#btnSend,#btnMic,#btnExitViewer')].every(el => {
            const r = el.getBoundingClientRect();
            return r.width >= 48 && r.height >= 48 && r.top >= 0 && r.bottom <= innerHeight &&
              el.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2));
          });
      }));
      if (width === 206) await snap(page, 'mobile-mini-ime');
    }
    await page.evaluate(() => XIslandShellNative.insets({ textZoom: 100, imeVisible: false, appliedByNative: true }));
    await page.locator('#btnExitViewer').click();
    await page.setViewportSize({width:673,height:841});
    await page.evaluate(() => XIslandShellNative.fold({orientation:'vertical', posture:'half-opened', hinge:{left:323,width:26}}));
    await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
    const bounds = await page.evaluate(() => ['.column-main', '.column-side'].map(selector => {
      const { left, right } = document.querySelector(selector).getBoundingClientRect();return [left,right];
    }));
    report.foldBounds = bounds;
    check('fold/separation', bounds[0][1] <= 315.5 && bounds[1][0] >= 356.5);
    await snap(page, 'mobile-vertical');
    await page.evaluate(() => XIslandShellNative.fold({orientation:'horizontal', posture:'half-opened', hinge:{top:390,height:16}}));
    await page.evaluate(() => window.scrollTo(0,0));
    check('fold/tabletop', await page.evaluate(() =>
      document.querySelector('.stage-card').getBoundingClientRect().bottom <= 390 &&
      document.querySelector('.layout').getBoundingClientRect().top >= 406));
    await snap(page, 'mobile-tabletop');
    await page.locator('#btnFullscreen').click();
    for (const [button, target] of [['#viewerInput','#textInput'],['#viewerApprovals','.btn-approve']]) {
      await page.locator(button).click();
      await page.locator(target).evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }));
      const visible = await page.locator(target).evaluate(el => {
        const stage = document.querySelector('#stage').getBoundingClientRect();
        const panel = document.querySelector('#viewerPanel').getBoundingClientRect();
        const r = el.getBoundingClientRect();
        return panel.top >= 406 && panel.bottom <= stage.bottom && panel.height >= 80 &&
          el.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2));
      });
      check('fold/fullscreen-' + button.slice(1), visible);
    }
    await snap(page, 'mobile-tabletop-full');
    await page.locator('#btnExitViewer').click();
    await page.evaluate(() => XIslandShellNative.fold({orientation:'none',posture:'flat'}));
    check('fold/restored', !await page.getAttribute('html','data-fold-hinge'));
    await page.locator('#btnMic').click();
    await page.evaluate(() => XIslandShellNative.speechResult({id:lastSpeechID,ok:true,text:'本地听写样本'}));
    check('speech/draft-not-sent', (await page.inputValue('#textInput')).includes('本地听写样本') &&
      !(await page.locator('#msgLog').innerText()).includes('本地听写样本'));
    await page.locator('#btnMic').click();
    await page.locator('#btnDisconnect').click();
    await page.evaluate(() => XIslandShellNative.speechResult({id:lastSpeechID,ok:true,text:'旧设备晚到'}));
    check('speech/discard-on-switch', !(await page.inputValue('#textInput')));
    check('mobile/no-page-errors', !faults.length);
  } finally { await page.close(); }
};
