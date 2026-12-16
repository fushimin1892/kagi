'use strict';

// 作業量の証明（プルーフ・オブ・ワーク）。新規登録・シークレットチャットの受け箱づくりなど、
// ログイン無しでできて大量に作られると困る操作の前に、端末に 1〜2 秒ほどの計算をしてもらう。
// これで「誰が（どの IP から）送ったか」を覚えなくても、大量の悪用を防げる。
//
// 1. GET /api/pow?for=register → { challenge, bits }
// 2. 端末は sha256(`${challenge}~${answer}`) の先頭 bits ビットが 0 になる answer を探す
// 3. 操作のときに x-kagi-pow: `${challenge}~${answer}` を付ける
//
// 問題の印（HMAC）の鍵はメモリにだけ置く（再起動で作り直す）。使った問題は期限まで覚えて、二度使わせない
const crypto = require('node:crypto');
const { fail } = require('./util');

// login: ログイン前の重い計算の入り口。ふだんは問題を出さず（0 ビット）、混んでいるときだけ求める（index.js）
const PURPOSES = new Set(['register', 'relay', 'support', 'login']);

// 攻撃を受けたら自動で重くする。用途ごとに、直近 10 分に解かれた回数（誰が解いたかは持たない）が
// ふだんの目安を超えたら、超えた倍数に応じて 1〜4 ビット足す（1 ビットで計算の手間は 2 倍。4 ビットで 16 倍）。
// 落ち着けば、10 分で元に戻る
const WINDOW_MS = 10 * 60 * 1000;
const NORMAL_PER_WINDOW = { register: 30, relay: 300, support: 20, login: 100 };
const MAX_EXTRA_BITS = 4;
const MAX_BITS = 24;
/** @type {Record<string, number[]>} 用途 → 解かれた時刻 */
const solvedAt = { register: [], relay: [], support: [], login: [] };

function recent(purpose, now = Date.now()) {
  const list = solvedAt[purpose].filter((t) => now - t < WINDOW_MS);
  solvedAt[purpose] = list;
  return list.length;
}

/** いまの重さに足すビット数 */
function extraBits(purpose) {
  const normal = NORMAL_PER_WINDOW[purpose] || 30;
  const n = recent(purpose);
  if (n <= normal) return 0;
  return Math.min(MAX_EXTRA_BITS, Math.ceil(Math.log2(n / normal)) + 1);
}
const TTL_MS = 5 * 60 * 1000;
const MAX_USED = 200000;

const secret = crypto.randomBytes(32);
/** @type {Map<string, number>} 使った問題の印 → 期限 */
const used = new Map();

function sign(body) {
  return crypto.createHmac('sha256', secret).update(body).digest('base64url').slice(0, 22);
}

function sweep(now) {
  for (const [nonce, exp] of used) {
    if (exp <= now) used.delete(nonce);
  }
}

/** @param {string} purpose @param {number} bits */
function issue(purpose, bits) {
  if (!PURPOSES.has(purpose)) fail(400, 'bad_purpose', '用途が正しくありません');
  if (bits <= 0) return { challenge: '', bits: 0 };
  bits = Math.min(MAX_BITS, bits + extraBits(purpose));
  const exp = Date.now() + TTL_MS;
  const nonce = crypto.randomBytes(12).toString('base64url');
  const body = `${purpose}.${bits}.${exp}.${nonce}`;
  return { challenge: `${body}.${sign(body)}`, bits };
}

function leadingZeroBits(buf) {
  let n = 0;
  for (const byte of buf) {
    if (byte === 0) { n += 8; continue; }
    n += Math.clz32(byte) - 24;
    break;
  }
  return n;
}

/**
 * 操作の前に確かめる。足りなければ 428 で断る（アプリは問題をもらい直して解き直す）
 * @param {import('http').IncomingMessage} req @param {string} purpose @param {number} bits
 */
function require_(req, purpose, bits) {
  if (bits <= 0) return;
  const header = String(req.headers['x-kagi-pow'] || '');
  const sep = header.lastIndexOf('~');
  const challenge = sep > 0 ? header.slice(0, sep) : '';
  const answer = sep > 0 ? header.slice(sep + 1) : '';
  const parts = challenge.split('.');
  const need = () => fail(428, 'pow_required', '少し計算してからもう一度お試しください（自動で行います）');
  if (parts.length !== 5 || answer.length === 0 || answer.length > 32) need();
  const [p, b, expText, nonce, sig] = parts;
  const body = `${p}.${b}.${expText}.${nonce}`;
  const exp = Number(expText);
  const now = Date.now();
  if (p !== purpose || Number(b) < bits || !(exp > now) || exp > now + TTL_MS + 1000) need();
  const want = Buffer.from(sign(body));
  const got = Buffer.from(sig);
  if (want.length !== got.length || !crypto.timingSafeEqual(want, got)) need();
  if (used.has(nonce)) need();
  const hash = crypto.createHash('sha256').update(`${challenge}~${answer}`).digest();
  if (leadingZeroBits(hash) < Number(b)) need();
  if (used.size > MAX_USED) sweep(now);
  used.set(nonce, exp);
  const list = solvedAt[purpose];
  list.push(now);
  // 数える時刻は多くても 10 万件まで（メモリを使い過ぎない）
  if (list.length > 100000) list.splice(0, list.length - 100000);
}

/** 管理画面向け: いまの重さ（ふだんより何ビット重いか） */
function status() {
  return Object.fromEntries([...PURPOSES].map((p) => [p, { recent: recent(p), extraBits: extraBits(p) }]));
}

module.exports = { issue, require: require_, leadingZeroBits, status };
