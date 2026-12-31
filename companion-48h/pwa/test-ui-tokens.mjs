// UI 回归断言（v3.4）：token 单一来源、触控板默认关、关键尺寸、对比度。
// 运行：node test-ui-tokens.mjs
import { readFileSync } from 'node:fs';
import assert from 'node:assert';

const tokens = readFileSync(new URL('./tokens.css', import.meta.url), 'utf8');
const styles = readFileSync(new URL('./styles.css', import.meta.url), 'utf8');
const html = readFileSync(new URL('./index.html', import.meta.url), 'utf8');
const sw = readFileSync(new URL('./sw.js', import.meta.url), 'utf8');

// token 单一来源且被页面与离线壳引用
assert.ok(html.indexOf('tokens.css') < html.indexOf('styles.css'), 'tokens.css 须先于 styles.css 加载');
assert.ok(sw.includes("'./tokens.css'"), 'SW 离线壳须含 tokens.css');
for (const t of ['--btn-h-lg: 50px', '--btn-h-md: 34px', '--btn-h-sm: 28px',
                 '--fs-body: 17px', '--lh-body: 24px']) {
  assert.ok(tokens.includes(t), '缺 token ' + t);
}
assert.ok(tokens.includes('prefers-contrast: more'), '缺高对比度 token');
assert.ok(tokens.includes('prefers-color-scheme: dark'), '缺深色 token');

// 触控板可选默认关：整卡 hidden + 开关 aria-checked=false
assert.ok(/id="touchpadCard"[^>]*hidden/.test(html), '触控板卡默认须 hidden');
assert.ok(/id="setTouchpad"[^>]*aria-checked="false"/.test(html), '触控板开关默认须关');

// 关键尺寸回归（v3.3 实测值不回退）
assert.ok(styles.includes('.island-pill { min-height: var(--btn-h-md)'), '状态胶囊须 Medium 34');
assert.ok(/\.tabbar \{[^}]*padding: 3px/.test(styles), '底栏含边框总高 62 的内衬须保留');
assert.ok(styles.includes('border-radius: 20px;\n  padding: 12px 16px; pointer-events: none'),
  'toast 多行圆角 20 且不挡点击');

// 左对齐基线（2026-12-18 定版）
assert.ok(styles.includes('text-align: left'), '左对齐基线须保留');

