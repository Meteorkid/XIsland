'use strict';
/* XIsland PWA 离线壳：只缓存应用外壳。
   不缓存带令牌的 URL、不拦截 WebSocket（SW 本来也拦不了）、
   不缓存任何配对/审批数据。升级时改 VERSION 即可清旧壳。 */
const VERSION = 'xisland-pwa-v8';
const SHELL = [
  './',
  './index.html',
  './glass.js',
  './tokens.css',
  './styles.css',
  './app.js',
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

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== VERSION).map((k) => caches.delete(k))))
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
    event.respondWith(
      fetch(req)
        .then((res) => {
          const copy = res.clone();
          caches.open(VERSION).then((cache) => cache.put('./index.html', copy));
          return res;
        })
        .catch(() => caches.match('./index.html'))
    );
    return;
  }
  // stale-while-revalidate：先给缓存壳（离线/秒开），后台拉新版
  // 更新缓存，下次打开即新 UI——不再被旧壳长期挡住。
  const isShell = SHELL.some((p) => url.pathname.endsWith(p.replace('./', '/')));
  event.respondWith(
    caches.match(req).then((hit) => {
      const refresh = fetch(req).then((res) => {
        if (res.ok && isShell) {
          const copy = res.clone();
          caches.open(VERSION).then((cache) => cache.put(req, copy));
        }
        return res;
      }).catch(() => hit);
      return hit || refresh;
    })
  );
});
