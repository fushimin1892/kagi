'use strict';

// 管理画面（/admin）を覚えておき、サーバーにつながらないときも画面だけは出す。
// 毎回まずサーバーに取りに行き、取れたら覚え直す。管理用の API（/api/）は覚えない
var CACHE = 'kagi-admin-v2';
var SHELL = [
  '/admin',
  '/admin-page.js',
  '/admin-theme.js',
  '/motion.js',
  '/admin-manifest.json',
  '/admin-icons/icon-192.png',
  '/admin-icons/apple-touch-icon.png',
];
var NETWORK_WAIT_MS = 6000;

self.addEventListener('install', function (e) {
  e.waitUntil(caches.open(CACHE).then(function (c) {
    return Promise.all(SHELL.map(function (p) {
      return fetch(p, { cache: 'no-store' }).then(function (res) {
        if (res.ok) return c.put(p, res);
      }).catch(function () {});
    }));
  }).then(function () { return self.skipWaiting(); }));
});

self.addEventListener('activate', function (e) {
  // 前の版の覚えを消す
  e.waitUntil(caches.keys().then(function (keys) {
    return Promise.all(keys.filter(function (k) { return k.indexOf('kagi-admin-') === 0 && k !== CACHE; })
      .map(function (k) { return caches.delete(k); }));
  }).then(function () { return self.clients.claim(); }));
});

function offlinePage() {
  var html = '<!DOCTYPE html><html lang="ja"><meta charset="utf-8">'
    + '<meta name="viewport" content="width=device-width, initial-scale=1"><title>Kagi 管理</title>'
    + '<body style="margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;'
    + 'background:#0E1116;color:#E6E9EF;font:15px/1.6 -apple-system,BlinkMacSystemFont,sans-serif;text-align:center;padding:24px">'
    + '<div><p><strong>サーバーにつながりません</strong></p><p>通信できる状態になってから開き直してください。</p></div>';
  return new Response(html, { status: 503, headers: { 'Content-Type': 'text/html; charset=utf-8' } });
}

function fromNetwork(request) {
  return new Promise(function (resolve, reject) {
    var timer = setTimeout(function () { reject(new Error('timeout')); }, NETWORK_WAIT_MS);
    fetch(request).then(function (res) { clearTimeout(timer); resolve(res); },
      function (err) { clearTimeout(timer); reject(err); });
  });
}

self.addEventListener('fetch', function (event) {
  var request = event.request;
  var url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin) return;
  if (url.pathname.indexOf('/api/') === 0) return;
  var key = url.pathname.replace(/\/+$/, '') || '/';
  var page = request.mode === 'navigate';

  event.respondWith(fromNetwork(request).then(function (res) {
    if (res.ok) {
      var copy = res.clone();
      caches.open(CACHE).then(function (c) { return c.put(key, copy); }).catch(function () {});
    }
    return res;
  }).catch(function () {
    return caches.match(key).then(function (hit) {
      if (hit) return hit;
      return page ? offlinePage() : new Response('', { status: 503 });
    });
  }));
});