// 对比度：label-3 墨色 .66 over 纸底 #f8f7f3 ≥ WCAG AA 4.5:1
function lum([r, g, b]) {
  const f = (c) => { c /= 255; return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
}
const paper = [248, 247, 243], ink = [27, 27, 27], a = 0.66;
const mixed = ink.map((c, i) => c * a + paper[i] * (1 - a));
const ratio = (lum(paper) + 0.05) / (lum(mixed) + 0.05);
assert.ok(ratio >= 4.5, `label-3 对比度 ${ratio.toFixed(2)} < 4.5`);

console.log('test-ui-tokens 全部通过（label-3 对比度 ' + ratio.toFixed(2) + ':1）');

// v3.5 Liquid Glass 回归：环境层 + 玻璃三档 + tinted/clear + 无障碍回退
for (const t of ['--env-a:', '--env-b:', '--env-c:', '--env-d:',
                 '--glass-thin:', '--glass-regular:', '--glass-thick:',
                 '--glass-blur: 26px', '--glass-sat: 180%',
                 '--tint-blue:', '--tint-green:', '--clear-glass:']) {
  assert.ok(tokens.includes(t), '缺 v3.5 材质 token ' + t);
}
assert.ok(styles.includes('.ambient {'), '缺 aurora 环境层');
assert.ok(styles.includes('background: var(--glass-regular)'), '内容卡须 regular 玻璃');
assert.ok(styles.includes('background: var(--glass-thick)'), '悬浮层须 thick 玻璃');
assert.ok(styles.includes('background: var(--tint-blue)'), '主按钮须 tinted glass');
assert.ok(styles.includes('prefers-reduced-transparency: reduce'), '缺减少透明度回退');
console.log('test-ui-tokens v3.5 Liquid Glass 断言通过');

// v3.6 液态玻璃无极调节：映射/持久化钳制/无障碍覆盖/对比度三点实测
import { createRequire } from 'node:module';
const Glass = createRequire(import.meta.url)('./glass.js');
const app = readFileSync(new URL('./app.js', import.meta.url), 'utf8');
assert.equal(Glass.DEFAULT, 50);
assert.equal(Glass.clamp(-20), 0); assert.equal(Glass.clamp(140), 100);
assert.equal(Glass.clamp('abc'), 50); assert.equal(Glass.clamp(null), 50);
assert.equal(Glass.clamp(37.5), 37.5, '连续值不吸附');
// 默认 50 = v3.5 观感（浅色数值逐项一致）
const m50 = Glass.mapping(50, false);
assert.deepEqual(m50.regular, { top: 0.62, bot: 0.42 });
assert.deepEqual(m50.thick, { top: 0.78, bot: 0.58 });
assert.equal(m50.blur, 26); assert.equal(m50.sat, 180);
// 层级不变量 + 单调性：任意值 thick > regular > thin，alpha/blur 随值递增
for (const dark of [false, true]) {
  let prev = -1;
  for (let v = 0; v <= 100; v += 5) {
    const m = Glass.mapping(v, dark);
    assert.ok(m.thick.top > m.regular.top && m.regular.top > m.thin.top, `层级 ${v}`);
    assert.ok(m.blurFloat > m.blur && m.blur > m.blurThin, `blur 层级 ${v}`);
    assert.ok(m.regular.top > prev, `单调 ${v}`); prev = m.regular.top;
  }
}
// 浓郁端仍透色（不退化纯白）、清透端有 scrim 保可读
assert.ok(Glass.mapping(100, false).regular.bot < 0.85, '浓郁端须保留透色');
assert.ok(Glass.mapping(0, false).scrim > 0 && Glass.mapping(0, true).scrim > 0, '清透端须有 scrim');
// 无障碍覆盖：reduced 实色、contrast 近实色+强描边，均盖过滑杆
const red = Glass.tokens(0, { reducedTransparency: true });
assert.ok(!red['--glass-regular'].includes('rgba(255,255,255,0.'), 'reduced 须实色');
assert.equal(red['--glass-blur'], '0px');
const hc = Glass.tokens(0, { contrastMore: true });
assert.ok(hc['--glass-regular'].includes('.96'), 'contrast 须近实色');
assert.ok(Glass.tokens(0, { dark: true, reducedTransparency: true })['--glass-thick'] === '#1b2947');
// 首屏 boot + 持久化 + 跨标签同步接线
assert.ok(html.indexOf('glass.js') < html.indexOf('tokens.css'), 'glass.js 须在样式表前首屏应用');
const swVersion = Number(sw.match(/const VERSION = 'xisland-pwa-v(\d+)'/)?.[1] || 0);
assert.ok(sw.includes("'./glass.js'") && sw.includes("'./shell-bridge.mjs'") && swVersion >= 13, 'SW 须含 glass.js 并升版至 v13+');
assert.ok(app.includes("addEventListener('storage'") && app.includes('Glass.save'), '须持久化+跨标签同步');
assert.ok(html.includes('step="any"') && html.includes('aria-valuetext'), '滑杆连续+aria 读数');
assert.ok(styles.includes('.glass-slider') && styles.includes('var(--env-opacity'), '滑杆/环境层样式须在');
// 对比度三点实测：label-3 over regular 玻璃（底 alpha 最差）over 环境色最差点
function mix(fg, a, bg) { return fg.map((c, i) => c * a + bg[i] * (1 - a)); }
function cratio(a, b) { const x = lum(a), y = lum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); }
const envL = [[64,156,255,.55],[150,120,255,.48],[64,220,205,.42],[255,183,140,.45]]
  .map(([r,g,b,a]) => mix([r,g,b], a, [233,238,246]));
const envD = [[10,84,200,.55],[104,64,220,.5],[0,170,190,.4],[220,110,90,.3]]
  .map(([r,g,b,a]) => mix([r,g,b], a, [10,18,36]));
const darkRgb = { 0: [160,190,255], 50: [160,190,255], 100: [58,84,140] };
for (const v of [0, 50, 100]) {
  const ml = Glass.mapping(v, false);
  const aEff = ml.scrim + ml.regular.bot * (1 - ml.scrim);
  const worstL = Math.min(...envL.map((e) => {
    const bg = mix([255,255,255], aEff, e);
    return cratio(mix([27,27,27], ml.label3, bg), bg);
  }));
  const md = Glass.mapping(v, true);
  const worstD = Math.min(...envD.map((e) => {
    const bg = mix(darkRgb[v], md.regular.bot, mix([6,12,26], md.scrim, e));
    return cratio(mix([245,243,238], md.label3, bg), bg);
  }));
  assert.ok(worstL >= 4.5, `浅色 ${v} 对比度 ${worstL.toFixed(2)} < 4.5`);
  assert.ok(worstD >= 4.5, `深色 ${v} 对比度 ${worstD.toFixed(2)} < 4.5`);
  console.log(`glass 对比度 ${v}: 浅 ${worstL.toFixed(2)}:1 深 ${worstD.toFixed(2)}:1`);
}
console.log('test-ui-tokens v3.6 无极调节断言通过');

