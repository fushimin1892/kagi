'use strict';

var TAG = 16;

var APP_CACHE = 'kagi-app-v1';
var NEXT_CACHE = 'kagi-app-next';
var RELEASE_KEY = '/__kagi_release__';
var SIGN_KEY = {"kty":"EC","crv":"P-256","x":"APvQf8rliu_hDkVztqTStuAlKzRT1JWpzsu0K0w5Ggg","y":"snXlOL5qKyNhHkoIfs-YF1536tiGQyp3D7SsDvSWfF0"};

function b64bytes(s) {
  var bin = atob(s);
  var out = new Uint8Array(bin.length);
  for (var i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function hexOf(buf) {
  return Array.prototype.map.call(new Uint8Array(buf), function (b) { return ('0' + b.toString(16)).slice(-2); }).join('');
}

async function fetchRelease() {
  var res;
  try {
    res = await fetch('/app/release.json', { cache: 'no-store' });
  } catch (e) {
    return { offline: true };
  }
  if (!res.ok) return { missing: true };
  var rel = await res.json();
  var key = await crypto.subtle.importKey('jwk', SIGN_KEY, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
  var ok = await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, b64bytes(rel.sig), new TextEncoder().encode(rel.payload));
  if (!ok) return { tamper: '署名が正しくありません' };
  return { body: JSON.parse(rel.payload) };
}

async function pinnedRelease() {
  var cache = await caches.open(APP_CACHE);
  var hit = await cache.match(RELEASE_KEY);
  return hit ? hit.json() : null;
}

function appPath(url) {
  var p = url.pathname;
  if (p === '/app' || p === '/app/') return 'index.html';
  return p.slice('/app/'.length);
}

var KEEP_HEADERS = [
  'content-security-policy', 'cross-origin-opener-policy', 'cross-origin-embedder-policy',
  'x-frame-options', 'x-content-type-options', 'referrer-policy', 'permissions-policy',
];

async function fetchVerified(rel, expected) {
  for (var attempt = 0; attempt < 2; attempt++) {
    var res = await fetch('/app/' + rel, { cache: 'no-store' });
    if (!res.ok) throw new Error('取得できません: ' + rel);
    var bytes = await res.arrayBuffer();
    var h = hexOf(await crypto.subtle.digest('SHA-256', bytes));
    if (h === expected) {
      // 覚えた版から出すときも、サーバーが付けた保護の設定（CSP など）をそのまま付けて返す
      var headers = { 'Content-Type': res.headers.get('Content-Type') || 'application/octet-stream' };
      KEEP_HEADERS.forEach(function (name) {
        var v = res.headers.get(name);
        if (v) headers[name] = v;
      });
      return new Response(bytes, { headers: headers });
    }
  }
  var err = new Error('署名と違うファイル: ' + rel);
  err.tamper = true;
  throw err;
}

// 予備フォント（fonts/）は全部で 20 MB ほどあるので、日本語・英数字・記号・絵文字だけ先に覚え、
// ほかの文字は表示に要ったときに取って覚える（serveApp）。
// 端末の言語が日本語以外だと漢字・かなに中国語用（sc/tc/hk）が使われるので、それも先に覚える
function pinLater(rel) {
  return rel.indexOf('fonts/') === 0
    && !/^fonts\/(notosansjp|notosanssc|notosanstc|notosanshk|notosans|notosanssymbols2?|notocoloremoji)\//.test(rel);
}

// 覚えたはずのファイルが消えていたら（途中で止まった・iOS が消した）取り直す。
// 今の版の署名どおりのものだけを入れるので、1 つずつ入れてよい
async function repairApp(current) {
  var cache = await caches.open(APP_CACHE);
  for (var rel in current.files) {
    if (pinLater(rel) || await cache.match('/app/' + rel)) continue;
    await cache.put('/app/' + rel, await fetchVerified(rel, current.files[rel]));
  }
}

async function pinApp() {
  var got = await fetchRelease();
  if (got.offline || got.missing) return { ok: true };
  if (got.tamper) return { tamper: got.tamper };
  var current = await pinnedRelease();
  if (current && got.body.version <= current.version) {
    try {
      await repairApp(current);
    } catch (e) {
      if (e.tamper) return { tamper: e.message };
    }
    return { ok: true };
  }
  // 新しい版のファイルはいったん NEXT_CACHE に 1 つずつ置く。全部で 40 MB ほどあり、
  // iPhone では途中で止められることがあるので、次に開いたときに続きから取れるようにする
  var cache = await caches.open(APP_CACHE);
  var next = await caches.open(NEXT_CACHE);
  var fresh = [];
  var stale = [];
  try {
    for (var rel in got.body.files) {
      var want = got.body.files[rel];
      if (current && current.files[rel] === want && (pinLater(rel) || await cache.match('/app/' + rel))) continue;
      if (pinLater(rel)) { stale.push(rel); continue; }
      fresh.push(rel);
      var staged = await next.match('/app/' + rel);
      if (staged && hexOf(await crypto.subtle.digest('SHA-256', await staged.arrayBuffer())) === want) continue;
      await next.put('/app/' + rel, await fetchVerified(rel, want));
    }
  } catch (e) {
    if (e.tamper) return { tamper: e.message };
    return { ok: true };
  }
  for (var j = 0; j < fresh.length; j++) {
    await cache.put('/app/' + fresh[j], await next.match('/app/' + fresh[j]));
  }
  for (var i = 0; i < stale.length; i++) await cache.delete('/app/' + stale[i]);
  if (current) {
    for (var old in current.files) {
      if (!(old in got.body.files)) await cache.delete('/app/' + old);
    }
  }
  await cache.put(RELEASE_KEY, new Response(JSON.stringify(got.body), { headers: { 'Content-Type': 'application/json' } }));
  await caches.delete(NEXT_CACHE);
  return { ok: true, updated: true };
}

async function tellTamper(reason) {
  var list = await self.clients.matchAll({ includeUncontrolled: true });
  list.forEach(function (c) { c.postMessage({ type: 'kagi-tamper', reason: reason }); });
}

// 開いている画面に「新しい版を覚えた」と知らせる（画面は「更新」の帯を出す）
async function tellUpdated() {
  var list = await self.clients.matchAll();
  list.forEach(function (c) { c.postMessage({ type: 'kagi-updated' }); });
}

async function serveApp(request) {
  var url = new URL(request.url);
  var current = await pinnedRelease();
  if (!current) return fetch(request);
  var rel = appPath(url);
  var cache = await caches.open(APP_CACHE);
  var hit = await cache.match('/app/' + rel);
  if (hit) return hit;
  if (!(rel in current.files)) return fetch(request);
  try {
    var res = await fetchVerified(rel, current.files[rel]);
    await cache.put('/app/' + rel, res.clone());
    return res;
  } catch (e) {
    if (e.tamper) tellTamper(e.message);
    return new Response('', { status: 503 });
  }
}

var sources = Object.create(null);

self.addEventListener('install', function (e) {
  e.waitUntil(self.skipWaiting());
});

// 初めて入ったとき（まだ覚えた版が無いとき）は、アプリの起動を先に済ませてから版を覚え始める。
// 覚える分（フォントなどで 40MB ほど）が起動に要る読み込みと回線を取り合わないように
var FIRST_PIN_DELAY_MS = 15000;

self.addEventListener('activate', function (e) {
  e.waitUntil(self.clients.claim().then(function () {
    return pinnedRelease().then(function (current) {
      if (current) return null;
      return new Promise(function (resolve) { setTimeout(resolve, FIRST_PIN_DELAY_MS); });
    });
  }).then(function () {
    return pinApp().then(function (r) {
      if (r.tamper) return tellTamper(r.tamper);
      if (r.updated) return tellUpdated();
    }).catch(function () {});
  }));
});

self.addEventListener('message', function (e) {
  var data = e.data || {};
  if (data.type === 'publish') {
    adopt(data.source);
    if (e.ports && e.ports[0]) e.ports[0].postMessage({ ok: true });
  } else if (data.type === 'unpublish') {
    delete sources[data.id];
    if (e.ports && e.ports[0]) e.ports[0].postMessage({ ok: true });
  } else if (data.type === 'checkApp') {
    // 取り終わるまで iPhone に見張り役を止められないよう waitUntil で待たせる
    var pinning = pinApp().catch(function () { return { ok: true }; }).then(function (r) {
      if (e.ports && e.ports[0]) e.ports[0].postMessage(r);
    });
    if (e.waitUntil) e.waitUntil(pinning);
  } else if (data.type === 'version') {
    // 今覚えている版の番号（画面の「更新を確認」が、動いている版と比べる）
    pinnedRelease().catch(function () { return null; }).then(function (r) {
      if (e.ports && e.ports[0]) e.ports[0].postMessage({ version: r ? r.version : 0 });
    });
  } else if (data.type === 'ping') {
    if (e.ports && e.ports[0]) e.ports[0].postMessage({ ok: true, ready: true });
  } else if (data.type === 'cacheStatus') {
    countCached(data.key, data.chunks).then(function (n) {
      if (e.ports && e.ports[0]) e.ports[0].postMessage({ ok: true, count: n });
    });
  } else if (data.type === 'storeCipher') {
    if (data.key && data.bytes) {
      writeCipher({ cacheKey: data.key }, data.index, new Uint8Array(data.bytes));
    }
  } else if (data.type === 'prefetchAll') {
    var src = sources[data.id];
    if (src) prefetchAll(src).catch(function () {});
    if (e.ports && e.ports[0]) e.ports[0].postMessage({ ok: !!src });
  } else if (data.type === 'clearCache') {
    openCipherCache().then(function (c) {
      if (!c) return;
      if (!data.key) { meta = {}; return caches.delete(CIPHER_CACHE); }
      return loadMeta(c).then(function () { return forgetKey(c, data.key); }).then(function () { return saveMeta(c); });
    }).catch(function () {}).then(function () {
      if (e.ports && e.ports[0]) e.ports[0].postMessage({ ok: true });
    });
  }
});

function adopt(raw) {
  if (!raw || !raw.id) return null;
  var s = {
    id: raw.id,
    dataUrl: raw.dataUrl,
    fallbackUrl: raw.fallbackUrl && raw.fallbackUrl !== raw.dataUrl ? raw.fallbackUrl : null,
    keyRaw: raw.keyRaw,
    key: null,
    nonce: new Uint8Array(raw.nonce),
    totalSize: raw.totalSize,
    chunkSize: raw.chunkSize,
    chunks: raw.chunks,
    mime: raw.mime || 'video/mp4',
    headers: raw.headers || null,
    cacheKey: raw.cacheKey || null,
    prefetching: false,
    inflight: {},
    cache: [],
  };
  sources[s.id] = s;
  return s;
}

function ask(id) {
  return self.clients.matchAll({ type: 'window' }).then(function (clients) {
    if (!clients.length) return null;
    return new Promise(function (resolve) {
      var settled = false;
      var timer = setTimeout(function () {
        if (!settled) { settled = true; resolve(null); }
      }, 3000);
      var channel = new MessageChannel();
      channel.port1.onmessage = function (ev) {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        resolve(adopt(ev.data && ev.data.source));
      };
      clients[0].postMessage({ type: 'need', id: id }, [channel.port2]);
    });
  });
}

function cipherLength(s, i) {
  var plainLen = i === s.chunks - 1 ? s.totalSize - i * s.chunkSize : s.chunkSize;
  return plainLen + TAG;
}

function chunkStart(s, i) {
  return i * (s.chunkSize + TAG);
}

function chunkNonce(fileNonce, index) {
  var nonce = new Uint8Array(12);
  nonce.set(fileNonce.subarray(0, 8), 0);
  new DataView(nonce.buffer).setUint32(8, index, false);
  return nonce;
}

var CACHE_CHUNKS = 4;

var OPEN_RANGE_CHUNKS = 4;

// 大きい範囲を流すとき、1 回に復号する数
var STREAM_STEP_CHUNKS = 2;

function cached(s, index) {
  for (var i = 0; i < s.cache.length; i++) {
    if (s.cache[i].index === index) {
      var hit = s.cache.splice(i, 1)[0];
      s.cache.push(hit);
      return hit.bytes;
    }
  }
  return null;
}

function remember(s, index, bytes) {
  if (cached(s, index)) return;
  s.cache.push({ index: index, bytes: bytes });
  while (s.cache.length > CACHE_CHUNKS) s.cache.shift();
}

function getKey(s) {
  if (s.key) return Promise.resolve(s.key);
  return crypto.subtle
    .importKey('raw', s.keyRaw, { name: 'AES-GCM' }, false, ['decrypt'])
    .then(function (k) { s.key = k; return k; });
}

function fetchRange(url, start, end, attempt, extraHeaders) {
  var headers = { Range: 'bytes=' + start + '-' + end };
  if (extraHeaders) for (var k in extraHeaders) headers[k] = extraHeaders[k];
  return fetch(url, { headers: headers })
    .then(function (r) {
      if (r.status !== 206 && r.status !== 200) {
        throw new Error('取得に失敗しました (' + r.status + ')');
      }
      return r.arrayBuffer();
    })
    .catch(function (err) {
      if ((attempt || 0) >= 2) throw err;
      return new Promise(function (resolve) {
        setTimeout(resolve, 600 * ((attempt || 0) + 1));
      }).then(function () {
        return fetchRange(url, start, end, (attempt || 0) + 1, extraHeaders);
      });
    });
}

// 速い入り口（別のアドレス）から取れなかったときは、1 度だけで諦めて普通の入り口へ切り替える
var FAST_TIMEOUT_MS = 15000;
function fetchSource(s, start, end) {
  if (!s.fallbackUrl) return fetchRange(s.dataUrl, start, end, 0, s.headers);
  var headers = { Range: 'bytes=' + start + '-' + end };
  if (s.headers) for (var k in s.headers) headers[k] = s.headers[k];
  var ctrl = self.AbortController ? new AbortController() : null;
  var timer = ctrl ? setTimeout(function () { ctrl.abort(); }, FAST_TIMEOUT_MS) : 0;
  return fetch(s.dataUrl, { headers: headers, mode: 'cors', credentials: 'omit', signal: ctrl ? ctrl.signal : undefined })
    .then(function (r) {
      // 待つのは応答が返り始めるまで。回線が遅いだけなら本体はゆっくりでも受け取る
      clearTimeout(timer);
      if (r.status !== 206 && r.status !== 200) throw new Error('fast ' + r.status);
      return r.arrayBuffer();
    })
    .catch(function () {
      clearTimeout(timer);
      if (s.fallbackUrl) { s.dataUrl = s.fallbackUrl; s.fallbackUrl = null; }
      return fetchRange(s.dataUrl, start, end, 0, s.headers);
    });
}

var CIPHER_CACHE = 'kagi-cipher-v1';
var CIPHER_LIMIT_BYTES = 1024 * 1024 * 1024;
var READ_AHEAD_CHUNKS = 24;
// 先読みを何本並べて取るか。遠いサーバーでは 1 本の接続の速さが頭打ちになるので並べる
var AHEAD_LANES = 4;
var AHEAD_BATCH = 4;
var META_PATH = '/__kagi_cipher/_meta';

function cipherUrl(key, i) {
  return self.location.origin + '/__kagi_cipher/' + key + '/' + i;
}

function openCipherCache() {
  if (!self.caches) return Promise.resolve(null);
  return caches.open(CIPHER_CACHE).catch(function () { return null; });
}

function readCipher(s, i) {
  if (!s.cacheKey) return Promise.resolve(null);
  return openCipherCache()
    .then(function (c) { return c ? c.match(cipherUrl(s.cacheKey, i)) : null; })
    .then(function (r) { return r ? r.arrayBuffer().then(function (b) { return new Uint8Array(b); }) : null; })
    .catch(function () { return null; });
}

var meta = null;
function loadMeta(c) {
  if (meta) return Promise.resolve(meta);
  return c.match(META_PATH)
    .then(function (r) { return r ? r.json() : {}; })
    .catch(function () { return {}; })
    .then(function (m) { meta = m || {}; return meta; });
}

function saveMeta(c) {
  return c.put(META_PATH, new Response(JSON.stringify(meta), { headers: { 'Content-Type': 'application/json' } }));
}

function forgetKey(c, key) {
  var prefix = self.location.origin + '/__kagi_cipher/' + key + '/';
  return c.keys().then(function (reqs) {
    return Promise.all(reqs.filter(function (r) { return r.url.indexOf(prefix) === 0; })
      .map(function (r) { return c.delete(r); }));
  }).then(function () { delete meta[key]; });
}

function evict(c) {
  var total = 0;
  for (var k in meta) total += meta[k].bytes || 0;
  if (total <= CIPHER_LIMIT_BYTES) return Promise.resolve();
  var oldest = Object.keys(meta).sort(function (a, b) { return meta[a].used - meta[b].used; })[0];
  if (!oldest) return Promise.resolve();
  return forgetKey(c, oldest).then(function () { return evict(c); });
}

function writeCipher(s, i, bytes) {
  if (!s.cacheKey) return Promise.resolve();
  return openCipherCache().then(function (c) {
    if (!c) return;
    return loadMeta(c).then(function () {
      return c.put(cipherUrl(s.cacheKey, i), new Response(bytes.slice()));
    }).then(function () {
      var m = meta[s.cacheKey] || (meta[s.cacheKey] = { bytes: 0, used: 0 });
      m.bytes += bytes.length;
      m.used = Date.now();
      return evict(c).then(function () { return saveMeta(c); });
    });
  }).catch(function () {
  });
}

function countCached(key, chunks) {
  return openCipherCache().then(function (c) {
    if (!c) return 0;
    var prefix = self.location.origin + '/__kagi_cipher/' + key + '/';
    return c.keys().then(function (reqs) {
      var n = 0;
      for (var i = 0; i < reqs.length; i++) {
        if (reqs[i].url.indexOf(prefix) === 0) {
          var idx = parseInt(reqs[i].url.slice(prefix.length), 10);
          if (idx >= 0 && idx < chunks) n += 1;
        }
      }
      return n;
    });
  });
}

function loadCiphers(s, from, to) {
  var inflight = s.inflight || (s.inflight = {});
  var out = new Array(to - from + 1);
  var firstPass = [];
  for (var i = from; i <= to; i++) {
    (function (at) {
      var p = inflight[at] || readCipher(s, at);
      firstPass.push(p.then(function (b) { out[at - from] = b; }));
    })(i);
  }
  return Promise.all(firstPass).then(function () {
    var runStart = -1;
    for (var at = from; at <= to + 1; at++) {
      var need = at <= to && !out[at - from] && !inflight[at];
      if (need && runStart < 0) runStart = at;
      if (!need && runStart >= 0) { fetchRun(s, runStart, at - 1); runStart = -1; }
    }
    var waits = [];
    for (var k = from; k <= to; k++) {
      if (out[k - from]) continue;
      (function (idx) {
        waits.push(inflight[idx].then(function (b) { out[idx - from] = b; }));
      })(k);
    }
    return Promise.all(waits);
  }).then(function () { return out; });
}

function fetchRun(s, first, last) {
  var inflight = s.inflight;
  var byteStart = chunkStart(s, first);
  var byteEnd = chunkStart(s, last) + cipherLength(s, last) - 1;
  var whole = fetchSource(s, byteStart, byteEnd)
    .then(function (buf) { return new Uint8Array(buf); });
  for (var at = first; at <= last; at++) {
    (function (idx) {
      var p = whole.then(function (bytes) {
        var offset = chunkStart(s, idx) - byteStart;
        var piece = bytes.subarray(offset, offset + cipherLength(s, idx));
        writeCipher(s, idx, piece);
        return piece;
      });
      inflight[idx] = p;
      var done = function () { if (inflight[idx] === p) delete inflight[idx]; };
      p.then(done, done);
    })(at);
  }
}

function loadChunks(s, from, to) {
  var out = new Array(to - from + 1);
  var missingFrom = -1;
  var missingTo = -1;
  for (var i = from; i <= to; i++) {
    var hit = cached(s, i);
    if (hit) out[i - from] = hit;
    else {
      if (missingFrom < 0) missingFrom = i;
      missingTo = i;
    }
  }
  if (missingFrom < 0) return Promise.resolve(out);

  return loadCiphers(s, missingFrom, missingTo).then(function (ciphers) {
    return getKey(s).then(function (key) {
      var at = missingFrom;
      function next() {
        if (at > missingTo) return Promise.resolve();
        var idx = at;
        at += 1;
        if (out[idx - from]) return next();
        return crypto.subtle
          .decrypt({ name: 'AES-GCM', iv: chunkNonce(s.nonce, idx) }, key, ciphers[idx - missingFrom])
          .then(function (plain) {
            var view = new Uint8Array(plain);
            out[idx - from] = view;
            remember(s, idx, view);
            return next();
          });
      }
      return next();
    });
  }).then(function () {
    for (var k = 0; k < out.length; k++) {
      if (!out[k]) throw new Error('チャンク ' + (from + k) + ' を復号できませんでした');
    }
    return out;
  });
}

function readAhead(s, fromChunk, count) {
  if (!s.cacheKey) return;
  var end = Math.min(s.chunks - 1, fromChunk + count - 1);
  if (fromChunk > end) return;
  if (s.aheadNext === undefined || fromChunk > s.aheadNext || fromChunk + count < s.aheadNext) {
    s.aheadNext = fromChunk;
    s.aheadEnd = end;
  } else if (end > s.aheadEnd) {
    s.aheadEnd = end;
  }
  s.lanes = s.lanes || 0;
  function lane() {
    if (!sources[s.id] || s.aheadNext > s.aheadEnd) { s.lanes -= 1; return; }
    var from = s.aheadNext;
    var to = Math.min(s.aheadEnd, from + AHEAD_BATCH - 1);
    s.aheadNext = to + 1;
    loadCiphers(s, from, to).then(lane, function () { s.lanes -= 1; });
  }
  // 取る分が残っている間だけ増やす（残りが無いのに増やすと lane がすぐ戻り、ここが終わらなくなる）
  while (s.lanes < AHEAD_LANES && s.aheadNext <= s.aheadEnd) { s.lanes += 1; lane(); }
}

var PREFETCH_LANES = 4;
var PREFETCH_BATCH = 4;
function prefetchAll(s) {
  if (!s.cacheKey) return Promise.resolve(false);
  var at = 0;
  function lane() {
    if (at >= s.chunks || !sources[s.id]) return Promise.resolve();
    var from = at;
    var batchEnd = Math.min(s.chunks - 1, at + PREFETCH_BATCH - 1);
    at = batchEnd + 1;
    return loadCiphers(s, from, batchEnd).then(lane);
  }
  var lanes = [];
  for (var i = 0; i < PREFETCH_LANES; i++) lanes.push(lane());
  return Promise.all(lanes).then(function () { return at >= s.chunks && !!sources[s.id]; });
}

function parseRange(header, totalSize) {
  if (!header || header.indexOf('bytes=') !== 0) return null;
  var spec = header.slice(6).split(',')[0].trim();
  var dash = spec.indexOf('-');
  if (dash < 0) return null;
  var head = spec.slice(0, dash);
  var tail = spec.slice(dash + 1);
  var start;
  var end;

  if (head === '') {
    var want = parseInt(tail, 10);
    if (isNaN(want)) return null;
    if (want <= 0) return { bad: true };
    start = want >= totalSize ? 0 : totalSize - want;
    end = totalSize - 1;
  } else {
    start = parseInt(head, 10);
    if (isNaN(start)) return null;
    end = tail === '' ? totalSize - 1 : parseInt(tail, 10);
    var open = tail === '';
    if (isNaN(end)) end = totalSize - 1;
  }
  if (start >= totalSize) return { bad: true };
  if (end >= totalSize) end = totalSize - 1;
  if (start > end) return { bad: true };
  return { start: start, end: end, open: !!open };
}

function serve(s, request) {
  var range = parseRange(request.headers.get('range'), s.totalSize);
  if (range && range.bad) {
    return new Response(null, {
      status: 416,
      headers: { 'Content-Range': 'bytes */' + s.totalSize },
    });
  }

  var start = range ? range.start : 0;
  var end = range ? range.end : s.totalSize - 1;
  if (range && range.open) end = Math.min(end, start + OPEN_RANGE_CHUNKS * s.chunkSize - 1);
  var first = Math.floor(start / s.chunkSize);
  var last = Math.floor(end / s.chunkSize);

  var headers = {
    'Content-Type': s.mime,
    'Content-Length': String(end - start + 1),
    'Accept-Ranges': 'bytes',
    'Cache-Control': 'no-store',
  };
  var partial = !!range;
  if (partial) {
    headers['Content-Range'] = 'bytes ' + start + '-' + end + '/' + s.totalSize;
  }
  var status = partial ? 206 : 200;

  // 必要な範囲の平文から [start, end] にあたる所だけを切り出す
  function piece(i, plain) {
    var base = i * s.chunkSize;
    var from = i === first ? start - base : 0;
    var to = i === last ? end - base : plain.length - 1;
    return from > to ? null : plain.subarray(from, to + 1);
  }

  // 小さい範囲は、まとめて復号して返す
  if (last - first + 1 <= STREAM_STEP_CHUNKS || typeof ReadableStream !== 'function') {
    readAhead(s, last + 1, READ_AHEAD_CHUNKS);
    return loadChunks(s, first, last).then(function (plains) {
      var out = new Uint8Array(end - start + 1);
      var written = 0;
      for (var i = first; i <= last; i++) {
        var part = piece(i, plains[i - first]);
        if (!part) continue;
        out.set(part, written);
        written += part.length;
      }
      return new Response(out, { status: status, headers: headers });
    });
  }

  // 大きい範囲（iPhone は動画のほぼ全体を 1 回で頼んでくる）は、全部を復号し終えるのを待たずに、
  // 復号できた所から順に流す。待ち時間が動画の大きさに比例しなくなる
  var next = first;
  function step() {
    var from = next;
    var to = Math.min(last, from + STREAM_STEP_CHUNKS - 1);
    next = to + 1;
    readAhead(s, to + 1, READ_AHEAD_CHUNKS);
    return loadChunks(s, from, to).then(function (plains) {
      var parts = [];
      for (var i = from; i <= to; i++) {
        var part = piece(i, plains[i - from]);
        if (part) parts.push(part);
      }
      return parts;
    });
  }
  // 最初の分は応答を返す前に用意する（ここで失敗したら 502 になり、アプリが別の方法で再生し直す）
  return step().then(function (firstParts) {
    var body = new ReadableStream({
      start: function (controller) {
        firstParts.forEach(function (p) { controller.enqueue(p); });
      },
      pull: function (controller) {
        if (next > last) { controller.close(); return; }
        return step().then(function (parts) {
          parts.forEach(function (p) { controller.enqueue(p); });
          if (next > last) controller.close();
        }, function (err) { controller.error(err); });
      },
      cancel: function () { next = last + 1; },
    });
    return new Response(body, { status: status, headers: headers });
  });
}

self.addEventListener('fetch', function (event) {
  var url = new URL(event.request.url);
  if (url.origin !== self.location.origin) return;

  if ((url.pathname === '/app' || url.pathname.indexOf('/app/') === 0) && url.pathname !== '/app/release.json'
      && event.request.method === 'GET') {
    event.respondWith(serveApp(event.request));
    return;
  }

  var m = /^\/stream\/([A-Za-z0-9_-]{8,64})$/.exec(url.pathname);
  if (!m) return;

  var id = m[1];
  event.respondWith(
    Promise.resolve(sources[id] || ask(id))
      .then(function (s) {
        if (!s) {
          return new Response('この再生は終了しています', {
            status: 404,
            headers: { 'Content-Type': 'text/plain; charset=utf-8' },
          });
        }
        return serve(s, event.request);
      })
      .catch(function (err) {
        return new Response('復号できませんでした: ' + (err && err.message ? err.message : ''), {
          status: 502,
          headers: { 'Content-Type': 'text/plain; charset=utf-8' },
        });
      })
  );
});
