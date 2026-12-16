'use strict';

const { startTestServer } = require('./test-server');

let passed = 0;
let failed = 0;

function check(cond, name, detail) {
  if (cond) { passed++; console.log(`  \x1b[32m✓\x1b[0m ${name}`); }
  else { failed++; console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail || ''}`); }
}

async function main() {
  const srv = await startTestServer();
  const get = async (p) => {
    const res = await fetch(srv.base + p);
    return { status: res.status, type: res.headers.get('content-type') || '', text: await res.text() };
  };
  try {
    console.log('\n\x1b[1m公開ページと SEO\x1b[0m');
    const pages = {
      top: await get('/'),
      share: await get('/s/AAAAAAAAAAAAAAAAAAAAAA'),
      admin: await get('/admin'),
      verify: await get('/verify?token=x'),
    };
    for (const [name, r] of Object.entries(pages)) {
      check(!r.text.includes('{{'), `${name}: 差し込み（{{…}}）が残っていない`, r.text.match(/\{\{[^}]*\}\}/)?.[0]);
      check(r.text.includes('--font:') && r.text.includes('kagi-reveal'), `${name}: 共通スタイルが埋め込まれている`);
    }
    check(/<meta name="robots" content="index, follow/.test(pages.top.text), 'トップは検索に載せる（index, follow）');
    for (const name of ['share', 'admin', 'verify']) {
      check(/<meta name="robots" content="noindex/.test(pages[name].text), `${name} は検索に載せない（noindex）`);
    }
    check(pages.top.text.includes('rel="canonical" href="http'), 'トップに絶対 URL の canonical がある');

    const robots = await get('/robots.txt');
    check(robots.status === 200 && robots.type.startsWith('text/plain'), 'robots.txt を返す', `${robots.status} ${robots.type}`);
    check(/^Allow: \/\$$/m.test(robots.text) && /^Disallow: \/$/m.test(robots.text), 'robots.txt はトップ以外を許可しない', robots.text);
    check(new RegExp(`^Sitemap: ${srv.base}/sitemap\\.xml$`, 'm').test(robots.text), 'robots.txt に絶対 URL のサイトマップ', robots.text);

    const sitemap = await get('/sitemap.xml');
    check(sitemap.status === 200 && sitemap.type.startsWith('application/xml'), 'sitemap.xml を返す', `${sitemap.status} ${sitemap.type}`);
    check(sitemap.text.includes(`<loc>${srv.base}/</loc>`) && (sitemap.text.match(/<loc>/g) || []).length === 1, 'サイトマップはトップだけ', sitemap.text);

    for (const p of ['/index.html', '/share.html', '/admin.html', '/verified.html', '/delete-account.html', '/partials/kagi-base.css']) {
      const r = await get(p);
      check(r.status === 404, `${p} を生のまま配らない`, `status=${r.status}`);
    }
  } finally {
    srv.stop();
  }
  console.log(`\n${failed ? '\x1b[31m' : '\x1b[32m'}${passed} 件 OK / ${failed} 件 NG\x1b[0m`);
  process.exitCode = failed ? 1 : 0;
}

main().catch((err) => { console.error(err); process.exitCode = 1; });
