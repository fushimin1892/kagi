'use strict';

// 隠しページの「秘密のチャット」の中継。サーバーは暗号文を預かって相手に渡すだけで、
// 誰と誰の会話かは記録しない（受け箱にアカウントを結び付けない・アクセスログにも残さない）。
// 中継はログインの印（トークン）を受け取らない。アカウントと受け箱を、サーバーからも結び付けられないようにする。
// 受け箱の中身は、受け箱の鍵を持つ人だけが受け取れる。作れる数は、接続元ごとの回数でしぼる（lib/ratelimit.js）
// 受け取られたメッセージはすぐ消し、受け取られないものも 7 日で消す。

const U = require('../lib/util');
const L = require('../lib/limits');
const pow = require('../lib/pow');

const ID_RE = /^[A-Za-z0-9_-]{16,64}$/;
const KEY_RE = /^[A-Za-z0-9_-]{16,128}$/;
const MAX_MSG_CHARS = 64 * 1024;
const MAX_PENDING = 500;
// 受け取られていない分の合計の上限（画像は 30KB ずつに分けて届くので、数枚分は入るように）
const MAX_BOX_CHARS = 16 * 1024 * 1024;
const MAX_BOXES = 20000;
const MAX_INVITES = 5000;
const MSG_TTL_MS = 7 * 24 * 60 * 60 * 1000;
const INVITE_TTL_MS = 24 * 60 * 60 * 1000;
// アプリは 10 時間シークレットチャットを使わないと、端末の会話をすべて消す。
// 中継も、11 時間だれも受け取りに来ない受け箱は、中身ごと消す
const BOX_IDLE_MS = 11 * 60 * 60 * 1000;
const SWEEP_EVERY_MS = 10 * 60 * 1000;

