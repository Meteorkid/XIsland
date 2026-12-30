'use strict';
// 对一次性测试模拟器用系统触摸事件打开输入法。只测演示草稿，不发送文字。
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { setTimeout: pause } = require('node:timers/promises');
const { qaDevice, withWebView, temporaryDisplay } = require('./android-qa.cjs');
const { until } = require('./fixtures.cjs');

function geometry() {
  const root = document.documentElement;
  const box = selector => {
    const node = document.querySelector(selector);
    const r = node.getBoundingClientRect();
    const x = r.x + r.width/2, y = r.y + r.height/2;
    return { x, y, width:r.width, height:r.height, visible:r.left >= 0 && r.right <= innerWidth &&
      r.top >= 0 && r.bottom <= innerHeight && node.contains(document.elementFromPoint(x,y)) };
  };
  const summary = document.querySelector('#shellDiagSummary').textContent;
  const bars = summary.match(/top (\d+) .*?left (\d+)/);
  const input = box('#textInput');
  return { width:innerWidth, height:innerHeight, open:root.classList.contains('is-keyboard-open'),
    full:root.classList.contains('viewing'), focused:document.activeElement.id === 'textInput',
    input, send:box('#btnSend'), mic:box('#btnMic'), icon:box('#btnMic svg').width,
    tap:[Math.round((input.x + Number(bars[2])) * devicePixelRatio),
      Math.round((input.y + Number(bars[1])) * devicePixelRatio)] };
}

async function run() {
  const out = path.resolve(process.argv[2]);
  const adb = qaDevice();
  const display = temporaryDisplay(adb);
  const { sh } = display;
  const initial = sh('settings get secure show_ime_with_hard_keyboard');
  assert.match(initial,/^(0|1|null)$/);
  const restoreKeyboard = initial === 'null' ? 'settings delete secure show_ime_with_hard_keyboard' :
      'settings put secure show_ime_with_hard_keyboard ' + initial;
  fs.mkdirSync(out, { mode: 0o700 });
  const results=[];
  await withWebView(adb, async js => {
    const read = () => js('(' + geometry.toString() + ')()');
    const click = selector => js('document.querySelector(' + JSON.stringify(selector) + ').click()');
    assert.equal(await js('document.documentElement.dataset.shell'), 'android');
    assert.equal(await js('!!document.querySelector("#btnDemo").offsetWidth && !document.querySelector("#inToken").value'), true);
    await click('#btnDemo');
    await until(() => js('!!document.querySelector(".approval")'), 15000);
    try {
      sh('settings put secure show_ime_with_hard_keyboard 1');
      for (const [name, size, dpi, rotation, full] of [
        ['portrait','1256x2760',480,0,false], ['landscape','1256x2760',480,1,false],
        ['full-phone','1256x2760',480,0,true], ['full-land','1256x2760',480,1,true],
        ['small','720x1440',360,0,false], ['tablet','1600x2560',300,1,false],
      ]) {
        display.apply([size, dpi, 'lock ' + rotation, 1]);
        await until(() => js(`Math.abs(devicePixelRatio*160 - ${dpi}) < 1 &&
          (innerWidth > innerHeight) === ${Boolean(rotation)}`),20000);
        await pause(1600);
        if (full) {
          await click('#btnFullscreen');
          await until(() => js('document.documentElement.classList.contains("viewing")'),15000);
          await click('#viewerInput');
        }
        await js('document.querySelector("#textInput").value="QA draft";document.querySelector("#textInput").scrollIntoView({block:"center",behavior:"instant"})');
        await pause(1350);
        const before=await read();
        assert.ok(before.input.visible && before.full === full);
        console.log('tap',name,before.width,before.height);
        sh('input tap '+before.tap.join(' '));
        try {
          await until(() => js('document.documentElement.classList.contains("is-keyboard-open")'),20000);
        } catch (error) {
          fs.writeFileSync(path.join(out,'unconfirmed-'+name+'.json'),JSON.stringify(await read(),null,2));
          throw error;
        }
        // 分开记录首次样本与布局稳定后的几何，避免把输入法过渡帧计为通过。
        await pause(1400);
        const first = await read();
        await pause(2200);
        const current=await read();
        results.push({name,beforeHeight:before.height,first,...current});
        fs.writeFileSync(path.join(out,'metrics.json'),JSON.stringify(results,null,2)+'\n');
        fs.writeFileSync(path.join(out,name+'.png'),adb('exec-out','screencap','-p'));
        assert.ok(current.focused && current.open && current.height < before.height && current.full === full);
        assert.ok(current.input.visible && current.send.visible && current.mic.visible && current.icon >= 21);
        console.log(name,before.height,current.height,'OK');
        sh('input keyevent KEYCODE_BACK');
        await until(() => js('!document.documentElement.classList.contains("is-keyboard-open")'),15000);
        await js('document.querySelector("#textInput").blur()');
        if (full) await click('#btnExitViewer');
      }
    } finally {
      sh(restoreKeyboard);
      display.restore();
    }
  });
}
run().catch(e => {
  console.error('IME test failed',e.name,e.code || '',e.stack?.match(/android-(?:keyboard|qa).cjs:\d+/)?.[0]);
  process.exitCode=1;
});
