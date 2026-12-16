'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const PUBLIC = process.env.KAGI_PUBLIC_DIR ? path.resolve(process.env.KAGI_PUBLIC_DIR) : path.join(__dirname, '..', 'public');
const APP = path.join(PUBLIC, 'app');
const SW = path.join(PUBLIC, 'share-sw.js');
const RELEASE = path.join(APP, 'release.json');

function walk(dir, base = dir) {
  return fs.readdirSync(dir).flatMap((n) => {
    const p = path.join(dir, n);
    if (fs.statSync(p).isDirectory()) return walk(p, base);
    const rel = path.relative(base, p).split(path.sep).join('/');
    if (/\.(br|gz)$/.test(rel) || rel === 'release.json' || rel === '.last_build_id' || rel === 'flutter_service_worker.js') return [];
    return [rel];
  });
}

const sha256 = (file) => crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');

function keygen() {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const jwk = publicKey.export({ format: 'jwk' });
  process.stdout.write(JSON.stringify({
    privatePem: privateKey.export({ format: 'pem', type: 'pkcs8' }),
    publicJwk: { kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y },
  }));
}

function sign() {
  const pem = process.env.KAGI_SIGN_KEY;
  if (!pem) throw new Error('署名鍵がありません（tools/sign.ps1 から実行してください）');
  const files = {};
  for (const rel of walk(APP).sort()) files[rel] = sha256(path.join(APP, rel));
  const payload = JSON.stringify({ version: Date.now(), sw: sha256(SW), files });
  const sig = crypto.sign('sha256', Buffer.from(payload, 'utf8'), { key: pem, dsaEncoding: 'ieee-p1363' });
  fs.writeFileSync(RELEASE, JSON.stringify({ payload, sig: sig.toString('base64') }));
  console.log(`署名しました: ${Object.keys(files).length} 個のファイル + share-sw.js`);
}

// Android アプリの配布情報（public/kagi-apk.json）に署名する。アプリは埋め込んだ公開鍵でこれを確かめ、
// 書かれた SHA-256 と一致する APK だけを入れる。minBuild より古い版のアプリには、更新を強く求める
//   node tools/sign-release.js apk <build> [minBuild]
function signApk(buildArg, minArg) {
  const pem = process.env.KAGI_SIGN_KEY;
  if (!pem) throw new Error('署名鍵がありません（tools/sign.ps1 から実行してください）');
  const apk = path.join(PUBLIC, 'kagi.apk');
  const build = Number(buildArg);
  const manifestFile = path.join(PUBLIC, 'kagi-apk.json');
  let prevMin = 0;
  try {
    const prev = JSON.parse(fs.readFileSync(manifestFile, 'utf8'));
    if (prev.payload) prevMin = Number(JSON.parse(prev.payload).minBuild) || 0;
  } catch {}
  const minBuild = minArg === undefined ? prevMin : Number(minArg);
  if (!Number.isSafeInteger(build) || build <= 0 || !Number.isSafeInteger(minBuild) || minBuild < 0 || minBuild > build) {
    throw new Error('build / minBuild が不正です');
  }
  const payload = JSON.stringify({
    kind: 'kagi-apk', build, minBuild, sha256: sha256(apk), size: fs.statSync(apk).size,
  });
  const sig = crypto.sign('sha256', Buffer.from(payload, 'utf8'), { key: pem, dsaEncoding: 'ieee-p1363' });
  // build は前の版のアプリ（署名を確かめない）のために外にも置く
  fs.writeFileSync(manifestFile, JSON.stringify({ build, payload, sig: sig.toString('base64') }));
  console.log(`APK の配布情報に署名しました（build ${build}、minBuild ${minBuild}）`);
}

{
  const cmd = process.argv[2];
  if (cmd === 'keygen') keygen();
  else if (cmd === 'sign') sign();
  else if (cmd === 'apk') signApk(process.argv[3], process.argv[4]);
  else {
    console.error('使い方: node tools/sign-release.js keygen|sign|apk <build> [minBuild]');
    process.exitCode = 1;
  }
}
