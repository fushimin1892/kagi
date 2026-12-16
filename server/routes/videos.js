'use strict';

const fs = require('node:fs');
const U = require('../lib/util');
const A = require('../lib/auth');
const F = require('../lib/files');
const L = require('../lib/limits');

const TAG_BYTES = 16;
const ALLOWED_CHUNK_SIZES = new Set([262144, 524288, 1048576, 2097152, 4194304]);
const MAX_THUMB_CT_CHARS = 256 * 1024;

function register(app) {
  const { store, config, dataDir } = app;

  app.post('/api/videos/init', async (req, res) => {
    const { user } = A.requireUser(store, req);
    const body = await U.readJson(req, 8192);

    const chunkSize = Number(body.chunkSize);
    const totalSize = Number(body.totalSize);
    const nonce = String(body.nonce || '');
    if (!ALLOWED_CHUNK_SIZES.has(chunkSize)) U.fail(400, 'bad_chunk_size', 'chunkSize が不正です');
    if (!Number.isSafeInteger(totalSize) || totalSize <= 0) U.fail(400, 'bad_size', 'totalSize が不正です');
    if (totalSize > config.maxVideoBytes) {
      U.fail(413, 'too_large', `1 ファイル ${Math.floor(config.maxVideoBytes / 1024 / 1024)}MB までです`);
    }
    if (!/^[A-Za-z0-9+/=_-]{8,32}$/.test(nonce)) U.fail(400, 'bad_nonce', 'nonce が不正です');

    if (config.maxUserBytes > 0) {
      const used = usedBytes(store, user.id);
      if (used + totalSize + Math.ceil(totalSize / chunkSize) * TAG_BYTES > config.maxUserBytes) {
        const limitGb = (config.maxUserBytes / 1024 / 1024 / 1024).toFixed(1);
        const usedGb = (used / 1024 / 1024 / 1024).toFixed(2);
        U.fail(413, 'quota', `保存容量の上限（${limitGb}GB）に達しています。現在 ${usedGb}GB 使用中です。`);
      }
    }

    L.checkStorage(app, totalSize + Math.ceil(totalSize / chunkSize) * TAG_BYTES);

    const id = U.randomToken(16);
    const chunks = Math.ceil(totalSize / chunkSize);
    store.data.videos[id] = {
      id,
      userId: user.id,
      status: 'uploading',
      chunkSize,
      totalSize,
      chunks,
      nonce,
      received: [],
      encryptedSize: chunks * TAG_BYTES + totalSize,
      createdAt: Date.now(),
    };
    store.touch();
    if (app.onStorageChanged) app.onStorageChanged();
    U.json(res, 201, { videoId: id, chunks, chunkSize, mediaUrl: mediaUrl(config) });
  });

  app.put('/api/videos/:id/chunk', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const v = ownedVideo(store, user, ctx.params.id);
    if (v.status !== 'uploading') U.fail(409, 'finished', 'このアップロードは完了済みです');

    const index = Number(req.headers['x-chunk-index']);
    if (!Number.isInteger(index) || index < 0 || index >= v.chunks) U.fail(400, 'bad_index', 'チャンク番号が不正です');

    const raw = await U.readBody(req, config.maxUploadChunkBytes);
    A.requireUser(store, req);
    if (store.data.videos[v.id] !== v) U.fail(404, 'not_found', '動画が削除されました');
    if (v.status !== 'uploading') U.fail(409, 'finished', 'このアップロードは完了済みです');
    const binary = /^application\/octet-stream\b/i.test(String(req.headers['content-type'] || ''));
    const buf = binary ? raw : Buffer.from(raw.toString('utf8'), 'base64');
    const isLast = index === v.chunks - 1;
    const expected = isLast
      ? (v.totalSize - index * v.chunkSize) + TAG_BYTES
      : v.chunkSize + TAG_BYTES;
    if (buf.length !== expected) {
      U.fail(400, 'bad_chunk', `チャンク ${index} の長さが違います (${buf.length} / 期待 ${expected})`);
    }

    F.writeChunkAt(F.videoPath(dataDir, user.id, v.id), index * (v.chunkSize + TAG_BYTES), buf);
    if (!v.received.includes(index)) v.received.push(index);
    v.updatedAt = Date.now();
    store.touch();

    U.json(res, 200, { ok: true, index, received: v.received.length, chunks: v.chunks });
  });

  app.post('/api/videos/:id/finish', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const v = ownedVideo(store, user, ctx.params.id);
    const body = await U.readJson(req, 512 * 1024);

    A.requireUser(store, req);
    if (store.data.videos[v.id] !== v) U.fail(404, 'not_found', '動画が削除されました');
    if (v.status === 'ready') return U.json(res, 200, { item: publicVideo(store, v) });

    if (v.received.length !== v.chunks) {
      const missing = [];
      for (let i = 0; i < v.chunks && missing.length < 20; i++) {
        if (!v.received.includes(i)) missing.push(i);
      }
      U.fail(409, 'incomplete', `未受信のチャンクがあります: ${missing.join(',')}`);
    }
    const meta = U.checkSealed(body.meta, 'meta', 64 * 1024);
    const wrappedKey = U.checkSealed(body.wrappedKey, 'wrappedKey', 1024);
    const thumb = body.thumb ? U.checkSealed(body.thumb, 'thumb', MAX_THUMB_CT_CHARS) : null;
    Object.assign(v, { meta, wrappedKey, ...(thumb ? { thumb } : {}) });
    v.status = 'ready';
    v.finishedAt = Date.now();
    delete v.received;
    store.touch();
    U.json(res, 200, { item: publicVideo(store, v) });
  });

  app.put('/api/videos/:id/thumb', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const v = ownedVideo(store, user, ctx.params.id);
    if (v.status !== 'ready') U.fail(409, 'not_ready', '送信が終わっていない動画です');
    const body = await U.readJson(req, 512 * 1024);
    v.thumb = U.checkSealed(body.thumb, 'thumb', MAX_THUMB_CT_CHARS);
    store.touch();
    U.json(res, 200, { ok: true });
  });

  app.get('/api/videos', async (req, res) => {
    const { user } = A.requireUser(store, req);
    const items = Object.values(store.data.videos)
      .filter((v) => v.userId === user.id && v.status === 'ready')
      .map((v) => publicVideo(store, v))
      .sort((a, b) => b.createdAt - a.createdAt);
    U.json(res, 200, { items, mediaUrl: mediaUrl(config) });
  });

  app.get('/api/videos/:id/data', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const v = ownedVideo(store, user, ctx.params.id);
    streamEncrypted(app, req, res, user.id, v);
  });

  app.delete('/api/videos/pending', async (req, res) => {
    const { user } = A.requireUser(store, req);
    let count = 0;
    let bytes = 0;
    for (const [id, v] of Object.entries(store.data.videos)) {
      if (v.userId !== user.id || v.status !== 'uploading') continue;
      const file = F.videoPath(dataDir, user.id, v.id);
      bytes += F.sizeOf(file);
      F.removeFile(file);
      delete store.data.videos[id];
      count += 1;
    }
    if (count) store.touch();
    U.json(res, 200, { ok: true, count, bytes });
  });

  app.delete('/api/videos/:id', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const v = ownedVideo(store, user, ctx.params.id);
    const S = require('./share');
    if (v.status === 'ready' && S.isShared(store, v.id)) {
      // 共有リンクに入っている間は、リンクから見られるように残す（持ち主の一覧からは消える）
      v.status = S.SHARED_ONLY;
      v.deletedAt = Date.now();
      delete v.thumb;
    } else {
      F.removeFile(F.videoPath(dataDir, user.id, v.id));
      delete store.data.videos[v.id];
    }
    store.touch();
    if (app.onStorageChanged) app.onStorageChanged();
    U.json(res, 200, { ok: true });
  });

  app.get('/api/usage', async (req, res) => {
    const { user } = A.requireUser(store, req);
    let count = 0;
    let readyBytes = 0;
    let pendingCount = 0;
    let pendingBytes = 0;
    for (const v of Object.values(store.data.videos)) {
      if (v.userId !== user.id) continue;
      if (v.status === 'ready') {
        count += 1;
        readyBytes += v.encryptedSize || 0;
      } else if (v.status === 'shared-only') {
        // 削除したが共有リンクに残している動画。容量には数える
        readyBytes += v.encryptedSize || 0;
      } else {
        pendingCount += 1;
        pendingBytes += F.sizeOf(F.videoPath(dataDir, user.id, v.id));
      }
    }
    const notes = Object.values(store.data.records)
      .filter((r) => r.userId === user.id && !r.deleted);

    let recordBytes = 0;
    for (const r of notes) recordBytes += Math.floor(((r.ct || '').length + (r.iv || '').length) * 3 / 4);
    const used = readyBytes + pendingBytes + recordBytes;
    let diskFree = null;
    try {
      const st = fs.statfsSync(dataDir);
      diskFree = Number(st.bavail) * Number(st.bsize);
    } catch {}
    const userQuota = config.maxUserBytes > 0 ? config.maxUserBytes : 0;
    const totalLimit = config.maxTotalBytes > 0 ? config.maxTotalBytes : 0;
    const totalRoom = totalLimit ? Math.max(0, totalLimit - L.storageUsed(store)) + readyBytes + pendingBytes : 0;
    const caps = [userQuota, totalRoom].filter((n) => n > 0);
    const quota = caps.length ? Math.min(...caps) : 0;
    const limit = quota
      ? (diskFree === null ? quota : Math.min(quota, used + diskFree))
      : (diskFree === null ? null : used + diskFree);

    // サーバーの容量は全アカウントで共有しているので、使用量は全アカウントの合計で見せる（自分の分は mine）
    let allRecordBytes = 0;
    for (const r of Object.values(store.data.records)) {
      if (!r.deleted) allRecordBytes += Math.floor(((r.ct || '').length + (r.iv || '').length) * 3 / 4);
    }
    const allUsed = L.storageUsed(store) + allRecordBytes;
    const roomLimits = [totalLimit, diskFree === null ? 0 : allUsed + diskFree].filter((n) => n > 0);
    const allLimit = roomLimits.length ? Math.min(...roomLimits) : null;

    U.json(res, 200, {
      storage: {
        used: allUsed,
        limit: allLimit,
        limitKind: 'shared',
        mine: used,
        mineLimit: limit,
      },
      videos: { count, bytes: readyBytes },
      pending: { count: pendingCount, bytes: pendingBytes },
      notes: notes.filter((r) => r.type === 'note').length,
      events: notes.filter((r) => r.type === 'event').length,
      shares: Object.values(store.data.shares).filter((s) => s.userId === user.id).length,
      maxVideoBytes: config.maxVideoBytes,
      maxUserBytes: config.maxUserBytes || null,
    });
  });
}

