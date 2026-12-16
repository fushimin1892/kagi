'use strict';

const U = require('../lib/util');
const A = require('../lib/auth');
const F = require('../lib/files');
const { streamEncrypted } = require('./videos');

const MAX_SHARES_PER_VIDEO = 20;
const MAX_VIDEOS_PER_SHARE = 50;

function register(app) {
  const { store } = app;

  let scrubbed = 0;
  for (const s of Object.values(store.data.shares || {})) {
    if (Object.prototype.hasOwnProperty.call(s, 'label')) { delete s.label; scrubbed++; }
  }
  if (scrubbed) { store.touch(); console.log(`[share] 平文の共有メモ ${scrubbed} 件を消しました`); }

  function readKdf(body) {
    const kdf = body.kdf || {};
    const salt = String(kdf.salt || '');
    const iterations = Number(kdf.iterations || 0);
    if (!/^[A-Za-z0-9+/=_-]{16,64}$/.test(salt)) U.fail(400, 'bad_salt', 'salt が不正です');
    if (!Number.isInteger(iterations) || iterations < 50000 || iterations > 2000000) {
      U.fail(400, 'bad_iterations', 'iterations が不正です');
    }
    return { salt, iterations };
  }

  function readLimits(body) {
    const hours = Number(body.expiresInHours);
    const expiresAt = Number.isFinite(hours) && hours > 0
      ? Date.now() + Math.min(hours, 24 * 365) * 3600 * 1000
      : null;
    const maxViews = Number.isInteger(body.maxViews) && body.maxViews > 0
      ? Math.min(body.maxViews, 100000)
      : null;
    return { expiresAt, maxViews };
  }

  function ownedReady(user, videoId) {
    const v = store.data.videos[videoId];
    if (!v || v.userId !== user.id || v.status !== 'ready') U.fail(404, 'not_found', '動画が見つかりません');
    return v;
  }

  function checkShareCount(videoId) {
    const count = Object.values(store.data.shares).filter((s) => shareVideoIds(s).includes(videoId)).length;
    if (count >= MAX_SHARES_PER_VIDEO) {
      U.fail(409, 'too_many_shares', 'この動画の共有リンクが多すぎます。古いものを削除してください。');
    }
  }

  function createShare(req, res, user, fields) {
    const token = U.randomToken(16);
    store.data.shares[token] = Object.assign({
      token,
      userId: user.id,
      views: 0,
      revoked: false,
      createdAt: Date.now(),
    }, fields);
    store.touch();
    U.json(res, 201, {
      share: publicShare(store.data.shares[token]),
      urlBase: `${app.baseUrl(req)}/s/${token}`,
    });
  }

  app.post('/api/videos/:id/share', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const v = ownedReady(user, ctx.params.id);
    const body = await U.readJson(req, 32 * 1024);
    const wrappedKey = U.checkSealed(body.wrappedKey, 'wrappedKey', 2048);
    const nameCt = body.nameCt ? U.checkSealed(body.nameCt, 'nameCt', 8192) : null;
    const kdf = readKdf(body);
    checkShareCount(v.id);
    createShare(req, res, user, Object.assign({
      videoId: v.id,
      wrappedKey,
      nameCt,
      kdf,
      labelCt: body.labelCt ? U.checkSealed(body.labelCt, 'labelCt', 1024) : null,
      // リンクの「#」以降の秘密を、持ち主の鍵で暗号化したもの（サーバーには読めない）
      secretCt: body.secretCt ? U.checkSealed(body.secretCt, 'secretCt', 1024) : null,
    }, readLimits(body)));
  });

  app.post('/api/shares', async (req, res) => {
    const { user } = A.requireUser(store, req);
    const body = await U.readJson(req, 512 * 1024);
    const list = Array.isArray(body.items) ? body.items : [];
    if (!list.length) U.fail(400, 'no_items', '共有する動画を選んでください');
    if (list.length > MAX_VIDEOS_PER_SHARE) {
      U.fail(400, 'too_many_items', `1 つのリンクにまとめられるのは ${MAX_VIDEOS_PER_SHARE} 本までです`);
    }
    const kdf = readKdf(body);
    const items = [];
    const seen = new Set();
    for (const raw of list) {
      const videoId = String((raw && raw.videoId) || '');
      if (seen.has(videoId)) continue;
      seen.add(videoId);
      ownedReady(user, videoId);
      checkShareCount(videoId);
      items.push({
        videoId,
        wrappedKey: U.checkSealed(raw.wrappedKey, 'wrappedKey', 2048),
        nameCt: raw.nameCt ? U.checkSealed(raw.nameCt, 'nameCt', 8192) : null,
      });
    }
    createShare(req, res, user, Object.assign({
      items,
      kdf,
      labelCt: body.labelCt ? U.checkSealed(body.labelCt, 'labelCt', 1024) : null,
      // リンクの「#」以降の秘密を、持ち主の鍵で暗号化したもの（サーバーには読めない）
      secretCt: body.secretCt ? U.checkSealed(body.secretCt, 'secretCt', 1024) : null,
    }, readLimits(body)));
  });

  app.get('/api/shares', async (req, res) => {
    const { user } = A.requireUser(store, req);
    const items = Object.values(store.data.shares)
      .filter((s) => s.userId === user.id)
      .map((s) => {
        const ids = shareVideoIds(s);
        return Object.assign(publicShare(s), {
          videoId: ids[0] || null,
          videoIds: ids,
          urlBase: `${app.baseUrl(req)}/s/${s.token}`,
        });
      })
      .sort((a, b) => b.createdAt - a.createdAt);
    U.json(res, 200, { items });
  });

  // 前の版で作ったリンクの秘密を、あとから（暗号化して）預ける。持ち主だけ
  app.put('/api/shares/:token/secret', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const s = store.data.shares[ctx.params.token];
    if (!s || s.userId !== user.id) U.fail(404, 'not_found', '共有リンクが見つかりません');
    const body = await U.readJson(req, 8192);
    if (!s.secretCt) {
      s.secretCt = U.checkSealed(body.secretCt, 'secretCt', 1024);
      store.touch();
    }
    U.json(res, 200, { ok: true });
  });

  app.delete('/api/shares/:token', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const s = store.data.shares[ctx.params.token];
    if (!s || s.userId !== user.id) U.fail(404, 'not_found', '共有リンクが見つかりません');
    delete store.data.shares[ctx.params.token];
    dropUnsharedVideos(app);
    store.touch();
    U.json(res, 200, { ok: true });
  });

  app.get('/s/:token', async (req, res, ctx) => {
    const html = app.renderTemplate('share.html', { TOKEN: U.escapeHtml(ctx.params.token), BASE: U.escapeHtml(app.baseUrl(req)) });
    app.sendHtml(req, res, 200, html, { 'cache-control': 'no-store', 'referrer-policy': 'no-referrer' });
  });

  app.get('/api/s/:token', async (req, res, ctx) => {
    const { share, entries } = liveShare(store, ctx.params.token);
    const items = entries.map(({ item, video }) => ({
      wrappedKey: item.wrappedKey,
      nameCt: item.nameCt,
      chunkSize: video.chunkSize,
      totalSize: video.totalSize,
      chunks: video.chunks,
      nonce: video.nonce,
      encryptedSize: video.encryptedSize,
    }));
    U.json(res, 200, Object.assign({}, items[0], {
      kdf: share.kdf,
      items,
      expiresAt: share.expiresAt,
      viewsLeft: share.maxViews ? Math.max(0, share.maxViews - share.views) : null,
      createdAt: share.createdAt,
    }));
  });

  app.get('/api/s/:token/data', async (req, res, ctx) => {
    const { share, entries } = liveShare(store, ctx.params.token, { forTicket: true });
    const ticket = ctx.query.get('t') || '';
    const until = ticket && share.tickets ? share.tickets[U.sha256hex(ticket)] : 0;
    if (!until || until < Date.now()) {
      U.fail(403, 'need_ticket', '閲覧の手続きが済んでいません。ページを開き直してください。');
    }
    const index = Number(ctx.query.get('i') || 0);
    if (!Number.isInteger(index) || index < 0 || index >= entries.length) {
      U.fail(404, 'not_found', '動画が見つかりません');
    }
    streamEncrypted(app, req, res, share.userId, entries[index].video);
  });

  app.post('/api/s/:token/hit', async (req, res, ctx) => {
    const { share } = liveShare(store, ctx.params.token);
    const now = Date.now();
    // 何回見られたかだけ数え（閲覧回数の上限のため）、いつ見られたかは残さない
    share.views += 1;

    const tickets = {};
    for (const [hash, until] of Object.entries(share.tickets || {})) {
      if (until > now) tickets[hash] = until;
    }
    const ticket = U.randomToken(24);
    tickets[U.sha256hex(ticket)] = now + TICKET_TTL_MS;
    const kept = Object.entries(tickets).sort((a, b) => b[1] - a[1]).slice(0, MAX_TICKETS);
    share.tickets = Object.fromEntries(kept);
    store.touch();

    U.json(res, 200, {
      ok: true,
      ticket,
      ticketExpiresAt: now + TICKET_TTL_MS,
      viewsLeft: share.maxViews ? Math.max(0, share.maxViews - share.views) : null,
    });
  });
}

