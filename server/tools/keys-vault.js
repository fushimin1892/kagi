'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');

const MAGIC = 'kagi-keys-v1';
const SCRYPT = { N: 1 << 17, r: 8, p: 1, maxmem: 256 * 1024 * 1024 };

function deriveKey(passphrase, salt) {
  return crypto.scryptSync(passphrase, salt, 32, SCRYPT);
}

function encrypt(plain, passphrase) {
  const salt = crypto.randomBytes(16);
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', deriveKey(passphrase, salt), iv);
  const ct = Buffer.concat([cipher.update(plain), cipher.final()]);
  return JSON.stringify({
    magic: MAGIC, kdf: 'scrypt', N: SCRYPT.N, r: SCRYPT.r, p: SCRYPT.p,
    salt: salt.toString('base64'), iv: iv.toString('base64'),
    tag: cipher.getAuthTag().toString('base64'), ct: ct.toString('base64'),
  }, null, 2);
}

function decrypt(text, passphrase) {
  const box = JSON.parse(text);
  if (box.magic !== MAGIC) throw new Error('Kagi の鍵の控えではありません');
  const key = crypto.scryptSync(passphrase, Buffer.from(box.salt, 'base64'), 32, { N: box.N, r: box.r, p: box.p, maxmem: SCRYPT.maxmem });
  const decipher = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(box.iv, 'base64'));
  decipher.setAuthTag(Buffer.from(box.tag, 'base64'));
  try {
    return Buffer.concat([decipher.update(Buffer.from(box.ct, 'base64')), decipher.final()]);
  } catch {
    throw new Error('合言葉が違うか、ファイルが壊れています');
  }
}

const [cmd, inFile, outFile] = process.argv.slice(2);
const passphrase = process.env.KAGI_VAULT_PASS || '';
try {
  if (passphrase.length < 12) throw new Error('合言葉は 12 文字以上にしてください');
  if (cmd === 'encrypt') fs.writeFileSync(outFile, encrypt(fs.readFileSync(inFile), passphrase));
  else if (cmd === 'decrypt') fs.writeFileSync(outFile, decrypt(fs.readFileSync(inFile, 'utf8'), passphrase));
  else throw new Error('使い方: node keys-vault.js encrypt|decrypt <入力> <出力>');
} catch (err) {
  console.error(err.message);
  process.exitCode = 1;
}
