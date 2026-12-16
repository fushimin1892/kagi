(function () {
  'use strict';

  var TOKEN = document.documentElement.getAttribute('data-token') || '';
  var TAG = 16;

  var el = function (id) { return document.getElementById(id); };
  var state = {
    meta: null, secret: null, blobUrl: null, fileInfo: null,
    fileKeyRaw: null, source: null, streaming: false, saving: false,
    ticket: null,
  };

  function b64ToBytes(b64) {
    var s = String(b64).replace(/-/g, '+').replace(/_/g, '/');
    while (s.length % 4) s += '=';
    var bin = atob(s);
    var out = new Uint8Array(bin.length);
    for (var i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  function showMsg(text, kind) {
    var m = el('msg');
    m.textContent = text;
    m.className = 'msg show ' + (kind || 'info');
  }
  function hideMsg() { el('msg').className = 'msg'; }
  function unusable(text) {
    el('gateErrorText').textContent = text;
    el('gate').classList.add('unusable');
    el('go').disabled = true;
  }
  function fmtBytes(n) {
    if (!n && n !== 0) return '-';
    var units = ['B', 'KB', 'MB', 'GB'];
    var i = 0;
    while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
    return (i === 0 ? n : n.toFixed(1)) + ' ' + units[i];
  }
  function chip(text) {
    var d = document.createElement('span');
    d.className = 'chip';
    d.textContent = text;
    return d;
  }
  function setProgress(pct, text) {
    el('barFill').style.width = Math.max(0, Math.min(100, pct)) + '%';
    el('progressPct').textContent = Math.round(pct) + '%';
    if (text) el('progressText').textContent = text;
  }

  function boot() {
    state.secret = location.hash.replace(/^#/, '').trim();
    if (!state.secret) {
      unusable('URL が不完全です。「#」以降まで含めた完全なリンクを開いてください。');
      return;
    }
    if (!window.crypto || !window.crypto.subtle) {
      unusable('このブラウザは復号に必要な機能 (Web Crypto) に対応していません。HTTPS か localhost で開いてください。');
      return;
    }
    loadMeta();
  }

  function loadMeta() {
    fetch('/api/s/' + encodeURIComponent(TOKEN)).then(function (r) {
      return r.json().then(function (j) { return { ok: r.ok, body: j }; });
    }).then(function (res) {
      if (!res.ok) {
        unusable(res.body.message || 'このリンクは利用できません。');
        return;
      }
      state.meta = res.body;
      var box = el('limits');
      box.innerHTML = '';
      box.appendChild(chip('約 ' + fmtBytes(res.body.totalSize)));
      if (res.body.expiresAt) {
        box.appendChild(chip('期限 ' + new Date(res.body.expiresAt).toLocaleString('ja-JP')));
      }
      if (res.body.viewsLeft !== null && res.body.viewsLeft !== undefined) {
        box.appendChild(chip('残り ' + res.body.viewsLeft + ' 回'));
      }
    }).catch(function () {
      unusable('サーバーに接続できませんでした。通信の良い所でページを開き直してください。');
    });
  }

  function deriveShareKey(password, secretB64, saltB64, iterations) {
    var enc = new TextEncoder();
    var material = enc.encode(password + String.fromCharCode(0) + secretB64);
    return crypto.subtle.importKey('raw', material, 'PBKDF2', false, ['deriveBits'])
      .then(function (baseKey) {
        return crypto.subtle.deriveBits({
          name: 'PBKDF2', hash: 'SHA-256', salt: b64ToBytes(saltB64), iterations: iterations
        }, baseKey, 256);
      })
      .then(function (bits) {
        return crypto.subtle.importKey('raw', bits, { name: 'AES-GCM' }, false, ['decrypt']);
      });
  }

  function chunkNonce(fileNonce, index) {
    var nonce = new Uint8Array(12);
    nonce.set(fileNonce.subarray(0, 8), 0);
    new DataView(nonce.buffer).setUint32(8, index, false);
    return nonce;
  }

  function open_() {
    var password = el('pw').value;
    if (!password) { showMsg('パスワードを入力してください。', 'error'); return; }
    if (!state.meta) { loadMeta(); return; }

    hideMsg();
    el('go').disabled = true;
    el('go').innerHTML = '<span class="spinner"></span>鍵を作っています…';

    var m = state.meta;
    deriveShareKey(password, state.secret, m.kdf.salt, m.kdf.iterations)
      .then(function (shareKey) {
        return crypto.subtle.decrypt(
          { name: 'AES-GCM', iv: b64ToBytes(m.wrappedKey.iv) },
          shareKey, b64ToBytes(m.wrappedKey.ct)
        ).then(function (raw) {
          return { fileKeyRaw: new Uint8Array(raw), shareKey: shareKey };
        }, function () {
          throw new Error('WRONG_PASSWORD');
        });
      })
      .then(function (r) {
        return crypto.subtle.importKey('raw', r.fileKeyRaw, { name: 'AES-GCM' }, false, ['decrypt'])
          .then(function (fileKey) {
            return { fileKey: fileKey, shareKey: r.shareKey, fileKeyRaw: r.fileKeyRaw };
          });
      })
      .then(function (keys) {
        return takeTicket().then(function () { return keys; });
      })
      .then(function (keys) {
        state.shareKey = keys.shareKey;
        el('gate').classList.add('hidden');
        var items = state.meta.items || [];
        if (items.length > 1) return showList();
        return playItem(0);
      })
      .catch(function (err) {
        el('progressCard').classList.add('hidden');
        el('gate').classList.remove('hidden');
        el('go').disabled = false;
        el('go').textContent = '動画を開く';
        if (err && err.message === 'WRONG_PASSWORD') {
          showMsg('パスワードが違います。', 'error');
        } else {
          showMsg('開けませんでした: ' + (err && err.message ? err.message : '不明なエラー'), 'error');
        }
      });
  }

  function useItem(i) {
    var it = state.meta.items && state.meta.items[i];
    if (it) {
      ['wrappedKey', 'nameCt', 'chunkSize', 'totalSize', 'chunks', 'nonce', 'encryptedSize']
        .forEach(function (k) { state.meta[k] = it[k]; });
    }
    state.index = i;
  }

  function playItem(i) {
    useItem(i);
    el('listCard').classList.add('hidden');
    el('progressCard').classList.remove('hidden');
    setProgress(0, '再生の準備をしています');
    var m = state.meta;
    return crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: b64ToBytes(m.wrappedKey.iv) }, state.shareKey, b64ToBytes(m.wrappedKey.ct)
    ).then(function (raw) {
      var fileKeyRaw = new Uint8Array(raw);
      return crypto.subtle.importKey('raw', fileKeyRaw, { name: 'AES-GCM' }, false, ['decrypt'])
        .then(function (fileKey) {
          return decryptName(state.shareKey).then(function (info) {
            state.fileInfo = info;
            state.fileKeyRaw = fileKeyRaw;
            return startStreaming(fileKeyRaw).then(function (streamUrl) {
              if (streamUrl) return showStream(streamUrl);
              return downloadAndDecrypt(fileKey).then(show);
            });
          });
        });
    }).then(function () {
      el('backToList').classList.toggle('hidden', !(state.meta.items && state.meta.items.length > 1));
    });
  }

  function showList() {
    var items = state.meta.items;
    var box = el('list');
    box.innerHTML = '';
    el('listTitle').textContent = '共有された動画（' + items.length + ' 本）';
    return Promise.all(items.map(function (it) {
      return decryptNameOf(state.shareKey, it.nameCt);
    })).then(function (names) {
      names.forEach(function (info, i) {
        var b = document.createElement('button');
        b.type = 'button';
        var name = document.createElement('span');
        name.textContent = info.name || ('動画 ' + (i + 1));
        var size = document.createElement('span');
        size.textContent = fmtBytes(items[i].totalSize);
        b.appendChild(name);
        b.appendChild(size);
        b.addEventListener('click', function () {
          hideMsg();
          playItem(i).catch(function (err) {
            el('progressCard').classList.add('hidden');
            el('listCard').classList.remove('hidden'); if (window.kagiMotion) window.kagiMotion.reveal([el('listCard')]);
            showMsg('開けませんでした: ' + (err && err.message ? err.message : '不明なエラー'), 'error');
          });
        });
        box.appendChild(b);
      });
      el('progressCard').classList.add('hidden');
      el('listCard').classList.remove('hidden'); if (window.kagiMotion) window.kagiMotion.reveal([el('listCard')]);
    });
  }

  function backToList() {
    var player = el('player');
    player.pause();
    player.removeAttribute('src');
    player.load();
    if (state.source && navigator.serviceWorker && navigator.serviceWorker.controller) {
      navigator.serviceWorker.controller.postMessage({ type: 'unpublish', id: state.source.id });
    }
    state.source = null;
    state.streaming = false;
    if (state.blobUrl) { URL.revokeObjectURL(state.blobUrl); state.blobUrl = null; }
    el('playerCard').classList.add('hidden');
    el('listCard').classList.remove('hidden'); if (window.kagiMotion) window.kagiMotion.reveal([el('listCard')]);
  }

  function takeTicket() {
    if (state.ticket) return Promise.resolve(state.ticket);
    return fetch('/api/s/' + encodeURIComponent(TOKEN) + '/hit', { method: 'POST' })
      .then(function (r) {
        return r.json().catch(function () { return {}; }).then(function (j) {
          if (!r.ok || !j.ticket) throw new Error(j.message || ('閲覧を始められませんでした (' + r.status + ')'));
          state.ticket = j.ticket;
          return j.ticket;
        });
      });
  }

  function dataUrl() {
    return '/api/s/' + encodeURIComponent(TOKEN) + '/data?t=' + encodeURIComponent(state.ticket || '') +
      '&i=' + (state.index || 0);
  }

  function decryptName(shareKey) {
    return decryptNameOf(shareKey, state.meta.nameCt);
  }

  function decryptNameOf(shareKey, nameCt) {
    if (!nameCt) return Promise.resolve({ name: '共有動画', mime: 'video/mp4' });
    return crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: b64ToBytes(nameCt.iv) }, shareKey, b64ToBytes(nameCt.ct)
    ).then(function (raw) {
      try { return JSON.parse(new TextDecoder().decode(raw)); }
      catch (e) { return { name: '共有動画', mime: 'video/mp4' }; }
    }).catch(function () {
      return { name: '共有動画', mime: 'video/mp4' };
    });
  }

  function startStreaming(fileKeyRaw) {
    if (!('serviceWorker' in navigator) || !window.isSecureContext) {
      return Promise.resolve(null);
    }
    return navigator.serviceWorker.register('/share-sw.js', { scope: '/' })
      .then(function () { return navigator.serviceWorker.ready; })
      .then(function () {
        if (navigator.serviceWorker.controller) return true;
        return new Promise(function (resolve) {
          var timer = setTimeout(function () { resolve(false); }, 5000);
          navigator.serviceWorker.addEventListener('controllerchange', function () {
            clearTimeout(timer);
            resolve(!!navigator.serviceWorker.controller);
          }, { once: true });
        });
      })
      .then(function (controlling) {
        if (!controlling) return null;
        var m = state.meta;
        state.source = {
          id: randomId(),
          dataUrl: dataUrl(),
          keyRaw: fileKeyRaw,
          nonce: b64ToBytes(m.nonce),
          totalSize: m.totalSize,
          chunkSize: m.chunkSize,
          chunks: m.chunks,
          mime: (state.fileInfo && state.fileInfo.mime) || 'video/mp4',
        };
        return tellWorker({ type: 'publish', source: state.source })
          .then(function (reply) {
            if (!reply || !reply.ok) return null;
            state.streaming = true;
            return '/stream/' + state.source.id;
          });
      })
      .catch(function () {
        return null;
      });
  }

  function randomId() {
    var bytes = new Uint8Array(16);
    crypto.getRandomValues(bytes);
    var out = '';
    for (var i = 0; i < bytes.length; i++) {
      out += ('0' + bytes[i].toString(16)).slice(-2);
    }
    return out;
  }

  function tellWorker(message) {
    var worker = navigator.serviceWorker.controller;
    if (!worker) return Promise.resolve(null);
    return new Promise(function (resolve) {
      var timer = setTimeout(function () { resolve(null); }, 5000);
      var channel = new MessageChannel();
      channel.port1.onmessage = function (e) {
        clearTimeout(timer);
        resolve(e.data);
      };
      worker.postMessage(message, [channel.port2]);
    });
  }

  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.addEventListener('message', function (e) {
      var data = e.data || {};
      if (data.type !== 'need') return;
      var port = e.ports && e.ports[0];
      if (!port) return;
      var source = state.source && state.source.id === data.id ? state.source : null;
      port.postMessage({ source: source });
    });
  }

  function showStream(url) {
    el('progressCard').classList.add('hidden');
    el('playerCard').classList.remove('hidden'); if (window.kagiMotion) window.kagiMotion.reveal([el('playerCard')]);
    el('player').src = url;
    var info = state.fileInfo || {};
    el('fileName').textContent = info.name || '共有動画';
    var meta = el('fileMeta');
    meta.innerHTML = '';
    meta.appendChild(chip(fmtBytes(state.meta.totalSize)));
    if (info.mime) meta.appendChild(chip(info.mime));
    if (info.createdAt) meta.appendChild(chip(new Date(info.createdAt).toLocaleDateString('ja-JP')));
    meta.appendChild(chip('見ている所だけ復号'));
  }

  function saveToDevice() {
    if (state.blobUrl) return Promise.resolve(state.blobUrl);
    if (state.saveUrl) return Promise.resolve(state.saveUrl);
    if (!state.fileKeyRaw) return Promise.resolve(null);
    return crypto.subtle
      .importKey('raw', state.fileKeyRaw, { name: 'AES-GCM' }, false, ['decrypt'])
      .then(function (fileKey) {
        // 端末のファイル置き場に書けるなら、そこへ少しずつ書く（大きい動画でもメモリを使い切らない）
        return openSink(state.meta.totalSize).then(function (sink) {
          if (!sink) {
            return downloadAndDecrypt(fileKey).then(function (blob) {
              state.blobUrl = URL.createObjectURL(blob);
              return state.blobUrl;
            });
          }
          return downloadAndDecrypt(fileKey, sink).then(function (blob) {
            state.saveUrl = URL.createObjectURL(blob);
            return state.saveUrl;
          }, function (err) {
            sink.abort();
            throw err;
          });
        });
      });
  }

  // 保存用のファイル置き場（ブラウザ専用の OPFS）。前に保存したときの残りは、ここで片付ける
  var SAVE_PREFIX = 'kagi-save-';
  function openSink(totalSize) {
    if (!navigator.storage || !navigator.storage.getDirectory) return Promise.resolve(null);
    var root;
    var name = SAVE_PREFIX + randomId();
    return navigator.storage.getDirectory().then(function (r) {
      root = r;
      return cleanOldSaves(root);
    }).then(function () {
      if (!navigator.storage.estimate) return null;
      return navigator.storage.estimate().then(function (est) {
        var free = (est.quota || 0) - (est.usage || 0);
        if (est.quota && free < totalSize + 64 * 1024 * 1024) {
          throw new Error('端末の空きが足りません（あと ' + fmtBytes(totalSize - free) + ' ほど必要です）');
        }
      });
    }).then(function () {
      return root.getFileHandle(name, { create: true });
    }).then(function (fh) {
      var remove = function () { return root.removeEntry(name).catch(function () {}); };
      var finish = function () { return fh.getFile(); };
      if (fh.createWritable) {
        return fh.createWritable().then(function (w) {
          return {
            write: function (bytes) { return w.write(bytes); },
            close: function () { return w.close().then(finish); },
            abort: function () { return w.abort().catch(function () {}).then(remove); },
          };
        });
      }
      // 作業用スクリプトが 10 秒たっても応えなければ、これまでどおりの保存に切り替える
      var opened = Promise.race([
        workerSink(name),
        new Promise(function (resolve, reject) { setTimeout(function () { reject(new Error('timeout')); }, 10000); }),
      ]);
      return opened.then(function (ws) {
        return {
          write: ws.write,
          close: function () { return ws.close().then(finish); },
          abort: function () { return ws.close().catch(function () {}).then(remove); },
        };
      });
    }).catch(function (err) {
      if (err && /空きが足りません/.test(err.message)) throw err;
      if (root) root.removeEntry(name).catch(function () {});
      return null;
    });
  }

  function cleanOldSaves(root) {
    if (!root.keys) return Promise.resolve();
    var names = [];
    var it = root.keys();
    function step() {
      return it.next().then(function (r) {
        if (r.done) return null;
        if (String(r.value).indexOf(SAVE_PREFIX) === 0) names.push(r.value);
        return step();
      });
    }
    return step().then(function () {
      return Promise.all(names.map(function (n) { return root.removeEntry(n).catch(function () {}); }));
    }).catch(function () {});
  }

  function workerSink(name) {
    var worker = new Worker('/share-save-worker.js');
    var seq = 0;
    var waiting = {};
    worker.onmessage = function (e) {
      var d = e.data || {};
      var p = waiting[d.id];
      if (!p) return;
      delete waiting[d.id];
      d.ok ? p.resolve() : p.reject(new Error(d.error || '書き込めませんでした'));
    };
    function call(msg, transfer) {
      return new Promise(function (resolve, reject) {
        msg.id = ++seq;
        waiting[msg.id] = { resolve: resolve, reject: reject };
        worker.postMessage(msg, transfer || []);
      });
    }
    return call({ type: 'open', name: name }).then(function () {
      return {
        write: function (bytes) {
          var copy = bytes.slice().buffer;
          return call({ type: 'write', bytes: copy }, [copy]);
        },
        close: function () {
          return call({ type: 'close' }).then(function () { worker.terminate(); });
        },
      };
    });
  }

  function downloadAndDecrypt(fileKey, sink) {
    var m = state.meta;
    var BATCH = 8;
    var fileNonce = b64ToBytes(m.nonce);
    var parts = new Array(m.chunks);
    var encChunk = m.chunkSize + TAG;
    var doneBytes = 0;

    function cipherLength(i) {
      var plainLen = i === m.chunks - 1 ? m.totalSize - i * m.chunkSize : m.chunkSize;
      return plainLen + TAG;
    }

    function fetchRange(start, end, attempt) {
      return fetch(dataUrl(), {
        headers: { Range: 'bytes=' + start + '-' + end }
      }).then(function (r) {
        if (r.status !== 206 && r.status !== 200) {
          throw new Error('取得に失敗しました (' + r.status + ')');
        }
        return r.arrayBuffer();
      }).catch(function (err) {
        if ((attempt || 0) >= 2) throw err;
        return new Promise(function (resolve) { setTimeout(resolve, 800 * ((attempt || 0) + 1)); })
          .then(function () { return fetchRange(start, end, (attempt || 0) + 1); });
      });
    }

    function step(from) {
      if (from >= m.chunks) {
        var mime = (state.fileInfo && state.fileInfo.mime) || 'video/mp4';
        // 置き場に書いたときは、そのファイルを指す Blob（中身はメモリに読み込まない）
        if (sink) return sink.close().then(function (file) { return new Blob([file], { type: mime }); });
        return Promise.resolve(new Blob(parts, { type: mime }));
      }
      var to = Math.min(from + BATCH, m.chunks);
      var start = from * encChunk;
      var end = (to - 1) * encChunk + cipherLength(to - 1) - 1;

      return fetchRange(start, end, 0).then(function (buf) {
        var bytes = new Uint8Array(buf);
        var index = from;

        function next() {
          if (index >= to) return step(to);
          var offset = (index - from) * encChunk;
          var slice = bytes.subarray(offset, offset + cipherLength(index));
          var at = index;
          index += 1;
          return crypto.subtle.decrypt(
            { name: 'AES-GCM', iv: chunkNonce(fileNonce, at) }, fileKey, slice
          ).then(function (plain) {
            var bytes = new Uint8Array(plain);
            var stored = sink ? sink.write(bytes) : Promise.resolve(parts[at] = bytes);
            return stored.then(function () {
              doneBytes += plain.byteLength;
              setProgress(doneBytes / m.totalSize * 100,
                fmtBytes(doneBytes) + ' / ' + fmtBytes(m.totalSize));
              return next();
            });
          });
        }
        return next();
      });
    }

    setProgress(0, '開始しています');
    return step(0);
  }

  function show(blob) {
    state.blobUrl = URL.createObjectURL(blob);
    el('progressCard').classList.add('hidden');
    el('playerCard').classList.remove('hidden'); if (window.kagiMotion) window.kagiMotion.reveal([el('playerCard')]);
    el('player').src = state.blobUrl;
    var info = state.fileInfo || {};
    el('fileName').textContent = info.name || '共有動画';
    var meta = el('fileMeta');
    meta.innerHTML = '';
    meta.appendChild(chip(fmtBytes(blob.size)));
    if (info.mime) meta.appendChild(chip(info.mime));
    if (info.createdAt) meta.appendChild(chip(new Date(info.createdAt).toLocaleDateString('ja-JP')));
    meta.appendChild(chip('復号済み'));
  }

  // 再生できない形式（iPhone の「高効率」= H.265 で撮った動画を、対応していないブラウザで開いたなど）を知らせる
  el('player').addEventListener('error', function () {
    var e = el('player').error;
    if (!e || (e.code !== 3 && e.code !== 4)) return;
    showMsg('このブラウザではこの動画を再生できませんでした。iPhone の「高効率」で撮った動画（H.265）は、'
      + 'Windows のパソコンなど一部のブラウザで再生できません。「端末に保存」してから、ほかのアプリや端末で開いてください。', 'error');
  });

  el('go').addEventListener('click', open_);
  el('pw').addEventListener('keydown', function (e) { if (e.key === 'Enter') open_(); });
  el('peek').addEventListener('click', function () {
    var input = el('pw');
    var show_ = input.type === 'password';
    input.type = show_ ? 'text' : 'password';
    el('peek').textContent = show_ ? '隠す' : '表示';
  });
  el('backToList').addEventListener('click', backToList);

  el('download').addEventListener('click', function () {
    if (state.saving) return;
    var button = el('download');
    if (!state.blobUrl) {
      state.saving = true;
      button.disabled = true;
      button.innerHTML = '<span class="spinner"></span>復号しています…';
      el('progressCard').classList.remove('hidden');
      el('progressTitle').textContent = '端末に保存する準備をしています';
    }
    saveToDevice()
      .then(function (url) {
        state.saving = false;
        button.disabled = false;
        button.textContent = '端末に保存';
        el('progressCard').classList.add('hidden');
        if (!url) return;
        var a = document.createElement('a');
        a.href = url;
        a.download = (state.fileInfo && state.fileInfo.name) || 'video.mp4';
        document.body.appendChild(a);
        a.click();
        a.remove();
      })
      .catch(function (err) {
        state.saving = false;
        button.disabled = false;
        button.textContent = '端末に保存';
        el('progressCard').classList.add('hidden');
        showMsg('保存できませんでした: ' + (err && err.message ? err.message : '不明なエラー'), 'error');
      });
  });
  window.addEventListener('pagehide', function () {
    if (state.blobUrl) URL.revokeObjectURL(state.blobUrl);
    if (state.source && navigator.serviceWorker && navigator.serviceWorker.controller) {
      navigator.serviceWorker.controller.postMessage({
        type: 'unpublish', id: state.source.id,
      });
    }
  });

  boot();
})();

