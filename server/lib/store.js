'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

// 保存ファイルは AES-256-GCM で暗号化して置く（中身は、もともと端末で暗号化されたもの・印・日付だけ）。
// 鍵はデータの置き場所とは別の所（/etc/kagi/store.key、root だけが読める）に置き、
// systemd が起動のときだけ Kagi に渡す（LoadCredential）。データのフォルダだけが漏れても読めない
const ENC = 'kagi-enc-v1';

/** 鍵（32 バイト）を探す。KAGI_STORE_KEY_FILE があればそれだけを見る（空なら暗号化しない） */
function loadStoreKey() {
  const env = process.env.KAGI_STORE_KEY_FILE;
  const candidates = env !== undefined
    ? (env ? [env] : [])
    : [process.env.CREDENTIALS_DIRECTORY && path.join(process.env.CREDENTIALS_DIRECTORY, 'store-key'), '/etc/kagi/store.key'];
  for (const file of candidates.filter(Boolean)) {
    let raw;
    try { raw = fs.readFileSync(file); } catch { continue; }
    const key = raw.length === 32 ? raw : Buffer.from(raw.toString('utf8').trim(), 'base64');
    if (key.length === 32) return key;
    throw new Error(`保存の鍵の形が正しくありません: ${file}`);
  }
  return null;
}

/** @param {Buffer} key @param {string} name @param {string} text */
function sealText(key, name, text) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);
  // ファイル名も確かめる（別のファイルと入れ替えられても気づく）
  cipher.setAAD(Buffer.from(name, 'utf8'));
  const ct = Buffer.concat([cipher.update(text, 'utf8'), cipher.final()]);
  return JSON.stringify({
    kagi: ENC,
    iv: iv.toString('base64'),
    ct: ct.toString('base64'),
    tag: cipher.getAuthTag().toString('base64'),
  }) + '\n';
}

/** @param {Buffer|null} key @param {string} name @param {any} box */
function openBox(key, name, box) {
  if (!key) throw new Error(`${name} は暗号化されていますが、鍵が見つかりません（/etc/kagi/store.key）`);
  const decipher = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(box.iv, 'base64'));
  decipher.setAAD(Buffer.from(name, 'utf8'));
  decipher.setAuthTag(Buffer.from(box.tag, 'base64'));
  return Buffer.concat([decipher.update(Buffer.from(box.ct, 'base64')), decipher.final()]).toString('utf8');
}

const isSealed = (v) => !!v && typeof v === 'object' && v.kagi === ENC && typeof v.ct === 'string';

const EMPTY = {
  version: 1,
  users: {},
  sessions: {},
  records: {},
  videos: {},
  shares: {},
};

// 保存先のファイル。メモと予定は、メモリ上では records にまとめたまま、保存時に type で振り分ける
const FILES = {
  users: 'users.json',
  notes: 'notes.json',
  events: 'events.json',
  sessions: 'devices.json',
  videos: 'videos.json',
  shares: 'shares.json',
  supportRequests: 'support.json',
  adminPins: 'admin.json',
  adminPasskeys: 'admin-passkeys.json',
  adminRecovery: 'admin-recovery.json',
  relay: 'relay.json',
};
// version や、上に無いコレクションはここへ
const META_FILE = 'meta.json';
const LEGACY_FILE = 'db.json';

const isObject = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
const clone = (v) => JSON.parse(JSON.stringify(v));

