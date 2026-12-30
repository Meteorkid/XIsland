#!/usr/bin/env node
/* 手机视口实测：CDP 真机尺寸（mobile=true + DPR2）打开页面，量横向溢出并出截图。
   无头 Chrome 的 --window-size 是桌面窗口，不认 viewport meta，量出来的溢出不可信；
   这个脚本走 Emulation.setDeviceMetricsOverride，和真手机一致。

   用法：
   node scripts/measure-mobile.mjs --url http://127.0.0.1:8799/index.html?demo=1 \
        --width 390 --height 844 --out /tmp/pwa-390.png
*/
import { spawn } from 'node:child_process';
import { writeFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';

const args = process.argv.slice(2);
const arg = (name, fallback) => {
  const i = args.indexOf('--' + name);
  return i >= 0 && args[i + 1] ? args[i + 1] : fallback;
};
const url = arg('url', 'http://127.0.0.1:8799/index.html?demo=1');
const width = Number(arg('width', 390));
const height = Number(arg('height', 844));
const dpr = Number(arg('dpr', 2));
const out = arg('out', `/tmp/pwa-${width}.png`);
const port = Number(arg('port', 9333));
const scrollTo = arg('scroll', '');   // 可选：截图前滚到某个选择器（如 #composer）

const chromeCandidates = [
  process.env.CHROME,
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Chromium.app/Contents/MacOS/Chromium',
  '/usr/bin/google-chrome',
  '/usr/bin/chromium',
].filter(Boolean);

const profile = mkdtempSync(path.join(tmpdir(), 'xisland-mobile-'));
const child = spawn(chromeCandidates.find((p) => p) || 'google-chrome', [
  '--headless=new', '--disable-gpu', '--mute-audio', '--no-first-run',
  '--hide-scrollbars', '--no-default-browser-check',
  `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, 'about:blank',
], { stdio: 'ignore' });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitForTarget() {
  for (let i = 0; i < 60; i += 1) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/json/list`);
      const list = await res.json();
      const page = list.find((t) => t.type === 'page');
      if (page && page.webSocketDebuggerUrl) return page.webSocketDebuggerUrl;
    } catch { /* 还没起来 */ }
    await sleep(250);
  }
  throw new Error('Chrome 调试端口没起来');
}

const wsUrl = await waitForTarget();
const ws = new WebSocket(wsUrl);
await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = reject; });

let seq = 0;
const pending = new Map();
ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    msg.error ? reject(new Error(msg.error.message)) : resolve(msg.result);
    return;
  }
  if (msg.method === 'Page.loadEventFired') loaded = true;
};
let loaded = false;
const send = (method, params = {}) => new Promise((resolve, reject) => {
  const id = ++seq;
  pending.set(id, { resolve, reject });
  ws.send(JSON.stringify({ id, method, params }));
});

await send('Page.enable');
await send('Runtime.enable');
await send('Emulation.setDeviceMetricsOverride', {
  width, height, deviceScaleFactor: dpr, mobile: true,
});
await send('Emulation.setTouchEmulationEnabled', { enabled: true });
await send('Page.navigate', { url });
for (let i = 0; i < 40 && !loaded; i += 1) await sleep(200);
await sleep(1200);

if (scrollTo) {
  await send('Runtime.evaluate', {
    expression: `(() => { const el = document.querySelector(${JSON.stringify(scrollTo)}); if (el) el.scrollIntoView({ block: 'center' }); })()`,
  });
  await sleep(400);
}

const metrics = await send('Runtime.evaluate', {
  returnByValue: true,
  expression: `(() => {
    const de = document.documentElement;
    const overflowing = [...document.querySelectorAll('body *')]
      .filter((el) => {
        const r = el.getBoundingClientRect();
        return r.width > 0 && (r.right > innerWidth + 0.5 || r.left < -0.5);
      })
      .slice(0, 6)
      .map((el) => (el.id || el.className || el.tagName) + ':' + Math.round(el.getBoundingClientRect().right));
    const mic = document.getElementById('btnMic');
    const composer = document.getElementById('composer');
    const micBox = mic ? mic.getBoundingClientRect() : null;
    return {
      innerWidth, innerHeight,
      scrollWidth: de.scrollWidth,
      overflowX: de.scrollWidth - innerWidth,
      overflowing,
      mic: micBox ? { w: Math.round(micBox.width), h: Math.round(micBox.height), visible: micBox.width > 0 } : null,
      composerHeight: composer ? Math.round(composer.getBoundingClientRect().height) : null,
      shell: de.getAttribute('data-shell') || 'web',
      title: document.title,
    };
  })()`,
});
console.log(JSON.stringify({ width, height, dpr, ...metrics.result.value }, null, 2));

const shot = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
writeFileSync(out, Buffer.from(shot.data, 'base64'));
console.log('screenshot ->', out);

ws.close();
child.kill('SIGKILL');
process.exit(0);
