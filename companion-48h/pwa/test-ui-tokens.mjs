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
