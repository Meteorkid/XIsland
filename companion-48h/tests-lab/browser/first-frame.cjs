'use strict';
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const { serve, until, fakeSensors } = require('./fixtures.cjs');
const rtc = process.env.XI_QA_DATA_CHANNEL === '1';

// 实际 Swift HostCore、信令客户端及回环服务。只使用当前进程创建的只读房间和合成图。
// 配对材料走标准输入，不放入命令行、截图或断言输出。
async function startFixture(endpoint, jpeg, executable, display = false) {
  if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(endpoint)) throw Error('loopback required');
  const result = await fetch(endpoint + '/v1/pairings', {
    method: 'POST', headers: {'Content-Type':'application/json'},
    body: JSON.stringify({ hostName:'本地首帧验证', hostPublicKey:'A'.repeat(43), guestScopes:['view'] })
  });
  if (result.status !== 201) throw Error('pairing failed');
  const { roomId, hostToken, qrPayload } = await result.json();
  const child = spawn(executable, [], {stdio:['pipe','pipe','ignore'], env:{
    HOME:process.env.HOME, XISLAND_WEBRTC:rtc ? '1' : '0', XISLAND_WEBRTC_ICE_SERVERS:'none', CFFIXED_USER_HOME:process.env.CFFIXED_USER_HOME
  }});
  let markers = '';
  child.stdout.setEncoding('utf8').on('data', data => { markers += data; });
  child.stdin.end(JSON.stringify({ endpoint, roomId, hostToken, jpeg, display }) + '\n');
  return {
    qr: JSON.stringify({ ...qrPayload, server:endpoint, iceServers:[] }),
    displayCount: () => markers.split('sent-display\n').length - 1,
    ackCount: () => markers.split('acked\n').length - 1,
    sent: () => markers.includes('sent\n'), acked: () => markers.includes('acked\n'),
    async close() {
      if (child.exitCode !== null || child.signalCode !== null) return;
      const closed = once(child, 'close');
      child.kill('SIGTERM');
      await closed;
    }
  };
}

function sampleFrame() {
  const c = document.createElement('canvas');
  c.width=600; c.height=320;
  const ctx = c.getContext('2d');
  ctx.fillStyle='#152d48'; ctx.fillRect(0,0,600,320);
  for (let i=0;i<600;i+=4) {
    ctx.fillStyle='rgb('+(i*31%255)+',145,186)';
    ctx.fillRect(i,0,3,320);
  }
  ctx.fillStyle='#152d48'; ctx.fillRect(25,24,550,272);
  ctx.fillStyle='white'; ctx.font='bold 32px sans-serif'; ctx.fillText('X Island · 本机验证',64,150);
  ctx.fillStyle='#c8e1ff'; ctx.font='24px sans-serif'; ctx.fillText('合成窗口 · 600 × 320',64,196);
  return c.toDataURL('image/jpeg',0.92).split(',')[1];
}

async function checkDirect(browser, executable) {
  const listener = require('node:net').createServer();
  listener.listen(0, '127.0.0.1');
  await once(listener, 'listening');
  const endpoint = 'http://127.0.0.1:' + listener.address().port;
  await new Promise(resolve => listener.close(resolve));
  const page = await browser.newPage({ viewport: {width:390, height:844},isMobile:true });
  page.setDefaultTimeout(5000);
  const hostToken = crypto.randomUUID();
  const jpeg = await page.evaluate(sampleFrame);
  const child = spawn(executable, [], {stdio:['pipe','pipe','ignore'],env:{ XISLAND_WEBRTC:'0',HOME:process.env.HOME }});
  try {
    let markers = '';
    child.stdout.setEncoding('utf8').on('data', data => { markers += data; });
    child.stdin.end(JSON.stringify({ endpoint, roomId:'', hostToken, jpeg,
      localRoot:path.resolve(__dirname,'../../pwa') }) + '\n');
    await until(async () => {
      try { return (await fetch(endpoint+'/health')).ok; } catch { return false; }
    });
    await page.goto(endpoint+'/?token='+encodeURIComponent(hostToken));
    await page.locator('.window-card').waitFor();
    if (await page.locator('#btnShareDisplay').isVisible()) throw Error('display leaked');
    await page.locator('.window-card').click();
    await until(() => markers.includes('acked'));
    if (page.url().includes(hostToken) || await page.evaluate(t =>
        [document.body.innerText, JSON.stringify(localStorage),JSON.stringify(sessionStorage),
         document.querySelector('#inToken').value].some(v => v.includes(t)), hostToken)) throw Error('token persisted');
    await page.locator('#btnDisconnect').click();
    console.log('direct host link, authenticated WS, decoded frame, ACK, no token or display in UI');
  } finally {
    child.kill('SIGTERM');
    await page.close();
  }
}

