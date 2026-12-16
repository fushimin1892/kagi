'use strict';

const crypto = require('node:crypto');

class HttpError extends Error {
  constructor(status, code, message) {
    super(message || code);
    this.status = status;
    this.code = code;
  }
}

function fail(status, code, message) {
  throw new HttpError(status, code, message);
}

const CORS_HEADERS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET,POST,PUT,DELETE,OPTIONS',
  // range: 動画データを速い入り口（別のアドレス）から範囲指定で取るため
  'access-control-allow-headers': 'content-type,authorization,x-chunk-index,range,x-kagi-pow',
  'access-control-expose-headers': 'content-range,content-length,accept-ranges',
  'access-control-max-age': '86400',
};

function send(res, status, headers, body) {
  if (res.writableEnded) return;
  res.writeHead(status, Object.assign({}, CORS_HEADERS, headers));
  if (body === undefined || body === null) res.end();
  else res.end(body);
}

// 通信量の偽装: API の応答の大きさを段（1KB, 2KB, 4KB … 64KB、その先は 64KB ごと）にそろえ、
// 大きさから「何をしたか」を推し量られにくくする。足すのは読み捨ての乱数（_p）。
// 足した分は月の転送量に数えない（res.kagiPadBytes。管理画面の合計は変わらない）
function padTarget(n) {
  if (n <= 1024) return 1024;
  if (n <= 65536) return 2 ** Math.ceil(Math.log2(n));
  return Math.ceil(n / 65536) * 65536;
}

/** @param {any} res @param {any} obj */
function padded(res, obj) {
  const plain = JSON.stringify(obj);
  if (!res.kagiPad || !obj || typeof obj !== 'object' || Array.isArray(obj)) return Buffer.from(plain, 'utf8');
  const base = Buffer.byteLength(JSON.stringify(Object.assign({}, obj, { _p: '' })), 'utf8');
  const fill = padTarget(base) - base;
  const noise = crypto.randomBytes(Math.ceil((fill * 3) / 4) + 3).toString('base64url').slice(0, fill);
  const body = Buffer.from(JSON.stringify(Object.assign({}, obj, { _p: noise })), 'utf8');
  res.kagiPadBytes = (res.kagiPadBytes || 0) + (body.length - Buffer.byteLength(plain, 'utf8'));
  return body;
}

function json(res, status, obj) {
  const body = padded(res, obj);
  send(res, status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': String(body.length),
    'cache-control': 'no-store',
  }, body);
}

function readBody(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (c) => {
      total += c.length;
      if (total > limit) {
        reject(new HttpError(413, 'payload_too_large', 'データが大きすぎます'));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

async function readJson(req, limit) {
  const buf = await readBody(req, limit || 1024 * 1024);
  if (buf.length === 0) return {};
  try {
    const value = JSON.parse(buf.toString('utf8'));
    if (!value || typeof value !== 'object' || Array.isArray(value)) {
      fail(400, 'bad_json', 'JSON オブジェクトを送信してください');
    }
    return value;
  } catch {
    fail(400, 'bad_json', 'JSON を解釈できません');
  }
}

function b64url(buf) {
  return Buffer.from(buf).toString('base64')
    .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function fromB64url(str) {
  const s = String(str).replace(/-/g, '+').replace(/_/g, '/');
  return Buffer.from(s, 'base64');
}

function randomToken(bytes) {
  return b64url(crypto.randomBytes(bytes || 32));
}

function sha256hex(input) {
  return crypto.createHash('sha256').update(input).digest('hex');
}

// メモリの中で数えるときの名札。メールアドレスをそのまま置かない（鍵は起動のたびに作り直す）
const MEMORY_KEY = crypto.randomBytes(32);
function memoryKey(value) {
  return crypto.createHmac('sha256', MEMORY_KEY).update(String(value)).digest('base64');
}

function safeEqual(a, b) {
  const ba = Buffer.from(String(a));
  const bb = Buffer.from(String(b));
  if (ba.length !== bb.length) return false;
  return crypto.timingSafeEqual(ba, bb);
}

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

function normEmail(email) {
  return String(email || '').trim().toLowerCase();
}

// メールアドレスなしの匿名アカウントの ID（端末で作る乱数。k と 26 文字の base32、130 ビット）
const ANON_ID_RE = /^k[a-z2-7]{26}$/;
function isAnonId(id) {
  return ANON_ID_RE.test(normEmail(id));
}

function isEmail(email) {
  const e = normEmail(email);
  return e.length >= 5 && e.length <= 254 && EMAIL_RE.test(e);
}

function checkSealed(value, name, maxCtChars) {
  if (!value || typeof value !== 'object') fail(400, 'bad_field', `${name} が不正です`);
  const iv = value.iv;
  const ct = value.ct;
  if (typeof iv !== 'string' || iv.length < 8 || iv.length > 64) fail(400, 'bad_field', `${name}.iv が不正です`);
  if (typeof ct !== 'string' || ct.length < 8) fail(400, 'bad_field', `${name}.ct が不正です`);
  if (ct.length > (maxCtChars || 4 * 1024 * 1024)) fail(400, 'bad_field', `${name}.ct が大きすぎます`);
  return { iv, ct };
}

function nowIso() {
  return new Date().toISOString();
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => (
    { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]
  ));
}

module.exports = {
  HttpError, fail, send, json, readBody, readJson, padTarget,
  b64url, fromB64url, randomToken, sha256hex, safeEqual, memoryKey,
  normEmail, isEmail, isAnonId, checkSealed, nowIso, escapeHtml, CORS_HEADERS,
};
