'use strict';
/* XIsland PWA 离线壳：只缓存应用外壳。
   不缓存带令牌的 URL、不拦截 WebSocket（SW 本来也拦不了）、
   不缓存任何配对/审批数据。升级时改 VERSION 即可清旧壳。 */
const VERSION = 'xisland-pwa-v14';
const indexURL = new URL('./index.html', self.registration.scope).href;
const SHELL = [
  './',
  './index.html',
  './glass.js',
  './tokens.css',
  './styles.css',
  './app.js',
  './shell-bridge.mjs',
  './viewer.mjs',
  './bridge-v2.mjs',
  './path-probe.mjs',
  './ui-logic.mjs',
  './features-v22.mjs',
  './features-ui.mjs',
  './manifest.webmanifest',
  './icons/icon.svg',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './icons/maskable-512.png',
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(VERSION)
      .then((cache) => cache.addAll(SHELL))
      .then(() => self.skipWaiting())
  );
});

// 同源下可能还有别的应用。只更新本应用的旧壳，不接管其他请求。
const assets = new Set(SHELL.map(file => new URL(file, self.registration.scope).href));
self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => /^xisland-pwa-v(?:[1-9]|10)$/.test(k)).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  // 带配对参数的导航不进缓存，避免令牌落盘（token/code/guestToken/pairingId 全算）
  if (/[?#&](token|code|guestToken|pairingId)=/.test(url.search + url.hash)) return;

  if (req.mode === 'navigate') {
    if (![self.registration.scope, indexURL].includes(url.origin + url.pathname)) return;
    event.respondWith(
      fetch(req)
        .catch(async () => (await caches.open(VERSION)).match('./index.html'))
    );
    return;
  }
  // 只响应无参数的清单资源。版本内用同一批文件，避免离线时脚本与样式版本混用。
  if (!assets.has(url.href)) return;
  event.respondWith(caches.open(VERSION).then(async cache => (await cache.match(req)) || fetch(req)));
});