// 動画データの送受信に使う速い入り口（無ければ null）
function mediaUrl(config) {
  return /^https:\/\/[^/]+$/.test(config.mediaBaseUrl || '') ? config.mediaBaseUrl : null;
}

function usedBytes(store, userId) {
  let total = 0;
  for (const v of Object.values(store.data.videos)) {
    if (v.userId !== userId) continue;
    total += v.encryptedSize || 0;
  }
  return total;
}

function ownedVideo(store, user, id) {
  const v = store.data.videos[id];
  if (!v || v.userId !== user.id || v.status === 'shared-only') U.fail(404, 'not_found', '動画が見つかりません');
  return v;
}

function publicVideo(store, v) {
  const { shareVideoIds } = require('./share');
  const shares = Object.values(store.data.shares).filter((s) => !s.revoked && shareVideoIds(s).includes(v.id));
  return {
    id: v.id,
    meta: v.meta,
    wrappedKey: v.wrappedKey,
    chunkSize: v.chunkSize,
    totalSize: v.totalSize,
    chunks: v.chunks,
    nonce: v.nonce,
    encryptedSize: v.encryptedSize,
    thumb: v.thumb || null,
    createdAt: v.createdAt,
    shareCount: shares.length,
  };
}

function streamEncrypted(app, req, res, userId, v) {
  const file = F.videoPath(app.dataDir, userId, v.id);
  const size = F.sizeOf(file);
  if (!size) U.fail(404, 'no_data', 'データがありません');
  if (app.traffic) app.traffic.requireOpen();

  const range = req.headers.range;
  let start = 0;
  let end = size - 1;
  let status = 200;
  if (range) {
    const m = /^bytes=(\d*)-(\d*)$/.exec(String(range).trim());
    if (!m) U.fail(416, 'bad_range', 'Range が不正です');
    if (m[1] === '' && m[2] === '') U.fail(416, 'bad_range', 'Range が不正です');
    if (m[1] === '') { start = Math.max(0, size - Number(m[2])); }
    else {
      start = Number(m[1]);
      if (m[2] !== '') end = Math.min(size - 1, Number(m[2]));
    }
    if (start > end || start >= size) {
      U.send(res, 416, { 'content-range': `bytes */${size}` }, null);
      return;
    }
    status = 206;
  }

  const headers = {
    'content-type': 'application/octet-stream',
    'content-length': String(end - start + 1),
    'accept-ranges': 'bytes',
    'cache-control': 'no-store',
    'x-chunk-size': String(v.chunkSize),
    'x-total-size': String(v.totalSize),
  };
  if (status === 206) headers['content-range'] = `bytes ${start}-${end}/${size}`;

  res.writeHead(status, Object.assign({}, U.CORS_HEADERS, headers));
  if (req.method === 'HEAD') return res.end();

  const stream = fs.createReadStream(file, { start, end });
  stream.on('error', () => { try { res.destroy(); } catch {} });
  res.once('close', () => stream.destroy());
  const startedAt = Date.now();
  const length = end - start + 1;
  if (length >= 512 * 1024) {
    res.on('close', () => {
      const ms = Math.max(1, Date.now() - startedAt);
      const sent = res.writableFinished ? length : '途中で切断';
      const rate = res.writableFinished ? `${(length / 1024 / 1024 / (ms / 1000)).toFixed(2)} MB/s` : '-';
      console.log(`[stream] ${typeof sent === 'number' ? `${(sent / 1024 / 1024).toFixed(1)}MB` : sent} ${(ms / 1000).toFixed(1)}s ${rate}`);
    });
  }
  stream.pipe(res);
}

module.exports = { register, streamEncrypted, publicVideo, TAG_BYTES };
