'use strict';
// 只启动回环服务。真实浏览器 + 仓库信令 + 合成 Host，不接触用户的 Mac 窗口或账号。
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const { once } = require('node:events');
const { setTimeout: delay } = require('node:timers/promises');

const companion = path.resolve(__dirname, '../..');
const mime = {
  html: 'text/html', css: 'text/css', js: 'text/javascript', mjs: 'text/javascript',
  webmanifest: 'application/manifest+json', svg: 'image/svg+xml', png: 'image/png',
};

async function serve(nativeOrigin) {
  const { createSignalingServer } = await import('../../signaling/server.mjs');
  let serving = true;
  const site = http.createServer((req, res) => {
    if (!serving) return req.socket.destroy();
    const url = new URL(req.url, 'http://127.0.0.1');
    const file = url.pathname === '/' ? 'index.html' : url.pathname.slice(1);
    const type = mime[file.split('.').pop()];
    const local = path.join(companion, 'pwa', file);
    if (!type || !/^(icons\/)?[\w.-]+$/.test(file) || !fs.existsSync(local)) {
      return res.writeHead(404).end();
    }
    res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'no-cache' });
    fs.createReadStream(local).pipe(res);
  });
  site.listen(0, '127.0.0.1');
  await once(site, 'listening');
  const origin = 'http://127.0.0.1:' + site.address().port;
  const signal = createSignalingServer({ corsOrigin: nativeOrigin || origin });
  const { port } = await signal.listen(0, '127.0.0.1');
  return {
    base: origin + '/',
    setServing(enabled) { serving = enabled; },
    endpoint: 'http://127.0.0.1:' + port,
    async close() { site.close(); await signal.close(); },
  };
}

async function until(check, timeout = 4000) {
  const deadline = performance.now() + timeout;
  while (performance.now() < deadline) {
    if (await check()) return;
    await delay(40);
  }
  throw new Error('condition timed out');
}

async function hostFor(endpoint, guestScopes) {
  const created = await fetch(endpoint + '/v1/pairings', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ hostName: 'Test Mac', hostPublicKey: 'A'.repeat(43), guestScopes }),
  });
  if (!created.ok) throw new Error('create pairing');
  const room = await created.json();
  const received = [];
  let ws;
  async function join() {
    const start = received.length;
    ws = new WebSocket(endpoint.replace('http:', 'ws:') + room.wsPath + '?token=' + room.hostToken);
    ws.addEventListener('message', e => received.push(JSON.parse(e.data)));
    await until(() => received.slice(start).some(m => m.type === 'welcome'));
  }
  await join();
  let serial = 0;
  return {
    received, join,
    qr: JSON.stringify({ ...room.qrPayload, server: endpoint }),
    send(kind, payload, type = 'status') {
      ws.send(JSON.stringify({ v: 2, type, kind, payload, id: 'test-' + (++serial), ts: Date.now() }));
    },
    async revoke() {
      const res = await fetch(endpoint + '/v1/devices/' + room.pairingId + '/revoke', {
        method: 'POST', headers: { Authorization: 'Bearer ' + room.hostToken },
      });
      if (!res.ok) throw new Error('revoke pairing');
    },
    close() { ws.close(); },
  };
}

// 扫码替身只替换相机和解码结果，后续解析、一次性兑换、浏览器签名、WS 消息均走产品代码。
function fakeSensors() {
  const state = window.sensors = { opens: 0, stops: 0, code: null, deny: false };
  Object.defineProperty(navigator, 'mediaDevices', { value: {
    async getUserMedia() {
      if (state.deny) throw new DOMException('denied', 'NotAllowedError');
      state.opens++;
      const stream = new MediaStream();
      stream.getTracks = () => [{ stop: () => { state.stops++; } }];
      if (state.delayCamera) await new Promise(resolve => { state.grant = resolve; });
      return stream;
    },
  } });
  // 空视频流在各浏览器不会触发 playing。
  HTMLVideoElement.prototype.play = async function () {};
  window.BarcodeDetector = class {
    constructor() { if (state.unsupported) throw new Error('unsupported format'); }
    async detect() {
      if (state.slow) await new Promise(resolve => { state.finish = resolve; });
      return state.code ? [{ rawValue: state.code }] : [];
    }
  };
  window.SpeechRecognition = window.webkitSpeechRecognition = class {
    start() { state.speech = this; }
    stop() { this.onend(); }
  };
}
async function capturePage(page, options) {
  page.capturing = true;
  try { return await page.screenshot(options); }
  finally { page.capturing = false; }
}

module.exports = { serve, until, hostFor, fakeSensors, capturePage };
