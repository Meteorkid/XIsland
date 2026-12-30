/* XIsland Liquid Glass 无极调节 — 单一映射模块（v3.6）
   学 Apple 现行做法：Settings > Appearance > Liquid Glass 滑杆，
   左清透（clear）右浓郁（tinted），连续无分档；Reduce Transparency /
   Increase Contrast 优先于滑杆（Apple 官方说明须关掉两者才能改外观）。
   数值口径：Apple 未公布材质 alpha/blur 逐项数值；下表锚点是本项目
   clean-room 实测取值，50 = v3.5 观感，0/100 为清透/浓郁两端，
   中间连续分段线性插值。未复制任何第三方代码/素材/品牌。
   本文件以经典脚本在 <head> 首屏绘制前加载（防闪烁），app.js 复用
   window.XIslandGlass；Node 测试经 module.exports 读取同一份映射。 */
(function (global) {
  'use strict';
  var KEY = 'xisland-glass-tint-v1';
  var DEFAULT = 50;
  var PALETTE_KEY = 'xisland-palette-v1';
  var PALETTE_BG = {
    sky:   { light: '#edf4fa', dark: '#0d1926' },
    kraft: { light: '#f5f0e6', dark: '#1e1914' },
    mint:  { light: '#edf6f2', dark: '#0b1b19' },
    slate: { light: '#eff1f3', dark: '#15191e' },
  };
  var themeListeners = [];
  function palette(value) {
    return ['sky', 'kraft', 'mint', 'slate'].includes(value) ? value : 'sky';
  }
  function isDarkMode() {
    return Boolean(global.matchMedia && global.matchMedia('(prefers-color-scheme: dark)').matches);
  }
  function chromeInfo() {
    var p = palette(global.document && global.document.documentElement.dataset.palette);
    var dark = isDarkMode();
    return { palette: p, dark: dark, bg: PALETTE_BG[p][dark ? 'dark' : 'light'] };
  }
  function notifyChrome() {
    var info = chromeInfo();
    if (global.document) {
      var meta = global.document.querySelector('meta[name="theme-color"]');
      if (meta) meta.setAttribute('content', info.bg);
    }
    for (var i = 0; i < themeListeners.length; i++) {
      try { themeListeners[i](info); } catch (e) { /* 忽略回调错误 */ }
    }
    return info;
  }
  function onThemeChange(fn) {
    if (typeof fn === 'function') themeListeners.push(fn);
  }
  function applyPalette(value, persist) {
    var next = palette(value);
    if (global.document) global.document.documentElement.dataset.palette = next;
    if (persist) {
      try { global.localStorage.setItem(PALETTE_KEY, next); } catch (e) { /* 私密模式仍生效 */ }
    }
    notifyChrome();
    return next;
  }

  function clamp(v) {
    if (v == null || v === '' || (typeof v !== 'number' && typeof v !== 'string')) return DEFAULT;
    var n = Number(v);
    if (!Number.isFinite(n)) return DEFAULT;
    return Math.min(100, Math.max(0, n));
  }
  /* 锚点 [清透 0, 默认 50, 浓郁 100] 分段线性插值，连续无吸附 */
  function interp(v, a) {
    var t = clamp(v) / 100;
    return t <= 0.5 ? a[0] + (a[1] - a[0]) * (t * 2)
                    : a[1] + (a[2] - a[1]) * ((t - 0.5) * 2);
  }
  function interpRgb(v, a) {
    return [0, 1, 2].map(function (i) {
      return Math.round(interp(v, [a[0][i], a[1][i], a[2][i]]));
    }).join(',');
  }
  function f(n, d) { return Number(n.toFixed(d == null ? 3 : d)); }
  function rgba(rgb, a) { return 'rgba(' + rgb + ',' + f(a) + ')'; }
  function grad(rgbTop, aTop, rgbBot, aBot, scrimRgb, scrimA) {
    var base = 'linear-gradient(160deg,' + rgba(rgbTop, aTop) + ',' + rgba(rgbBot, aBot) + ')';
    if (scrimA > 0.001) {
      return 'linear-gradient(' + rgba(scrimRgb, scrimA) + ',' + rgba(scrimRgb, scrimA) + '),' + base;
    }
    return base;
  }

  /* 锚点表：每项 [0 清透, 50 默认(=v3.5), 100 浓郁]
     层级不变量：任意值下 thick > regular > thin/clear（填充 alpha 与
     blur 同序），悬浮层始终比内容卡更厚。 */
  var LIGHT = {
    thin:    { top: [0.16, 0.52, 0.82], bot: [0.08, 0.34, 0.68] },
    regular: { top: [0.22, 0.62, 0.90], bot: [0.11, 0.42, 0.76] },
    thick:   { top: [0.34, 0.78, 0.95], bot: [0.19, 0.58, 0.86] },
    clear:   { top: [0.18, 0.55, 0.84], bot: [0.08, 0.32, 0.68] },
    rgbTop: '255,255,255', rgbBot: '255,255,255',
    scrimRgb: '255,255,255', scrim: [0.10, 0, 0],
    edge: [0.55, 0.85, 0.96], edgeSoft: [0.32, 0.55, 0.78],
    specTop: [0.65, 0.95, 1], specBand: [0.5, 0.85, 0.95],
    specSide: [0.28, 0.45, 0.6], specSide2: [0.15, 0.25, 0.4], specBot: [0.28, 0.45, 0.6],
    shadowRgb: '38,64,120',
    shadow: [[0.08, 0.16, 0.24], [0.05, 0.10, 0.16]],
    shadowFloat: [[0.12, 0.22, 0.30], [0.08, 0.14, 0.20]],
    label2: [0.84, 0.72, 0.72], label3: [0.78, 0.66, 0.66],
    labelRgb: '27,27,27', envOpacity: [1, 1, 0.68],
    hud: { top: [0.66, 0.80, 0.92], bot: [0.52, 0.62, 0.78], rgb: '255,255,255' },
  };
  var DARK = {
    thin:    { top: [0.07, 0.16, 0.34], bot: [0.03, 0.08, 0.22] },
    regular: { top: [0.10, 0.22, 0.48], bot: [0.05, 0.12, 0.34] },
    thick:   { top: [0.16, 0.30, 0.58], bot: [0.09, 0.18, 0.42] },
    clear:   { top: [0.09, 0.20, 0.38], bot: [0.04, 0.10, 0.24] },
    rgbTop: '190,215,255', rgbBot: '160,190,255',
    clearRgb: '255,255,255',
    scrimRgb: '6,12,26', scrim: [0.24, 0.10, 0.16], /* 深色常驻暗 scrim 保对比度 */
    rgbTopA: [[190,215,255],[190,215,255],[86,116,178]], /* 浓郁端 tint 转深海军蓝 */
    rgbBotA: [[160,190,255],[160,190,255],[58,84,140]],
    clearRgbA: [[255,255,255],[255,255,255],[140,170,225]],
    edge: [0.22, 0.38, 0.55], edgeSoft: [0.12, 0.22, 0.36],
    specTop: [0.3, 0.45, 0.6], specBand: [0.18, 0.28, 0.4],
    specSide: [0.12, 0.20, 0.3], specSide2: [0.06, 0.10, 0.18], specBot: [0.1, 0.16, 0.26],
    shadowRgb: '0,0,0',
    shadow: [[0.28, 0.45, 0.58], [0.2, 0.35, 0.46]],
    shadowFloat: [[0.38, 0.55, 0.68], [0.26, 0.40, 0.52]],
    label2: [0.96, 0.90, 0.90], label3: [0.92, 0.84, 0.84],
    labelRgb: '245,243,238', envOpacity: [1, 1, 0.8],
    hud: { top: [0.74, 0.82, 0.90], bot: [0.64, 0.72, 0.82], rgb: '14,24,46' },
  };
  var COMMON = {
    blurThin: [14, 22, 30], blur: [16, 26, 34], blurFloat: [18, 30, 38],
    sat: [150, 180, 205], satFloat: [155, 190, 210],
    /* v3.7: tintBlue 加深色相+提高 alpha，白字滑杆三点/最差底均 ≥4.5（豆包 v3.6 低-1） */
    tintBlue:   { top: [0.90, 0.96, 0.99], bot: [0.88, 0.94, 0.98], rgbTop: '0,82,190', rgbBot: '0,64,160' },
    /* v3.7: tintGreen 加深色相+提高 alpha，白字滑杆三点/浅深/最差底均 ≥4.5 */
    tintGreen:  { top: [0.90, 0.96, 0.99], bot: [0.88, 0.94, 0.98], rgbTop: '18,110,48', rgbBot: '10,84,36' },
    /* 拒绝与批准等权重，深浅两种主题均使用白字。 */
    tintRedL:   { top: [0.90, 0.96, 0.99], bot: [0.88, 0.94, 0.98], rgbTop: '186,32,44', rgbBot: '150,18,32' },
    tintRedD:   { top: [0.90, 0.96, 0.99], bot: [0.88, 0.94, 0.98], rgbTop: '186,32,44', rgbBot: '150,18,32' },
  };

  /* 数值映射（测试与报告共用）：返回各档 alpha/blur/sat 等原始数值 */
  function mapping(value, dark) {
    var v = clamp(value), P = dark ? DARK : LIGHT;
    function tier(t) { return { top: f(interp(v, t.top)), bot: f(interp(v, t.bot)) }; }
    return {
      value: v, dark: !!dark,
      thin: tier(P.thin), regular: tier(P.regular),
      thick: tier(P.thick), clear: tier(P.clear),
      scrim: f(interp(v, P.scrim)),
      edge: f(interp(v, P.edge)), edgeSoft: f(interp(v, P.edgeSoft)),
      blurThin: f(interp(v, COMMON.blurThin), 1),
      blur: f(interp(v, COMMON.blur), 1),
      blurFloat: f(interp(v, COMMON.blurFloat), 1),
      sat: f(interp(v, COMMON.sat), 1), satFloat: f(interp(v, COMMON.satFloat), 1),
      envOpacity: f(interp(v, P.envOpacity)),
      label2: f(interp(v, P.label2)), label3: f(interp(v, P.label3)),
      tintBlueTop: f(interp(v, COMMON.tintBlue.top)),
      tintBlue: tier(COMMON.tintBlue),
      tintGreen: tier(COMMON.tintGreen),
      tintRed: tier(dark ? COMMON.tintRedD : COMMON.tintRedL),
      tintRedTop: f(interp(v, (dark ? COMMON.tintRedD : COMMON.tintRedL).top)),
      hud: tier(P.hud),
    };
  }

  function specular(P, v) {
    return 'inset 0 1px 0 ' + rgba('255,255,255', interp(v, P.specTop)) +
      ',inset 0 12px 18px -12px ' + rgba('255,255,255', interp(v, P.specBand)) +
      ',inset 1px 0 0 ' + rgba('255,255,255', interp(v, P.specSide)) +
      ',inset -1px 0 0 ' + rgba('255,255,255', interp(v, P.specSide2)) +
      ',inset 0 -1px 0 ' + rgba('255,255,255', interp(v, P.specBot));
  }
  function shadow(P, v, float) {
    var s = float ? P.shadowFloat : P.shadow;
    var a = interp(v, s[0]), b = interp(v, s[1]);
    return float
      ? '0 22px 52px ' + rgba(P.shadowRgb, a) + ',0 6px 18px ' + rgba(P.shadowRgb, b)
      : '0 18px 44px ' + rgba(P.shadowRgb, a) + ',0 4px 14px ' + rgba(P.shadowRgb, b);
  }

  /* CSS 变量表。opts: {dark, reducedTransparency, contrastMore}
     无障碍优先：reduced → 实色；contrast → 近实色+强描边；两者都盖过滑杆。 */
  function tokens(value, opts) {
    opts = opts || {};
    var v = clamp(value), dark = !!opts.dark, P = dark ? DARK : LIGHT;
    if (opts.reducedTransparency) {
      var solid = dark
        ? { thin: '#131e35', regular: '#16203a', thick: '#1b2947', clear: '#182540', hud: '#1b2947',
            edge: 'rgba(255,255,255,.28)', soft: 'rgba(255,255,255,.18)' }
        : { thin: '#eef3fa', regular: '#f4f7fb', thick: '#ffffff', clear: '#f8fafc', hud: '#ffffff',
            edge: 'rgba(27,27,27,.18)', soft: 'rgba(27,27,27,.12)' };
      return base(solid, dark, P, v, 0, 100, dark ? 0.3 : 0.35);
    }
    if (opts.contrastMore) {
      var hc = dark
        ? { thin: 'rgba(24,32,52,.96)', regular: 'rgba(26,35,56,.97)',
            thick: 'rgba(30,40,62,.98)', clear: 'rgba(26,35,56,.97)', hud: 'rgba(18,28,52,.97)',
            edge: 'rgba(255,255,255,.48)', soft: 'rgba(255,255,255,.36)' }
        : { thin: 'rgba(255,255,255,.94)', regular: 'rgba(255,255,255,.96)',
            thick: 'rgba(255,255,255,.98)', clear: 'rgba(255,255,255,.96)', hud: 'rgba(255,255,255,.97)',
            edge: 'rgba(27,27,27,.34)', soft: 'rgba(27,27,27,.24)' };
      var t = base(hc, dark, P, v, 12, 140, 0.45);
      t['--label-2'] = rgba(P.labelRgb, dark ? 0.94 : 0.88);
      t['--label-3'] = rgba(P.labelRgb, dark ? 0.86 : 0.80);
      return t;
    }
    var m = mapping(v, dark);
    var rgbTop = P.rgbTopA ? interpRgb(v, P.rgbTopA) : P.rgbTop;
    var rgbBot = P.rgbBotA ? interpRgb(v, P.rgbBotA) : P.rgbBot;
    var clearRgb = P.clearRgbA ? interpRgb(v, P.clearRgbA) : (P.clearRgb || P.rgbTop);
    var g = {
      thin: grad(rgbTop, m.thin.top, rgbBot, m.thin.bot, P.scrimRgb, m.scrim),
      regular: grad(rgbTop, m.regular.top, rgbBot, m.regular.bot, P.scrimRgb, m.scrim),
      thick: grad(rgbTop, m.thick.top, rgbBot, m.thick.bot, P.scrimRgb, m.scrim),
      clear: grad(clearRgb, m.clear.top, clearRgb, m.clear.bot, P.scrimRgb, m.scrim),
      hud: grad(P.hud.rgb, m.hud.top, P.hud.rgb, m.hud.bot, null, 0),
      edge: rgba('255,255,255', m.edge), soft: rgba('255,255,255', m.edgeSoft),
    };
    var out = base(g, dark, P, v, null, null, m.envOpacity);
    out['--glass-blur'] = m.blur + 'px';
    out['--glass-blur-float'] = m.blurFloat + 'px';
    out['--glass-blur-thin'] = m.blurThin + 'px';
    out['--glass-sat'] = m.sat + '%';
    out['--glass-sat-float'] = m.satFloat + '%';
    out['--label-2'] = rgba(P.labelRgb, m.label2);
    out['--label-3'] = rgba(P.labelRgb, m.label3);
    return out;
  }
  function base(g, dark, P, v, blur, sat, envOpacity) {
    var red = dark ? COMMON.tintRedD : COMMON.tintRedL;
    var spec = specular(P, v);
    var out = {
      '--glass-thin': g.thin, '--glass-regular': g.regular,
      '--glass-thick': g.thick, '--clear-glass': g.clear, '--glass-hud': g.hud,
      '--glass-edge': g.edge, '--glass-edge-soft': g.soft,
      '--glass-specular': spec,
      '--shadow-glass': shadow(P, v, false),
      '--shadow-glass-float': shadow(P, v, true),
      '--tint-blue': grad(COMMON.tintBlue.rgbTop, interp(v, COMMON.tintBlue.top),
                          COMMON.tintBlue.rgbBot, interp(v, COMMON.tintBlue.bot), null, 0),
      '--tint-green': grad(COMMON.tintGreen.rgbTop, interp(v, COMMON.tintGreen.top),
                           COMMON.tintGreen.rgbBot, interp(v, COMMON.tintGreen.bot), null, 0),
      '--tint-red': grad(red.rgbTop, interp(v, red.top), red.rgbBot, interp(v, red.bot), null, 0),
      '--env-opacity': String(envOpacity),
    };
    if (blur != null) {
      out['--glass-blur'] = blur + 'px';
      out['--glass-blur-float'] = blur + 'px';
      out['--glass-blur-thin'] = blur + 'px';
      out['--glass-sat'] = sat + '%';
      out['--glass-sat-float'] = sat + '%';
    }
    return out;
  }

  function read() {
    try { return clamp(global.localStorage.getItem(KEY)); }
    catch (e) { return DEFAULT; }
  }
  function save(v) {
    try { global.localStorage.setItem(KEY, String(clamp(v))); } catch (e) { /* 私密模式忽略 */ }
  }
  function mediaOpts() {
    var mq = global.matchMedia;
    if (!mq) return {};
    return {
      dark: mq('(prefers-color-scheme: dark)').matches,
      reducedTransparency: mq('(prefers-reduced-transparency: reduce)').matches,
      contrastMore: mq('(prefers-contrast: more)').matches,
    };
  }
  /* 应用到 <html> 内联变量：首屏绘制前由 boot 调用，拖动时 app 调用 */
  function apply(value, opts) {
    var v = clamp(value);
    var o = opts || mediaOpts();
    var t = tokens(v, o);
    var root = global.document && global.document.documentElement;
    if (root) {
      // 切到实色时移除前一主题写入的字色，让 tokens.css 接管系统配色。
      if (o.reducedTransparency) {
        root.style.removeProperty('--label-2');
        root.style.removeProperty('--label-3');
      }
      for (var k in t) root.style.setProperty(k, t[k]);
      root.dataset.glassTint = String(Math.round(v));
      root.dataset.glassA11y = o.reducedTransparency ? 'reduced-transparency'
        : (o.contrastMore ? 'contrast-more' : 'none');
    }
    return { value: v, opts: o, tokens: t };
  }

  var api = { KEY: KEY, PALETTE_KEY: PALETTE_KEY, palette: palette, applyPalette: applyPalette,
              chromeInfo: chromeInfo, onThemeChange: onThemeChange, DEFAULT: DEFAULT, clamp: clamp,
              mapping: mapping, tokens: tokens, read: read, save: save, apply: apply, mediaOpts: mediaOpts };
  global.XIslandGlass = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;

  /* boot：仅浏览器且文档未解析完时首屏应用；系统外观变化时跟随重算 */
  if (global.document && global.matchMedia) {
    try { applyPalette(global.localStorage.getItem(PALETTE_KEY)); } catch (e) { applyPalette(); }
    apply(read());
    ['(prefers-color-scheme: dark)', '(prefers-reduced-transparency: reduce)',
     '(prefers-contrast: more)'].forEach(function (q) {
      var m = global.matchMedia(q);
      if (m.addEventListener) m.addEventListener('change', function () { apply(read()); notifyChrome(); });
    });
  }
})(typeof window !== 'undefined' ? window : globalThis);
