'use strict';

const U = require('../lib/util');
const A = require('../lib/auth');

const TYPES = new Set(['note', 'event']);
const MAX_CT_CHARS = 512 * 1024;
const MAX_RECORDS_PER_USER = 20000;

function register(app) {
  const { store } = app;

  app.get('/api/records', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const since = Number(ctx.query.get('since') || 0);
    const type = ctx.query.get('type');
    const items = [];
    for (const r of Object.values(store.data.records)) {
      if (r.userId !== user.id) continue;
      if (type && r.type !== type) continue;
      if (since && r.updatedAt <= since) continue;
      items.push(publicRecord(r));
    }
    items.sort((a, b) => a.updatedAt - b.updatedAt);
    U.json(res, 200, { items, serverTime: Date.now() });
  });

  app.put('/api/records/:id', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const id = ctx.params.id;
    if (!/^[A-Za-z0-9_-]{8,64}$/.test(id)) U.fail(400, 'bad_id', 'ID が不正です');

    const body = await U.readJson(req, MAX_CT_CHARS + 8192);
    const type = String(body.type || '');
    if (!TYPES.has(type)) U.fail(400, 'bad_type', 'type は note か event です');
    const sealed = U.checkSealed(body, 'record', MAX_CT_CHARS);

    const existing = store.data.records[id];
    if (existing && existing.userId !== user.id) U.fail(403, 'forbidden', '他のユーザーのデータです');
    if (!existing) {
      const count = Object.values(store.data.records).filter((r) => r.userId === user.id && !r.deleted).length;
      if (count >= MAX_RECORDS_PER_USER) U.fail(409, 'quota', '保存できる件数の上限に達しました');
    }

    const updatedAt = Date.now();
    store.data.records[id] = {
      id,
      userId: user.id,
      type,
      iv: sealed.iv,
      ct: sealed.ct,
      updatedAt,
      createdAt: existing ? existing.createdAt : updatedAt,
      deleted: false,
    };
    store.touch();
    U.json(res, 200, { item: publicRecord(store.data.records[id]) });
  });

  app.delete('/api/records/:id', async (req, res, ctx) => {
    const { user } = A.requireUser(store, req);
    const r = store.data.records[ctx.params.id];
    if (!r || r.userId !== user.id) U.fail(404, 'not_found', '見つかりません');
    // 墓標は残さずその場で完全に消す（アプリは毎回全件を取り直すので同期に困らない）
    delete store.data.records[r.id];
    store.touch();
    U.json(res, 200, { ok: true, item: publicRecord({ ...r, iv: '', ct: '', updatedAt: Date.now(), deleted: true }) });
  });
}

function publicRecord(r) {
  return {
    id: r.id,
    type: r.type,
    iv: r.iv,
    ct: r.ct,
    updatedAt: r.updatedAt,
    createdAt: r.createdAt,
    deleted: !!r.deleted,
  };
}

module.exports = { register };
