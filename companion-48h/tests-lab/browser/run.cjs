'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { serve, capturePage } = require('./fixtures.cjs');
const playwright = require('playwright');
const flows = require('./flows.cjs');
const audit = require('./audit.cjs');
const mobile = require('./mobile.cjs');
const revisit = require('./revisit.cjs');
const storage = require('./storage.cjs');
const recovery = require('./recovery.cjs');

async function run() {
  if (!process.argv[2]) throw new Error('pass a new output directory');
  const out = path.resolve(process.argv[2]);
  fs.mkdirSync(out, { mode: 0o700 }); // 保留之前的失败记录
  const site = await serve();
  const results = [];
  try {
    for (const name of ['chromium', 'webkit']) {
      const engine = playwright[name];
      const browser = await engine.launch({ headless: true });
      const report = { engine: name, version: browser.version(), passed: [], failed: [] };
      results.push(report);
      function check(item, ok) {
        report[ok ? 'passed' : 'failed'].push(item);
        if (!ok) console.log(name, 'FAIL', item);
      }
      async function snap(page, tag, selector) {
        await page.evaluate(key => {
          const header = document.querySelector('.topbar');
          const inset = getComputedStyle(header).position === 'sticky' ? header.offsetHeight + 12 : 12;
          const y = key ? document.querySelector(key).getBoundingClientRect().top + scrollY - inset : 0;
          window.scrollTo({ top: y, behavior: 'instant' });
        }, selector);
        await page.waitForTimeout(100);
        // 不采集配对表单值或真实屏幕。避免 animations:disabled 注入样式触发页面 CSP。
        await capturePage(page, { path: path.join(out, name + '-' + tag + '.png') });
      }
      for (const test of [flows, storage, recovery, audit, mobile, revisit]) {
        if (process.argv[3] === '--mobile-only' && test !== mobile) continue;
        if (process.argv[3] === '--recovery-only' && test !== recovery) continue;
        try {
          await test({ ...site, browser, report, check, snap });
        } catch (err) {
          // 只报告失败位置，不记录 URL、凭据、WS 包或回复内容。
          const loc = err.stack?.match(/(?:flows|fixtures|audit|storage|recovery|mobile|revisit|run)\.cjs:\d+/)?.[0];
          check(err.name + ' at ' + (loc || test.name), false);
        }
      }
      await browser.close();
      console.log(name, report.passed.length, 'passed,', report.failed.length, 'failed');
    }
  } finally {
    fs.writeFileSync(path.join(out, 'checks.json'), JSON.stringify(results, null, 2) + '\n');
    await site.close();
  }
  if (results.some(r => r.failed.length)) process.exitCode = 1;
}

run().catch(error => { console.error('Browser suite stopped:', error.name); process.exitCode = 1; });
