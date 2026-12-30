'use strict';
const { capturePage } = require('./fixtures.cjs');

function ratio(fg, bg) {
  const luminance = rgb => rgb.reduce((sum, value, i) => {
    const c = value / 255;
    return sum + [.2126, .7152, .0722][i] * (c <= .04045 ? c / 12.92 : ((c + .055) / 1.055) ** 2.4);
  }, 0);
  const a = fg[3] ?? 1;
  const blended = bg.map((v, i) => v * (1 - a) + fg[i] * a);
  const [lo, hi] = [luminance(bg), luminance(blended)].sort((x, y) => x - y);
  return (hi + .05) / (lo + .05);
}

// 使用浏览器实际合成的背景，而非把所有文字都和纯白底比较。
// 取字框中线三点，隐藏字形只用于读取玻璃背板像素，不保存测量中间图。
async function contrast(page, selectors) {
  await page.evaluate(() => document.fonts.ready.then(() => true));
  const targets = await page.evaluate(keys => {
    const nodes = [];
    for (const key of keys) {
      const el = document.querySelector(key);
      if (!el?.offsetWidth) continue;
      // 只取文字，略过胶囊里的状态圆点等图形。
      const text = [...el.childNodes].find(n => n.nodeType === Node.TEXT_NODE && n.data.trim());
      if (!text) continue;
      const range = new Range();
      range.selectNodeContents(text);
      const rect = range.getClientRects()[0];
      if (!rect?.width) continue;
      const row = Math.floor(rect.y + rect.height / 2);
      const cols = [.25, .5, .75].map(t => Math.floor(rect.x + rect.width * t));
      // 展示型 HUD 用 pointer-events:none 让手势穿透，仅在测量时恢复命中判断。
      const pointer = el.style.pointerEvents;
      el.style.pointerEvents = 'auto';
      const exposed = cols.every(x => el.contains(document.elementFromPoint(x, row)));
      el.style.pointerEvents = pointer;
      if (!exposed) continue;
      const color = getComputedStyle(el).color.match(/[\d.]+/g).map(Number);
      const wrapper = document.createElement('span');
      wrapper.dataset.probe = key;
      wrapper.style.visibility = 'hidden';
      text.replaceWith(wrapper);
      wrapper.append(text);
      nodes.push({ key, color, row, cols });
    }
    return nodes;
  }, selectors);
  await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));
  // WebKit 在替换最后一个文字节点后可能重新布局。以截图时的字框为准，
  // 避免把按钮的高光边线当成文字正下方的背景。缺失的目标仍由调用方判失败。
  const positions = await page.evaluate(() => [...document.querySelectorAll('[data-probe]')].map(el => {
    const range = new Range();
    range.selectNodeContents(el.firstChild);
    const r = range.getClientRects()[0];
    return { key: el.dataset.probe, row: Math.floor(r.y + r.height / 2),
      cols: [.25,.5,.75].map(t => Math.floor(r.x + r.width * t)) };
  }));
  for (const point of positions) Object.assign(targets.find(t => t.key === point.key), point);
  const pixels = (await capturePage(page)).toString('base64');
  const samples = await page.evaluate(async ({ targets, pixels }) => {
    for (const node of document.querySelectorAll('[data-probe]')) node.replaceWith(node.firstChild);
    const img = new Image();
    img.src = 'data:image/png;base64,' + pixels;
    await img.decode();
    const canvas = document.createElement('canvas');
    canvas.width = img.width; canvas.height = img.height;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    ctx.drawImage(img, 0, 0);
    return targets.map(({ row, cols }) =>
      cols.map(x => Array.from(ctx.getImageData(x, row, 1, 1).data.slice(0, 3))));
  }, { targets, pixels });
  return Object.fromEntries(targets.map(({ key, color }, i) =>
    [key, Math.min(...samples[i].map(bg => ratio(color, bg)))]));
}

