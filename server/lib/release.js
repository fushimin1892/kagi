'use strict';

const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');
const crypto = require('node:crypto');

const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const HASH = /^[a-f0-9]{64}$/;
const REQUIRED_FILES = ['index.html', 'flutter_bootstrap.js', 'main.dart.js'];
const ignoredFile = (rel) => /\.(br|gz)$/.test(rel) || ['release.json', '.last_build_id', 'flutter_service_worker.js'].includes(rel);

function publicKeyFile() {
  if (process.env.KAGI_SIGN_PUB) return path.resolve(process.env.KAGI_SIGN_PUB);
  return path.join(process.env.LOCALAPPDATA || '', 'Kagi', 'signing', 'app-sign.pub.json');
}

function loadPublicKey() {
  try {
    const jwk = JSON.parse(fs.readFileSync(publicKeyFile(), 'utf8').replace(/^\uFEFF/, ''));
    if (jwk.kty !== 'EC' || jwk.crv !== 'P-256' || jwk.d) return null;
    return crypto.createPublicKey({ key: jwk, format: 'jwk' });
  } catch {
    return null;
  }
}

function validRelease(body) {
  if (!body || !Number.isSafeInteger(body.version) || body.version <= 0 || !HASH.test(body.sw)) return false;
  if (!body.files || Array.isArray(body.files) || typeof body.files !== 'object') return false;
  const entries = Object.entries(body.files);
  if (!entries.length || entries.length > 20000 || REQUIRED_FILES.some((rel) => !Object.hasOwn(body.files, rel))) return false;
  return entries.every(([rel, h]) => HASH.test(h) && !ignoredFile(rel)
    && !/[\\\u0000-\u001f\u007f?#%:]/.test(rel)
    && rel.split('/').every((part) => part && part !== '.' && part !== '..'));
}

const decodedCache = new Map();
function decodedHash(file, encoding) {
  const raw = fs.readFileSync(file);
  const packedHash = sha256(raw);
  const hit = decodedCache.get(file);
  if (hit?.packedHash === packedHash) return hit.hash;
  const plain = encoding === 'br' ? zlib.brotliDecompressSync(raw) : zlib.gunzipSync(raw);
  const hash = sha256(plain);
  if (decodedCache.size >= 20000) decodedCache.clear();
  decodedCache.set(file, { packedHash, hash });
  return hash;
}

function checkRelease(publicDir, key) {
  const appDir = path.join(publicDir, 'app');
  const problems = [];
  let body;
  if (!key) return { ok: false, problems: ['署名の公開鍵を読み込めません'] };
  try {
    const release = JSON.parse(fs.readFileSync(path.join(appDir, 'release.json'), 'utf8'));
    if (typeof release.payload !== 'string' || typeof release.sig !== 'string'
      || !crypto.verify('sha256', Buffer.from(release.payload, 'utf8'),
        { key, dsaEncoding: 'ieee-p1363' }, Buffer.from(release.sig, 'base64'))) {
      return { ok: false, problems: ['署名が正しくありません'] };
    }
    body = JSON.parse(release.payload);
    if (!validRelease(body)) return { ok: false, problems: ['署名のファイル一覧が正しくありません'] };
  } catch {
    return { ok: false, problems: ['署名ファイル（release.json）を読み込めません'] };
  }

  function verifyFile(file, label, expected) {
    try {
      if (!fs.lstatSync(file).isFile() || sha256(fs.readFileSync(file)) !== expected) problems.push(label);
    } catch { problems.push(label); }
    for (const enc of ['br', 'gz']) {
      const packed = file + '.' + enc;
      if (!fs.existsSync(packed)) continue;
      try {
        if (!fs.lstatSync(packed).isFile() || decodedHash(packed, enc) !== expected) problems.push(label + '.' + enc);
      } catch { problems.push(label + '.' + enc); }
    }
  }
  for (const [rel, hash] of Object.entries(body.files)) verifyFile(path.join(appDir, rel), 'app/' + rel, hash);
  verifyFile(path.join(publicDir, 'share-sw.js'), 'share-sw.js', body.sw);
  function inspect(dir, prefix = '') {
    for (const item of fs.readdirSync(dir, { withFileTypes: true })) {
      const rel = prefix + item.name;
      if (item.isSymbolicLink()) problems.push('app/' + rel);
      else if (item.isDirectory()) inspect(path.join(dir, item.name), rel + '/');
      else if (!ignoredFile(rel) && !Object.hasOwn(body.files, rel)) problems.push('app/' + rel + ' (未署名)');
      else if (/\.(br|gz)$/.test(rel) && !ignoredFile(rel.slice(0, -3)) && !Object.hasOwn(body.files, rel.slice(0, -3))) problems.push('app/' + rel + ' (未署名)');
    }
  }
  try { inspect(appDir); } catch { problems.push('app/ を読み込めません'); }
  return { ok: problems.length === 0, problems: [...new Set(problems)], version: body.version };
}

module.exports = { loadPublicKey, checkRelease, publicKeyFile, sha256, validRelease, ignoredFile };