// v3.7 豆包 v3.5 回退修复回归
const glassSrc = readFileSync(new URL('./glass.js', import.meta.url), 'utf8');
const v37 = styles.slice(styles.indexOf('v3.7 豆包'));
assert.ok(v37.length > 1000, '缺 v3.7 修复层');
// 2 几何 padding/border 口径（视觉高 = padding×2 + line-height + border×2）
for (const rule of [
  '.btn { min-height: var(--btn-h-lg); padding: 14px 20px',          // 14+20+14+2=50
  '.btn-small, .stage-toolbar .btn {\n  min-height: var(--btn-h-md); padding: 6px 12px', // 6+20+6+2=34
  'min-height: var(--btn-h-sm); padding: 4px 10px',                   // 4+18+4+2=28
  '.btn-sm::after { content: ""; position: absolute; inset: -9px 0; }', // 内边距盒 26 + 18 = 44
  '.search-field input, .field input { min-height: var(--hit-min); padding: 11px 14px', // 11+20+11+2=44
  '.segmented { padding: 1px;',                                       // 轨 1+1+44+1+1=48
  'min-height: var(--hit-min); padding: 11px 16px',                   // 段 11+20+11+2=44
  '.switch { width: 51px; height: 31px; }',
  '.switch-knob { width: 27px; height: 27px; top: 1px; left: 1px; }',
  'transform: translateX(20px)',
  '.island-pill { min-height: var(--btn-h-md); padding: 6px 12px',    // 胶囊 34
  '.tabbar { width: min(calc(100% - 32px), 420px); padding: 3px; }',  // 底栏 3+54+3+2=62
  '.tabbar a {\n  flex: 1;',
  '.approval-actions { max-width: 520px; }',
]) assert.ok(v37.includes(rule), '缺 v3.7 几何规则: ' + rule);
// btn-sm 实际使用（设置页恢复默认），且 --btn-h-sm 有消费点
assert.ok(html.includes('btn btn-ghost btn-sm" id="btnGlassReset"'), '恢复默认须用 btn-sm');
assert.ok(styles.includes('var(--btn-h-sm)'), '--btn-h-sm 须有消费点');
// 3 risk 级联顺序：clear 规则之后 risk 只加边框，分级底色在其后
const iStatus = v37.indexOf('.status-ico { background: var(--clear-glass)');
const iRisk = v37.indexOf('.risk { background: transparent;');
const iLow = v37.indexOf('.risk-low {'), iMed = v37.indexOf('.risk-medium {'), iHigh = v37.indexOf('.risk-high {');
assert.ok(iStatus >= 0 && iRisk > iStatus && iLow > iRisk && iMed > iLow && iHigh > iMed,
  'risk 级联顺序须 status-ico < risk < low/medium/high');
assert.ok(!styles.includes('.status-ico, .risk { background: var(--clear-glass)'),
  'v3.5 冲掉分级底色的合并规则须删除');
