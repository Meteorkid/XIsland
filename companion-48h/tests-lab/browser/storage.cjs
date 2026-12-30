'use strict';

module.exports = async function storage({ base, browser, check, snap, report, setServing }) {
  const context = await browser.newContext({ isMobile: true, hasTouch: true, locale: 'zh-CN',
    viewport: { width: 390, height: 844 }, colorScheme: 'dark', reducedMotion: 'reduce' });
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(6000);
    // 在同源下种一个与应用无关的缓存。只在一次性浏览器上下文中运行。
    await page.goto(base + 'icons/icon.svg');
    await page.evaluate(async () => {
      await caches.open('fixture-other-app');
      await caches.open('xisland-pwa-v8');
      await caches.open('xisland-pwa-v9');
      await caches.open('xisland-pwa-v10');
      localStorage.setItem('xisland-glass-tint-v1', '37.5');
    });
    await page.goto(base);
    const manifest = await page.evaluate(async () => {
      const url = document.querySelector('link[rel="manifest"]').href;
      return (await fetch(url)).json();
    });
    check('manifest/standalone-rotate', manifest.display === 'standalone' &&
      manifest.orientation === 'any' && manifest.icons.some(icon => icon.sizes === '512x512'));
    const ready = await page.evaluate(async () => Promise.race([
      navigator.serviceWorker.ready.then(() => true),
      new Promise(resolve => setTimeout(() => resolve(false), 5000)),
    ]));
    check('worker/installed', ready);
    if (ready) {
      await page.waitForFunction(() => !!navigator.serviceWorker.controller);
      // 真正通过 SW 重载（不模拟页面函数），所有请求均指向测试服务器。
      await page.evaluate(async () => {
        await fetch('./tokens.css?diagnostics=1');
        await fetch('./api/status');
      });
      const cache = await page.evaluate(async () => {
        const names = await caches.keys();
        const shell = await caches.open('xisland-pwa-v11');
        const urls = (await shell.keys()).map(r => new URL(r.url));
        return { own: names.includes('xisland-pwa-v11'), stale: names.some(k => ['xisland-pwa-v8', 'xisland-pwa-v9', 'xisland-pwa-v10'].includes(k)),
          other: names.includes('fixture-other-app'), shell: ['app.js', 'shell-bridge.mjs'].every(name => urls.some(u => u.pathname.endsWith('/' + name))),
          isolated: urls.every(u => !u.search && !u.pathname.includes('/api/')) };
      });
      check('worker/only-own-version', cache.own && !cache.stale && cache.other);
      check('worker/only-static-assets', cache.shell && cache.isolated);
      // WebKit 的 setOffline 会在进入服务工作线程之前中断导航，直接断开来源服务。
      setServing(false);
      try {
        const response = await page.goto(base + 'index.html', { timeout: 6000 });
        check('worker/served-from-worker', response.ok() && response.fromServiceWorker());
        await page.locator('#btnDemo').click();
        await page.locator('.approval').waitFor();
        check('worker/offline-shell', await page.inputValue('#glassTint') === '37.5');
      } finally { setServing(true); }
    }

    // 先实测引擎内的深色/浅色和高对比度模拟，减少透明度另用可切换的媒体查询替身。
    await page.emulateMedia({ colorScheme: 'light', contrast: 'more' });
    report.contrastEmulation = await page.evaluate(() => matchMedia('(prefers-contrast: more)').matches);
    if (report.contrastEmulation) {
      await page.waitForFunction(() => document.documentElement.dataset.glassA11y === 'contrast-more');
      check('contrast/override', await page.isDisabled('#glassTint') && await page.isDisabled('#btnGlassReset'));
      await snap(page, 'contrast', '#settingsCard');
    }
    await page.emulateMedia({ colorScheme: 'dark', contrast: 'no-preference' });
    await page.addInitScript(() => {
      const original = window.matchMedia.bind(window);
      window.matchMedia = q => q === '(prefers-reduced-transparency: reduce)'
        ? { matches: true, addEventListener() {} } : original(q);
    });
    await page.goto(base);
    check('transparency/solid', await page.evaluate(() => {
      const style = getComputedStyle(document.documentElement);
      return document.documentElement.dataset.glassA11y === 'reduced-transparency' &&
        document.querySelector('#glassTint').disabled && document.querySelector('#btnGlassReset').disabled &&
        style.getPropertyValue('--glass-blur').trim() === '0px' &&
        localStorage.getItem('xisland-glass-tint-v1') === '37.5';
    }));
    await snap(page, 'solid', '#settingsCard');
  } finally { await context.close(); }
};
