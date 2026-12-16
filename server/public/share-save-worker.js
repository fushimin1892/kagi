'use strict';
// 共有ページの「端末に保存」用：復号した動画を、ブラウザ専用のファイル置き場（OPFS）へ少しずつ書く。
// iPhone の Safari はページから直接書けない（createWritable が無い）ので、この作業用スクリプトの中で書く。
// メモリには今書いている分しか持たないので、何 GB の動画でも保存できる
var handle = null;
var offset = 0;

self.onmessage = function (e) {
  var d = e.data || {};
  Promise.resolve().then(function () {
    if (d.type === 'open') {
      return navigator.storage.getDirectory()
        .then(function (root) { return root.getFileHandle(d.name, { create: true }); })
        .then(function (fh) { return fh.createSyncAccessHandle(); })
        .then(function (h) { handle = h; handle.truncate(0); offset = 0; });
    }
    if (d.type === 'write') {
      offset += handle.write(new Uint8Array(d.bytes), { at: offset });
      return null;
    }
    if (d.type === 'close') {
      handle.flush();
      handle.close();
      handle = null;
      return null;
    }
    throw new Error('unknown');
  }).then(function () {
    self.postMessage({ id: d.id, ok: true });
  }, function (err) {
    self.postMessage({ id: d.id, ok: false, error: String(err && err.message ? err.message : err) });
  });
};
