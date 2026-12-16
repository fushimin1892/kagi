'use strict';

// IP アドレス → 国。DB-IP の「IP to Country Lite」（CC BY 4.0）をこのサーバーに置き、メモリの中で引く。
// 利用者の IP を外のサービスへ送らない。引いた結果も、引いたことも、どこにも残さない。
// 表は月に 1 回出るので、古くなったら（35 日）取り直す。取れなくても動き、国は「分からない」になる。

const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');

const MAX_AGE_MS = 35 * 24 * 60 * 60 * 1000;
const SOURCE = (ym) => `https://download.db-ip.com/free/dbip-country-lite-${ym}.csv.gz`;

function ipv4ToInt(ip) {
  const p = ip.split('.');
  if (p.length !== 4) return null;
  let n = 0;
  for (const s of p) {
    const v = Number(s);
    if (!Number.isInteger(v) || v < 0 || v > 255) return null;
    n = n * 256 + v;
  }
  return n;
}

// IPv6 の上位 64 ビット（国の割り当ては /64 より細かくならない）
function ipv6Top64(ip) {
  let s = String(ip).toLowerCase().split('%')[0];
  if (s.includes('.')) return null;
  const halves = s.split('::');
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(':') : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(':') : [];
  const fill = halves.length === 2 ? 8 - head.length - tail.length : 0;
  const groups = [...head, ...Array(Math.max(fill, 0)).fill('0'), ...tail];
  if (groups.length !== 8) return null;
  let n = 0n;
  for (let i = 0; i < 4; i++) {
    const g = parseInt(groups[i], 16);
    if (!Number.isInteger(g) || g < 0 || g > 0xffff) return null;
    n = (n << 16n) | BigInt(g);
  }
  return n;
}

class GeoIP {
  constructor(dir) {
    this.file = path.join(dir, 'geoip-country.csv.gz');
    this.v4 = null;
    this.v6 = null;
    this.codes = [];
    this.loading = null;
    this.names = new Intl.DisplayNames(['ja'], { type: 'region' });
  }

  async ensure() {
    if (this.v4) return true;
    if (!this.loading) {
      this.loading = this._prepare().catch((err) => {
        console.error('[geoip] 国の対応表を用意できませんでした:', err.message);
        return false;
      }).finally(() => { this.loading = null; });
    }
    return this.loading;
  }

  async _prepare() {
    let stale = true;
    try { stale = Date.now() - fs.statSync(this.file).mtimeMs > MAX_AGE_MS; } catch {}
    if (stale) await this._download().catch((err) => {
      if (!fs.existsSync(this.file)) throw err;
    });
    this._load(zlib.gunzipSync(fs.readFileSync(this.file)).toString('utf8'));
    return true;
  }

  async _download() {
    const now = new Date();
    const months = [0, 1].map((back) => {
      const d = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - back, 1));
      return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}`;
    });
    for (const ym of months) {
      const res = await fetch(SOURCE(ym), { signal: AbortSignal.timeout(120000) });
      if (!res.ok) continue;
      const buf = Buffer.from(await res.arrayBuffer());
      zlib.gunzipSync(buf); // 壊れていないか確かめてから置く
      fs.writeFileSync(`${this.file}.tmp`, buf);
      fs.renameSync(`${this.file}.tmp`, this.file);
      return;
    }
    throw new Error('対応表を取得できませんでした');
  }

  _load(text) {
    const codeIndex = new Map();
    const idx = (cc) => {
      if (!codeIndex.has(cc)) { codeIndex.set(cc, this.codes.length); this.codes.push(cc); }
      return codeIndex.get(cc);
    };
    const v4s = []; const v4e = []; const v4c = [];
    const v6s = []; const v6e = []; const v6c = [];
    for (const line of text.split('\n')) {
      const [a, b, cc] = line.trim().split(',');
      if (!cc) continue;
      if (a.includes(':')) {
        const s = ipv6Top64(a); const e = ipv6Top64(b);
        if (s === null || e === null) continue;
        v6s.push(s); v6e.push(e); v6c.push(idx(cc));
      } else {
        const s = ipv4ToInt(a); const e = ipv4ToInt(b);
        if (s === null || e === null) continue;
        v4s.push(s); v4e.push(e); v4c.push(idx(cc));
      }
    }
    this.v4 = { s: Uint32Array.from(v4s), e: Uint32Array.from(v4e), c: Uint16Array.from(v4c) };
    this.v6 = { s: BigUint64Array.from(v6s), e: BigUint64Array.from(v6e), c: Uint16Array.from(v6c) };
  }

  static _find(table, key) {
    let lo = 0;
    let hi = table.s.length - 1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (table.s[mid] <= key) lo = mid + 1; else hi = mid - 1;
    }
    return hi >= 0 && key <= table.e[hi] ? table.c[hi] : -1;
  }

  /** 国コードと日本語の国名。分からなければ null */
  async country(ip) {
    if (!ip || !(await this.ensure())) return null;
    const plain = String(ip).replace(/^::ffff:/i, '');
    let i = -1;
    const v4 = ipv4ToInt(plain);
    if (v4 !== null) i = GeoIP._find(this.v4, v4);
    else {
      const v6 = ipv6Top64(plain);
      if (v6 !== null) i = GeoIP._find(this.v6, v6);
    }
    const code = i >= 0 ? this.codes[i] : null;
    if (!code || code === 'ZZ') return null;
    let name = code;
    try { name = this.names.of(code) || code; } catch {}
    return { code, name };
  }
}

module.exports = { GeoIP, ipv4ToInt, ipv6Top64 };