const TICKET_TTL_MS = 6 * 60 * 60 * 1000;
const MAX_TICKETS = 200;

function shareItems(s) {
  if (Array.isArray(s.items)) return s.items;
  return [{ videoId: s.videoId, wrappedKey: s.wrappedKey, nameCt: s.nameCt }];
}

function shareVideoIds(s) {
  return shareItems(s).map((i) => i.videoId);
}

function liveShare(store, token, opts) {
  const forTicket = !!(opts && opts.forTicket);
  const share = store.data.shares[token];
  if (!share || share.revoked) U.fail(404, 'not_found', 'このリンクは存在しないか、削除されています');
  if (share.expiresAt && share.expiresAt <= Date.now()) U.fail(410, 'expired', 'このリンクは有効期限が切れています');
  if (!forTicket) {
    if (share.maxViews && share.views >= share.maxViews) U.fail(410, 'view_limit', 'このリンクは閲覧回数の上限に達しました');
  }
  const entries = [];
  for (const item of shareItems(share)) {
    const video = store.data.videos[item.videoId];
    if (video && (video.status === 'ready' || video.status === SHARED_ONLY)) entries.push({ item, video });
  }
  if (!entries.length) U.fail(404, 'not_found', '動画が削除されています');
  return { share, entries };
}

// 持ち主が削除した動画でも、共有リンクに入っている間はリンクから見られるように残す（持ち主の一覧には出さない）。
// その動画を入れたリンクがすべて消えたら dropUnsharedVideos で本当に消す
const SHARED_ONLY = 'shared-only';

function isShared(store, videoId) {
  return Object.values(store.data.shares).some((s) => shareVideoIds(s).includes(videoId));
}

/// 削除済み（共有リンクだけに残っている）動画のうち、もうどのリンクにも入っていないものを消す
function dropUnsharedVideos(app) {
  const { store } = app;
  let removed = 0;
  for (const [id, v] of Object.entries(store.data.videos)) {
    if (v.status !== SHARED_ONLY || isShared(store, id)) continue;
    F.removeFile(F.videoPath(app.dataDir, v.userId, v.id));
    delete store.data.videos[id];
    removed += 1;
  }
  if (removed) {
    store.touch();
    if (app.onStorageChanged) app.onStorageChanged();
  }
  return removed;
}

function publicShare(s) {
  return {
    token: s.token,
    labelCt: s.labelCt || null,
    secretCt: s.secretCt || null,
    expiresAt: s.expiresAt,
    maxViews: s.maxViews,
    views: s.views,
    createdAt: s.createdAt,
    revoked: !!s.revoked,
  };
}

module.exports = { register, shareVideoIds, isShared, dropUnsharedVideos, SHARED_ONLY };
