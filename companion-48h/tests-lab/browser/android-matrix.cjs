'use strict';
// 只在专门创建的一次性 AVD 上更改分辨率、屏幕方向和字体。离线演示，不采集用户数据。
const { qaDevice, withWebView, temporaryDisplay } = require('./android-qa.cjs');
const { until } = require('./fixtures.cjs');
const { setTimeout: pause } = require('node:timers/promises');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

// 分辨率来自设备规格，逻辑密度用于覆盖显示缩放，不代表厂商默认配置。
const profiles = [
  ['find-x8', '1256x2760', 480], ['find-x8-land', '1256x2760', 480, 1],
  ['find-x8-compact', '1256x2760', 440], ['find-x8-medium', '1256x2760', 520],
  ['find-x8-zoom', '1256x2760', 560], ['find-x8-text135', '1256x2760', 560, 0, 1.35],
  ['find-x8-text200', '1256x2760', 560, 0, 2], ['small-text200', '720x1440', 360, 0, 2],
  ['small', '720x1440', 360], ['small-land', '720x1440', 360, 1],
  ['split', '540x2160', 420], ['narrow-outer', '832x2268', 380],
  ['fold-inner', '1768x2208', 320], ['fold-inner-land', '1768x2208', 320, 1],
  ['s25', '1080x2340', 420], ['s25-ultra', '1440x3120', 520],
  ['xiaomi-15', '1200x2670', 480], ['honor-magic7-pro', '1280x2800', 480],
  ['vivo-x200-pro', '1260x2800', 480], ['oneplus-13', '1440x3168', 560],
  ['tablet-compact', '1200x1920', 320], ['tablet-compact-land', '1200x1920', 320, 1],
  ['tablet-text200', '1600x2560', 320, 0, 2], ['tablet', '1600x2560', 320],
  ['tablet-land', '1600x2560', 320, 1],
  ['xiaomi-pad7', '2136x3200', 350], ['xiaomi-pad7-land', '2136x3200', 350, 1],
  ['oneplus-pad2', '2120x3000', 320, 1], ['tab-s10-ultra', '1848x2960', 280, 1],
  ['find-x8-return', '1256x2760', 480],
];

function sample() {
  const root = document.documentElement;
  const el = key => document.querySelector(key);
  const box = key => el(key).getBoundingClientRect();
  const touch = ['.btn-approve', '.btn-deny', '#btnSend', '#btnMic'].map(box);
  const [a,b] = touch;
  const brand = box('.brand strong').width ? box('.brand strong') : box('.brand img');
  const clipped = [...document.querySelectorAll('.brand strong,.card,.approval-actions,.composer,.progress,' +
    '.task-controls,.stage-toolbar,.palette-picker,.tabbar a,.btn-approve,.btn-deny,#btnSend,.pair-actions')]
    .filter(e => e.clientWidth && e.scrollWidth > e.clientWidth + 1).map(e => e.id || e.className || e.tagName);
  const diag = el('#shellDiagSummary').textContent;
  return {
    size: [innerWidth, innerHeight], dpr: devicePixelRatio, textZoom: Number(diag.match(/字体 (\d+)%/)?.[1]),
    nativeInsets: diag.split('\n').find(line => line.startsWith('安全区')),
    columns: getComputedStyle(el('.layout')).gridTemplateColumns.split(' ').length,
    overflow: root.scrollWidth - innerWidth, clipped,
    titleGap: Math.round(box('#connPill').left - brand.right),
    hit: Math.min(...touch.flatMap(r => [r.width, r.height])), micIcon: Math.round(box('#btnMic svg').width),
    overlap: a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top,
    cards: document.querySelectorAll('.window-card').length, requests: document.querySelectorAll('.approval').length,
    draft: el('#textInput').value === 'QA draft', large: root.dataset.largeText === 'true',
  };
}

async function run() {
  const out = path.resolve(process.argv[2]);
  const adb = qaDevice();
  const sh = command => adb('shell', command).toString().trim();
  const display = temporaryDisplay(adb);
  const report = [];
  fs.mkdirSync(out, { mode: 0o700 });
  await withWebView(adb, async act => {
    assert.equal(await act('document.documentElement.dataset.shell'), 'android');
    // 必须从未配对的测试首页启动，避免把其他页面误当作演示。
    assert.equal(await act('!!document.querySelector("#btnDemo").offsetWidth && !document.querySelector("#inToken").value'), true);
    try {
      for (const [name, size, dpi, rotation = 0, scale = 1] of profiles) {
        // 演示审批有效期五分钟。每组 5 档开始前准备新演示，切换后不补数据。
        if (report.length % 5 === 0) {
          await act('document.querySelector("#btnDemo").click()');
          await until(() => act('document.querySelectorAll(".approval").length === 1'), 15000);
          await act('document.querySelector("#textInput").value = "QA draft";window.scrollTo(0,0)');
        }
        display.apply([size, dpi, 'lock ' + rotation, scale]);
        await pause(1700);
        const zoom = Math.round(scale * 100);
        await until(() => act(`Math.abs(devicePixelRatio*160 - ${dpi}) < 1 &&
          (innerWidth > innerHeight) === ${Boolean(rotation)} &&
          document.querySelector('#shellDiagSummary').textContent.includes('字体 ${zoom}%')`), 18000);
        // 等视口尺寸稳定再强制读取布局。窗口切换期间模拟器可能暂停帧回调。
        const viewport = () => act('document.visibilityState === "visible" && [innerWidth,innerHeight].join("x")');
        let last = await viewport();
        await until(async () => {
          await pause(250);
          const current = await viewport();
          const stable = current && current === last;
          last = current;
          return stable;
        }, 18000);
        const data = await act('(' + sample.toString() + ')()');
        const system = display.sh('wm size; wm density; wm user-rotation').split('\n');
        // 恰好等于物理尺寸或密度时，Android 不会打印 Override 行。
        const effective = kind => system.find(s => s.startsWith('Override ' + kind + ': ')) ??
          system.find(s => s.startsWith('Physical ' + kind + ': '));
        const sizeReport = effective('size');
        const densityReport = effective('density');
        const ok = sizeReport?.endsWith(': ' + size) && densityReport?.endsWith(': ' + dpi) &&
          system.includes('lock ' + rotation) && data.large === (zoom >= 120) && data.draft &&
          data.cards === 4 && data.requests === 1 && !data.overflow && !data.clipped.length &&
          data.hit >= 48 && data.micIcon >= 21 && data.titleGap >= 4 && !data.overlap;
        report.push({ name, group: 1 + Math.floor(report.length / 5), sizePx:size, dpi, rotation, sizeReport, densityReport, ...data, ok });
        fs.writeFileSync(path.join(out,'metrics.json'), JSON.stringify(report,null,2) + '\n');
        console.log(name, data.size.join('x'), ok ? 'OK' : 'FAIL');
        if (!ok || ['find-x8','find-x8-land','find-x8-text200','small-text200','fold-inner','tablet-text200','xiaomi-pad7-land'].includes(name)) {
          await pause(1150);
          fs.writeFileSync(path.join(out,name+'.png'),adb('exec-out','screencap','-p'));
        }
      }
    } finally {
      display.restore();
    }
  });
  assert.ok(report.length === profiles.length && report.every(r => r.ok));
}
run().catch(err => {
  console.error('Android matrix failed',err.name,err.code || '',err.stack?.match(/android-(?:matrix|qa).cjs:\d+/)?.[0]);
  process.exitCode = 1;
});
