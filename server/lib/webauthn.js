'use strict';

// 管理者のパスキー（WebAuthn）を確かめる。外部のライブラリは使わない。
// 登録のときは、ブラウザが取り出した公開鍵（SPKI）を受け取るので、CBOR を読まずに済む。
// どの場面でも「本人の確認（指紋・顔・端末の PIN）」が済んだものだけを受け付ける（UV 必須）
const crypto = require('node:crypto');

const ALGS = new Set([-7, -8, -257]); // ES256, EdDSA, RS256
const FLAG_UP = 0x01;
const FLAG_UV = 0x04;
const FLAG_AT = 0x40;

const b64u = (buf) => Buffer.from(buf).toString('base64url');

function fromB64u(value, name, max = 64 * 1024) {
  if (typeof value !== 'string' || !value || value.length > max || !/^[A-Za-z0-9_-]+$/.test(value)) {
    throw new Error(`${name} が不正です`);
  }
  return Buffer.from(value, 'base64url');
}

// Host（Caddy がそのまま渡す）から、ブラウザが使う RP ID と origin を決める。
// localhost と .onion は http でも安全な場所として扱われる
function relyingParty(req) {
  const host = String(req.headers.host || '').toLowerCase();
  if (!/^[a-z0-9.-]+(:\d+)?$/.test(host)) throw new Error('Host が不正です');
  const rpId = host.replace(/:\d+$/, '');
  const plain = rpId === 'localhost' || rpId.endsWith('.onion');
  return { rpId, origin: `${plain ? 'http' : 'https'}://${host}` };
}

function newChallenge() {
  return b64u(crypto.randomBytes(32));
}

function checkClientData(raw, type, expected) {
  let data;
  try { data = JSON.parse(raw.toString('utf8')); } catch { throw new Error('clientDataJSON を読めません'); }
  if (data.type !== type) throw new Error('種類が違います');
  if (data.challenge !== expected.challenge) throw new Error('チャレンジが違います');
  if (data.origin !== expected.origin) throw new Error('接続元が違います');
  if (data.crossOrigin === true) throw new Error('別のサイトの中からは使えません');
}

function parseAuthData(buf, rpId) {
  if (buf.length < 37) throw new Error('authenticatorData が短すぎます');
  const rpIdHash = crypto.createHash('sha256').update(rpId).digest();
  if (!crypto.timingSafeEqual(buf.subarray(0, 32), rpIdHash)) throw new Error('RP ID が違います');
  const flags = buf[32];
  if (!(flags & FLAG_UP)) throw new Error('操作の確認（UP）がありません');
  if (!(flags & FLAG_UV)) throw new Error('本人の確認（UV）がありません');
  return { flags, signCount: buf.readUInt32BE(33) };
}

// 登録。返すのは保存する値（秘密は無い）
function verifyRegistration(cred, expected) {
  if (!cred || typeof cred !== 'object') throw new Error('パスキーの応答がありません');
  const id = fromB64u(cred.id, 'id', 1024);
  const clientData = fromB64u(cred.clientDataJSON, 'clientDataJSON');
  const authData = fromB64u(cred.authenticatorData, 'authenticatorData');
  const spki = fromB64u(cred.publicKey, 'publicKey', 4096);
  const alg = Number(cred.publicKeyAlgorithm);
  if (!ALGS.has(alg)) throw new Error('使えない種類の鍵です');

  checkClientData(clientData, 'webauthn.create', expected);
  const { flags, signCount } = parseAuthData(authData, expected.rpId);
  if (!(flags & FLAG_AT)) throw new Error('鍵の情報がありません');
  // authenticatorData の中の鍵 ID と、ブラウザが言う鍵 ID が同じか
  const idLen = authData.readUInt16BE(53);
  const inner = authData.subarray(55, 55 + idLen);
  if (inner.length !== idLen || !inner.equals(id)) throw new Error('鍵 ID が合いません');

  const key = crypto.createPublicKey({ key: spki, format: 'der', type: 'spki' });
  const kind = key.asymmetricKeyType;
  if ((alg === -7 && kind !== 'ec') || (alg === -8 && kind !== 'ed25519') || (alg === -257 && kind !== 'rsa')) {
    throw new Error('鍵の種類が合いません');
  }
  return { id: b64u(id), publicKey: b64u(spki), alg, signCount, rpId: expected.rpId };
}

// ログイン。成功したら新しい signCount を返す
function verifyAssertion(cred, stored, expected) {
  if (!cred || typeof cred !== 'object') throw new Error('パスキーの応答がありません');
  if (cred.id !== stored.id) throw new Error('鍵 ID が違います');
  const clientData = fromB64u(cred.clientDataJSON, 'clientDataJSON');
  const authData = fromB64u(cred.authenticatorData, 'authenticatorData');
  const signature = fromB64u(cred.signature, 'signature', 4096);

  checkClientData(clientData, 'webauthn.get', expected);
  const { signCount } = parseAuthData(authData, expected.rpId);

  const signed = Buffer.concat([authData, crypto.createHash('sha256').update(clientData).digest()]);
  const key = crypto.createPublicKey({ key: Buffer.from(stored.publicKey, 'base64url'), format: 'der', type: 'spki' });
  let ok;
  if (stored.alg === -8) ok = crypto.verify(null, signed, key, signature);
  else if (stored.alg === -7) ok = crypto.verify('sha256', signed, { key, dsaEncoding: 'der' }, signature);
  else ok = crypto.verify('sha256', signed, key, signature);
  if (!ok) throw new Error('署名が合いません');
  // 回数が戻っていたら、鍵が複製された疑い（0 のままの鍵は数えない）
  if ((signCount !== 0 || stored.signCount !== 0) && signCount <= stored.signCount) {
    throw new Error('パスキーの使用回数が戻っています');
  }
  return { signCount };
}

module.exports = { relyingParty, newChallenge, verifyRegistration, verifyAssertion, b64u };