async function geometry(page) {
  return page.evaluate(() => {
    const errors = [];
    const $ = key => document.querySelector(key);
    const rect = key => $(key).getBoundingClientRect();
    const min = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--hit-min'));
    const sizes = {};
    if (document.documentElement.scrollWidth > innerWidth) errors.push('page overflow');
    for (const selector of ['#stageHudBottom', '#stage', '#settingsCard', '#approvalCard', '#vkeyboard']) {
      const el = $(selector);
      if (el?.offsetWidth && el.scrollWidth > el.clientWidth + 1) errors.push(selector + ' overflow');
    }
    const tab = document.documentElement.dataset.activeTab;
    const isSplit = document.documentElement.dataset.navMode === 'split';
    const expected = new Set(['#btnScanHero', '.btn-approve', '.btn-deny', '#btnRefreshWindows', '#btnGlassReset']);
    if (!isSplit) {
      if (tab !== 'approval') { expected.delete('.btn-approve'); expected.delete('.btn-deny'); }
      if (tab !== 'windows') expected.delete('#btnRefreshWindows');
      if (tab !== 'settings') expected.delete('#btnGlassReset');
      if (tab !== 'stage') expected.delete('#btnScanHero');
    }
    for (const selector of expected) {
      const el = $(selector);
      if (!el?.offsetWidth) {
        const active = !!$('#btnDemo').offsetWidth;
        if (selector === '#btnScanHero' ? active : (!active || !selector.startsWith('.btn-'))) {
          errors.push(selector + ' missing');
        }
        continue;
      }
      const h = el.classList.contains('btn-sm') ? 28 : el.classList.contains('btn-small') ? 34 : 50;
      const r = rect(selector);
      const style = getComputedStyle(el);
      sizes[selector] = [r.height, Math.min(parseFloat(style.borderTopLeftRadius), r.width / 2, r.height / 2)];
      if (Math.abs(r.height - h) > .5 || Math.abs(sizes[selector][1] - h / 2) > .5) errors.push(selector + ' size');
    }
    for (const el of document.querySelectorAll('button, input, textarea, .tabbar a, .touchpad')) {
      if (!el.offsetWidth || el.disabled) continue;
      const name = el.id || el.classList[0] || el.type;
      const target = el.closest('label.check-row') || el;
      const r = target.getBoundingClientRect();
      const pseudo = getComputedStyle(target, '::after');
      const extra = side => pseudo.content === 'none' ? 0 : Math.max(0, -parseFloat(pseudo[side]) || 0);
      if (r.width + extra('left') + extra('right') < min - .5 ||
          r.height + extra('top') + extra('bottom') < min - .5) errors.push(name + ' hit');
      if (el.tagName === 'BUTTON' && (el.matches('.btn-approve,.btn-deny,.btn-answer,.vk-key')) &&
          el.scrollWidth > el.clientWidth + 1) errors.push(name + ' clipped');
    }
    if (rect('#stageHudBottom').width) {
      const box = rect('#stage');
      for (const key of ['#btnZoomIn', '#btnZoomOut', '#btnZoomReset']) {
        const r = rect(key);
        if (r.x < box.x || r.right > box.right) errors.push(key + ' cropped');
      }
    }
    // 包含边框。计算内容边界处的同心半径，避免只检查源文件字符串。
    let concentric = null;
    if (rect('.stage-card').width && rect('#stage').width) {
      const radius = key => parseFloat(getComputedStyle($(key)).borderTopLeftRadius);
      const inset = rect('#stage').left - rect('.stage-card').left;
      concentric = [radius('.stage-card'), inset, radius('#stage')];
      if (Math.abs(concentric[0] - inset - concentric[2]) > .5) errors.push('stage radius');
    }
    return { sizes, concentric, errors: [...new Set(errors)] };
  });
}

