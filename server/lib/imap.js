'use strict';

// Gmail の「送信済み」に残る、Kagi が利用者へ送ったメールを消すための、小さな IMAP の道具。
// Gmail は SMTP で送ったメールも自動で「送信済み」に保存するので、放っておくと
// 管理者のメールボックスに利用者のメールアドレスと確認・削除のリンクがたまる。
// 外部の部品は使わない（Node の tls / net だけ）。
const net = require('node:net');
const tls = require('node:tls');

class Imap {
  constructor({ host, port = 993, user, pass, secure = true, timeoutMs = 20000 }) {
    this.host = host;
    this.port = port;
    this.user = user;
    this.pass = pass;
    this.secure = secure;
    this.timeoutMs = timeoutMs;
    this.socket = null;
    this.seq = 0;
    this.buf = '';
    this.waiters = [];
  }

  connect() {
    return new Promise((resolve, reject) => {
      const opts = { host: this.host, port: this.port, servername: this.host };
      const socket = this.secure ? tls.connect(opts) : net.connect(opts);
      this.socket = socket;
      socket.setEncoding('utf8');
      socket.setTimeout(this.timeoutMs);
      socket.on('timeout', () => this._fail(new Error('IMAP タイムアウト')));
      socket.on('error', (err) => this._fail(err));
      socket.on('close', () => this._fail(new Error('IMAP の接続が切れました')));
      socket.on('data', (d) => { this.buf += d; this._pump(); });
      // 最初のあいさつ（* OK ...）を待つ
      this.waiters.push({ greeting: true, lines: [], resolve, reject });
    });
  }

  _fail(err) {
    const w = this.waiters.splice(0);
    for (const x of w) x.reject(err);
  }

  _pump() {
    let i;
    while ((i = this.buf.indexOf('\r\n')) !== -1) {
      const line = this.buf.slice(0, i);
      this.buf = this.buf.slice(i + 2);
      const w = this.waiters[0];
      if (!w) continue;
      if (w.greeting) {
        this.waiters.shift();
        if (/^\* (OK|PREAUTH)/i.test(line)) w.resolve(line); else w.reject(new Error(`IMAP: ${line}`));
        continue;
      }
      if (line.startsWith(`${w.tag} `)) {
        this.waiters.shift();
        if (/^\S+ OK/i.test(line)) w.resolve(w.lines);
        else w.reject(new Error(`IMAP: ${line.replace(/^\S+ /, '').slice(0, 200)}`));
      } else {
        w.lines.push(line);
      }
    }
  }

  cmd(text) {
    const tag = `k${++this.seq}`;
    return new Promise((resolve, reject) => {
      this.waiters.push({ tag, lines: [], resolve, reject });
      this.socket.write(`${tag} ${text}\r\n`);
    });
  }

