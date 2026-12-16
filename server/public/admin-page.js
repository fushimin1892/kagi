(() => {
  'use strict';
  // 画面を拡大させない（iPhone の Safari は user-scalable=no を無視するので、拡大の指の動きも止める）
  for (const type of ['gesturestart', 'gesturechange', 'gestureend']) {
    document.addEventListener(type, (e) => e.preventDefault(), { passive: false });
  }
  document.addEventListener('touchmove', (e) => { if (e.touches.length > 1) e.preventDefault(); }, { passive: false });
  // パソコン: Ctrl（Mac は ⌘）と ＋ / − / 0、Ctrl とホイール、タッチパッドで指を広げる動き
  document.addEventListener('keydown', (e) => {
    if ((e.ctrlKey || e.metaKey) && ['+', '-', '=', '_', '0', ';'].includes(e.key)) e.preventDefault();
    if ((e.ctrlKey || e.metaKey) && ['NumpadAdd', 'NumpadSubtract', 'Numpad0'].includes(e.code)) e.preventDefault();
  }, true);
  window.addEventListener('wheel', (e) => { if (e.ctrlKey) e.preventDefault(); }, { passive: false, capture: true });
  const DEVICE_TOKEN_KEY = 'kagi-admin-device-token';
  const SESSION_KEY = 'kagi-admin-session';
  const LOCAL_TOKEN_KEY = 'kagi-admin-token';
  const PIN_DEVICE_KEY = 'kagi-admin-pin-device';
  let limitsEdited = false; // 上限の欄を書き換えて、まだ保存していない
  const $ = (id) => document.getElementById(id);
  const store = {
    get: (s, k) => { try { return s.getItem(k) || ''; } catch { return ''; } },
    set: (s, k, v) => { try { v ? s.setItem(k, v) : s.removeItem(k); } catch {} },
  };

  let mode = { local: false, remoteEnabled: false };
  // 以前の版はこのパソコンで管理用トークンをタブに残していた。今はパスワードで入るので消しておく
  store.set(sessionStorage, LOCAL_TOKEN_KEY, '');
  let session = store.get(sessionStorage, SESSION_KEY);

  const el = (tag, text, cls) => {
    const e = document.createElement(tag);
    if (text !== undefined && text !== null) e.textContent = String(text);
    if (cls) e.className = cls;
    return e;
  };
  const fmtBytes = (n) => {
    if (n === null || n === undefined) return '-';
    const u = ['B', 'KB', 'MB', 'GB', 'TB'];
    let v = n; let i = 0;
    while (v >= 1024 && i < u.length - 1) { v /= 1024; i += 1; }
    return `${v.toFixed(v < 10 && i > 0 ? 1 : 0)} ${u[i]}`;
  };
  const fmtDate = (t) => (t ? new Date(t).toLocaleString('ja-JP') : '-');
  const showMsg = (text, kind) => { const m = $('msg'); m.textContent = text; m.className = `msg show ${kind || 'ok'}`; };
  const hideMsg = () => { $('msg').className = 'msg'; };
  // 浮かんだ知らせは、押すと消える。うまくいった知らせは 6 秒で自動で消える
  let msgTimer = 0;
  $('msg').addEventListener('click', hideMsg);
  new MutationObserver(() => {
    clearTimeout(msgTimer);
    if ($('msg').classList.contains('ok')) msgTimer = setTimeout(hideMsg, 6000);
  }).observe($('msg'), { attributes: true, attributeFilter: ['class'] });
  const dl = (pairs) => {
    const d = el('dl');
    for (const [k, v] of pairs) d.append(el('dt', k), el('dd', v));
    return d;
  };
  const button = (text, cls, data) => {
    const b = el('button', text, cls);
    b.type = 'button';
    Object.assign(b.dataset, data);
    return b;
  };

  async function api(method, path, body) {
    const headers = {};
    if (session) headers.authorization = `Admin ${session}`;
    if (body) headers['content-type'] = 'application/json';
    let res;
    try {
      res = await fetch(path, { method, headers, body: body ? JSON.stringify(body) : undefined });
    } catch {
      const err = new Error('サーバーにつながりません。通信できる状態になってから、もう一度お試しください。');
      err.code = 'offline';
      throw err;
    }
    const json = await res.json().catch(() => ({}));
    if (!res.ok) {
      const err = new Error(json.message || `エラー (${res.status})`);
      err.status = res.status;
      err.code = json.error;
      throw err;
    }
    return json;
  }

  // 小さなアイコン（線の絵）
  const ICONS = {
    users: '<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c.8-3.6 3.4-5.5 6.5-5.5s5.7 1.9 6.5 5.5"/><path d="M16 4.6a3.5 3.5 0 0 1 0 6.8M18.5 14.8c1.6.8 2.6 2.5 3 5.2"/>',
    video: '<rect x="3" y="5" width="13" height="14" rx="2"/><path d="M16 10l5-3v10l-5-3z"/>',
    note: '<path d="M5 4h14v16H5z"/><path d="M9 9h6M9 13h6M9 17h3"/>',
    link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
    pause: '<circle cx="12" cy="12" r="9"/><path d="M10 9v6M14 9v6"/>',
    disk: '<ellipse cx="12" cy="6" rx="8" ry="3"/><path d="M4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"/>',
    traffic: '<path d="M7 4v14M3 14l4 4 4-4M17 20V6M13 10l4-4 4 4"/>',
    free: '<rect x="3" y="6" width="18" height="12" rx="2"/><path d="M7 12h.01M11 12h6"/>',
    chat: '<path d="M4 5h16v11H9l-5 4z"/><rect x="9" y="8" width="6" height="5" rx="1"/><path d="M10.5 8V7a1.5 1.5 0 0 1 3 0v1"/>',
  };
  const icon = (name, color) => {
    const box = el('span', null, color ? `ico c-${color}` : 'ico');
    box.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[name]}</svg>`;
    return box;
  };

  function renderStatus(o) {
    const integ = o.integrity || {};
    const t = o.traffic || {};
    const st = o.storage || {};
    const checks = [];
    checks.push(integ.locked
      ? { s: 'bad', b: 'アプリの改ざんの見張り', d: '署名と違うファイルがあるため、サービスを止めています' }
      : integ.enabled
        ? { s: 'ok', b: 'アプリの改ざんの見張り', d: '署名どおりです' }
        : { s: 'warn', b: 'アプリの改ざんの見張り', d: '署名の鍵が無いため、見張っていません' });
    checks.push(o.passkeys > 0
      ? { s: 'ok', b: '管理者の 2 段階認証', d: `パスキー ${o.passkeys} 個で守られています` }
      : { s: 'warn', b: '管理者の 2 段階認証', d: '未登録（パスワードだけで入れます）', go: ['登録する', 'admin'] });
    if (o.passkeys > 0 && !o.recoveryCodes) {
      checks.push({ s: 'warn', b: '回復コード', d: 'パスキーを無くしたときの回復コードを作っていません', go: ['作る', 'admin'] });
    } else if (o.passkeys > 0 && o.recoveryCodes <= 2) {
      checks.push({ s: 'warn', b: '回復コード', d: `残りが ${o.recoveryCodes} 個です。作り直してください`, go: ['作る', 'admin'] });
    }
    checks.push(!o.registrationOpen
      ? { s: 'none', b: '新規登録', d: '止めています（手動）' }
      : o.registrationAutoClosed
        ? { s: 'warn', b: '新規登録', d: `自動で止めています（${o.registrationAutoClosed}）` }
        : { s: 'ok', b: '新規登録', d: '受け付けています' });
    if (st.limit && st.used >= st.limit) checks.push({ s: 'bad', b: '保存容量', d: '上限に達したため、動画を追加できません' });
    if (t.blocked) checks.push({ s: 'bad', b: '今月の転送量', d: '上限に達したため、動画の再生と APK の配布を止めています' });
    // 悪用の自動防御（作業量の証明）。大量の新規登録などを受けると、自動で計算を重くしている
    if (o.pow) {
      const names = { register: '新規登録', relay: 'チャット作成', support: '削除の申請' };
      const parts = Object.keys(names).filter((k) => o.pow[k]).map((k) => `${names[k]} ${o.pow[k].recent}`);
      const raised = Object.keys(names).filter((k) => o.pow[k] && o.pow[k].extraBits > 0);
      if (!o.pow.bits) {
        checks.push({ s: 'warn', b: '悪用の自動防御', d: '作業量の証明を使っていません' });
      } else if (raised.length) {
        checks.push({ s: 'warn', b: '悪用の自動防御', d: `大量の操作を受けて、自動で重くしています（${raised.map((k) => `${names[k]} ${2 ** o.pow[k].extraBits} 倍`).join('・')}）。直近 10 分: ${parts.join('・')}` });
      } else {
        checks.push({ s: 'ok', b: '悪用の自動防御', d: `平常です。直近 10 分: ${parts.join('・')}` });
      }
    }
    if (o.emergency) {
      checks.push({ s: 'bad', b: '緊急停止中', d: `${o.emergency.since} から、管理画面以外を止めています。「受け付け」の「緊急停止」から再開できます` });
    }
    // サーバーの守り（仮想マシンでだけ分かる）
    const pr = o.protection;
    if (pr) {
      checks.push(pr.logFiles === 0 && pr.logInMemory
        ? { s: 'ok', b: 'サーバーの記録', d: '残っていません（記録の置き場所はメモリの上だけ）' }
        : { s: 'warn', b: 'サーバーの記録', d: pr.logInMemory ? `中身のある記録が ${pr.logFiles} 件あります（1 秒ごとに消える設定です）` : '記録の置き場所がディスクのままです' });
      checks.push(pr.storeEncrypted
        ? { s: 'ok', b: '保存ファイルの暗号化', d: 'AES-256-GCM で暗号化しています' }
        : { s: 'bad', b: '保存ファイルの暗号化', d: '暗号化の鍵が見つからず、暗号化していません' });
      const sv = pr.services || {};
      const down = Object.entries({ tor: 'Tor（.onion）', caddy: 'https の入り口', 'kagi-scrub': '記録を消す見張り' })
        .filter(([k]) => sv[k] && sv[k] !== 'active').map(([, name]) => name);
      checks.push(down.length
        ? { s: 'bad', b: 'サーバーの仕組み', d: `止まっています: ${down.join('・')}` }
        : { s: 'ok', b: 'サーバーの仕組み', d: 'Tor・https の入り口・記録を消す見張りが動いています' });
      if (pr.onionCertDays !== null && pr.onionCertDays !== undefined) {
        checks.push(pr.onionCertDays < 30
          ? { s: 'warn', b: '.onion の証明書', d: `残り ${pr.onionCertDays} 日です（月 1 回の点検で自動で作り直します）` }
          : { s: 'ok', b: '.onion の証明書', d: `残り ${pr.onionCertDays} 日` });
      }
    }
    checks.push(o.mailMode === 'smtp'
      ? { s: 'ok', b: '確認メール', d: '送れる設定です' }
      : { s: 'warn', b: '確認メール', d: '開発モード（実際には送られません）' });

    const worst = checks.some((c) => c.s === 'bad') ? 'bad' : checks.some((c) => c.s === 'warn') ? 'warn' : 'ok';
    const ic = $('statusIcon');
    ic.className = `status-icon ${worst}`;
    $('statusCard').classList.remove('st-ok', 'st-warn', 'st-bad');
    $('statusCard').classList.add(`st-${worst}`);
    ic.textContent = worst === 'ok' ? '✓' : '!';
    $('statusTitle').textContent = { ok: 'すべて正常です', warn: '確かめてほしいことがあります', bad: 'すぐに対応が必要です' }[worst];
    $('statusNote').textContent = `ログイン中: 端末 ${o.sessions} 台・管理者 ${o.adminSessions} 人`;
    $('checks').replaceChildren(...checks.map((c) => {
      const li = el('li', null, c.s);
      const what = el('div', null, 'what');
      what.append(el('b', c.b), el('span', c.d));
      li.append(el('span', null, 'dot'), what);
      if (c.go) li.append(button(c.go[0], 'go', { action: 'goTab', id: c.go[1] }));
      return li;
    }));
  }

  function renderMeters(o) {
    const box = $('meters');
    box.replaceChildren();
    const meter = (ico, color, name, used, limit, extra) => {
      const m = el('div', null, 'meter');
      const line = el('div', null, 'line');
      line.append(icon(ico, color), el('b', name), el('span', limit ? `${fmtBytes(used)} / ${fmtBytes(limit)}` : `${fmtBytes(used)}（上限なし）`));
      m.append(line);
      if (limit) {
        const r = Math.min(1, used / limit);
        const bar = el('div', null, `bar${r >= 1 ? ' bad' : r >= 0.9 ? ' warn' : ''}`);
        const fill = el('i');
        fill.style.width = `${Math.max(1, Math.round(r * 100))}%`;
        bar.append(fill);
        m.append(bar);
      }
      if (extra) m.append(el('p', extra, 'note'));
      box.append(m);
    };
    const st = o.storage || {};
    meter('disk', 'blue', '保存容量', st.used || 0, st.limit || 0, '動画とシークレットチャットの合計');
    if (o.traffic) meter('traffic', 'purple', '今月の転送量', o.traffic.bytes, o.traffic.limit || 0);
    const d = el('div', null, 'meter');
    const line = el('div', null, 'line');
    // シークレットチャット: 大きさだけ（会話の数・相手・中身は管理者にも見えない）
    const sc = el('div', null, 'meter');
    const scLine = el('div', null, 'line');
    scLine.append(icon('chat', 'pink'), el('b', 'シークレットチャット'), el('span', `${fmtBytes(o.secretBytes || 0)} 使用中`));
    sc.append(scLine, el('p', '保存容量に含みます。中身・相手は見えません', 'note meter-note'));
    box.append(sc);
    const low = o.diskFree < 5 * 1024 ** 3;
    line.append(icon('free', low ? 'red' : 'teal'), el('b', 'ディスクの空き'), el('span', fmtBytes(o.diskFree), low ? 'bad-text' : ''));
    d.append(line);
    box.append(d);
  }

  function renderOverview(o) {
    renderStatus(o);
    renderMeters(o);
    const stats = $('stats');
    stats.replaceChildren();
    const add = (ico, color, label, value, sub) => {
      const r = el('div', null, 'row stat');
      const main = el('div', null, 'main');
      main.append(el('div', label, 't'));
      if (sub) main.append(el('div', sub, 's'));
      r.append(icon(ico, color), main, el('span', String(value), 'val'));
      stats.append(r);
    };
    add('users', 'blue', '利用者', `${o.users} 人`, o.unverified ? `メール未確認 ${o.unverified} 人` : '');
    add('video', 'pink', '動画', `${o.videos.count} 本`, fmtBytes(o.videos.bytes));
    add('note', 'orange', 'メモ / 予定', `${o.notes} / ${o.events}`);
    add('link', 'green', '共有リンク', `${o.shares} 件`);
    const integ = o.integrity || {};
    $('lockCard').classList.toggle('hidden', !integ.locked);
    $('lockProblems').replaceChildren(...(integ.problems || []).map((p) => el('li', p)));
    $('meta').textContent = '';
    const regOk = o.registrationOpen && !o.registrationAutoClosed;
    $('regState').replaceChildren(el('span', !o.registrationOpen ? '停止中' : o.registrationAutoClosed ? `自動で停止中（${o.registrationAutoClosed}）` : '受付中',
      `state ${regOk ? 'ok' : 'warn'}`));
    const t = $('regToggle');
    t.setAttribute('aria-checked', String(!!o.registrationOpen));
    t.dataset.next = o.registrationOpen ? 'close' : 'open';
    $('pendingState').textContent = o.pending.count
      ? `${o.pending.count} 件（${fmtBytes(o.pending.bytes)}）` : 'ありません';
    $('sweep').disabled = o.pending.count === 0;
    $('loginMailState').replaceChildren(el('span', o.loginMail ? '知らせる' : '知らせない', `state ${o.loginMail ? 'ok' : 'warn'}`));
    $('loginMailGo').textContent = o.loginMail ? '知らせないようにする' : '知らせるようにする';
    $('loginMailGo').dataset.next = o.loginMail ? 'off' : 'on';
    $('emergencyState').replaceChildren(el('span', o.emergency ? `停止中（${o.emergency.since} から）` : '動いています', `state ${o.emergency ? 'bad' : 'ok'}`));
    $('emergencyOpen').textContent = o.emergency ? '再開' : '止める';
    $('emergencyGo').textContent = o.emergency ? '再開する' : '緊急停止する';
    $('emergencyGo').dataset.next = o.emergency ? 'off' : 'on';
    $('emergencyFacts').classList.toggle('hidden', !!o.emergency);
    // 入力した値は、保存できるまで 5 秒ごとの再読み込みで消さない
    $('memoTagState').replaceChildren(o.memoTag
      ? el('span', '設定済み（ここにも表示されません）', 'state ok')
      : el('span', '未設定（チャットには誰も入れません）', 'state warn'));
    const lim = o.limits || {};
    if (!limitsEdited) {
      const num = (n, unit, digits) => String(Number(((n || 0) / unit).toFixed(digits)));
      $('limStorage').value = num(lim.maxTotalBytes, 1024 ** 3, 1);
      $('limStorageWarn').value = num(lim.storageWarnBytes, 1024 ** 3, 1);
      $('limTraffic').value = num(lim.monthlyTrafficBytes, 1024 ** 4, 2);
      $('limTrafficWarn').value = num(lim.trafficWarnBytes, 1024 ** 4, 2);
    }

    for (const id of ['remoteCard', 'resetCard', 'pinCard', 'passkeyCard']) $(id).classList.remove('hidden');
    $('adminIntro').textContent = 'パソコンでもスマホでも、同じ URL とパスワードで使えます。';
  }

  // 利用者の一覧（ID の先頭で絞り込める。絞り込みは画面の中だけで、サーバーには送らない）
  let allUsers = [];
  function renderUsers(items) {
    allUsers = items;
    const box = $('users');
    box.replaceChildren();
    const q = ($('userFilter').value || '').trim().toLowerCase();
    const shown = q ? items.filter((u) => u.id.toLowerCase().startsWith(q)) : items;
    $('userCount').textContent = q ? `${shown.length} / ${items.length} 人` : `${items.length} 人`;
    $('noUsers').textContent = items.length ? '当てはまる利用者はいません' : '利用者はまだいません';
    $('noUsers').classList.toggle('hidden', shown.length > 0);
    for (const u of shown) {
      const short = u.id.slice(0, 8);
      const row = el('div', null, 'li');
      row.append(el('div', (short.replace(/[^A-Za-z0-9]/g, '')[0] || 'K').toUpperCase(), 'avatar'));
      const body = el('div', null, 'body');
      const title = el('div', null, 'title');
      title.append(el('span', short, 'name'), u.anonymous
        ? el('span', 'ID のみ', 'tag info')
        : el('span', u.emailVerified ? '確認済み' : '未確認', `tag ${u.emailVerified ? 'ok' : 'warn'}`));
      if (u.hasRecoveryKey) title.append(el('span', '回復キー', 'tag info'));
      body.append(title);
      body.append(el('div', `動画 ${u.videos}・メモ ${u.notes}・予定 ${u.events}・共有 ${u.shares}`, 'sub'));
      const acts = el('div', null, 'acts hidden');
      acts.append(el('div', `${fmtBytes(u.videoBytes)}・${String(u.createdAt || '-').replace(/-/g, '/')} 登録`, 'sub when'));
      acts.append(
        button('ログインを切る', 'btn-sm', { action: 'logout', id: u.id, email: `アカウント ${short}` }),
        button('削除', 'btn-sm danger', { action: 'delete', id: u.id, email: `アカウント ${short}` }),
      );
      body.append(acts);
      const more = button('…', 'more-btn', { action: 'more' });
      more.setAttribute('aria-label', `アカウント ${short} の操作`);
      more.setAttribute('aria-expanded', 'false');
      row.append(body, more);
      box.append(row);
    }
  }

  function renderShares(items) {
    const box = $('shares');
    box.replaceChildren();
    $('shareCount').textContent = `${items.length} 件`;
    $('noShares').classList.toggle('hidden', items.length > 0);
    for (const s of items) {
      const row = el('div', null, 'li');
      row.append(icon('link', 'green'));
      const body = el('div', null, 'body');
      body.append(el('div', s.owner, 'title'));
      const views = s.maxViews ? `${s.views} / ${s.maxViews} 回` : `${s.views} 回`;
      body.append(el('div', `動画 ${s.videos} 本・閲覧 ${views}・期限 ${s.expiresAt ? fmtDate(s.expiresAt) : 'なし'}`, 'sub'));
      body.append(el('div', `リンクの印 ${s.id}・作成 ${fmtDate(s.createdAt)}`, 'sub'));
      row.append(body, button('無効に', 'btn-sm danger', { action: 'revoke', token: s.id }));
      box.append(row);
    }
  }

  // 表示（自動 / ライト / ダーク）。admin-theme.js が覚えて、読み込みの最初に効かせる
  function renderModes() {
    const theme = window.kagiAdminTheme;
    if (!theme) return;
    const mode = theme.get();
    for (const b of document.querySelectorAll('#modes .mode')) b.setAttribute('aria-pressed', String(b.dataset.mode === mode));
    $('modeNote').textContent = mode === 'system'
      ? '端末の設定（ライト / ダーク）に合わせて切り替わります。'
      : 'このブラウザでは常にこの表示を使います。';
  }
  $('modes').addEventListener('click', (e) => {
    const b = e.target.closest('.mode');
    if (!b || !window.kagiAdminTheme) return;
    window.kagiAdminTheme.set(b.dataset.mode);
    renderModes();
  });
  renderModes();

  let passkeyCount = 0;
  function renderPasskeys(pk) {
    passkeyCount = pk.items.length;
    const box = $('passkeys');
    box.replaceChildren();
    $('pkHost').textContent = pk.rpId || '-';
    // 未登録の知らせは、概要の「サービスの状態」に出す（同じ知らせを 2 度出さない）
    $('pkWarn').classList.add('hidden');
    $('rcState').replaceChildren(pk.recoveryCodes
      ? el('span', `残り ${pk.recoveryCodes} 個`, `state ${pk.recoveryCodes <= 2 ? 'warn' : 'ok'}`)
      : el('span', '未作成', 'state warn'));
    $('rcOpen').textContent = pk.recoveryCodes ? '作り直す' : '作る';
    $('rcMake').textContent = pk.recoveryCodes ? '回復コードを作り直す' : '回復コードを作る';
    $('tabAdmin').querySelector('.ic').classList.toggle('dot', pk.items.length === 0);
    $('passkeyState').replaceChildren(pk.items.length
      ? el('span', `${pk.items.length} 個・有効`, 'state ok')
      : el('span', '未登録', 'state warn'));
    for (const p of pk.items) {
      const r = el('div', null, 'sub-row');
      const main = el('div', null, 'main');
      main.append(el('div', p.name, 't'), el('div', `${p.rpId}・${p.createdAt}`, 's'));
      r.append(main, button('消す', 'btn-sm danger', { action: 'pkRemove', id: p.id, email: p.name }));
      box.append(r);
    }
  }

  // WebAuthn の値（base64url）とバイト列の変換
  const fromB64u = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
  const toB64u = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  const noPasskeys = () => !window.PublicKeyCredential || !navigator.credentials;

  async function passkeyGet(options) {
    if (noPasskeys()) throw new Error('このブラウザはパスキーに対応していません');
    const cred = await navigator.credentials.get({
      publicKey: Object.assign({}, options, {
        challenge: fromB64u(options.challenge),
        allowCredentials: options.allowCredentials.map((c) => ({ type: c.type, id: fromB64u(c.id) })),
      }),
    });
    if (!cred) throw new Error('パスキーで確かめられませんでした');
    return {
      id: toB64u(cred.rawId),
      clientDataJSON: toB64u(cred.response.clientDataJSON),
      authenticatorData: toB64u(cred.response.authenticatorData),
      signature: toB64u(cred.response.signature),
    };
  }

  async function passkeyCreate(options) {
    if (noPasskeys()) throw new Error('このブラウザはパスキーに対応していません');
    const cred = await navigator.credentials.create({
      publicKey: Object.assign({}, options, {
        challenge: fromB64u(options.challenge),
        user: Object.assign({}, options.user, { id: fromB64u(options.user.id) }),
        excludeCredentials: options.excludeCredentials.map((c) => ({ type: c.type, id: fromB64u(c.id) })),
      }),
    });
    if (!cred) throw new Error('パスキーを作れませんでした');
    const r = cred.response;
    if (typeof r.getPublicKey !== 'function' || !r.getPublicKey()) {
      throw new Error('このブラウザはパスキーの公開鍵を渡せません。新しいブラウザでお試しください');
    }
    return {
      id: toB64u(cred.rawId),
      clientDataJSON: toB64u(r.clientDataJSON),
      authenticatorData: toB64u(r.getAuthenticatorData()),
      publicKey: toB64u(r.getPublicKey()),
      publicKeyAlgorithm: r.getPublicKeyAlgorithm(),
    };
  }

  // パスワードか PIN が通ったあと。パスキーが要るなら、パスキーの画面を出して確かめる
  let pendingPasskey = null;
  async function finishLogin(r) {
    if (!r.needPasskey) {
      session = r.session;
      store.set(sessionStorage, SESSION_KEY, session);
      return true;
    }
    // パスキーは、ボタンを押したその場で呼ぶ（iPhone の Safari は、通信を待った後だと断る）
    pendingPasskey = r;
    $('gate').classList.add('hidden');
    $('pinGate').classList.add('hidden');
    $('passkeyGate').classList.remove('hidden');
    // このアドレス用のパスキーが無いときは、回復コードだけを出す
    $('passkeyGoBox').classList.toggle('hidden', !!r.codeOnly);
    $('useRecovery').classList.toggle('hidden', !!r.codeOnly || !r.recoveryCodes);
    $('recoveryForm').classList.toggle('hidden', !r.codeOnly);
    $('rcCode').value = '';
    if (r.codeOnly) $('rcCode').focus(); else $('passkeyGo').focus();
    return false;
  }
  async function passkeyStep() {
    const r = pendingPasskey;
    if (!r) return false;
    hideMsg();
    try {
      const credential = await passkeyGet(r.options);
      const done = await api('POST', '/api/admin/login/passkey', { ticket: r.ticket, credential });
      pendingPasskey = null;
      session = done.session;
      store.set(sessionStorage, SESSION_KEY, session);
      return true;
    } catch (err) {
      if (err.code === 'passkey_expired' || err.code === 'bad_passkey' || err.code === 'admin_locked') {
        pendingPasskey = null;
        showGate();
      }
      showMsg(err.name === 'NotAllowedError' ? 'パスキーでの確認が取り消されたか、時間切れになりました。もう一度押してください。' : err.message, 'error');
      return false;
    }
  }

  // PIN が使えないときに代わりに入る方法。このパソコンでは管理用トークン、スマホでは管理者パスワード
  const fallbackName = () => '管理者パスワード';

  function renderPinCard() {
    const has = !!store.get(localStorage, PIN_DEVICE_KEY);
    $('pinState').replaceChildren(has
      ? el('span', '設定済み', 'state ok')
      : el('span', '未設定', 'state none'));
    $('pinSet').textContent = has ? '変更' : '設定';
    $('pinRemove').classList.toggle('hidden', !has);
    $('pinSet').disabled = !mode.remoteEnabled;
    if (!mode.remoteEnabled) $('pinState').textContent = '先に管理者パスワードを設定すると、PIN を使えます。';
  }

  const LIVE_INTERVAL_MS = 5000;
  const motion = {
    reveal: (targets) => window.kagiMotion?.reveal(targets),
    flash: (target) => window.kagiMotion?.flash(target),
  };
  const known = { users: null, shares: null };

  function markNew(kind, boxId, ids) {
    const before = known[kind];
    known[kind] = new Set(ids);
    if (!before) return;
    const cards = $(boxId).children;
    ids.forEach((id, i) => { if (!before.has(id) && cards[i]) motion.flash(cards[i]); });
  }
  const shown = { overview: '', users: '', shares: '', passkeys: '' };
  let liveTimer = 0;

  async function load() {
    const [o, u, s, pk] = await Promise.all([
      api('GET', '/api/admin/overview'),
      api('GET', '/api/admin/users'),
      api('GET', '/api/admin/shares'),
      api('GET', '/api/admin/passkeys'),
    ]);
    mode.remoteEnabled = o.remoteEnabled;
    const changed = (key, value) => {
      const text = JSON.stringify(value);
      if (shown[key] === text) return false;
      shown[key] = text;
      return true;
    };
    const { time, ...overview } = o;
    const firstView = $('main').classList.contains('hidden');
    if (changed('overview', overview)) {
      const before = Array.from($('stats').children, (n) => n.textContent);
      renderOverview(o);
      if (before.length) Array.from($('stats').children).forEach((n, i) => { if (n.textContent !== before[i]) motion.flash(n); });
    }
    if (changed('users', u.items)) { renderUsers(u.items); markNew('users', 'users', u.items.map((x) => x.id)); }
    if (changed('shares', s.items)) { renderShares(s.items); markNew('shares', 'shares', s.items.map((x) => x.id)); }
    if (changed('passkeys', pk)) renderPasskeys(pk);
    if (firstView) queueMicrotask(() => motion.reveal($('main').querySelectorAll('.tab.active > section:not(.hidden)')));
    renderPinCard();
    $('liveStamp').textContent = `自動で更新中・${new Date().toLocaleTimeString('ja-JP', { hour: '2-digit', minute: '2-digit' })}`;
    startLive();
    $('gate').classList.add('hidden');
    $('pinGate').classList.add('hidden');
    $('passkeyGate').classList.add('hidden');
    $('main').classList.remove('hidden');
    $('gateWrap').classList.add('hidden');
    $('tabbar').classList.remove('hidden');
    $('wrap').classList.remove('no-tabs');
    $('logout').classList.remove('hidden');
  }

  // 利用者のアプリの ⌫ のキー（Flutter の Icons.backspace_outlined）と同じ図形
  const BACKSPACE_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M22 3H7c-.69 0-1.23.35-1.59.88L0 12l5.41 8.11c.36.53.9.89 1.59.89h15c1.1 0 2-.9 2-2V5c0-1.1-.9-2-2-2zm0 16H7.07L2.4 12l4.66-7H22v14zm-11.59-2L14 13.41 17.59 17 19 15.59 15.41 12 19 8.41 17.59 7 14 10.59 10.41 7 9 8.41 12.59 12 9 15.59z"/></svg>';
  const PIN_NOTE = 'この端末に設定した管理者 PIN で入ります。';
  // PIN を間違えたときの知らせは、画面の上ではなく説明の場所に出す（カードの位置を動かさない）
  function pinNote(text) {
    $('pinNote').textContent = text || PIN_NOTE;
    $('pinNote').classList.toggle('error', !!text);
  }
  let pinValue = '';
  let pinBusy = false;
  let usePasswordNow = false;
  // 最初の登録で、手順 1 で確かめた管理用トークン（手順 2 でパスワードと一緒に送る。画面の外には残さない）
  let setupToken = '';
  const drawDots = (error) => {
    const dots = $('pinDots');
    dots.replaceChildren();
    dots.classList.toggle('error', !!error);
    for (let i = 0; i < Math.max(4, pinValue.length); i++) dots.append(el('span', null, i < pinValue.length ? 'on' : ''));
    // 「入る」は 4 桁そろうまで薄くして押せないようにする（利用者のアプリと同じ）
    const ok = $('keypad').querySelector('button[data-key="ok"]');
    if (ok) ok.disabled = pinValue.length < 4;
  };
  (() => {
    const pad = $('keypad');
    for (const k of ['1', '2', '3', '4', '5', '6', '7', '8', '9', 'del', '0', 'ok']) {
      const b = button(k === 'del' ? '' : k === 'ok' ? '入る' : k, k === 'ok' ? 'ok' : '', { key: k });
      if (k === 'del') b.innerHTML = BACKSPACE_SVG;
      b.setAttribute('aria-label', k === 'del' ? '1 文字消す' : k === 'ok' ? 'PIN で入る' : k);
      pad.append(b);
    }
    drawDots();
    pad.addEventListener('click', (e) => {
      const b = e.target.closest('button[data-key]');
      if (!b || pinBusy) return;
      const k = b.dataset.key;
      if (k === 'del') pinValue = pinValue.slice(0, -1);
      else if (k === 'ok') { pinLogin(); return; }
      else if (pinValue.length < 8) pinValue += k;
      if ($('pinNote').classList.contains('error')) pinNote('');
      drawDots();
    });
  })();

  async function pinLogin() {
    if (pinValue.length < 4 || pinBusy) return;
    hideMsg();
    const pin = pinValue;
    pinValue = '';
    // 押したらすぐ、説明の場所に「確かめています…」を出す（場所は同じなのでキーは動かない）
    pinBusy = true;
    $('pinNote').classList.remove('error');
    $('pinNote').textContent = '確かめています…';
    $('keypad').classList.add('busy');
    try {
      const r = await api('POST', '/api/admin/pin-login', {
        device: store.get(localStorage, PIN_DEVICE_KEY),
        pin,
      });
      drawDots();
      pinNote('');
      if (await finishLogin(r)) await load();
    } catch (err) {
      drawDots(true);
      pinNote(err.message);
      if (err.code === 'pin_reset' || err.code === 'admin_remote_disabled') {
        store.set(localStorage, PIN_DEVICE_KEY, '');
        showGate();
      }
    } finally {
      pinBusy = false;
      $('keypad').classList.remove('busy');
    }
  }

  function canUsePin() {
    return mode.remoteEnabled && !usePasswordNow
      && !!store.get(localStorage, PIN_DEVICE_KEY);
  }

  function startLive() {
    if (liveTimer) return;
    liveTimer = setInterval(() => {
      if (document.visibilityState === 'visible') tryLoad();
    }, LIVE_INTERVAL_MS);
  }

  function stopLive() {
    clearInterval(liveTimer);
    liveTimer = 0;
    for (const key of Object.keys(shown)) shown[key] = '';
    for (const key of Object.keys(known)) known[key] = null;
  }

  // 開いたまま 15 分さわらなければ、自動でログアウトする（画面は 5 秒ごとに自動で最新になるが、それは数えない）
  const IDLE_LIMIT_MS = 15 * 60 * 1000;
  let lastInput = Date.now();
  for (const ev of ['pointerdown', 'keydown', 'wheel', 'touchstart']) {
    document.addEventListener(ev, () => { lastInput = Date.now(); }, { passive: true, capture: true });
  }
  setInterval(async () => {
    if (!session || Date.now() - lastInput < IDLE_LIMIT_MS) return;
    lastInput = Date.now();
    try { await api('POST', '/api/admin/logout'); } catch {}
    session = ''; store.set(sessionStorage, SESSION_KEY, '');
    showGate('15 分操作がなかったので、ログアウトしました。');
  }, 30 * 1000);

  // 管理画面から離れたら（アプリの切り替え・別のタブ）中身をぼかす。30 秒以上離れていたら、戻ったときに入り直してもらう
  const AWAY_LIMIT_MS = 30 * 1000;
  let hiddenAt = 0;
  document.addEventListener('visibilitychange', async () => {
    if (document.visibilityState !== 'visible') {
      hiddenAt = Date.now();
      $('privacyCover').classList.remove('hidden');
      return;
    }
    const away = hiddenAt ? Date.now() - hiddenAt : 0;
    hiddenAt = 0;
    if (session && away > AWAY_LIMIT_MS) {
      try { await api('POST', '/api/admin/logout'); } catch {}
      session = ''; store.set(sessionStorage, SESSION_KEY, '');
      showGate('しばらく離れていたので、もう一度入ってください。');
    } else if (liveTimer) {
      tryLoad();
    }
    $('privacyCover').classList.add('hidden');
  });

  function showGate(note) {
    stopLive();
    $('gateWrap').classList.remove('hidden');
    $('tabbar').classList.add('hidden');
    $('wrap').classList.add('no-tabs');
    pendingPasskey = null;
    $('passkeyGate').classList.add('hidden');
    $('main').classList.add('hidden');
    $('forgotGate').classList.add('hidden');
    $('logout').classList.add('hidden');
    if (canUsePin()) {
      $('usePassword').textContent = `${fallbackName()}で入る`;
      $('gate').classList.add('hidden');
      $('pinGate').classList.remove('hidden');
      pinValue = '';
      pinNote('');
      drawDots();
      return;
    }
    $('pinGate').classList.add('hidden');
    $('gate').classList.remove('hidden');
    $('setupBack').classList.add('hidden');
    if (!mode.remoteEnabled && !setupToken) {
      // 最初の 1 回・手順 1: 管理用トークンを確かめる
      $('gateTitle').textContent = '管理者の登録 1/2：管理用トークン';
      $('tokenLabel').textContent = '管理用トークン（config.json の adminToken）';
      $('tokenBox').classList.remove('hidden');
      $('passBox').classList.add('hidden');
      $('newPwBox').classList.add('hidden');
      $('gateSubmit').textContent = '次へ';
      $('forgotLink').classList.add('hidden');
      $('gateNote').textContent = note || '最初の 1 回だけ、config.json の adminToken を入れてください。次の画面で管理者パスワードを決めます。';
    } else if (!mode.remoteEnabled) {
      // 手順 2: 管理者パスワードを決める
      $('gateTitle').textContent = '管理者の登録 2/2：管理者パスワードを決める';
      $('tokenBox').classList.add('hidden');
      $('passBox').classList.add('hidden');
      $('newPwBox').classList.remove('hidden');
      $('gateSubmit').textContent = '登録する';
      $('forgotLink').classList.add('hidden');
      $('setupBack').classList.remove('hidden');
      $('gateNote').textContent = note || 'トークンを確認しました。これから使う管理者パスワードを決めてください。次からはこのパスワードだけで入れます。';
    } else {
      // ログイン: パソコンでもスマホでも、管理者パスワードだけ
      $('newPwBox').classList.add('hidden');
      $('tokenBox').classList.add('hidden');
      $('forgotLink').classList.remove('hidden');
      $('gateSubmit').textContent = 'ログイン';
      $('gateTitle').textContent = '管理者ログイン';
      $('passBox').classList.remove('hidden');
      $('gateNote').textContent = note || '管理者パスワードを入力してください。';
    }
  }

  async function tryLoad() {
    try {
      await load();
    } catch (err) {
      if (err.status === 401) {
        session = ''; store.set(sessionStorage, SESSION_KEY, '');
        showGate();
      } else {
        showMsg(err.message, 'error');
      }
    }
  }

  async function run(fn, done) {
    hideMsg();
    try {
      const r = await fn();
      if (done) showMsg(typeof done === 'function' ? done(r) : done, 'ok');
      await load();
    } catch (err) {
      showMsg(err.message, 'error');
      if (err.status === 401) showGate();
    }
  }

  $('gateForm').addEventListener('submit', async (e) => {
    e.preventDefault();
    hideMsg();
    try {
      let registered = false;
      if (!mode.remoteEnabled && !setupToken) {
        const typed = $('token').value.trim();
        await api('POST', '/api/admin/setup/token', { token: typed });
        setupToken = typed;
        $('token').value = '';
        showGate();
        $('gateNewPw').focus();
        return;
      } else if (!mode.remoteEnabled) {
        const newPw = $('gateNewPw').value;
        if (newPw !== $('gateNewPw2').value) throw new Error('管理者パスワードの 2 回の入力が一致しません');
        const r = await api('POST', '/api/admin/setup', { token: setupToken, password: newPw });
        session = r.session;
        store.set(sessionStorage, SESSION_KEY, session);
        store.set(localStorage, PIN_DEVICE_KEY, '');
        setupToken = '';
        $('gateNewPw').value = ''; $('gateNewPw2').value = '';
        mode.remoteEnabled = true;
        registered = true;
      } else {
        const r = await api('POST', '/api/admin/login', { password: $('password').value });
        $('password').value = '';
        if (!(await finishLogin(r))) return;
      }
      $('password').value = '';
      usePasswordNow = false;
      await load();
      if (registered) {
        showMsg('管理者を登録しました。次からは、パソコンでもスマホでもこの URL で管理者パスワードを入れるだけで入れます。', 'ok');
      } else if (!store.get(localStorage, PIN_DEVICE_KEY) && mode.remoteEnabled) {
        showMsg('「この端末の PIN」で PIN を設定すると、次からは PIN だけで入れます。', 'ok');
      }
    } catch (err) {
      // 別のタブで登録や初期化をした後なら、画面の状態を合わせる
      if (err.code === 'admin_already_setup') { mode.remoteEnabled = true; setupToken = ''; }
      // トークンがその間に作り直されていたら、手順 1 からやり直す
      if (err.code === 'bad_admin_token') setupToken = '';
      if (err.code === 'admin_remote_disabled') { mode.remoteEnabled = false; setupToken = ''; }
      showMsg(err.message, 'error');
      showGate();
    }
  });

  // あまり使わない長いカード（data-fold="closed"）だけ、見出しを押すと閉じたり開いたりできる。最初は閉じておく。
  // 開いた・閉じたはこのブラウザだけに覚える（サーバーには送らない）
  const FOLD_KEY = 'kagi-admin-folds';
  let foldState = {};
  try { foldState = JSON.parse(store.get(localStorage, FOLD_KEY) || '{}') || {}; } catch {}
  const saveFolds = () => store.set(localStorage, FOLD_KEY, JSON.stringify(foldState));
  function setOpen(sec, open) {
    sec.classList.toggle('collapsed', !open);
    const btn = sec.querySelector(':scope > h2 > .card-toggle');
    if (btn) btn.setAttribute('aria-expanded', String(open));
  }
  document.querySelectorAll('.tab > section.card[data-fold]').forEach((sec, n) => {
    const h = sec.querySelector(':scope > h2');
    if (!h) return;
    const key = `${sec.closest('.tab').dataset.tab}:${(h.firstChild && h.firstChild.textContent || String(n)).trim()}`;
    const body = el('div', null, 'card-body');
    body.id = `card-body-${n}`;
    while (h.nextSibling) body.append(h.nextSibling);
    sec.append(body);
    const btn = button('', 'card-toggle');
    btn.setAttribute('aria-controls', body.id);
    btn.append(...h.childNodes);
    btn.append(el('span', '›', 'chev'));
    h.append(btn);
    sec.dataset.foldKey = key;
    setOpen(sec, key in foldState ? foldState[key] === 'open' : sec.dataset.fold !== 'closed');
    btn.addEventListener('click', () => {
      const open = sec.classList.contains('collapsed');
      setOpen(sec, open);
      foldState[key] = open ? 'open' : 'closed';
      saveFolds();
    });
  });
  // 行の右の小さなボタン（data-open）で、その下の入力欄を開け閉めする
  function setPanel(id, open) {
    const p = $(id);
    if (!p) return;
    p.classList.toggle('hidden', !open);
    document.querySelectorAll(`[data-open="${id}"]`).forEach((b) => b.setAttribute('aria-expanded', String(open)));
  }
  document.querySelectorAll('[data-open]').forEach((b) => {
    b.setAttribute('aria-expanded', 'false');
    b.setAttribute('aria-controls', b.dataset.open);
    b.addEventListener('click', () => {
      const open = $(b.dataset.open).classList.contains('hidden');
      setPanel(b.dataset.open, open);
      if (open) $(b.dataset.open).querySelector('input')?.focus({ preventScroll: true });
    });
  });
  // ボタンで移った先のカードが閉じていたら開く
  function openCard(id) {
    if (id === 'passkeyCard') { setPanel('pkPanel', true); return; }
    const sec = $(id);
    if (sec && sec.classList.contains('collapsed')) {
      setOpen(sec, true);
      foldState[sec.dataset.foldKey] = 'open';
      saveFolds();
    }
  }

  // 下のタブ（アプリと同じ）。最後に開いたタブはこのブラウザだけに覚える
  const TAB_KEY = 'kagi-admin-tab';
  const TAB_TITLES = { home: '概要', users: '利用者', settings: '設定', admin: '管理者' };
  function showTab(name) {
    if (!TAB_TITLES[name]) name = 'home';
    document.querySelectorAll('.tab').forEach((t) => t.classList.toggle('active', t.dataset.tab === name));
    document.querySelectorAll('#tabbar button').forEach((b) => {
      if (b.dataset.go === name) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current');
    });
    $('tabTitle').textContent = TAB_TITLES[name];
    store.set(localStorage, TAB_KEY, name);
    window.scrollTo({ top: 0 });
    motion.reveal(document.querySelectorAll('.tab.active > section:not(.hidden)'));
  }
  $('tabbar').addEventListener('click', (e) => {
    const b = e.target.closest('button[data-go]');
    if (b) showTab(b.dataset.go);
  });
  showTab(store.get(localStorage, TAB_KEY) || 'home');

  $('logout').addEventListener('click', async () => {
    try { if (session) await api('POST', '/api/admin/logout'); } catch {}
    session = ''; store.set(sessionStorage, SESSION_KEY, '');
    showGate('ログアウトしました。');
  });
  $('recheck').addEventListener('click', () => run(() => api('POST', '/api/admin/integrity/check'),
    (r) => (r.locked ? 'まだ署名と違うファイルがあります' : '署名どおりに戻りました。サービスを再開しました')));

  $('usePassword').addEventListener('click', () => { usePasswordNow = true; hideMsg(); showGate(); });
  $('passkeyGo').addEventListener('click', async () => { if (await passkeyStep()) await tryLoad(); });
  $('pkWarnGo').addEventListener('click', () => {
    showTab('admin');
    openCard('passkeyCard');
    $('pkName').focus({ preventScroll: true });
  });
  $('passkeyCancel').addEventListener('click', () => { hideMsg(); showGate(); });
  $('useRecovery').addEventListener('click', () => {
    $('recoveryForm').classList.remove('hidden');
    $('useRecovery').classList.add('hidden');
    $('rcCode').focus();
  });
  $('recoveryForm').addEventListener('submit', async (e) => {
    e.preventDefault();
    const r = pendingPasskey;
    if (!r) { showGate(); return; }
    hideMsg();
    try {
      const done = await api('POST', '/api/admin/login/recovery', { ticket: r.ticket, code: $('rcCode').value });
      pendingPasskey = null;
      session = done.session;
      store.set(sessionStorage, SESSION_KEY, session);
      $('rcCode').value = '';
      await tryLoad();
      showMsg(done.recoveryCodesLeft
        ? `回復コードで入りました（残り ${done.recoveryCodesLeft} 個）。パスキーを無くしたなら、「管理者」タブで新しい端末のパスキーを登録し、無くした端末のパスキーを消してください。`
        : '回復コードで入りました。残りがありません。「管理者」タブで回復コードを作り直してください。', 'ok');
    } catch (err) {
      $('rcCode').value = '';
      pendingPasskey = null;
      showGate();
      showMsg(err.message, 'error');
    }
  });
  $('rcForm').addEventListener('submit', (e) => {
    e.preventDefault();
    const password = $('rcPw').value;
    if (!password) { showMsg('確認のため、管理者パスワードを入れてください', 'error'); return; }
    run(async () => {
      const r = await api('POST', '/api/admin/recovery-codes', { password });
      $('rcPw').value = '';
      $('rcList').replaceChildren(...r.codes.map((c) => el('li', c)));
      $('rcForm').classList.add('hidden');
      $('rcShow').classList.remove('hidden');
      $('rcShow').scrollIntoView({ block: 'center' });
    }, '回復コードを作りました。下のコードを紙に書き写してください。');
  });
  $('rcDone').addEventListener('click', () => {
    if (!confirm('紙に書き写しましたか？\n\n閉じると、このコードは二度と表示できません。')) return;
    $('rcList').replaceChildren();
    $('rcShow').classList.add('hidden');
    $('rcForm').classList.remove('hidden');
  });
  // 登録は 2 回に分けて押す。1 回目でパスワードを確かめて準備し、2 回目（「パスキーを作る」）でその場でパスキーを作る
  let pendingCreate = null;
  const resetCreate = () => {
    pendingCreate = null;
    $('pkCreate').classList.add('hidden');
    $('pkPrepare').classList.remove('hidden');
  };
  $('passkeyForm').addEventListener('submit', (e) => {
    e.preventDefault();
    const password = $('pkPw').value;
    if (!password) { showMsg('確認のため、管理者パスワードを入れてください', 'error'); return; }
    run(async () => {
      pendingCreate = await api('POST', '/api/admin/passkeys/options', { password, name: $('pkName').value });
      $('pkPw').value = '';
      $('pkPrepare').classList.add('hidden');
      $('pkCreate').classList.remove('hidden');
      $('pkCreate').focus();
    }, '「パスキーを作る」を押し、指紋・顔・端末のロック解除で確かめてください（3 分以内）。');
  });
  $('pkCreate').addEventListener('click', () => {
    const o = pendingCreate;
    if (!o) return;
    run(async () => {
      let credential;
      try {
        credential = await passkeyCreate(o.options);
      } catch (err) {
        throw new Error(err.name === 'NotAllowedError' ? 'パスキーの作成が取り消されたか、時間切れになりました。もう一度押してください' :
          err.name === 'InvalidStateError' ? 'この端末のパスキーは登録済みです' : err.message);
      }
      try {
        await api('POST', '/api/admin/passkeys', { ticket: o.ticket, credential });
      } finally {
        resetCreate();
      }
      $('pkName').value = '';
    }, 'パスキーを登録しました。次からはパスワード（または PIN）の後にパスキーで確かめます。ほかの端末はログアウトしました。');
  });
  document.addEventListener('keydown', (e) => {
    if ($('pinGate').classList.contains('hidden') || pinBusy) return;
    if (/^[0-9]$/.test(e.key) && pinValue.length < 8) { pinValue += e.key; drawDots(); }
    else if (e.key === 'Backspace') { pinValue = pinValue.slice(0, -1); drawDots(); }
    else if (e.key === 'Enter') pinLogin();
  });
  const closePinForm = () => {
    $('pinForm').classList.add('hidden');
    $('pinActions').classList.remove('hidden');
    $('newPin').value = ''; $('newPin2').value = '';
  };
  $('pinSet').addEventListener('click', () => {
    $('pinForm').classList.remove('hidden');
    $('pinActions').classList.add('hidden');
    $('newPin').focus();
  });
  $('pinCancel').addEventListener('click', closePinForm);
  $('pinFormEl').addEventListener('submit', (e) => {
    e.preventDefault();
    const a = $('newPin').value;
    if (!/^\d{6,8}$/.test(a)) { showMsg('PIN は 6〜8 桁の数字にしてください', 'error'); return; }
    if (a !== $('newPin2').value) { showMsg('2 回の入力が一致しません', 'error'); return; }
    const had = !!store.get(localStorage, PIN_DEVICE_KEY);
    run(async () => {
      const r = await api('POST', '/api/admin/pin', { pin: a, device: store.get(localStorage, PIN_DEVICE_KEY) || undefined });
      store.set(localStorage, PIN_DEVICE_KEY, r.device);
      closePinForm();
    }, had ? '管理者 PIN を変更しました' : 'PIN を設定しました。次からは PIN だけで入れます。');
  });
  $('pinRemove').addEventListener('click', () => {
    if (!confirm(`この端末の PIN をやめますか？\n\n次からは${fallbackName()}で入ります。`)) return;
    run(async () => {
      await api('POST', '/api/admin/pin/remove', { device: store.get(localStorage, PIN_DEVICE_KEY) });
      store.set(localStorage, PIN_DEVICE_KEY, '');
    }, 'PIN をやめました');
  });

  $('userFilter').addEventListener('input', () => renderUsers(allUsers));
  $('loginMailForm').addEventListener('submit', (e) => {
    e.preventDefault();
    const on = $('loginMailGo').dataset.next === 'on';
    const password = $('loginMailPw').value;
    run(async () => {
      await api('POST', '/api/admin/login-mail', { on, password });
      $('loginMailPw').value = '';
      setPanel('loginMailPanel', false);
    }, on ? 'ログインの知らせを再開しました' : 'ログインの知らせを止めました');
  });
  $('emergencyForm').addEventListener('submit', (e) => {
    e.preventDefault();
    const on = $('emergencyGo').dataset.next === 'on';
    if (on && !confirm('緊急停止しますか？\n\n利用者全員のログインが切れ、管理画面以外が止まります。データは消えません。')) return;
    const password = $('emergencyPw').value;
    run(async () => {
      await api('POST', '/api/admin/emergency', { on, password });
      $('emergencyPw').value = '';
      setPanel('emergencyPanel', false);
    }, on ? '緊急停止しました。再開するまで、利用者は使えません' : '再開しました。利用者はもう一度ログインすれば使えます');
  });

  $('regToggle').addEventListener('click', (e) => {
    const open = e.currentTarget.dataset.next === 'open';
    run(() => api('POST', '/api/admin/registration', { open }), open ? '新規登録を再開しました' : '新規登録を止めました');
  });
  $('limitsForm').addEventListener('input', (e) => { if (e.target.id !== 'limPw') limitsEdited = true; });
  $('limitsForm').addEventListener('submit', (e) => {
    e.preventDefault();
    const password = $('limPw').value;
    if (!password) { showMsg('確認のため、管理者パスワードを入れてください', 'error'); return; }
    run(async () => {
      const r = await api('POST', '/api/admin/limits', {
        maxTotalGB: $('limStorage').value,
        storageWarnGB: $('limStorageWarn').value,
        monthlyTrafficTB: $('limTraffic').value,
        trafficWarnTB: $('limTrafficWarn').value,
        password,
      });
      $('limPw').value = '';
      limitsEdited = false;
      return r;
    }, (r) => {
      const l = r.limits;
      const gb = (n) => (n ? `${Number((n / 1024 ** 3).toFixed(1))}GB` : 'なし');
      const tb = (n) => (n ? `${Number((n / 1024 ** 4).toFixed(2))}TB` : 'なし');
      return `上限を変更しました（保存容量 ${gb(l.maxTotalBytes)}・月の転送量 ${tb(l.monthlyTrafficBytes)}）`;
    });
  });
  // 合言葉をランダムに作る（このブラウザの中だけで作り、どこにも送らない・残さない）
  function clearMemoTagForm() {
    $('memoTagForm').reset();
    $('mtGenerated').hidden = true;
    $('mtGenerated').textContent = '';
    for (const id of ['mtPhrase', 'mtPhrase2']) $(id).classList.remove('shown');
  }
  $('mtRandom').addEventListener('click', () => {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';
    // サーバーの決まり（くり返し・よくある並びを断る）に合うまで作り直す
    const usable = (s) => s.length === 14 && new Set(s).size >= 8 && !/(.)\1\1/.test(s) && !/(.{3,}).*\1/.test(s) &&
      !/password|passwd|qwerty|asdf|zxcv|1234|abcd|admin|kagi|secret|himitsu/i.test(s);
    let out = '';
    while (!usable(out)) {
      out = '';
      for (const b of crypto.getRandomValues(new Uint8Array(64))) {
        if (b >= 224) continue; // 224 = 56 × 4（偏りを出さない）
        out += alphabet[b % 56];
        if (out.length === 14) break;
      }
    }
    $('mtPhrase').value = out;
    $('mtPhrase2').value = out;
    $('mtGenerated').textContent = `作った合言葉: ${out}（控えて利用者に伝えてください）`;
    $('mtGenerated').hidden = false;
  });
  $('mtShow').addEventListener('click', () => {
    for (const id of ['mtPhrase', 'mtPhrase2']) $(id).classList.toggle('shown');
  });
  $('memoTagForm').addEventListener('submit', (e) => {
    e.preventDefault();
    const phrase = $('mtPhrase').value.trim();
    const checked = document.querySelector('input[name="mtColor"]:checked');
    const password = $('mtPw').value;
    if ([...phrase].length < 12) { showMsg('合言葉は 12 文字以上にしてください（「ランダムに作る」がおすすめです）', 'error'); return; }
    if (phrase !== $('mtPhrase2').value.trim()) { showMsg('2 回の入力が一致しません', 'error'); return; }
    if (!checked) { showMsg('メモの色を選んでください', 'error'); return; }
    if (!password) { showMsg('確認のため、管理者パスワードを入れてください', 'error'); return; }
    run(async () => {
      const r = await api('POST', '/api/admin/memo-tag', { phrase, color: Number(checked.value), password });
      clearMemoTagForm();
      return r;
    }, 'メモの合言葉を決めました。利用者のアプリには 1 分ほどで届きます');
  });
  $('mtClear').addEventListener('click', () => {
    const password = $('mtPw').value;
    if (!password) { showMsg('確認のため、管理者パスワードを入れてください', 'error'); return; }
    if (!confirm('合言葉を取り消しますか？\n\n誰もシークレットチャットに入れなくなります。\n会話の記録は各端末に残ります。')) return;
    run(async () => {
      const r = await api('POST', '/api/admin/memo-tag', { clear: true, password });
      clearMemoTagForm();
      return r;
    }, 'メモの合言葉を取り消しました');
  });
  $('sweep').addEventListener('click', () => {
    if (!confirm('止まった送信を片付けますか？\n\nいま送信中のものがあれば失敗します。')) return;
    run(() => api('POST', '/api/admin/sweep-pending'), (r) => `止まった送信 ${r.count} 件（${fmtBytes(r.bytes)}）を片付けました`);
  });
  $('pwForm').addEventListener('submit', (e) => {
    e.preventDefault();
    const a = $('newPw').value;
    if (a !== $('newPw2').value) { showMsg('2 回の入力が一致しません', 'error'); return; }
    run(() => api('POST', '/api/admin/password', { currentPassword: $('curPw').value, password: a }), () => {
      $('curPw').value = ''; $('newPw').value = ''; $('newPw2').value = '';
      store.set(localStorage, PIN_DEVICE_KEY, '');
      return '管理者パスワードを変更しました。ほかの端末では新しいパスワードで入り直してください（PIN はすべての端末で設定し直しです）。';
    });
  });
  $('resetForm').addEventListener('submit', async (e) => {
    e.preventDefault();
    if (!confirm('管理者アカウントを初期化しますか？\n\nパスワード・PIN・パスキー・回復コード・管理用トークンが消え、すべての端末がログアウトします。\n\n利用者のデータは消えません。')) return;
    hideMsg();
    try {
      await api('POST', '/api/admin/reset', { password: $('resetPw').value });
      $('resetPw').value = '';
      afterReset();
    } catch (err) {
      showMsg(err.message, 'error');
      if (err.status === 401) showGate();
    }
  });

  function afterReset() {
    session = ''; store.set(sessionStorage, SESSION_KEY, '');
    setupToken = '';
    store.set(localStorage, PIN_DEVICE_KEY, '');
    mode.remoteEnabled = false;
    $('token').value = '';
    showGate('管理者アカウントを初期化しました。config.json の新しい adminToken を入れて、管理者パスワードを決め直してください。');
  }

  $('setupBack').addEventListener('click', () => {
    setupToken = '';
    $('gateNewPw').value = ''; $('gateNewPw2').value = '';
    hideMsg();
    showGate();
  });
  $('forgotLink').addEventListener('click', () => {
    hideMsg();
    $('gate').classList.add('hidden');
    $('forgotGate').classList.remove('hidden');
    $('forgotToken').focus();
  });
  $('forgotCancel').addEventListener('click', () => { hideMsg(); showGate(); });
  $('forgotForm').addEventListener('submit', async (e) => {
    e.preventDefault();
    hideMsg();
    if (!confirm('管理者アカウントを初期化しますか？\n\nすべての端末がログアウトします。\n\n利用者のデータは消えません。')) return;
    try {
      await api('POST', '/api/admin/reset', { token: $('forgotToken').value.trim() });
      $('forgotToken').value = '';
      afterReset();
    } catch (err) {
      showMsg(err.message, 'error');
    }
  });
  document.addEventListener('click', (e) => {
    const b = e.target.closest('button[data-action]');
    if (!b) return;
    const { action, id, email, token } = b.dataset;
    if (action === 'logout') {
      if (!confirm(`${email} のログインをすべて切りますか？\n\nデータは消えません。`)) return;
      run(() => api('POST', `/api/admin/users/${encodeURIComponent(id)}/logout`), (r) => `${r.sessions} 台の端末のログインを切りました`);
    } else if (action === 'delete') {
      const typed = prompt(`${email} を削除しますか？\n\nメモ・予定・動画・共有リンクもすべて消え、元に戻せません。\n\n確認のため「${id.slice(0, 8)}」と入力してください。`);
      if (typed === null) return;
      run(() => api('POST', `/api/admin/users/${encodeURIComponent(id)}/delete`, { confirmId: typed }), `${email} を削除しました`);
    } else if (action === 'goTab') {
      showTab(id);
      if (id === 'admin') openCard('passkeyCard');
    } else if (action === 'more') {
      const acts = b.closest('.li').querySelector('.acts');
      acts.classList.toggle('hidden');
      b.setAttribute('aria-expanded', String(!acts.classList.contains('hidden')));
    } else if (action === 'pkRemove') {
      const password = prompt(`パスキー「${email}」を消しますか？${passkeyCount === 1 ? '\n\n最後の 1 つなので、2 段階認証が無効になります。' : ''}\n\n管理者パスワードを入れてください。`);
      if (!password) return;
      run(() => api('POST', '/api/admin/passkeys/remove', { id, password }),
        (r) => (r.remaining ? 'パスキーを消しました' : 'パスキーを消しました。2 段階認証は無効になりました'));
    } else if (action === 'revoke') {
      if (!confirm('この共有リンクを無効にしますか？\n\n受け取った人は開けなくなります。')) return;
      run(() => api('DELETE', `/api/admin/shares/${encodeURIComponent(token)}`), '共有リンクを無効にしました');
    }
  });

  // 管理画面を端末に覚えさせ、サーバーにつながらないときも画面とメッセージだけは出せるようにする
  if ('serviceWorker' in navigator && window.isSecureContext) {
    navigator.serviceWorker.register('/admin-sw.js', { scope: '/admin' }).catch(() => {});
  }

  (async () => {
    try { mode = await (await fetch('/api/admin/mode')).json(); } catch {
      // つながらないときは、最初の登録画面ではなくいつものログイン画面を出し、つながったら開き直す
      mode = { local: false, remoteEnabled: true };
      showMsg('サーバーにつながりません。通信できる状態になると自動で開き直します。', 'error');
      window.addEventListener('online', () => location.reload(), { once: true });
    }
    // 以前の版が覚えていた端末のトークンは、もう使わないので消す
    store.set(localStorage, DEVICE_TOKEN_KEY, '');
    if (location.hash) history.replaceState(null, '', location.pathname);
    if (session) await tryLoad();
    else showGate();
  })();
})();