module.exports = async function audit({ browser, base, report, check, snap }) {
  report.layout = {};
  report.ratios = {};
  for (const [width, height] of [[320,568], [390,844], [430,932], [844,390]]) {
    for (const theme of ['light', 'dark']) {
      const key = width + '-' + theme;
      const page = await browser.newPage({ viewport: { width, height }, colorScheme: theme, isMobile: true,
        hasTouch: true, deviceScaleFactor: 1, locale: 'zh-CN', reducedMotion: 'reduce' });
      const faults = [];
      page.on('pageerror', e => faults.push(e.name));
      page.on('console', msg => {
        if (msg.type() !== 'error') return;
        // 无截图时不报错，WebKit 每次截图注入的样式被 style-src 拒绝。单列，不改生产 CSP。
        if (page.capturing && report.engine === 'webkit' &&
            msg.text().startsWith('Refused to apply a stylesheet') && msg.text().includes('style-src')) {
          report.captureWarnings = (report.captureWarnings || 0) + 1;
        } else faults.push(msg.type());
      });
      page.setDefaultTimeout(5000);
      await page.goto(base);
      const capture = async (name, el) => snap(page, key + '-' + name, el);
      const reportGeometry = async label => {
        const g = await geometry(page);
        report.layout[key + '-' + label] = g;
        check(key + '/' + label, !g.errors.length);
      };
      if (width === 390 || width === 320) await capture('pair');
      await reportGeometry('pair');
      await page.goto(base + '?demo=1');
      await page.locator('.approval').waitFor({ state: 'attached' });
      await page.evaluate(() => { document.querySelector('#toast').hidden = true; });
      await capture('stage');
      await reportGeometry('stage');
      // 复选框的选中态在深色模式下也必须能看清。勾的颜色与页面纸色一致。
      const boxColors = await page.evaluate(() => {
        const input = document.querySelector('.follow-cats input:checked');
        if (!input) return null;
        const colors = [getComputedStyle(input).backgroundColor,
          getComputedStyle(input, '::after').borderLeftColor];
        return colors.map(color => color.match(/[\d.]+/g).slice(0, 3).map(Number));
      });
      const selection = boxColors ? ratio(boxColors[1], boxColors[0]) : 0;
      report.layout[key + '-stage'].checkmark = selection;
      check(key + '/checked-mark', selection >= 3);
      for (const selector of ['#btnZoomIn', '#btnZoomOut', '#btnRefreshWindows', '#btnGlassReset', '#setTouchpad']) {
        if (selector === '#btnRefreshWindows') await page.locator('[data-tab="windows"]').click();
        else if (selector === '#btnGlassReset' || selector === '#setTouchpad') await page.locator('[data-tab="settings"]').click();
        else await page.locator('[data-tab="stage"]').click();
        const accessible = await page.locator(selector).evaluate(async el => {
          el.scrollIntoView({ block: 'center', behavior: 'instant' });
          await new Promise(done => requestAnimationFrame(() => done()));
          const r = el.getBoundingClientRect(), x = r.x + r.width / 2, y = r.y + r.height / 2;
          return [[0, -21.5], [0, 21.5], [-21.5, 0], [21.5, 0]].every(([dx, dy]) =>
            el.contains(document.elementFromPoint(x + dx, y + dy)));
        });
        check(key + '/tap-44/' + selector, accessible);
      }
      check(key + '/pad-default-off', await page.locator('#touchpadCard').isHidden());
      await page.locator('[data-tab="approval"]').click();
      await page.waitForTimeout(450);
      check(key + '/approval-visible', await page.evaluate(() =>
        ['.btn-approve','.btn-deny'].every(sel => {
          const b = document.querySelector(sel);
          const r = b.getBoundingClientRect();
          return [r.top+2,r.bottom-2].every(y => b.contains(document.elementFromPoint(r.x+r.width/2, y)));
        })));
      await capture('approval', '#approvalCard');
      await page.locator('[data-tab="windows"]').click();
      if (width === 390) {
        await capture('windows', '#windowsCard');
        await page.locator('#windowSearch').fill('文档');
        check(key + '/window-filter', await page.locator('.window-card').count() === 1);
        await page.locator('#windowSearch').fill('');
        await page.locator('[data-tab="stage"]').click();
        await page.locator('#btnToggleKeyboard').click();
        await capture('keyboard', '#vkeyboard');
        await reportGeometry('keyboard');
        await page.locator('[data-tab="settings"]').click();
        await capture('settings', '#settingsCard');
        for (const value of [0, 50, 100]) {
          await page.locator('[data-tab="settings"]').click();
          await page.locator('#glassTint').evaluate((el, v) => {
            el.value = String(v); el.dispatchEvent(new Event('input'));
          }, value);
          for (const [tab, screen, section, selectors] of [
            ['approval', 'approval', '#approvalCard', ['.btn-approve','.btn-deny','.risk-high','.approval h3',
              '.approval-detail','.approval-meta span','.count-badge','.approval .fine-print']],
            ['approval', 'tasks', '#taskControls', ['.state-running.status-state','.state-approval.status-state','.state-completed.status-state']],
            ['settings', 'settings', '#settingsCard', ['#settingsCard h2','#glassTintValue','#glassTintNote',
              '.glass-preview-btn','.glass-preview-capsule','#btnGlassReset','.brand strong']],
            ['stage', 'stage', '#stage', ['#chipMode','#btnToggleFrame','#btnDisconnect','#btnZoomReset',
              '#progressDetail','#gestureHint','#tabApprovalBadge','#connPillText']],
          ]) {
            await page.locator(`[data-tab="${tab}"]`).click();
            await page.evaluate(s => {
              const y = document.querySelector(s).getBoundingClientRect().top + scrollY - 104;
              window.scrollTo({ top: y, behavior: 'instant' });
            }, section);
            await page.waitForTimeout(160);
            const ratios = await contrast(page, selectors);
            report.ratios[key + '-' + screen + '-' + value] = ratios;
            check(key + '/' + screen + '-' + value + '/aa',
              selectors.every(selector => ratios[selector] >= 4.5));
          }
        }
        await page.locator('[data-tab="settings"]').click();
        await page.locator('#glassTint').evaluate(el => {
          el.value = '36.75'; el.dispatchEvent(new Event('input'));
        });
        await page.reload();
        await page.locator('[data-tab="settings"]').click();
        check(key + '/slider-restored', Number(await page.inputValue('#glassTint')) === 36.75);
        await page.locator('#setTouchpad').click();
        await page.locator('[data-tab="stage"]').click();
        check(key + '/pad-enabled', await page.locator('#touchpadCard').isVisible());
        await capture('touchpad', '#touchpadCard');
        await page.locator('[data-tab="settings"]').click();
        await page.locator('#setTouchpad').click();
        check(key + '/pad-toggle', await page.locator('#touchpadCard').isHidden());
      }
      if (width === 320) {
        await page.locator('[data-tab="stage"]').click();
        await page.locator('#btnToggleKeyboard').click();
        await capture('keyboard', '#vkeyboard');
        await reportGeometry('keyboard');
        await page.locator('[data-tab="settings"]').click();
        await capture('settings', '#settingsCard');
      }
      check(key + '/no-console-errors', faults.length === 0);
      await page.close();
    }
  }
};
