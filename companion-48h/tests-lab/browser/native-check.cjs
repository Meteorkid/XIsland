'use strict';
// 只接入测试者创建的临时模拟器。iOS 对应 ios-fixture/build.sh，Android 需要已启动的 Debug 包。
const { execFileSync } = require('node:child_process');
const { setTimeout: pause } = require('node:timers/promises');
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { serve, until: poll } = require('./fixtures.cjs');
const { qaDevice, withWebView } = require('./android-qa.cjs');
// 原生模拟器在软件渲染下可能跨过 4s。保留各次 ACK 时长，不把超时当成收到帧。
const until = check => poll(check, 20000);
const { startFixture, sampleFrame } = require('./first-frame.cjs');

const [platform, executable, destination] = process.argv.slice(2);
const out = path.resolve(destination);
const events = [];
function record(step, info) {
  events.push({ step, ...info });
  fs.writeFileSync(path.join(out, 'metrics.json'), JSON.stringify(events, null, 2));
  console.log(platform, step);
}

async function withRoom(origin, test, adb) {
  const site = await serve(origin);
  const port = 'tcp:' + new URL(site.endpoint).port;
  let host, reversed = false;
  try {
    const browser = await require('playwright').chromium.launch();
    let jpeg;
    try { jpeg = await (await browser.newPage()).evaluate(sampleFrame); }
    finally { await browser.close(); }
    if (adb) {
      adb('reverse', '--no-rebind', port, port);
      reversed = true;
    }
    host = await startFixture(site.endpoint, jpeg, path.resolve(executable), true);
    await test(host);
  } finally {
    await host?.close();
    await site.close();
    if (reversed) adb('reverse', '--remove', port);
  }
}

async function apple() {
  const { XI_SIM_SET: set, XI_SIM_ID: id, XI_PROBE_APP: bundle } = process.env;
  assert.ok(set && path.isAbsolute(set) && id && bundle);
  const sim = (...args) => execFileSync('xcrun', ['simctl', '--set', set, ...args],
    { encoding: 'utf8', timeout: 90000 }).trim();
  const devices = Object.values(JSON.parse(sim('list', 'devices', 'available', '-j')).devices).flat();
  assert.ok(devices.some(d => d.udid === id && d.state === 'Booted' && /^XIsland QA /.test(d.name)));
  const app = 'dev.xisland.companion.probe';
  const identifier = execFileSync('/usr/libexec/PlistBuddy',
    ['-c', 'Print :CFBundleIdentifier', path.join(bundle,'Info.plist')], { encoding:'utf8' }).trim();
  assert.equal(identifier, app);
  sim('install', id, bundle);
  const tmp = path.join(sim('get_app_container', id, app, 'data'), 'tmp');
  const marker = path.join(tmp, 'probe.json');
  async function run(phase) {
    if (fs.existsSync(marker)) fs.renameSync(marker, path.join(out, 'before-' + phase + '.json'));
    process.env.SIMCTL_CHILD_XI_PROBE = phase;
    sim('launch', '--terminate-running-process', id, app);
    for (let i = 0; i < 180 && !fs.existsSync(marker); i++) await pause(160);
    const result = JSON.parse(fs.readFileSync(marker, 'utf8'));
    await pause(1100);
    sim('io', id, 'screenshot', path.join(out, phase + '.png'));
    const { originPort, ...metrics } = result;
    record(phase, metrics);
    assert.ok(result.ok && result.phase === phase && result.platform === 'ios' && result.insets);
    assert.equal(result.overflow, 0);
    return result;
  }
  const boot = await run('boot');
  const demo = await run('demo');
  assert.ok(demo.cards === 4 && demo.approvals === 1 && demo.touchpadHidden);
  assert.equal((await run('restore')).palette, 'kraft');
  assert.equal((await run('tap')).focused, 1);
  assert.ok((await run('full')).inViewer);
  assert.ok((await run('tools')).approvalPanel);
  await withRoom('http://127.0.0.1:' + boot.originPort, async host => {
    fs.writeFileSync(path.join(tmp, 'fixture.json'), host.qr, { mode: 0o600, flag: 'wx' });
    for (const phase of ['pair', 'reconnect']) {
      const r = await run(phase);
      assert.equal(r.originPort, boot.originPort);
      assert.ok(r.visible && r.frame === 600 && r.progress === 'is-done' && r.readOnly && r.remembered);
      assert.equal(r.display, phase === 'pair');
      await until(() => host.ackCount() >= (phase === 'pair' ? 2 : 3));
    }
  });
}

async function android() {
  const adb = qaDevice();
  await withWebView(adb, async act => {
    const click = id => act('document.querySelector("#' + id + '").click()');
    const shot = async name => {
      await act('new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done(true))))');
      await pause(2300);
      fs.writeFileSync(path.join(out,name+'.png'),adb('exec-out','screencap','-p'));
    };
    const state = () => act('({visible:!document.getElementById("frameImg").hidden,' +
      'width:document.getElementById("frameImg").naturalWidth,readOnly:document.getElementById("btnSend").disabled,' +
      'overflow:document.documentElement.scrollWidth-innerWidth,done:document.querySelector("[data-step=media]").classList.contains("is-done")})');
    await click('btnDisconnect');
    await withRoom('https://appassets.androidplatform.net', async host => {
      await act('window.XIslandShellNative.scanResult({text:' + JSON.stringify(host.qr) + '})');
      await until(() => act('document.querySelectorAll(".window-card").length === 1'));
      const ackTimes = [];
      async function expectAck(selector) {
        const at = performance.now();
        await act('document.querySelector(' + JSON.stringify(selector) + ').click()');
        await until(() => host.ackCount() === ackTimes.length + 1);
        ackTimes.push(Math.round(performance.now() - at));
      }
      await expectAck('.window-card');
      const frame = await state();
      record('window',frame);
      assert.ok(frame.visible && frame.width === 600 && frame.readOnly && frame.done && frame.overflow === 0);
      await shot('window');
      await click('btnFullscreen');
      await shot('full');
      assert.ok(await act('!!document.fullscreenElement || document.querySelector("#stageViewer").open'));
      adb('shell','input','keyevent','KEYCODE_BACK');
      await until(() => act('!document.fullscreenElement && !document.querySelector("#stageViewer").open'));
      await click('btnShareDisplay');
      await shot('confirm');
      await click('cancelDisplay');
      assert.equal(host.displayCount(),0);
      await click('btnShareDisplay');
      await expectAck('#confirmDisplay');
      const display = await state();
      assert.ok(display.visible && display.width === 600 && display.readOnly && display.done);
      record('display',display);
      await shot('display');
      await click('btnStopDisplay');
      await until(() => act('document.querySelector("#frameImg").hidden'));
      await expectAck('.window-card');
      const restored = await state();
      assert.ok(restored.visible && restored.done && restored.readOnly && restored.width === 600);
      record('window-restored', { ...restored, ackTimes });
      await click('btnDisconnect');
      const end = await state();
      assert.ok(!end.visible && !end.done && end.width === 0);
      record('disconnect', end);
    },adb);
  });
}

async function main() {
  assert.ok(['android','ios'].includes(platform));
  assert.ok(fs.statSync(executable).isFile());
  fs.mkdirSync(out, { mode: 0o700 });
  if (platform === 'ios') await apple();
  else await android();
}
main().catch(err => {
  console.error('Simulator check failed', err.name, err.stack?.match(/native-check.cjs:\d+/)?.[0]);
  process.exitCode = 1;
});
