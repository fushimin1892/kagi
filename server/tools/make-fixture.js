'use strict';

const BASE = (process.argv[2] || 'http://localhost:8787').replace(/\/+$/, '');
const subtle = globalThis.crypto.subtle;
const te = new TextEncoder();

const b64 = (b) => Buffer.from(b).toString('base64');
const b64url = (b) => b64(b).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function rand(n) {
  const out = new Uint8Array(n);
  for (let off = 0; off < n; off += 65536) {
    globalThis.crypto.getRandomValues(out.subarray(off, Math.min(off + 65536, n)));
  }
  return out;
}
const sha256 = async (b) => new Uint8Array(await subtle.digest('SHA-256', b));

async function pbkdf2(pw, salt, iterations) {
  const base = await subtle.importKey('raw', pw, 'PBKDF2', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations }, base, 256));
}
async function hkdf(ikm, salt, info) {
  const base = await subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info: te.encode(info) }, base, 256));
}
const aesKey = (raw, u) => subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, u || ['encrypt', 'decrypt']);
async function seal(rawKey, plain) {
  const iv = rand(12);
  const ct = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv }, await aesKey(rawKey, ['encrypt']), plain));
  return { iv: b64(iv), ct: b64(ct) };
}
const sealJson = (k, o) => seal(k, te.encode(JSON.stringify(o)));

function chunkNonce(fileNonce, index) {
  const nonce = new Uint8Array(12);
  nonce.set(fileNonce.subarray(0, 8), 0);
  new DataView(nonce.buffer).setUint32(8, index, false);
  return nonce;
}

async function api(method, path, { body, token, headers } = {}) {
  const h = Object.assign({}, headers);
  if (token) h.authorization = `Bearer ${token}`;
  let payload = body;
  if (body !== undefined && typeof body !== 'string') { h['content-type'] = 'application/json'; payload = JSON.stringify(body); }
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: payload });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch {}
  if (!res.ok) throw new Error(`${method} ${path} → ${res.status} ${text.slice(0, 200)}`);
  return json;
}

function makePayload() {
  const banner = '=== Kagi 共有テスト ===\nこの文字が読めていれば復号に成功しています。\n';
  const filler = 'あいうえお かきくけこ さしすせそ たちつてと なにぬねの\n'.repeat(42000);
  return te.encode(banner + filler + '\n=== おわり ===\n');
}

async function main() {
  const health = await fetch(`${BASE}/api/health`).then((r) => r.json()).catch(() => null);
  if (health && health.mailMode === 'smtp') {
    throw new Error('このサーバーは実メール送信モードです。npm run check:share なら検証用サーバーで確認できます');
  }

  const stamp = Date.now();
  const email = `fixture${stamp}@example.com`;
  const password = 'Fixture-Pass-77!';
  const sharePassword = 'himitsu2026';

  const params = await api('POST', '/api/auth/params', { body: { email } });
  const emailSalt = await sha256(te.encode('kagi|v1|' + email));
  const prk = await pbkdf2(te.encode(password), emailSalt, params.iterations);
  const authKey = b64(await hkdf(prk, emailSalt, 'kagi-auth'));
  const masterKey = await hkdf(prk, emailSalt, 'kagi-master');

  const dek = rand(32);
  const reg = await api('POST', '/api/auth/register', {
    body: { email, authKey, wrappedDek: await seal(masterKey, dek) },
  });
  await fetch(reg.devVerifyLink);
  const login = await api('POST', '/api/auth/login', { body: { email, authKey, remember: true } });
  const token = login.token;

  const plain = makePayload();
  const CHUNK = 262144;
  const fileKeyRaw = rand(32);
  const fileKey = await aesKey(fileKeyRaw, ['encrypt']);
  const fileNonce = rand(8);
  const chunks = Math.ceil(plain.length / CHUNK);

  const init = await api('POST', '/api/videos/init', {
    token, body: { chunkSize: CHUNK, totalSize: plain.length, nonce: b64(fileNonce) },
  });
  for (let i = 0; i < chunks; i++) {
    const slice = plain.subarray(i * CHUNK, Math.min((i + 1) * CHUNK, plain.length));
    const ct = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv: chunkNonce(fileNonce, i) }, fileKey, slice));
    await api('PUT', `/api/videos/${init.videoId}/chunk`, {
      token, headers: { 'x-chunk-index': String(i), 'content-type': 'text/plain' },
      body: Buffer.from(ct).toString('base64'),
    });
  }
  const meta = { name: '共有テスト.txt', mime: 'text/plain', size: plain.length, createdAt: Date.now() };
  await api('POST', `/api/videos/${init.videoId}/finish`, {
    token, body: { meta: await sealJson(dek, meta), wrappedKey: await seal(dek, fileKeyRaw) },
  });

  const shareSecret = b64url(rand(16));
  const shareSalt = rand(16);
  const ITER = 150000;
  const shareKeyRaw = await pbkdf2(te.encode(sharePassword + String.fromCharCode(0) + shareSecret), shareSalt, ITER);
  const share = await api('POST', `/api/videos/${init.videoId}/share`, {
    token,
    body: {
      wrappedKey: await seal(shareKeyRaw, fileKeyRaw),
      nameCt: await sealJson(shareKeyRaw, { name: meta.name, mime: meta.mime, createdAt: meta.createdAt }),
      kdf: { salt: b64(shareSalt), iterations: ITER },
      label: 'fixture',
    },
  });

  console.log(JSON.stringify({
    email, password, sharePassword,
    shareUrl: `${share.urlBase}#${shareSecret}`,
    bytes: plain.length,
    videoId: init.videoId,
    token,
  }, null, 2));
}

main().catch((err) => { console.error(err.message); process.exitCode = 1; });