async function run(executable, output) {
  fs.mkdirSync(output);
  const site = await serve();
  try {
    for (const name of ['chromium','webkit']) {
      const browser = await require('playwright')[name].launch();
      let fixture;
      try {
        await checkDirect(browser,executable);
        const page = await browser.newPage({ viewport:{width:390,height:844}, isMobile:true,hasTouch:true });
        page.setDefaultTimeout(7500);
        await page.addInitScript(fakeSensors);
        if (rtc) await page.addInitScript(() => {
          window.observedBinary = 0;
          window.observedOpen = false;
          // 挂在原构造器上仅观察真实 datachannel 的消息，不代替信令或传输。
          const RealPeer = window.RTCPeerConnection;
          window.RTCPeerConnection = class extends RealPeer {
            constructor(config) {
              if (config.iceServers.length) throw Error('host candidates only');
              super(config);
              this.addEventListener('datachannel', ({channel}) => {
                channel.addEventListener('open', () => { window.observedOpen = true; });
                channel.addEventListener('message', ({data}) => {
                  if (typeof data !== 'string') window.observedBinary++;
                });
                if (channel.readyState === 'open') window.observedOpen = true;
              });
            }
          };
        });
        const issues=[];
        page.on('pageerror',err=>issues.push(err.name));
        await page.goto(site.base);
        const jpeg = await page.evaluate(sampleFrame);
        fixture = await startFixture(site.endpoint,jpeg,executable, true);
        console.log(name,'created read-only room');
        await page.locator('#btnScanHero').click();
        await page.evaluate(code=>{sensors.code=code},fixture.qr);
        try {
          await page.locator('.window-card').waitFor();
          console.log(name, 'window listed');
          if (rtc) await page.waitForFunction(() => window.observedOpen, null, { timeout: 14000 });
          const display = page.locator('#btnShareDisplay');
          await display.waitFor();
          await display.click();
          await page.locator('#cancelDisplay').click();
          if (fixture.displayCount() || fixture.sent()) throw Error('unexpected capture');
          await page.locator('.window-card').click();
          await until(fixture.sent);
          console.log(name,'Swift emitted frame');
          await page.waitForFunction(()=>document.querySelector('#frameImg')?.naturalWidth === 600);
          await until(fixture.acked);
          console.log(name,'decoded and acknowledged');
          await page.evaluate(()=>{ window.scrollTo({top:0,behavior:'instant'}); });
          await page.waitForTimeout(250);
          const summary = await page.evaluate(()=>{
            const el = document.querySelector('#frameImg');
            return { w:el.naturalWidth,h:el.naturalHeight,visible:!el.hidden,
              readOnly:document.querySelector('#btnSend').disabled,stage:document.querySelector('[data-step="media"]').className,
              empty:!document.querySelector('#stageEmpty').hidden, status:document.querySelector('#connPillText').textContent };
          });
          console.log(name, summary);
          await page.screenshot({path:path.join(output, name+'-frame.png')});
          if (!summary.visible || summary.empty || !summary.readOnly || !summary.stage.includes('is-done') ||
              summary.h!==320 || issues.length) throw Error('first-frame state');
          await display.click();
          await page.locator('#confirmDisplay').click();
          await until(() => fixture.displayCount() === 1 && fixture.ackCount() === 2);
          await page.locator('#btnStopDisplay').waitFor();
          await page.waitForFunction(() => document.querySelector('#frameImg').naturalWidth === 600);
          if ((await page.locator('#progressDetail').innerText()).includes('等第一帧')) throw Error('stale progress');
          console.log(name, 'explicit display confirmation and second ACK');
          await page.screenshot({path:path.join(output,name+'-display.png')});
          await page.locator('#btnStopDisplay').click();
          await page.locator('#frameImg').waitFor({state:'hidden'});
          if (await page.locator('#btnStopDisplay').isVisible()) throw Error('display still marked active');
          await page.locator('.window-card').click();
          await until(() => fixture.ackCount() === 3);
          console.log(name, 'stopped, returned to window and third ACK');
          // 同一帧序号的两个采集任务紧邻启动。第二个只有首帧，不借静帧心跳兜底。
          await page.evaluate(() => {
            document.querySelector('#btnShareDisplay').click();
            document.querySelector('#confirmDisplay').click();
          });
          await until(() => fixture.ackCount() === 4);
          console.log(name,'immediate switch ACK');
          if (rtc) {
            const received = await page.evaluate(() => window.observedBinary);
            if (received < 4) throw Error('missing data channel frames');
            console.log(name, received, 'binary messages on WebRTC data channel');
          }
        } catch (error) {
          console.log(name,'sent',fixture.sent(),'ack',fixture.acked(),'issues',issues);
          throw error;
        }
      } finally { await fixture?.close(); await browser.close(); }
    }
  } finally { await site.close(); }
}
module.exports = {startFixture,sampleFrame};
if (require.main===module) run(path.resolve(process.argv[2]),path.resolve(process.argv[3])).catch(e=>{
  console.error(e.name, e.stack?.match(/first-frame.cjs:\d+/)?.[0]);process.exitCode=1;
});
