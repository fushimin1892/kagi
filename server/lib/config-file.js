'use strict';

// 設定ファイル（config.json）の読み書き。秘密の項目（管理者の合言葉・パスワードの印・メールアドレスの印に使う秘密・
// メモの合言葉の印・送信用のメールアカウントとパスワード）は、保存ファイルと同じ鍵（AES-256-GCM）で暗号化して置く。
// それ以外（ポート番号・上限など）はそのまま読める
const fs = require('node:fs');
const { loadStoreKey, sealText, openBox, isSealed } = require('./store');

const SECRET_PATHS = [
  'adminToken',
  'adminPasswordHash',
  'emailPepper',
  'memoTag',
  'mail.from',
  'mail.smtp.user',
  'mail.smtp.pass',
];

function getPath(obj, dotted) {
  const keys = dotted.split('.');
  let cur = obj;
  for (const k of keys.slice(0, -1)) {
    if (!cur || typeof cur !== 'object') return { parent: null, key: keys[keys.length - 1] };
    cur = cur[k];
  }
  return { parent: cur && typeof cur === 'object' ? cur : null, key: keys[keys.length - 1] };
}

function readRaw(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^﻿/, ''));
}

/** 設定を読む（秘密の項目は復号して返す）。ファイルが無ければ {} */
function readConfigFile(file, key = loadStoreKey()) {
  let c;
  try {
    c = readRaw(file);
  } catch (err) {
    if (err.code === 'ENOENT') return {};
    throw err;
  }
  for (const p of SECRET_PATHS) {
    const { parent, key: k } = getPath(c, p);
    if (parent && isSealed(parent[k])) parent[k] = JSON.parse(openBox(key, `config:${p}`, parent[k]));
  }
  return c;
}

/** 暗号化されていない秘密の項目が残っているか */
function hasPlainSecrets(file) {
  let c;
  try { c = readRaw(file); } catch { return false; }
  return SECRET_PATHS.some((p) => {
    const { parent, key: k } = getPath(c, p);
    return !!parent && parent[k] !== undefined && parent[k] !== null && !isSealed(parent[k]);
  });
}

/** 設定を書く（鍵があれば、秘密の項目を暗号化して） */
function writeConfigFile(file, plain, key = loadStoreKey()) {
  const c = JSON.parse(JSON.stringify(plain));
  if (key) {
    for (const p of SECRET_PATHS) {
      const { parent, key: k } = getPath(c, p);
      if (parent && parent[k] !== undefined && parent[k] !== null && !isSealed(parent[k])) {
        parent[k] = JSON.parse(sealText(key, `config:${p}`, JSON.stringify(parent[k])));
      }
    }
  }
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(c, null, 2), { encoding: 'utf8', mode: 0o600 });
  fs.renameSync(tmp, file);
}

/** 読んで、変えて、書き戻す */
function updateConfigFile(file, change, key = loadStoreKey()) {
  let c = {};
  try { c = readConfigFile(file, key); } catch (err) { if (err.code !== 'ENOENT') throw err; }
  change(c);
  writeConfigFile(file, c, key);
  return c;
}

module.exports = { readConfigFile, writeConfigFile, updateConfigFile, hasPlainSecrets, SECRET_PATHS };