function register(app) {
  const { store } = app;
  const relay = () => {
    if (!store.data.relay) store.data.relay = { boxes: {}, invites: {} };
    return store.data.relay;
  };
  const checkId = (id) => { if (!ID_RE.test(String(id || ''))) U.fail(400, 'bad_id', 'ID が不正です'); return String(id); };
  // 自分で持っているものだけを見る。__defineGetter__ のような ID で共通のオブジェクトに届かないようにする
  const own = (map, id) => (Object.hasOwn(map, id) ? map[id] : undefined);
  const keyHash = (key) => {
    if (!KEY_RE.test(String(key || ''))) U.fail(400, 'bad_key', '鍵が不正です');
    return U.sha256hex(`kagi-relay|${key}`);
  };
  const ownBox = (id, key) => {
    const box = own(relay().boxes, checkId(id));
    if (!box || !U.safeEqual(box.keyHash, keyHash(key))) U.fail(404, 'not_found', '見つかりません');
    return box;
  };

  // 受け箱を作る（中身を受け取るための鍵はハッシュだけ持つ）
  app.post('/api/relay/boxes', async (req, res) => {
    // ログイン無しで作れるので、作業量の証明を求める（接続元は覚えない）
    pow.require(req, 'relay', Number(app.config.powBits) || 0);
    const body = await U.readJson(req, 4096);
    const id = checkId(body.id);
    const r = relay();
    if (own(r.boxes, id)) U.fail(409, 'exists', 'すでにあります');
    if (Object.keys(r.boxes).length >= MAX_BOXES) U.fail(503, 'full', 'いまは作れません');
    r.boxes[id] = { keyHash: keyHash(body.key), msgs: [], touchedAt: Date.now() };
    store.touch();
    U.json(res, 201, { ok: true });
  });

  // 相手の受け箱へ送る（受け箱の ID を知っている＝会話の相手だけが送れる）
  app.post('/api/relay/boxes/:id/send', async (req, res, ctx) => {
    const box = own(relay().boxes, checkId(ctx.params.id));
    if (!box) U.fail(404, 'gone', '相手はこの会話を終えました');
    const body = await U.readJson(req, MAX_MSG_CHARS + 4096);
    const sealed = U.checkSealed(body, 'message', MAX_MSG_CHARS);
    // 保存容量の上限（動画とシークレットチャットの合計）を超えるなら預からない
    const limit = Number(app.config.maxTotalBytes) || 0;
    if (limit && L.storageUsed(store) + Math.floor(sealed.ct.length * 3 / 4) > limit) {
      U.fail(507, 'server_full', 'サーバーの保存容量が上限に達したため、いまは送れません。');
    }
    const pending = box.msgs.reduce((n, m) => n + m.ct.length, 0);
    if (box.msgs.length >= MAX_PENDING || pending + sealed.ct.length > MAX_BOX_CHARS) {
      U.fail(429, 'box_full', '相手が受け取るまで、これ以上は送れません');
    }
    box.msgs.push({ id: U.randomToken(9), iv: sealed.iv, ct: sealed.ct, at: Date.now() });
    store.touch();
    U.json(res, 200, { ok: true });
  });

  // 自分の受け箱を見る。ack に入れた ID（受け取り済み）はここで消す
  app.post('/api/relay/boxes/:id/fetch', async (req, res, ctx) => {
    const body = await U.readJson(req, 64 * 1024);
    const box = ownBox(ctx.params.id, body.key);
    const ack = new Set(Array.isArray(body.ack) ? body.ack.map(String) : []);
    const before = box.msgs.length;
    if (ack.size) box.msgs = box.msgs.filter((m) => !ack.has(m.id));
    box.touchedAt = Date.now();
    if (box.msgs.length !== before) store.touch();
    U.json(res, 200, { items: box.msgs.map((m) => ({ id: m.id, iv: m.iv, ct: m.ct })) });
  });

  app.post('/api/relay/boxes/:id/close', async (req, res, ctx) => {
    const body = await U.readJson(req, 4096);
    ownBox(ctx.params.id, body.key);
    delete relay().boxes[ctx.params.id];
    store.touch();
    U.json(res, 200, { ok: true });
  });

  // 招待。作った人の公開鍵と、招待コードの鍵で封をした受け箱の ID を置く
  app.post('/api/relay/invites', async (req, res) => {
    pow.require(req, 'relay', Number(app.config.powBits) || 0);
    const body = await U.readJson(req, 16 * 1024);
    const id = checkId(body.id);
    const r = relay();
    if (own(r.invites, id)) U.fail(409, 'exists', 'すでにあります');
    if (Object.keys(r.invites).length >= MAX_INVITES) U.fail(503, 'full', 'いまは作れません');
    if (typeof body.pub !== 'string' || !/^[A-Za-z0-9+/=_-]{40,64}$/.test(body.pub)) U.fail(400, 'bad_pub', '公開鍵が不正です');
    r.invites[id] = {
      pub: body.pub,
      offer: U.checkSealed(body.offer, 'offer', 8192),
      keyHash: keyHash(body.key),
      reply: null,
      createdAt: Date.now(),
    };
    store.touch();
    U.json(res, 201, { ok: true });
  });

  app.post('/api/relay/invites/:id/open', async (req, res, ctx) => {
    const inv = own(relay().invites, checkId(ctx.params.id));
    if (!inv || inv.reply) U.fail(404, 'not_found', 'この招待コードは使えません（使用済みか期限切れです）');
    U.json(res, 200, { pub: inv.pub, offer: inv.offer });
  });

  app.post('/api/relay/invites/:id/reply', async (req, res, ctx) => {
    const inv = own(relay().invites, checkId(ctx.params.id));
    if (!inv || inv.reply) U.fail(404, 'not_found', 'この招待コードは使えません（使用済みか期限切れです）');
    const body = await U.readJson(req, 16 * 1024);
    inv.reply = U.checkSealed(body.reply, 'reply', 8192);
    store.touch();
    U.json(res, 200, { ok: true });
  });

  // 招待した人が返事を受け取る。受け取ったら招待は消す
  app.post('/api/relay/invites/:id/take', async (req, res, ctx) => {
    const body = await U.readJson(req, 4096);
    const id = checkId(ctx.params.id);
    const inv = own(relay().invites, id);
    if (!inv || !U.safeEqual(inv.keyHash, keyHash(body.key))) U.fail(404, 'not_found', '招待が見つかりません（期限切れの可能性があります）');
    if (!inv.reply) return U.json(res, 200, { reply: null });
    const reply = inv.reply;
    delete relay().invites[id];
    store.touch();
    U.json(res, 200, { reply });
  });

  app.post('/api/relay/invites/:id/cancel', async (req, res, ctx) => {
    const body = await U.readJson(req, 4096);
    const id = checkId(ctx.params.id);
    const inv = own(relay().invites, id);
    if (inv && U.safeEqual(inv.keyHash, keyHash(body.key))) {
      delete relay().invites[id];
      store.touch();
    }
    U.json(res, 200, { ok: true });
  });

  const sweep = () => {
    const r = store.data.relay;
    if (!r) return;
    const now = Date.now();
    let changed = false;
    for (const [id, inv] of Object.entries(r.invites)) {
      if (now - inv.createdAt > INVITE_TTL_MS) { delete r.invites[id]; changed = true; }
    }
    for (const [id, box] of Object.entries(r.boxes)) {
      const kept = box.msgs.filter((m) => now - m.at <= MSG_TTL_MS);
      if (kept.length !== box.msgs.length) { box.msgs = kept; changed = true; }
      if (now - box.touchedAt > BOX_IDLE_MS) { delete r.boxes[id]; changed = true; }
    }
    if (changed) store.touch();
  };
  sweep();
  setInterval(sweep, SWEEP_EVERY_MS).unref();
}

module.exports = { register };