// 5 topbar thick + float blur/sat + edge
assert.ok(/\.topbar \{\n  background: var\(--glass-thick\);/.test(v37), 'topbar 须 thick');
assert.ok(v37.includes('blur(var(--glass-blur-float)) saturate(var(--glass-sat-float))'), 'topbar 须 float blur/sat');
// 6 死 token 无残留（名字拼接避免断言文本本身成为引用）
const dead = ['glass-bg','glass-float-bg','hud-bg','shadow-inner','shadow-card',
              'shadow-float','on-ink','ink-surface','glass-border'].map((n) => '--' + n);
for (const src of [tokens, styles, glassSrc, app, html]) {
  for (const d of dead) assert.ok(!src.includes(d), '死 token 残留 ' + d);
  assert.ok(!/--glass-spec(?![a-z-])/.test(src), '死 token 残留 --glass-spec');
}
// 7 thumb tone：app.js hash 分配 + styles 6 tone
assert.ok(app.includes('function thumbToneClass') && app.includes('thumb-tone-'), 'app.js 须分配 thumb tone');
for (let i = 0; i < 6; i += 1) assert.ok(v37.includes('.thumb-tone-' + i + ' {'), '缺 thumb-tone-' + i);
// 8 键盘分层
assert.ok(v37.includes('.vk-key {\n  background: var(--glass-thick)'), '字母键须 thick 更亮');
assert.ok(v37.includes('rgba(105,125,165,.58)'), '修饰键须蓝灰 fill');
// 10 scrim 不挡点击
assert.ok(/body::after \{[^}]*pointer-events: none;/.test(v37), '底栏 scrim 须不挡点击');
// 11 hud token：tokens 兜底 + glass.js 映射 + chip/zoom 引用 + 无字面量覆盖
assert.ok(tokens.includes('--glass-hud:'), 'tokens 须有 --glass-hud 兜底');
assert.ok(glassSrc.includes("'--glass-hud': g.hud"), 'glass.js 须映射 --glass-hud');
assert.ok(v37.includes('.chip, .zoom-controls {\n  background: var(--glass-hud)'), 'chip/zoom 须引用 hud token');
assert.ok(!styles.includes('rgba(10,18,36,.58)'), '深色 chip 字面量须删除');
assert.ok(Glass.tokens(50, { reducedTransparency: true })['--glass-hud'] === '#ffffff');
assert.ok(Glass.tokens(50, { dark: true, reducedTransparency: true })['--glass-hud'] === '#1b2947');
assert.ok(Glass.tokens(50, { contrastMore: true })['--glass-hud'].includes('.97'));
// 1+4 对比度三点。口径：按钮渐变顶/底色 at 滑杆 0/50/100，composite over
// 最差环境底 = {4 个 aurora env 色 over env-base、审批卡 thin 底 over env、
// 浅色另加纯白}；批准、拒绝均为白字，均须 ≥4.5。
const cardL = envL.map((e) => mix([255,255,255], 0.34, e));
const cardD = envD.map((e) => mix([160,190,255], 0.08, mix([6,12,26], 0.10, e)));
for (const v of [0, 50, 100]) {
  const g = Glass.mapping(v, false).tintGreen;
  const approve = Math.min(...[...envL, ...cardL, [255,255,255], ...envD].flatMap((bg) => [
    cratio([255,255,255], mix([18,110,48], g.top, bg)),
    cratio([255,255,255], mix([10,84,36], g.bot, bg))]));
  assert.ok(approve >= 4.5, `批准 ${v} 对比度 ${approve.toFixed(2)} < 4.5`);
  const rl = Glass.mapping(v, false).tintRed, rd = Glass.mapping(v, true).tintRed;
  const denyL = Math.min(...[...envL, ...cardL, [255,255,255]].flatMap((bg) => [
    cratio([255,255,255], mix([186,32,44], rl.top, bg)),
    cratio([255,255,255], mix([150,18,32], rl.bot, bg))]));
  const denyD = Math.min(...[...envD, ...cardD].flatMap((bg) => [
    cratio([255,255,255], mix([186,32,44], rd.top, bg)),
    cratio([255,255,255], mix([150,18,32], rd.bot, bg))]));
  assert.ok(denyL >= 4.5, `拒绝浅 ${v} 对比度 ${denyL.toFixed(2)} < 4.5`);
  assert.ok(denyD >= 4.5, `拒绝深 ${v} 对比度 ${denyD.toFixed(2)} < 4.5`);
  console.log(`v3.7 对比度 ${v}: 批准 ${approve.toFixed(2)}:1 拒绝浅 ${denyL.toFixed(2)}:1 拒绝深 ${denyD.toFixed(2)}:1`);
}
// 锚点与 tokens 兜底同步（50 档）
assert.deepEqual(Glass.mapping(50, false).tintGreen, { top: 0.96, bot: 0.94 });
assert.deepEqual(Glass.mapping(0, false).tintRed, { top: 0.90, bot: 0.88 });
assert.deepEqual(Glass.mapping(100, false).tintRed, { top: 0.99, bot: 0.98 });
assert.ok(tokens.includes('rgba(18,110,48,.96)') && tokens.includes('rgba(186,32,44,.96)'));
assert.ok(tokens.includes('--badge-bg: #b2182d'));
assert.ok(cratio([255,255,255], [178,24,45]) >= 4.5, '深浅主题的数字徽章均须可读');
// risk 徽章文字对比（同口径 card composite）
for (const [txt, tint, a] of [[[10,84,32],[48,199,89],.22],[[130,42,0],[255,159,10],.24],[[140,0,10],[255,105,97],.22]]) {
  const r = Math.min(...cardL.map((bg) => cratio(txt, mix(tint, a, bg))));
  assert.ok(r >= 4.5, `risk 浅对比度 ${r.toFixed(2)} < 4.5`);
}
for (const [txt, tint, a] of [[[143,245,168],[12,76,36],.92],[[255,220,160],[110,52,0],.92],[[255,201,192],[132,18,28],.92]]) {
  const r = Math.min(...cardD.map((bg) => cratio(txt, mix(tint, a, bg))));
  assert.ok(r >= 4.5, `risk 深对比度 ${r.toFixed(2)} < 4.5`);
}
// hud 最差底：浅色墨字 over 纯黑画面、深色白字 over 纯白画面，滑杆三点 bot 档
for (const v of [0, 50, 100]) {
  const hl = Glass.mapping(v, false).hud, hd = Glass.mapping(v, true).hud;
  assert.ok(cratio([27,27,27], mix([255,255,255], hl.bot, [0,0,0])) >= 4.5, `hud 浅 ${v} 对比不足`);
  assert.ok(cratio([245,243,238], mix([14,24,46], hd.bot, [255,255,255])) >= 4.5, `hud 深 ${v} 对比不足`);
}
// v3.6 豆包问题合并：tint-blue 白字三点、深色预览底、meta、fine-print
for (const v of [0, 50, 100]) {
  const b = Glass.mapping(v, false).tintBlue;
  const blue = Math.min(...[...envL, ...cardL, [255,255,255], ...envD].flatMap((bg) => [
    cratio([255,255,255], mix([0,82,190], b.top, bg)),
    cratio([255,255,255], mix([0,64,160], b.bot, bg))]));
  assert.ok(blue >= 4.5, `tint-blue ${v} 对比度 ${blue.toFixed(2)} < 4.5`);
  console.log(`v3.7 tint-blue ${v}: ${blue.toFixed(2)}:1`);
}
assert.ok(tokens.includes('rgba(0,82,190,.96)'), 'tokens tint-blue 兜底须同步');
assert.match(styles, /\.glass-preview\s*\{[^}]*var\(--env-base\)/, '预览底须跟随选定主题');
for (const theme of ['sky', 'kraft', 'mint', 'slate']) {
  assert.equal(Glass.palette(theme), theme);
  assert.ok(html.includes('data-palette-choice="' + theme + '"'));
}
assert.equal(Glass.palette('unknown'), 'sky');
assert.ok(html.includes('name="mobile-web-app-capable"'), '须补 mobile-web-app-capable');
assert.ok(html.includes('连续调节，不分档；双击恢复默认。') && app.includes('连续调节，不分档；双击恢复默认。'), 'fine-print 须缩短防孤字（HTML+app.js 同步）');
assert.ok(v37.includes('text-wrap: balance'), 'fine-print 须 balance 断行');
// 豆包 v3.7 复跑修复断言
assert.ok(v37.includes('background: rgba(12,76,36,.92)'), '深色风险徽章须固定深底');
assert.ok(/\.chip-window \{[^}]*text-overflow: ellipsis;/.test(v37), 'chipWindow 须省略号');
assert.ok(v37.includes('rgba(40,52,78,.60)'), '深色修饰键须暗于字母键');
assert.match(styles, /\.btn-danger-ghost, \.btn-deny \{ background: var\(--tint-red\); color: #fff; \}/, '拒绝和断开均须白字实色');
assert.doesNotMatch(styles, /--(?:btn-h-\w+|r-stage|label-[23]|card-gap|hit-min)\s*:/,
  '页面样式不得覆盖统一的尺寸和主题变量');
assert.ok(html.includes('<dialog class="scan-overlay"') && html.includes('id="btnScanStop"'),
  '扫码必须有独立可取消的弹窗');
assert.equal(JSON.parse(readFileSync(new URL('./manifest.webmanifest', import.meta.url))).orientation, 'any');
assert.ok(styles.includes('var(--card-gap)') && styles.includes('var(--r-stage)'));
for (const d of ['--r-card:','--slider-thumb:','--slider-track:','--dur-fade:']) assert.ok(!tokens.includes(d) && !styles.includes(d), '冗余 token 残留 ' + d);
for (const alias of ['--text:','--muted:','--faint:','--accent:','--stroke:','--glass-strong:','--yellow:'])
  assert.ok(!styles.includes(alias), 'v2 别名死 token 残留 ' + alias);
console.log('test-ui-tokens v3.7 回退修复断言通过');