function readJson(file, key = null) {
  let value;
  try {
    value = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (err) {
    if (err.code === 'ENOENT') return undefined;
    throw err;
  }
  return isSealed(value) ? JSON.parse(openBox(key, path.basename(file), value)) : value;
}

function validate(data) {
  if (!isObject(data) || data.version !== 1) {
    throw new Error('Unsupported or invalid database structure');
  }
  for (const key of Object.keys(EMPTY).filter((k) => k !== 'version')) {
    if (!isObject(data[key])) throw new Error(`Invalid database collection: ${key}`);
  }
}

// 分けて保存したファイルを、メモリ上の 1 つの形に組み立てる。何も無ければ null
function readSplit(dir, storeKey = null) {
  const meta = readJson(path.join(dir, META_FILE), storeKey);
  const parts = {};
  for (const [key, name] of Object.entries(FILES)) parts[key] = readJson(path.join(dir, name), storeKey);
  if (meta === undefined && Object.values(parts).every((v) => v === undefined)) return null;

  for (const [key, v] of Object.entries(parts)) {
    if (v !== undefined && !isObject(v)) throw new Error(`Invalid database file: ${FILES[key]}`);
  }
  if (meta !== undefined && !isObject(meta)) throw new Error(`Invalid database file: ${META_FILE}`);

  const { notes = {}, events = {}, ...rest } = parts;
  const data = { ...(meta || { version: 1 }), records: { ...notes, ...events } };
  for (const [key, v] of Object.entries(rest)) {
    if (v !== undefined) data[key] = v;
    else if (EMPTY[key] !== undefined) data[key] = clone(EMPTY[key]);
  }
  validate(data);
  return data;
}

// メモリ上の形を、ファイル名 → 中身 に分ける
function splitData(data) {
  const out = {};
  const notes = {};
  const events = {};
  for (const [id, r] of Object.entries(data.records || {})) {
    if (r && r.type === 'event') events[id] = r;
    else notes[id] = r;
  }
  out[FILES.notes] = notes;
  out[FILES.events] = events;
  const meta = {};
  for (const [key, v] of Object.entries(data)) {
    if (key === 'records') continue;
    if (FILES[key]) out[FILES[key]] = v;
    else meta[key] = v;
  }
  out[META_FILE] = meta;
  return out;
}

class Store {
  /** @param {string} dir @param {Buffer|null} [key] */
  constructor(dir, key = loadStoreKey()) {
    this.dir = dir;
    this.key = key;
    this.data = null;
    this._timer = null;
    this._writing = false;
    this._dirty = false;
    this._written = new Map();
  }

  // 保存に使うファイル名の一覧（以前の db.json も含む）
  static fileNames() {
    return [META_FILE, ...Object.values(FILES), LEGACY_FILE];
  }

  // 保存ファイルが 1 つでもあるか（分割後の形・以前の db.json のどちらでも）
  static exists(dir) {
    return Store.fileNames().some((name) => fs.existsSync(path.join(dir, name)));
  }

  // 分けたファイルをまとめて 1 つの形で読む（確認用ツール向け・読むだけ）
  static readAll(dir) {
    const key = loadStoreKey();
    const split = readSplit(dir, key);
    if (split) return split;
    const legacy = readJson(path.join(dir, LEGACY_FILE), key);
    return legacy === undefined ? null : legacy;
  }

  // 分けたファイルの中身を全部つなげた文字列（「平文が混じっていないか」の確認用）
  static readAllText(dir) {
    return Store.fileNames()
      .map((name) => { try { return fs.readFileSync(path.join(dir, name), 'utf8'); } catch { return ''; } })
      .join('\n');
  }

  load() {
    let migrate = false;
    try {
      let data = readSplit(this.dir, this.key);
      if (!data) {
        const legacy = readJson(path.join(this.dir, LEGACY_FILE), this.key);
        if (legacy !== undefined) {
          validate(legacy);
          data = legacy;
          migrate = true;
        }
      }
      this.data = data || clone(EMPTY);
    } catch (err) {
      throw new Error('データベースを読めないため起動を停止しました。原本を保持してバックアップから復旧してください。', { cause: err });
    }
    for (const key of Object.keys(EMPTY)) {
      if (this.data[key] === undefined) this.data[key] = clone(EMPTY[key]);
    }
    // 鍵があるのに暗号化されていないファイルが残っていれば、すぐ暗号化して書き直す
    if (!migrate && this.key && this.hasPlainFiles()) {
      this.flushSync();
      if (this._dirty) throw new Error('保存ファイルの暗号化に失敗したため起動を停止しました。');
    }
    if (migrate) {
      // 以前の 1 ファイル形式から移す。書き終えてから元の db.json を脇へよける
      this.flushSync();
      if (this._dirty) throw new Error('データベースの分割保存に失敗したため起動を停止しました。db.json はそのまま残しています。');
      fs.renameSync(path.join(this.dir, LEGACY_FILE), path.join(this.dir, `${LEGACY_FILE}.migrated`));
    }
    return this.data;
  }

  /** 暗号化されていない保存ファイルがあるか */
  hasPlainFiles() {
    return [META_FILE, ...Object.values(FILES)].some((name) => {
      try {
        return !isSealed(JSON.parse(fs.readFileSync(path.join(this.dir, name), 'utf8')));
      } catch {
        return false;
      }
    });
  }

  touch() {
    this._dirty = true;
    this._schedule(120);
  }

  _schedule(ms) {
    if (this._timer) return;
    this._timer = setTimeout(() => {
      this._timer = null;
      this.flush();
    }, ms);
    if (this._timer.unref) this._timer.unref();
  }

  flush() {
    if (!this._dirty || this._writing) return;
    this._writing = true;
    this._dirty = false;
    try {
      fs.mkdirSync(this.dir, { recursive: true });
      for (const [name, value] of Object.entries(splitData(this.data))) {
        const text = JSON.stringify(value, null, 2) + '\n';
        // 変わったファイルだけ書き直す
        if (this._written.get(name) === text) continue;
        const file = path.join(this.dir, name);
        const tmp = `${file}.tmp`;
        fs.writeFileSync(tmp, this.key ? sealText(this.key, name, text) : text, 'utf8');
        fs.renameSync(tmp, file);
        this._written.set(name, text);
      }
    } catch (err) {
      this._dirty = true;
      console.error('[store] 保存に失敗:', err.message);
      // 一時的な失敗（ほかのプログラムが読んでいる間など）なら、次の変更を待たずに保存し直す
      this._schedule(1000);
    } finally {
      this._writing = false;
    }
  }

  flushSync() {
    if (this._timer) { clearTimeout(this._timer); this._timer = null; }
    this._dirty = true;
    this.flush();
  }
}

module.exports = { Store, FILES, loadStoreKey, sealText, openBox, isSealed };
