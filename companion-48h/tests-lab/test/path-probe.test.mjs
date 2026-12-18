// 三路路径探测模拟：对称 NAT 打洞失败、IPv6 通、LAN 通、
// 首帧优先、切换不丢审批、UI/报告不露 IP。真信令服务联测 path-probe。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import {
  PathSelector, classifyCandidate, probePlan, sanitizePathReport,
} from '../../pwa/path-probe.mjs';
import { createSignalingServer } from '../../signaling/server.mjs';

const IP_RE = /\d{1,3}(\.\d{1,3}){3}|[0-9a-f]{0,4}(:[0-9a-f]{0,4}){2,}/i;

test('classify: LAN / IPv6 / STUN / mDNS，relay 不用，出参无地址', () => {
  assert.equal(classifyCandidate({ candidateType: 'host', address: '192.168.1.8' }), 'lan');
  assert.equal(classifyCandidate({ candidateType: 'host', address: '10.0.0.3' }), 'lan');
  assert.equal(classifyCandidate('candidate:1 1 udp 1 abc.local 5000 typ host'), 'lan');
  assert.equal(classifyCandidate({ candidateType: 'host', address: '2409:8a00::1' }), 'ipv6');
  assert.equal(classifyCandidate({ candidateType: 'host', address: 'fe80::1' }), 'lan');
  assert.equal(classifyCandidate({ candidateType: 'srflx', address: '203.0.113.9' }), 'stun');
  assert.equal(classifyCandidate({ candidateType: 'relay', address: '203.0.113.9' }), 'state');
});

test('LAN 通：首帧分片先出，LAN 探测到即升级，UI 只露类型+RTT', () => {
  let t = 0; const sel = new PathSelector({ now: () => t });
  assert.equal(sel.current.kind, 'state'); // 永不黑屏起步
  t = 120; sel.report('relay-chunk'); // 首帧不等直连
  assert.equal(sel.firstFrameKind, 'relay-chunk');
  t = 300; sel.report('lan', 4);
  assert.equal(sel.current.kind, 'lan');
  assert.equal(sel.uiState().text, '直连（局域网） · 4ms');
  assert.ok(!IP_RE.test(JSON.stringify(sel.uiState())));
  assert.ok(!IP_RE.test(JSON.stringify(sel.events)));
});

test('IPv6 通（跨网无 NAT）：优于 STUN，STUN 后到不抢', () => {
  const sel = new PathSelector();
  sel.report('relay-chunk');
  sel.report('ipv6', 38);
  assert.equal(sel.current.kind, 'ipv6');
  sel.report('stun', 20);
  assert.equal(sel.current.kind, 'ipv6');
});

test('对称 NAT：打洞失败降级分片，分片再断落状态模式，审批不丢', () => {
  const sel = new PathSelector();
  sel.trackApproval('ap-1'); sel.trackApproval('ap-2');
  sel.report('relay-chunk', 180);
  // 对称 NAT：srflx 候选有但连通性检查全失败 -> fail stun/lan/ipv6
  sel.fail('stun'); sel.fail('lan'); sel.fail('ipv6');
  assert.equal(sel.current.kind, 'relay-chunk');
  assert.deepEqual(sel.approvalsToReplay().sort(), ['ap-1', 'ap-2']);
  sel.fail('relay-chunk');
  assert.equal(sel.current.kind, 'state'); // 兜底永不黑屏
  assert.deepEqual(sel.approvalsToReplay().sort(), ['ap-1', 'ap-2']);
  sel.ackApproval('ap-1');
  assert.deepEqual(sel.approvalsToReplay(), ['ap-2']);
});

test('切换不丢审批：state→分片→打洞→失败回分片，全程保留', () => {
  const sel = new PathSelector();
  sel.trackApproval('ap-x');
  sel.report('relay-chunk'); sel.report('stun', 60);
  assert.equal(sel.current.kind, 'stun');
  assert.deepEqual(sel.approvalsToReplay(), ['ap-x']);
  sel.fail('stun');
  assert.equal(sel.current.kind, 'relay-chunk');
  assert.deepEqual(sel.approvalsToReplay(), ['ap-x']);
});

test('probePlan：分片/状态 0ms 并行，三路错峰；关 STUN 不打洞', () => {
  const plan = probePlan();
  assert.deepEqual(plan.filter(p => p.role === 'first-frame').map(p => p.kind),
    ['state', 'relay-chunk']);
  assert.ok(plan.find(p => p.kind === 'lan').delayMs <
            plan.find(p => p.kind === 'stun').delayMs);
  assert.ok(!probePlan({ stunEnabled: false }).some(p => p.kind === 'stun'));
  assert.equal(sanitizePathReport({ kind: 'lan', rttMs: 5, address: '192.168.1.8' }).address,
    undefined);
});

test('信令联测：welcome 下发零中转策略，path-probe 转发且剥地址', async () => {
  const app = createSignalingServer({});
  const { port } = await app.listen(0);
  const base = `http://127.0.0.1:${port}`;
  const key = () => crypto.generateKeyPairSync('ed25519').publicKey
    .export({ type: 'spki', format: 'der' }).toString('base64');
  try {
    const created = await (await fetch(base + '/v1/pairings', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ hostPublicKey: key() }),
    })).json();
    const redeemed = await (await fetch(base + created.qrPayload.redeemPath, {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ token: created.token, deviceName: 't', devicePublicKey: key() }),
    })).json();
    const wsUrl = (tok) => `ws://127.0.0.1:${port}${created.wsPath}?token=${tok}`;
    const host = new WebSocket(wsUrl(created.hostToken));
    const guest = new WebSocket(wsUrl(redeemed.guestToken));
    const bufs = new Map();
    for (const ws of [host, guest]) {
      bufs.set(ws, []);
      ws.addEventListener('message', (ev) => bufs.get(ws).push(JSON.parse(ev.data)));
    }
    const next = async (ws, pred) => {
      for (let i = 0; i < 100; i++) {
        const m = bufs.get(ws).find(pred);
        if (m) return m;
        await new Promise(r => setTimeout(r, 30));
      }
      throw new Error('timeout: ' + JSON.stringify(bufs.get(ws)));
    };
    const welcome = await next(guest, m => m.type === 'welcome');
    assert.equal(welcome.pathPolicy.zeroRelay, true);
    assert.deepEqual(welcome.pathPolicy.kinds,
      ['lan', 'ipv6', 'stun', 'relay-chunk', 'state']);
    assert.ok(welcome.pathPolicy.iceServers.every(s =>
      JSON.stringify(s).includes('stun:') && !JSON.stringify(s).includes('turn:')));
    await next(host, m => m.type === 'welcome');
    const got = next(host, m => m.kind === 'path-probe');
    guest.send(JSON.stringify({ type: 'status', kind: 'path-probe', id: 'p1',
      payload: { kind: 'ipv6', rttMs: 42, address: '2409:8a00::1', port: 5000 } }));
    const m = await got;
    assert.deepEqual(m.payload, { kind: 'ipv6', rttMs: 42 }); // 地址被服务端剥掉
    host.close(); guest.close();
  } finally { await app.close(); }
});
