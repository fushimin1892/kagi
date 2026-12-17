'use strict';

const fs = require('node:fs');
const http = require('node:http');
const crypto = require('node:crypto');
const path = require('node:path');
const { startTestServer } = require('./test-server');
const { Store } = require('../lib/store');

let passed = 0;
let failed = 0;
const ok = (name) => { passed++; console.log(`  \x1b[32m✓\x1b[0m ${name}`); };
const ng = (name, detail) => { failed++; console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail || ''}`); };
function assert(cond, name, detail) {
  cond ? ok(name) : ng(name, detail);
  if (!cond) throw new Error(`中断: ${name}`);
}

function request(base, method, p, { headers = {}, body } = {}) {
  const u = new URL(base + p);
  return new Promise((resolve, reject) => {
    const payload = body === undefined ? null : Buffer.from(JSON.stringify(body));
    const req = http.request({
      host: u.hostname, port: u.port, path: u.pathname + u.search, method,
      headers: Object.assign(payload ? { 'content-type': 'application/json', 'content-length': payload.length } : {}, headers),
    }, (res) => {
      let data = '';
      res.on('data', (c) => { data += c; });
      res.on('end', () => {
        let json = null;
        try { json = JSON.parse(data); } catch {}
        resolve({ status: res.statusCode, text: data, json });
      });
    });
    req.on('error', reject);
    if (payload) req.write(payload);
    req.end();
  });
}

function form(base, p, fields) {
  const u = new URL(base + p);
  const payload = Buffer.from(new URLSearchParams(fields).toString());
  return new Promise((resolve, reject) => {
    const req = http.request({
      host: u.hostname, port: u.port, path: u.pathname, method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded', 'content-length': payload.length },
    }, (res) => {
      let data = '';
      res.on('data', (c) => { data += c; });
      res.on('end', () => resolve({ status: res.statusCode, text: data }));
    });
    req.on('error', reject);
    req.end(payload);
  });
}

async function main(srv) {
  const base = srv.base;
  console.log(`\n\x1b[1m管理画面の確認\x1b[0m  →  ${base}/admin`);

  const email = `admin${Date.now()}@example.com`;
  const fake = { iv: 'AAAAAAAAAAAAAAAA', ct: 'QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo=' };
  const reg = await request(base, 'POST', '/api/auth/register', { body: { email, authKey: 'x'.repeat(44), wrappedDek: fake } });
  assert(reg.status === 201, '確認用アカウントを作れた', reg.text);

  const configFile = path.join(path.dirname(srv.dataDir), 'config.json');
  const token = JSON.parse(fs.readFileSync(configFile, 'utf8')).adminToken;
  assert(typeof token === 'string' && token.length >= 32, '管理用トークンが自動で作られ、config.json に保存された');

  const local = { host: new URL(base).host };
  const withToken = Object.assign({ 'x-admin-token': token }, local);

  const page = await request(base, 'GET', '/admin', { headers: local });
  assert(page.status === 200 && page.text.includes('Kagi 管理'), '管理者アプリの画面が開ける');
  const remote = { host: 'admin.example.com', 'x-forwarded-for': '203.0.113.5' };
  const forwarded = await request(base, 'GET', '/api/admin/overview', { headers: Object.assign({}, remote, { 'x-admin-token': token }) });
  assert(forwarded.status === 401, '外からはトークンだけでは入れない', `status=${forwarded.status}`);
  const disabled = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { token, password: 'x'.repeat(16) } });
  assert(disabled.status === 403, '管理者パスワードを設定するまで、外からはログインできない', `status=${disabled.status}`);
  const direct = await request(base, 'GET', '/admin.html', { headers: local });
  assert(direct.status === 404, 'ページのファイルを直接取りに行っても出さない', `status=${direct.status}`);

  const noToken = await request(base, 'GET', '/api/admin/overview', { headers: local });
  assert(noToken.status === 401, 'トークン無しでは何も返さない', `status=${noToken.status}`);
  const badToken = await request(base, 'GET', '/api/admin/overview', { headers: Object.assign({ 'x-admin-token': 'x'.repeat(32) }, local) });
  assert(badToken.status === 401, '違うトークンでは何も返さない', `status=${badToken.status}`);

  const overview = await request(base, 'GET', '/api/admin/overview', { headers: withToken });
  assert(overview.status === 200 && overview.json.users === 1, '全体のようすが取れる', overview.text);

  const users = await request(base, 'GET', '/api/admin/users', { headers: withToken });
  assert(users.status === 200 && users.json.items[0].id && !users.text.includes(email), 'アカウントの一覧が取れる（メールアドレスは出ない）');
  {
    const files = fs.readdirSync(srv.dataDir).filter((n) => n.endsWith('.json')).map((n) => fs.readFileSync(path.join(srv.dataDir, n), 'utf8')).join('\n');
    assert(!files.includes(email) && !files.toLowerCase().includes(email.toLowerCase()), 'サーバーの保存データにメールアドレスが残らない');
  }
  const leaked = ['wrappedDek', 'authHash', 'recoveryWrappedDek', '"ct"', '"iv"', fake.ct].filter((k) => users.text.includes(k));
  assert(leaked.length === 0, '一覧に暗号文・鍵・パスワード由来の値が含まれない', leaked.join(', '));
  const userId = users.json.items[0].id;

  const close = await request(base, 'POST', '/api/admin/registration', { headers: withToken, body: { open: false } });
  assert(close.status === 200 && close.json.registrationOpen === false, '新規登録を止められる');
  const blocked = await request(base, 'POST', '/api/auth/register', { body: { email: `x${Date.now()}@example.com`, authKey: 'y'.repeat(44), wrappedDek: fake } });
  assert(blocked.status === 403, '止めている間は新規登録できない', `status=${blocked.status}`);
  const saved = JSON.parse(fs.readFileSync(configFile, 'utf8'));
  assert(saved.registrationOpen === false && saved.mail && saved.mail.mode === 'dev', '設定ファイルにも保存され、他の設定は変わらない');
  const reopen = await request(base, 'POST', '/api/admin/registration', { headers: withToken, body: { open: true } });
  assert(reopen.json.registrationOpen === true, '新規登録を再開できる');

  const adminPw = 'Kagi-Admin-Pass-2026!';
  // 公開 URL（外）でも、このパソコンでも、同じ流れで登録・ログインできる
  const loginBeforeSetup = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { token, password: adminPw } });
  assert(loginBeforeSetup.status === 403, '登録前はログインできない（先に登録）', `status=${loginBeforeSetup.status}`);
  const step1Bad = await request(base, 'POST', '/api/admin/setup/token', { headers: remote, body: { token: 'y'.repeat(32) } });
  assert(step1Bad.status === 401, '手順 1: トークンが違うと先へ進めない', `status=${step1Bad.status}`);
  const step1 = await request(base, 'POST', '/api/admin/setup/token', { headers: remote, body: { token } });
  const cfgStep1 = JSON.parse(fs.readFileSync(configFile, 'utf8'));
  assert(step1.status === 200 && !cfgStep1.adminPasswordHash, '手順 1: トークンが合えば先へ進める（まだ何も変わらない）', step1.text);
  const setupBadToken = await request(base, 'POST', '/api/admin/setup', { headers: remote, body: { token: 'x'.repeat(32), password: adminPw } });
  assert(setupBadToken.status === 401, '手順 2 でもトークンを確かめる（違えば登録しない）', `status=${setupBadToken.status}`);
  const weak = await request(base, 'POST', '/api/admin/setup', { headers: remote, body: { token, password: 'short' } });
  assert(weak.status === 400, '短い管理者パスワードは断る', `status=${weak.status}`);
  const setup = await request(base, 'POST', '/api/admin/setup', { headers: remote, body: { token, password: adminPw } });
  assert(setup.status === 200 && setup.json.session, '公開 URL からも、トークン → パスワードの順で登録できる（そのままログイン）', setup.text);
  const setupAgain = await request(base, 'POST', '/api/admin/setup/token', { headers: remote, body: { token } });
  assert(setupAgain.status === 409, '登録後はもう登録できない（パスワードを上書きさせない）', `status=${setupAgain.status}`);
  const asSetup = Object.assign({ authorization: `Admin ${setup.json.session}` }, remote);
  const setupView = await request(base, 'GET', '/api/admin/overview', { headers: asSetup });
  assert(setupView.status === 200, '登録するとそのままログインした状態になる', setupView.text);
  assert(setupView.json && setupView.json.memoTag === false, 'メモの合言葉は、決めるまで未設定');
  const strong = 'Tq7vMz2KpX9wRb';
  const tagNoPw = await request(base, 'POST', '/api/admin/memo-tag', { headers: asSetup, body: { phrase: strong, color: 3 } });
  assert(tagNoPw.status >= 400, 'メモの合言葉は管理者パスワードが無いと決められない', `status=${tagNoPw.status}`);
  for (const weak of ['abc', 'ひみつのへや77', 'aaaaaaaaaaaaaaaa', 'password1234', 'passwordpassword1', 'Qwerty!2024xyz']) {
    const r = await request(base, 'POST', '/api/admin/memo-tag', { headers: asSetup, body: { phrase: weak, color: 3, password: adminPw } });
    assert(r.status === 400, `推測されやすい合言葉は断る（${weak}）`, `status=${r.status}`);
  }
  const tagSet = await request(base, 'POST', '/api/admin/memo-tag', { headers: asSetup, body: { phrase: strong, color: 3, password: adminPw } });
  assert(tagSet.status === 200, '管理者がメモの合言葉を決められる', tagSet.text);
  const cfgText = fs.readFileSync(configFile, 'utf8');
  const tagCfg = JSON.parse(cfgText).memoTag;
  const expect = require('node:crypto').pbkdf2Sync(Buffer.from(`kagi-memo-tag|v1|3|${strong}`, 'utf8'), Buffer.from(tagCfg.salt, 'base64'), tagCfg.iterations, 32, 'sha256').toString('base64');
  assert(tagCfg.mark === expect && !cfgText.includes(strong), '合言葉そのものは保存せず、照合用の印だけを置く');
  assert(Object.keys(tagCfg).sort().join() === 'iterations,mark,salt', 'いつ決めたかなど、ほかの情報は残さない');
  assert(!srv.log().includes(strong) && !/合言葉/.test(srv.log()), 'サーバーの記録に合言葉も操作も残らない');
  const tagView = await request(base, 'GET', '/api/admin/overview', { headers: asSetup });
  assert(tagView.json.memoTag === true, '管理画面に「設定済み」とだけ出せる（日時も出さない）');
  const tagClear = await request(base, 'POST', '/api/admin/memo-tag', { headers: asSetup, body: { clear: true, password: adminPw } });
  assert(tagClear.status === 200 && JSON.parse(fs.readFileSync(configFile, 'utf8')).memoTag === null, 'メモの合言葉を取り消せる');
  const remotePwLogin = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
  assert(remotePwLogin.status === 200 && remotePwLogin.json.session, '公開 URL（スマホなど）では、管理者パスワードだけでログインできる', remotePwLogin.text);
  const localLogin = await request(base, 'POST', '/api/admin/login', { headers: local, body: { password: adminPw } });
  assert(localLogin.status === 200 && localLogin.json.session, 'このパソコン（localhost）でも同じくパスワードだけでログインできる', localLogin.text);
  const toolRemote = await request(base, 'GET', '/api/admin/overview', { headers: Object.assign({ 'x-admin-token': token }, remote) });
  assert(toolRemote.status === 401, '確認用のトークンヘッダーは外からは使えない（ログインが必要）', `status=${toolRemote.status}`);
  const cfg = JSON.parse(fs.readFileSync(configFile, 'utf8'));
  assert(cfg.adminPasswordHash && !JSON.stringify(cfg).includes(adminPw), '管理者パスワードはハッシュだけを保存する');
  const noCur = await request(base, 'POST', '/api/admin/password', { headers: withToken, body: { password: 'changed-admin-password' } });
  assert(noCur.status === 400 && noCur.json.error === 'current_password_required', '変更するときは、今のパスワードが無いと断る', noCur.text);
  const badCur = await request(base, 'POST', '/api/admin/password', { headers: withToken, body: { currentPassword: 'wrong-password-xx', password: 'changed-admin-password' } });
  assert(badCur.status === 403 && badCur.json.error === 'bad_current_password', '今のパスワードが違うと変更できない', badCur.text);
  const changed = await request(base, 'POST', '/api/admin/password', { headers: withToken, body: { currentPassword: adminPw, password: 'changed-admin-password' } });
  const back = await request(base, 'POST', '/api/admin/password', { headers: withToken, body: { currentPassword: 'changed-admin-password', password: adminPw } });
  assert(changed.status === 200 && back.status === 200, '今のパスワードが合っていれば変更できる', changed.text + ' / ' + back.text);
  for (const gone of ['/api/admin/pair', '/api/admin/pair/claim', '/api/admin/unpair', '/api/admin/local-login']) {
    const r = await request(base, 'POST', gone, { headers: withToken, body: {} });
    assert(r.status === 404, `端末の登録の仕組みは無くした（${gone} は無い）`, `status=${r.status}`);
  }

  const badLogin = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: 'wrong-admin-password' } });
  assert(badLogin.status === 401, 'パスワードが違えば入れない', `status=${badLogin.status}`);
  const tokenOnly = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { token } });
  assert(tokenOnly.status === 401, 'トークンだけでは入れない（ログインはパスワード）', `status=${tokenOnly.status}`);
  const login = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
  assert(login.status === 200 && login.json.session, 'パスワードでログインできる', login.text);
  const asRemote = Object.assign({}, remote, { authorization: `Admin ${login.json.session}` });
  const remoteView = await request(base, 'GET', '/api/admin/overview', { headers: asRemote });
  assert(remoteView.status === 200, '外からもセッションで全体を見られる', `status=${remoteView.status}`);
  const remoteSetPw = await request(base, 'POST', '/api/admin/password', { headers: asRemote, body: { password: 'another-admin-password' } });
  assert(remoteSetPw.status === 400 && remoteSetPw.json.error === 'current_password_required', 'ログイン中でも、今のパスワードが無いと変更できない', remoteSetPw.text);
  const out = await request(base, 'POST', '/api/admin/logout', { headers: asRemote });
  const afterOut = await request(base, 'GET', '/api/admin/overview', { headers: asRemote });
  assert(out.status === 200 && afterOut.status === 401, 'ログアウトするとそのセッションは使えない', `status=${afterOut.status}`);

  const login2 = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { token, password: adminPw } });
  const asRemote2 = Object.assign({}, remote, { authorization: 'Admin ' + login2.json.session });
  const badPin = await request(base, 'POST', '/api/admin/pin', { headers: asRemote2, body: { pin: '12' } });
  assert(badPin.status === 400, 'PIN は 4〜8 桁の数字だけ', 'status=' + badPin.status);
  const noAuthPin = await request(base, 'POST', '/api/admin/pin', { headers: remote, body: { pin: '246813' } });
  assert(noAuthPin.status === 401, 'ログインしていないと PIN を設定できない', 'status=' + noAuthPin.status);
  const setPin = await request(base, 'POST', '/api/admin/pin', { headers: asRemote2, body: { pin: '246813' } });
  assert(setPin.status === 200 && setPin.json.device && setPin.json.device.length >= 32, 'PIN を設定できる（端末用の合い言葉が返る）', setPin.text);
  const device = setPin.json.device;
  // 保存は少し遅れて書かれるので、書かれるまで待つ（最大 3 秒）
  for (let i = 0; i < 30 && !Object.keys((Store.readAll(srv.dataDir) || {}).adminPins || {}).length; i++) {
    await new Promise((r) => setTimeout(r, 100));
  }
  {
    const db = Store.readAllText(srv.dataDir);
    const pins = Store.readAll(srv.dataDir).adminPins || {};
    assert(Object.keys(pins).length > 0 && !db.includes(device) && !db.includes('"246813"'), '保存データに PIN も端末の合い言葉もそのままは残らない');
  }
  const pinLogin = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { token, device, pin: '246813' } });
  assert(pinLogin.status === 200 && pinLogin.json.session, 'PIN だけで（パスワード無しで）入れる', pinLogin.text);
  const pinView = await request(base, 'GET', '/api/admin/overview', { headers: Object.assign({}, remote, { authorization: 'Admin ' + pinLogin.json.session }) });
  assert(pinView.status === 200, 'PIN で入ったセッションで全体を見られる');
  const pinWrong = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { token, device, pin: '1111' } });
  assert(pinWrong.status === 401 && /あと 4 回/.test(pinWrong.json.message), 'PIN をまちがえると断り、残り回数を出す', pinWrong.text);
  const pinOther = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { token, device: 'y'.repeat(43), pin: '246813' } });
  assert(pinOther.status === 401 && pinOther.json.error === 'pin_reset', '別の端末（合い言葉が違う）では PIN で入れない', pinOther.text);
  const changePin = await request(base, 'POST', '/api/admin/pin', { headers: asRemote2, body: { pin: '975310', device } });
  assert(changePin.status === 200 && changePin.json.device === device, '管理者 PIN を変更できる（同じ端末のまま）', changePin.text);
  const oldPin = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { token, device, pin: '246813' } });
  const newPin = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { token, device, pin: '975310' } });
  assert(oldPin.status === 401 && newPin.status === 200, '変更後は古い PIN では入れず、新しい PIN で入れる', oldPin.status + '/' + newPin.status);

  // アカウント削除: 本人のメールに届くリンクで決める。管理者には何も届かず、何も見えない
  {
    const email2 = `bye${Date.now()}@example.com`;
    const reg2 = await request(base, 'POST', '/api/auth/register', { body: { email: email2, authKey: 'y'.repeat(44), wrappedDek: fake } });
    assert(reg2.status === 201, '削除の確認用アカウントを作れた', reg2.text);
    const users0 = (await request(base, 'GET', '/api/admin/overview', { headers: withToken })).json.users;
    const strip = (j) => JSON.stringify(Object.assign({}, j, { devDeleteLink: undefined, _p: undefined }));
    const ask = await request(base, 'POST', '/api/support/delete-request', { headers: remote, body: { email: email2 } });
    assert(ask.status === 200 && /\/delete-account\?token=/.test(ask.json.devDeleteLink || ''), '削除を申請すると、本人のメールに確認のリンクが届く', ask.text);
    const nobody = await request(base, 'POST', '/api/support/delete-request', { headers: remote, body: { email: 'nobody@example.com' } });
    assert(nobody.status === 200 && strip(nobody.json) === strip(ask.json) && !nobody.json.devDeleteLink, '登録の無いメールアドレスでも同じ答え（登録の有無を探れない）', nobody.text);
    const again = await request(base, 'POST', '/api/support/delete-request', { headers: remote, body: { email: email2 } });
    assert(again.status === 200 && !again.json.devDeleteLink, '続けて申請しても、10 分はメールを送り直さない（他人へのメール爆撃に使わせない）', again.text);
    for (const gone of ['/api/admin/requests']) {
      const r = await request(base, 'GET', gone, { headers: withToken });
      assert(r.status === 404, `管理者の削除申請の一覧は無い（${gone}）`, `status=${r.status}`);
    }
    await new Promise((r) => setTimeout(r, 300));
    const outbox = path.join(srv.dataDir, 'outbox');
    const mails = fs.readdirSync(outbox).filter((n) => n.endsWith('.txt')).map((n) => fs.readFileSync(path.join(outbox, n), 'utf8'));
    assert(mails.some((t) => t.includes(`To: ${email2}`) && t.includes('アカウント削除の確認')) && !mails.some((t) => /削除の申請/.test(t) && !t.includes(`To: ${email2}`)),
      '確認のメールは本人にだけ送り、管理者には知らせない');
    assert(!fs.existsSync(path.join(srv.dataDir, 'support')), '本人確認の画像の置き場所は無い');

    const link = new URL(ask.json.devDeleteLink);
    const tokenQ = link.searchParams.get('token');
    const view = await request(base, 'GET', `/delete-account?token=${encodeURIComponent(tokenQ)}`);
    assert(view.status === 200 && view.text.includes('削除する') && view.text.includes('method="post"'), 'リンクを開くと、確認のページが出る');
    const stillThere = (await request(base, 'GET', '/api/admin/overview', { headers: withToken })).json.users;
    assert(stillThere === users0, 'リンクを開いただけでは消さない（メールの安全確認の先読みで消えない）', `${users0} → ${stillThere}`);
    const bad = await form(base, '/delete-account', { token: 'z'.repeat(43) });
    assert(bad.status === 400, '違うリンクでは消せない', `status=${bad.status}`);
    const done = await form(base, '/delete-account', { token: tokenQ });
    assert(done.status === 200 && done.text.includes('削除しました'), '確認のページで「削除する」を押すと削除される', done.text.slice(0, 200));
    const after2 = (await request(base, 'GET', '/api/admin/overview', { headers: withToken })).json.users;
    assert(after2 === users0 - 1, 'アカウントが消えた', `${users0} → ${after2}`);
    const reuse = await form(base, '/delete-account', { token: tokenQ });
    assert(reuse.status === 400, '同じリンクは 2 度使えない', `status=${reuse.status}`);
    const login2 = await request(base, 'POST', '/api/auth/login', { body: { email: email2, authKey: 'y'.repeat(44) } });
    assert(login2.status === 401, '削除したアカウントではログインできない', `status=${login2.status}`);
  }

  const sweep = await request(base, 'POST', '/api/admin/sweep-pending', { headers: withToken });
  assert(sweep.status === 200 && sweep.json.count === 0, '止まった送信の片付けが動く');

  const wrong = await request(base, 'POST', `/api/admin/users/${userId}/delete`, { headers: withToken, body: { confirmId: 'zzzzzzzz' } });
  assert(wrong.status === 400, '確認のアカウント ID が違うと削除しない', `status=${wrong.status}`);
  const del = await request(base, 'POST', `/api/admin/users/${userId}/delete`, { headers: withToken, body: { confirmId: userId.slice(0, 8) } });
  assert(del.status === 200, 'アカウント ID の先頭 8 文字を打ち直すと削除できる');
  const after = await request(base, 'GET', '/api/admin/overview', { headers: withToken });
  assert(after.json.users === 0, '削除後はアカウントが 0 件');

  let lastPin;
  for (let i = 0; i < 5; i++) {
    lastPin = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { token, device, pin: '0000' } });
  }
  const pinGone = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { token, device, pin: '975310' } });
  assert(lastPin.json.error === 'pin_reset' && pinGone.status !== 200, 'PIN を 5 回まちがえると、その端末の PIN は消える', lastPin.text + ' / ' + pinGone.status);

  for (let i = 0; i < 5; i++) {
    await request(base, 'POST', '/api/admin/login', { headers: remote, body: { token, password: `wrong-${i}-password` } });
  }
  const locked = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { token, password: adminPw } });
  assert(locked.status === 429, '5 回まちがえると、正しいパスワードでもしばらく入れない', `status=${locked.status}`);

  // 外からの失敗でロックされても、このパソコン（localhost）からは入れる
  const localAfterLock = await request(base, 'POST', '/api/admin/login', { headers: local, body: { token, password: adminPw } });
  assert(localAfterLock.status === 200, '外からの失敗でロックされても、このパソコンからは入れる', `status=${localAfterLock.status}`);
  const readToken = () => JSON.parse(fs.readFileSync(configFile, 'utf8')).adminToken;

  // パスワード変更: 自分以外のログインと、すべての PIN が切れる
  const otherDev = await request(base, "POST", "/api/admin/login", { headers: local, body: { password: adminPw } });
  const asOther = Object.assign({ authorization: `Admin ${otherDev.json.session}` }, local);
  const asOperator = Object.assign({ authorization: `Admin ${localAfterLock.json.session}` }, local);
  const pin2 = await request(base, 'POST', '/api/admin/pin', { headers: asOther, body: { pin: '135790' } });
  const pwChange = await request(base, 'POST', '/api/admin/password', { headers: asOperator, body: { currentPassword: adminPw, password: 'Kagi-Admin-Pass-2027!' } });
  assert(pwChange.status === 200, 'ログイン中の端末からパスワードを変更できる', pwChange.text);
  const operatorAfter = await request(base, 'GET', '/api/admin/overview', { headers: asOperator });
  const otherAfter = await request(base, 'GET', '/api/admin/overview', { headers: asOther });
  assert(operatorAfter.status === 200 && otherAfter.status === 401, '変更した端末はそのまま、ほかの端末はログアウトされる', `${operatorAfter.status}/${otherAfter.status}`);
  const oldPinLogin = await request(base, 'POST', '/api/admin/pin-login', { headers: local, body: { device: pin2.json.device, pin: '135790' } });
  assert(oldPinLogin.status === 401 && oldPinLogin.json.error === 'pin_reset', 'パスワードを変えると、それまでの PIN は使えない', oldPinLogin.text);
  const oldPwLogin = await request(base, 'POST', '/api/admin/login', { headers: local, body: { password: adminPw } });
  const newPwLogin = await request(base, 'POST', '/api/admin/login', { headers: local, body: { password: 'Kagi-Admin-Pass-2027!' } });
  assert(oldPwLogin.status === 401 && newPwLogin.status === 200, '古いパスワードでは入れず、新しいパスワードで入れる', `${oldPwLogin.status}/${newPwLogin.status}`);

  // 管理者アカウント初期化: ログイン中ならパスワードの確認つきで。トークンもパスワードも消える
  const tokenBeforeReset = readToken();
  const asNew = Object.assign({ authorization: `Admin ${newPwLogin.json.session}` }, local);
  const resetNoPw = await request(base, 'POST', '/api/admin/reset', { headers: asNew, body: {} });
  assert(resetNoPw.status === 400, '初期化は、ログイン中でもパスワードの確認が要る', `status=${resetNoPw.status}`);
  const resetNoAuth = await request(base, 'POST', '/api/admin/reset', { headers: local, body: {} });
  assert(resetNoAuth.status === 401, 'ログインもトークンも無ければ初期化できない', `status=${resetNoAuth.status}`);
  const resetBadPw = await request(base, 'POST', '/api/admin/reset', { headers: asNew, body: { password: adminPw } });
  assert(resetBadPw.status === 403, 'パスワードが違えば初期化しない', `status=${resetBadPw.status}`);
  const reset = await request(base, 'POST', '/api/admin/reset', { headers: asNew, body: { password: 'Kagi-Admin-Pass-2027!' } });
  const cfgReset = JSON.parse(fs.readFileSync(configFile, 'utf8'));
  assert(reset.status === 200 && !reset.json.token && cfgReset.adminToken !== tokenBeforeReset && !cfgReset.adminPasswordHash,
    '初期化すると、トークンが作り直され、パスワードも消える（新しいトークンは返さない）', reset.text);
  const afterResetView = await request(base, 'GET', '/api/admin/overview', { headers: asOperator });
  assert(afterResetView.status === 401, '初期化するとすべての端末がログアウトされる', `status=${afterResetView.status}`);
  const mode = await request(base, 'GET', '/api/admin/mode', { headers: remote });
  assert(mode.json.remoteEnabled === false, '初期化の後は、最初の登録の状態に戻る');

  // パスワードを忘れたとき: どの URL からでも、config.json のトークンで初期化できる
  const setup2 = await request(base, 'POST', '/api/admin/setup', { headers: remote, body: { token: readToken(), password: adminPw } });
  assert(setup2.status === 200, '新しいトークンと新しいパスワードで登録し直せる', setup2.text);

  // パスキー（2 段階認証）。ソフトウェアで作った認証器で、登録とログインを確かめる
  {
    const asAdmin = Object.assign({ authorization: `Admin ${setup2.json.session}` }, remote);
    const origin = 'https://admin.example.com';
    const rpHash = crypto.createHash('sha256').update('admin.example.com').digest();
    const { publicKey, privateKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' });
    const credId = crypto.randomBytes(16);
    const id = credId.toString('base64url');
    const b64u = (b) => Buffer.from(b).toString('base64url');
    const makeCreate = (opts, { flags = 0x45, originOf = origin } = {}) => {
      const cd = Buffer.from(JSON.stringify({ type: 'webauthn.create', challenge: opts.challenge, origin: originOf, crossOrigin: false }));
      const len = Buffer.alloc(2); len.writeUInt16BE(credId.length);
      const ad = Buffer.concat([rpHash, Buffer.from([flags]), Buffer.alloc(4), Buffer.alloc(16), len, credId, Buffer.from([0xa0])]);
      return { id, clientDataJSON: b64u(cd), authenticatorData: b64u(ad), publicKey: b64u(publicKey.export({ type: 'spki', format: 'der' })), publicKeyAlgorithm: -7 };
    };
    let count = 0;
    const makeGet = (opts, { flags = 0x05, signCount = ++count, key = privateKey } = {}) => {
      const cd = Buffer.from(JSON.stringify({ type: 'webauthn.get', challenge: opts.challenge, origin, crossOrigin: false }));
      const n = Buffer.alloc(4); n.writeUInt32BE(signCount);
      const ad = Buffer.concat([rpHash, Buffer.from([flags]), n]);
      const sig = crypto.sign('sha256', Buffer.concat([ad, crypto.createHash('sha256').update(cd).digest()]), key);
      return { id, clientDataJSON: b64u(cd), authenticatorData: b64u(ad), signature: b64u(sig) };
    };

    const noPw = await request(base, 'POST', '/api/admin/passkeys/options', { headers: asAdmin, body: { name: 'x' } });
    assert(noPw.status === 400, 'パスキーの登録には管理者パスワードの確認が要る', `status=${noPw.status}`);
    const o1 = await request(base, 'POST', '/api/admin/passkeys/options', { headers: asAdmin, body: { password: adminPw, name: 'テストの鍵' } });
    assert(o1.status === 200 && o1.json.options.rp.id === 'admin.example.com' && o1.json.options.authenticatorSelection.userVerification === 'required',
      'パスキー登録の準備ができる（本人の確認を必須にする）', o1.text);
    const noUv = await request(base, 'POST', '/api/admin/passkeys', { headers: asAdmin, body: { ticket: o1.json.ticket, credential: makeCreate(o1.json.options, { flags: 0x41 }) } });
    assert(noUv.status === 400, '本人の確認（指紋・顔など）をしていないパスキーは登録しない', noUv.text);
    const o2 = await request(base, 'POST', '/api/admin/passkeys/options', { headers: asAdmin, body: { password: adminPw, name: 'テストの鍵' } });
    const badOrigin = await request(base, 'POST', '/api/admin/passkeys', { headers: asAdmin, body: { ticket: o2.json.ticket, credential: makeCreate(o2.json.options, { originOf: 'https://evil.example' }) } });
    assert(badOrigin.status === 400, '別のサイトで作られた応答は登録しない', badOrigin.text);
    const o3 = await request(base, 'POST', '/api/admin/passkeys/options', { headers: asAdmin, body: { password: adminPw, name: 'テストの鍵' } });
    const other = await request(base, 'POST', '/api/admin/login', { headers: local, body: { password: adminPw } });
    const asOther2 = Object.assign({ authorization: `Admin ${other.json.session}` }, local);
    const saved = await request(base, 'POST', '/api/admin/passkeys', { headers: asAdmin, body: { ticket: o3.json.ticket, credential: makeCreate(o3.json.options) } });
    assert(saved.status === 200, 'パスキーを登録できる', saved.text);
    const otherAfterPk = await request(base, 'GET', '/api/admin/overview', { headers: asOther2 });
    const selfAfterPk = await request(base, 'GET', '/api/admin/overview', { headers: asAdmin });
    assert(otherAfterPk.status === 401 && selfAfterPk.status === 200 && selfAfterPk.json.passkeys === 1,
      '登録すると、ほかの端末（パスキー無しで入った端末）はログアウトされる', `${otherAfterPk.status}/${selfAfterPk.status}`);
    const list = await request(base, 'GET', '/api/admin/passkeys', { headers: asAdmin });
    assert(list.json.items.length === 1 && list.json.items[0].name === 'テストの鍵' && !list.text.includes('publicKey'), '一覧に名前が出る（鍵そのものは出さない）', list.text);

    const pw = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
    assert(pw.status === 200 && pw.json.needPasskey === true && !pw.json.session, 'パスキーを登録すると、パスワードだけでは入れない（次にパスキーを求める）', pw.text);
    const wrongKey = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' }).privateKey;
    const forged = await request(base, 'POST', '/api/admin/login/passkey', { headers: remote, body: { ticket: pw.json.ticket, credential: makeGet(pw.json.options, { key: wrongKey }) } });
    assert(forged.status === 401 && !forged.json.session, '別の鍵で署名したものでは入れない', forged.text);
    const replay = await request(base, 'POST', '/api/admin/login/passkey', { headers: remote, body: { ticket: pw.json.ticket, credential: makeGet(pw.json.options) } });
    assert(replay.status === 401 && replay.json.error === 'passkey_expired', '一度使った札はもう使えない', replay.text);
    const pwB = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
    const noUvGet = await request(base, 'POST', '/api/admin/login/passkey', { headers: remote, body: { ticket: pwB.json.ticket, credential: makeGet(pwB.json.options, { flags: 0x01 }) } });
    assert(noUvGet.status === 401, '本人の確認をしていないパスキーでは入れない', noUvGet.text);
    const pwC = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
    const good = await request(base, 'POST', '/api/admin/login/passkey', { headers: remote, body: { ticket: pwC.json.ticket, credential: makeGet(pwC.json.options) } });
    assert(good.status === 200 && good.json.session, 'パスワードとパスキーの両方で入れる', good.text);
    const pwD = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
    const cloned = await request(base, 'POST', '/api/admin/login/passkey', { headers: remote, body: { ticket: pwD.json.ticket, credential: makeGet(pwD.json.options, { signCount: 1 }) } });
    assert(cloned.status === 401, '使用回数が戻ったパスキー（複製の疑い）では入れない', cloned.text);

    const asGood = Object.assign({ authorization: `Admin ${good.json.session}` }, remote);
    const pinSet = await request(base, 'POST', '/api/admin/pin', { headers: asGood, body: { pin: '864213' } });
    const pinStep = await request(base, 'POST', '/api/admin/pin-login', { headers: remote, body: { device: pinSet.json.device, pin: '864213' } });
    assert(pinStep.status === 200 && pinStep.json.needPasskey === true && !pinStep.json.session, 'PIN で入るときも、次にパスキーを求める', pinStep.text);
    const onion = await request(base, 'POST', '/api/admin/login', { headers: { host: 'abcdefghijklmnop.onion', 'x-forwarded-for': '127.0.0.1' }, body: { password: adminPw } });
    assert(onion.status === 403 && onion.json.error === 'passkey_other_host', 'パスキーを登録していないアドレスからは入れない', onion.text);

    // 回復コード（パスキーを無くしたとき用）
    const rcNoPw = await request(base, 'POST', '/api/admin/recovery-codes', { headers: asGood, body: {} });
    assert(rcNoPw.status === 400, '回復コードを作るには管理者パスワードの確認が要る', `status=${rcNoPw.status}`);
    const rc = await request(base, 'POST', '/api/admin/recovery-codes', { headers: asGood, body: { password: adminPw } });
    assert(rc.status === 200 && rc.json.codes.length === 10 && rc.json.codes.every((c) => /^[A-Z2-9]{5}-[A-Z2-9]{5}$/.test(c)), '回復コードを 10 個作れる', rc.text);
    const rcStore = JSON.stringify(Store.readAll(srv.dataDir));
    assert(!rc.json.codes.some((c) => rcStore.includes(c) || rcStore.includes(c.replace('-', ''))), '回復コードそのものは保存しない（元に戻せない印だけ）');
    const pwR = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
    assert(pwR.json.needPasskey && pwR.json.recoveryCodes === 10 && pwR.json.codeOnly === false, 'パスキーの画面で、回復コードが使えることが分かる', pwR.text);
    const badRc = await request(base, 'POST', '/api/admin/login/recovery', { headers: remote, body: { ticket: pwR.json.ticket, code: 'AAAAA-BBBBB' } });
    assert(badRc.status === 401, '違う回復コードでは入れない', badRc.text);
    const pwR2 = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
    const goodRc = await request(base, 'POST', '/api/admin/login/recovery', { headers: remote, body: { ticket: pwR2.json.ticket, code: rc.json.codes[0].toLowerCase().replace('-', ' ') } });
    assert(goodRc.status === 200 && goodRc.json.session && goodRc.json.recoveryCodesLeft === 9, 'パスキーの代わりに回復コードで入れる（大文字小文字・区切りは問わない）', goodRc.text);
    const pwR3 = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
    const reuse = await request(base, 'POST', '/api/admin/login/recovery', { headers: remote, body: { ticket: pwR3.json.ticket, code: rc.json.codes[0] } });
    assert(reuse.status === 401, '使った回復コードは二度と使えない', reuse.text);
    const noPwRc = await request(base, 'POST', '/api/admin/login/recovery', { headers: remote, body: { ticket: 'x'.repeat(43), code: rc.json.codes[1] } });
    assert(noPwRc.status === 401 && noPwRc.json.error === 'passkey_expired', 'パスワードを通っていなければ、回復コードだけでは入れない', noPwRc.text);
    const onion2 = await request(base, 'POST', '/api/admin/login', { headers: { host: 'abcdefghijklmnop.onion', 'x-forwarded-for': '127.0.0.1' }, body: { password: adminPw } });
    assert(onion2.status === 200 && onion2.json.needPasskey && onion2.json.codeOnly === true, 'パスキーの無いアドレスからでも、回復コードがあれば 2 段階目に進める', onion2.text);

    const rmNoPw = await request(base, 'POST', '/api/admin/passkeys/remove', { headers: asGood, body: { id } });
    assert(rmNoPw.status === 400, 'パスキーを消すにも管理者パスワードの確認が要る', `status=${rmNoPw.status}`);
  }
  const forgotBad = await request(base, 'POST', '/api/admin/reset', { headers: remote, body: { token: 'x'.repeat(32) } });
  assert(forgotBad.status === 401, 'パスワードを忘れたときの初期化は、トークンが違えばできない', `status=${forgotBad.status}`);
  const forgot = await request(base, 'POST', '/api/admin/reset', { headers: remote, body: { token: readToken() } });
  const cfgForgot = JSON.parse(fs.readFileSync(configFile, 'utf8'));
  assert(forgot.status === 200 && !cfgForgot.adminPasswordHash, 'パスワードを忘れても、トークンで初期化して登録し直せる', forgot.text);
  const setup3 = await request(base, 'POST', '/api/admin/setup', { headers: remote, body: { token: readToken(), password: adminPw } });
  const after3 = await request(base, 'POST', '/api/admin/login', { headers: remote, body: { password: adminPw } });
  assert(setup3.status === 200 && after3.status === 200 && after3.json.session && !after3.json.needPasskey,
    'パスキーを無くしても、トークンで初期化すればパスワードで入り直せる（パスキーも消える）', after3.text);
}

(async () => {
  const srv = await startTestServer({ publicBaseUrl: 'https://kagi.example.com' });
  try {
    await main(srv);
  } catch (err) {
    if (!String(err.message).startsWith('中断')) { failed++; console.log(`\n\x1b[31m途中で止まりました: ${err.message}\x1b[0m`); }
  } finally {
    srv.stop();
  }
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exitCode = failed ? 1 : 0;
})();
