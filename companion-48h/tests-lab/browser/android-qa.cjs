'use strict';
// 只准一次性模拟器上的测试包。所有 adb 调用同时绑定独立服务端口和设备序列号。
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');

function qaDevice() {
  const { ANDROID_SERIAL: id, ANDROID_ADB_SERVER_PORT: serverPort } = process.env;
  assert.match(id || '', /^emulator-[0-9]+$/);
  assert.match(serverPort || '', /^\d+$/);
  const adb = (...args) => execFileSync('adb', ['-P',serverPort,'-s',id,...args],
    { timeout: 30000, maxBuffer: 32 * 1024 * 1024 });
  const name = adb('emu','avd','name').toString().trim().split(/\s+/)[0];
  assert.match(name, /^(xi8_native|xisland_qa_[a-z0-9_]+)$/);
  return adb;
}

// 非默认尺寸恢复用原值，默认尺寸恢复用 reset。设备设置不会写到普通模拟器或手机。
function temporaryDisplay(adb) {
  assert.equal(adb('emu','avd','name').toString().trim().split(/\s+/)[0], process.env.XI_QA_AVD);
  const sh = cmd => adb('shell',cmd).toString().trim();
  const before = [
    ['wm size', sh('wm size').match(/Override size: (\d+x\d+)/)?.[1] || 'reset'],
    ['wm density', sh('wm density').match(/Override density: (\d+)/)?.[1] || 'reset'],
    ['wm user-rotation', sh('wm user-rotation')],
    ['settings put system font_scale', sh('settings get system font_scale')],
  ];
  assert.match(before[2][1], /^(free|lock [0-3])$/);
  assert.match(before[3][1], /^\d+(\.\d+)?$/);
  let prev = [];
  function apply(config) {
    const changes = before.flatMap(([cmd], i) => prev[i] === config[i] ? [] : [cmd + ' ' + config[i]]);
    if (changes.length) sh(changes.join('; '));
    prev = config;
  }
  return {
    sh, apply,
    restore: () => sh(before.map(pair => pair.join(' ')).join('; ')),
  };
}

async function openWebView(port) {
  const pages = await (await fetch('http://127.0.0.1:' + port + '/json/list')).json();
  const page = pages.find(p => p.url === 'https://appassets.androidplatform.net/index.html');
  assert.ok(page, '请先在临时模拟器内打开 Debug 应用首页');
  const url = new URL(page.webSocketDebuggerUrl);
  assert.ok(['localhost', '127.0.0.1'].includes(url.hostname) && url.port === port && url.protocol === 'ws:');
  const socket = new WebSocket(url.href);
  await new Promise((resolve, reject) => { socket.onopen = resolve; socket.onerror = reject; });
  let serial = 0;
  async function evaluate(expression) {
    return new Promise((resolve, reject) => {
      const id = ++serial;
      const timer = setTimeout(() => reject(Error('WebView timeout')), 20000);
      socket.onmessage = event => {
        const msg = JSON.parse(event.data);
        if (msg.id !== id) return;
        clearTimeout(timer);
        if (msg.error || msg.result.exceptionDetails) reject(Error('WebView evaluation failed'));
        else resolve(msg.result.result.value);
      };
      socket.send(JSON.stringify({ method:'Runtime.evaluate',id,params:{
        expression, returnByValue:true, awaitPromise:true,
      }}));
    });
  }
  return { evaluate, close: () => socket.close() };
}

async function withWebView(adb, run) {
  const pid = adb('shell','pidof','dev.xisland.companion.debug').toString().trim();
  assert.match(pid,/^\d+$/);
  const port = adb('forward','tcp:0','localabstract:webview_devtools_remote_' + pid).toString().trim();
  let web;
  try {
    web = await openWebView(port);
    return await run(web.evaluate);
  } finally {
    web?.close();
    adb('forward','--remove','tcp:' + port);
  }
}

module.exports = { qaDevice, withWebView, temporaryDisplay };