  static quote(s) {
    return `"${String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;
  }

  async login() {
    await this.cmd(`LOGIN ${Imap.quote(this.user)} ${Imap.quote(this.pass)}`);
  }

  // 「送信済み」と「ゴミ箱」の名前は、言語の設定で変わるので、SPECIAL-USE の印（\Sent \Trash）で探す
  async specialFolders() {
    const lines = await this.cmd('LIST "" "*"');
    const out = {};
    for (const line of lines) {
      const m = /^\* LIST \(([^)]*)\) (?:"[^"]*"|NIL) (.+)$/i.exec(line);
      if (!m) continue;
      let name = m[2].trim();
      if (name.startsWith('"')) name = name.slice(1, -1).replace(/\\(.)/g, '$1');
      if (/\\Sent\b/i.test(m[1])) out.sent = name;
      if (/\\Trash\b/i.test(m[1])) out.trash = name;
    }
    return out;
  }

  async uidSearch(criteria) {
    const lines = await this.cmd(`UID SEARCH ${criteria}`);
    const hit = lines.find((l) => /^\* SEARCH/i.test(l)) || '';
    return hit.replace(/^\* SEARCH\s*/i, '').split(/\s+/).filter((x) => /^\d+$/.test(x));
  }

  logout() {
    try { this.socket.write(`k${++this.seq} LOGOUT\r\n`); } catch {}
    try { this.socket.end(); } catch {}
  }
}

// 開いているフォルダのメールの見出しを読む（本文は読まない）。折り返された見出しもつなげる。
// Gmail の検索は Message-ID の一部だけでは探せないので、まとめて片付けるときはこちらで選ぶ
async function readHeaders(imap, fields = ['MESSAGE-ID', 'TO'], range = '1:*') {
  const lines = await imap.cmd(`UID FETCH ${range} (UID BODY.PEEK[HEADER.FIELDS (${fields.join(' ')})])`);
  const out = [];
  let cur = null;
  let last = null;
  for (const line of lines) {
    const f = /^\* \d+ FETCH .*\bUID (\d+)/i.exec(line);
    if (f) { cur = { uid: f[1], h: /** @type {Record<string, string>} */ ({}), messageId: '', to: '' }; out.push(cur); last = null; continue; }
    if (!cur) continue;
    if (/^[ \t]/.test(line) && last) { cur.h[last] += ` ${line.trim()}`; continue; }
    const h = /^([A-Za-z-]+):\s*(.*)$/.exec(line);
    if (h) { last = h[1].toLowerCase(); cur.h[last] = h[2].trim(); }
  }
  // 前の呼び出し方（messageId / to）でも読めるようにする
  for (const m of out) { m.messageId = m.h['message-id'] || ''; m.to = m.h.to || ''; }
  return out;
}

// 1 通の本文の先頭だけを読む（既読にしない）
async function readBodyStart(imap, uid, max = 40000) {
  const lines = await imap.cmd(`UID FETCH ${uid} (BODY.PEEK[TEXT]<0.${max}>)`);
  return lines.join('\n');
}

function imapDate(d) {
  const mon = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.getUTCMonth()];
  return `${d.getUTCDate()}-${mon}-${d.getUTCFullYear()}`;
}

// 選んだメールをゴミ箱へ移し、ゴミ箱からも完全に消す。ゴミ箱では UID が変わるので Message-ID で選び直す
async function moveToTrashAndErase(imap, trash, chosen) {
  await imap.cmd(`UID MOVE ${chosen.map((m) => m.uid).join(',')} ${Imap.quote(trash)}`);
  const ids = new Set(chosen.map((m) => m.messageId).filter(Boolean));
  if (!ids.size) return;
  await imap.cmd(`SELECT ${Imap.quote(trash)}`);
  const inTrash = (await readHeaders(imap, ['MESSAGE-ID'])).filter((m) => ids.has(m.messageId));
  if (inTrash.length) {
    const uids = inTrash.map((m) => m.uid).join(',');
    await imap.cmd(`UID STORE ${uids} +FLAGS.SILENT (\\Deleted)`);
    await imap.cmd(`UID EXPUNGE ${uids}`);
  }
}

// 「送信済み」から、選んだメールを完全に消す。消した数を返す。
// pick は IMAP の検索条件（文字列）か、{ messageId, to } を受けて消すかどうかを返す関数
async function purgeSent(cfg, pick) {
  const imap = new Imap(cfg);
  await imap.connect();
  try {
    await imap.login();
    const { sent, trash } = await imap.specialFolders();
    if (!sent || !trash) throw new Error('送信済み・ゴミ箱のフォルダが見つかりません');
    await imap.cmd(`SELECT ${Imap.quote(sent)}`);
    let chosen;
    if (typeof pick === 'function') {
      chosen = (await readHeaders(imap)).filter((m) => pick(m));
    } else {
      const uids = await imap.uidSearch(pick);
      chosen = uids.length ? await readHeaders(imap, ['MESSAGE-ID', 'TO'], uids.join(',')) : [];
    }
    if (!chosen.length) return 0;
    await moveToTrashAndErase(imap, trash, chosen);
    return chosen.length;
  } finally {
    imap.logout();
  }
}

// 受信トレイから、Kagi が送ったメールへの返信と、届かなかった知らせ（配信エラー）を完全に消す。
// どちらにも利用者のメールアドレスが入っている。Kagi 自身のお知らせ（Message-ID が @kagi）と、ほかのメールには触らない
async function purgeInboxReplies(cfg, { domain = 'kagi', days = 60 } = {}) {
  const ours = new RegExp(`@${domain}>`, 'i');
  const imap = new Imap(cfg);
  await imap.connect();
  try {
    await imap.login();
    const { trash } = await imap.specialFolders();
    if (!trash) throw new Error('ゴミ箱のフォルダが見つかりません');
    await imap.cmd('SELECT "INBOX"');
    const recent = await imap.uidSearch(`SINCE ${imapDate(new Date(Date.now() - days * 86400000))}`);
    if (!recent.length) return 0;
    const heads = await readHeaders(imap, ['MESSAGE-ID', 'IN-REPLY-TO', 'REFERENCES', 'FROM'], recent.join(','));
    const chosen = [];
    for (const m of heads) {
      if (ours.test(m.messageId)) continue;
      if (ours.test(`${m.h['in-reply-to'] || ''} ${m.h.references || ''}`)) { chosen.push(m); continue; }
      if (/mailer-daemon|postmaster/i.test(m.h.from || '') && ours.test(await readBodyStart(imap, m.uid))) chosen.push(m);
    }
    if (!chosen.length) return 0;
    await moveToTrashAndErase(imap, trash, chosen);
    return chosen.length;
  } finally {
    imap.logout();
  }
}

module.exports = { Imap, purgeSent, purgeInboxReplies };
