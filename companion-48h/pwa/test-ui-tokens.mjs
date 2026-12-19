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
                 '--r-card: 24px', '--r-inner: 16px', '--hit-min: 44px',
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
assert.ok(sw.includes("'./glass.js'") && sw.includes('xisland-pwa-v7'), 'SW 须含 glass.js 并升版');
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
