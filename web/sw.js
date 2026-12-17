'use strict';

// 可乐音乐 Web 端 Service Worker（PWA 可安装 + 应用外壳离线）
//
// 设计约束：
// 1. 只接管同源静态资源；跨域接口（api-enhanced / 图片 CDN）一律直连，
//    否则登录、歌单与封面加载会被缓存策略污染。
// 2. 带 Range 头的请求与音频/压缩包后缀一律不拦截，避免破坏流式播放与断点续传。
// 3. 导航请求走「网络优先 + 离线回落外壳」，静态资源走 stale-while-revalidate。

const CACHE_PREFIX = 'kele-shell-';
const CACHE_NAME = CACHE_PREFIX + 'v6';

// 相对 self.registration.scope 解析，兼容 --base-href 子路径部署
const PRECACHE = [
  './',
  'index.html',
  'flutter_bootstrap.js',
  'flutter.js',
  'main.dart.js',
  'manifest.json',
  'favicon.ico',
  'favicon-32.png',
  'apple-touch-icon.png',
  'icons/Icon-192.png',
  'icons/Icon-maskable-192.png',
  'icons/Icon-512.png',
  'icons/Icon-maskable-512.png',
  'canvaskit/canvaskit.js',
  'canvaskit/canvaskit.wasm',
];

const BYPASS_EXT = [
  '.mp3', '.m4a', '.flac', '.wav', '.aac', '.ogg', '.opus', '.zip',
];

function abs(path) {
  return new URL(path, self.registration.scope).toString();
}

function shellKey() {
  return new Request(abs('index.html'));
}

function shouldBypass(url) {
  const path = url.pathname.toLowerCase();
  return BYPASS_EXT.some((ext) => path.endsWith(ext));
}

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE_NAME);
    // 单个资源失败不阻断安装（离线能力是增强，不是启动前提）
    await Promise.all(PRECACHE.map(async (path) => {
      try {
        await cache.add(new Request(abs(path), { cache: 'reload' }));
      } catch (err) {
        console.warn('[sw] 预缓存跳过：' + path, err);
      }
    }));
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(
      keys
        .filter((key) => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME)
        .map((key) => caches.delete(key)),
    );
    await self.clients.claim();
  })());
});

// 导航（刷新 / 直接从地址栏进入）：网络优先，离线时回落缓存的外壳
async function handleNavigate(request) {
  const cache = await caches.open(CACHE_NAME);
  try {
    const fresh = await fetch(request);
    if (fresh && fresh.ok) {
      await cache.put(shellKey(), fresh.clone());
    }
    return fresh;
  } catch (err) {
    const cached = await cache.match(shellKey());
    if (cached) return cached;
    return Response.error();
  }
}

// 静态资源：先给缓存，后台顺带更新
async function handleAsset(request) {
  const cache = await caches.open(CACHE_NAME);
  const cached = await cache.match(request);
  const network = fetch(request)
    .then(async (response) => {
      if (response && response.ok && response.type === 'basic') {
        await cache.put(request, response.clone());
      }
      return response;
    })
    .catch(() => cached);
  return cached || network;
}

self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (request.method !== 'GET') return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return; // 接口 / CDN 直连
  if (shouldBypass(url)) return;
  if (request.headers.has('range')) return;       // 音频分段请求直连
  if (request.destination === 'audio') return;

  if (request.mode === 'navigate') {
    event.respondWith(handleNavigate(request));
    return;
  }
  event.respondWith(handleAsset(request));
});






