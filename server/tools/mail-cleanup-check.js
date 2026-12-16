'use strict';

// Gmail の「送信済み」と「受信トレイ」の片付けを、偽の IMAP サーバーで確かめる（本物の Gmail には触らない）
const assert = require('node:assert/strict');
const net = require('node:net');
const os = require('node:os');
const { test } = require('node:test');
const { Mailer } = require('../lib/mail');

// 偽の IMAP サーバー。フォルダごとのメール（uid・見出し・本文）を持ち、届いた命令を記録する
function fakeImap(box) {
  const seen = [];
  let cur = null;
  const folderOf = (cmd) => (/送信済み/.test(cmd) ? 'sent' : /ゴミ箱/.test(cmd) ? 'trash' : /INBOX/.test(cmd) ? 'inbox' : null);
  const pickRange = (range) => {
    if (range === '1:*') return box[cur];
    const want = range.split(',').map(Number);
    return box[cur].filter((m) => want.includes(m.uid));
  };
  const server = net.createServer((sock) => {
    sock.write('* OK fake imap\r\n');
    let buf = '';
    sock.on('data', (d) => {
      buf += d;
      let i;
      while ((i = buf.indexOf('\r\n')) !== -1) {
        const line = buf.slice(0, i);
        buf = buf.slice(i + 2);
        const sp = line.indexOf(' ');
        const tag = line.slice(0, sp);
        const cmd = line.slice(sp + 1);
        seen.push(cmd.replace(/^LOGIN .*/, 'LOGIN ***'));
        const ok = (extra = []) => { for (const e of extra) sock.write(`${e}\r\n`); sock.write(`${tag} OK done\r\n`); };
        if (/^LOGIN/.test(cmd)) ok();
        else if (/^LIST/.test(cmd)) {
          ok([
            String.raw`* LIST (\HasNoChildren \Sent) "/" "[Gmail]/送信済み"`,
            String.raw`* LIST (\HasNoChildren \Trash) "/" "[Gmail]/ゴミ箱"`,
            String.raw`* LIST (\HasNoChildren) "/" "INBOX"`,
          ]);
        } else if (/^(SELECT|EXAMINE)/.test(cmd)) { cur = folderOf(cmd); ok(); }
        else if (/^UID SEARCH SINCE/.test(cmd)) ok([`* SEARCH ${box[cur].map((m) => m.uid).join(' ')}`]);
        else if (/^UID SEARCH HEADER Message-ID/.test(cmd)) {
          const id = /"([^"]+)"/.exec(cmd)[1];
          ok([`* SEARCH ${box[cur].filter((m) => m.h['Message-ID'] === id).map((m) => m.uid).join(' ')}`.trim()]);
        } else if (/^UID FETCH \S+ \(BODY\.PEEK\[TEXT\]/.test(cmd)) {
          const m = pickRange(cmd.split(' ')[2])[0];
          ok([`* 1 FETCH (UID ${m.uid} BODY[TEXT]<0> {${Buffer.byteLength(m.body || '')}}`, ...(m.body || '').split('\r\n'), ')']);
        } else if (/^UID FETCH/.test(cmd)) {
          const fields = /HEADER\.FIELDS \(([^)]*)\)/.exec(cmd)[1].split(' ').map((x) => x.toLowerCase());
          const out = [];
          pickRange(cmd.split(' ')[2]).forEach((m, n) => {
            // 値に改行があれば、本物と同じく 2 行目以降を空白で始まる「折り返し」として返す
            const head = Object.entries(m.h).filter(([k]) => fields.includes(k.toLowerCase())).flatMap(([k, v]) => `${k}: ${v}`.split('\r\n'));
            out.push(`* ${n + 1} FETCH (UID ${m.uid} BODY[HEADER.FIELDS (${fields.join(' ').toUpperCase()})] {10}`, ...head, '', ')');
          });
          ok(out);
        } else if (/^UID MOVE/.test(cmd)) {
          const uids = cmd.split(' ')[2].split(',').map(Number);
          box.trash.push(...box[cur].filter((m) => uids.includes(m.uid)).map((m) => ({ ...m, uid: m.uid + 1000 })));
          box[cur] = box[cur].filter((m) => !uids.includes(m.uid));
          ok();
        } else if (/^UID STORE/.test(cmd)) ok();
        else if (/^UID EXPUNGE/.test(cmd)) {
          const uids = cmd.split(' ')[2].split(',').map(Number);
          box.trash = box.trash.filter((m) => !uids.includes(m.uid));
          ok();
        } else if (/^LOGOUT/.test(cmd)) sock.end();
        else sock.write(`${tag} BAD unknown\r\n`);
      }
    });
  });
  return { server, seen };
}

async function withMailer(box, fn) {
  const { server, seen } = fakeImap(box);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  try {
    const mailer = new Mailer({
      mode: 'smtp',
      smtp: { host: 'smtp.example.com', user: 'me@example.com', pass: 'x' },
      imap: { host: '127.0.0.1', port: server.address().port, secure: false },
    }, os.tmpdir());
    await fn(mailer, seen);
  } finally { server.close(); }
}

test('送信済みから、Kagi が利用者へ送ったメールだけを完全に消す（自分あて・ほかのメールは残す）', async () => {
  const box = {
    sent: [
      { uid: 11, h: { 'Message-ID': '<aa@kagi>', To: 'user@example.com' } },
      { uid: 12, h: { 'Message-ID': '<bb@kagi>', To: 'me@example.com' } },
      { uid: 13, h: { 'Message-ID': '<cc@other>', To: 'x@example.com' } },
    ],
    inbox: [],
    trash: [],
  };
  await withMailer(box, async (mailer, seen) => {
    assert.equal(mailer._isSelf('ME@example.com'), true);
    assert.equal(mailer._isSelf('user@example.com'), false);
    assert.equal(await mailer.sweepSent(), 1);
    assert.deepEqual(box.sent.map((m) => m.uid), [12, 13], '自分あて・Kagi 以外のメールは残る');
    assert.equal(box.trash.length, 0, 'ゴミ箱からも完全に消す');
    assert.ok(seen.some((c) => /^SELECT "\[Gmail\]\/送信済み"/.test(c)), '送信済みの名前は SPECIAL-USE の印で探す（言語に左右されない）');
  });
});

test('受信トレイから、Kagi のメールへの返信と配信エラーだけを完全に消す', async () => {
  const box = {
    sent: [],
    inbox: [
      { uid: 21, h: { 'Message-ID': '<r1@mail.example.com>', 'In-Reply-To': '<aa@kagi>', From: 'user@example.com' } },
      { uid: 22, h: { 'Message-ID': '<d1@google.com>', From: 'Mail Delivery Subsystem <mailer-daemon@googlemail.com>' }, body: 'Address not found\r\nMessage-ID: <zz@kagi>\r\nTo: typo@example.com' },
      { uid: 23, h: { 'Message-ID': '<bb@kagi>', From: 'Kagi <me@example.com>' } },
      { uid: 24, h: { 'Message-ID': '<f1@friend.example>', From: 'friend@example.com', References: '<x@friend.example>' } },
      { uid: 25, h: { 'Message-ID': '<d2@google.com>', From: 'mailer-daemon@googlemail.com' }, body: 'Address not found\r\nMessage-ID: <other@example.com>' },
      { uid: 26, h: { 'Message-ID': '<r2@mail.example.com>', References: '<x@a.example>\r\n <aa@kagi>', From: 'user2@example.com' } },
    ],
    trash: [],
  };
  // uid 26 の References は 2 行に折り返されていて、Kagi の目印は 2 行目にある
  await withMailer(box, async (mailer) => {
    const n = await mailer.sweepInbox();
    assert.deepEqual(box.inbox.map((m) => m.uid).sort(), [23, 24, 25], '自分のお知らせ・ほかのメール・関係ない配信エラーは残る');
    assert.equal(n, 3, '返信 2 通と、Kagi のメールの配信エラー 1 通を消す');
    assert.equal(box.trash.length, 0, 'ゴミ箱からも完全に消す');
  });
});

test('送った直後の 1 通だけを、Message-ID で選んで完全に消す', async () => {
  const { purgeSent, Imap } = require('../lib/imap');
  const box = {
    sent: [
      { uid: 31, h: { 'Message-ID': '<one@kagi>', To: 'user@example.com' } },
      { uid: 32, h: { 'Message-ID': '<two@kagi>', To: 'other@example.com' } },
    ],
    inbox: [],
    trash: [],
  };
  const { server } = fakeImap(box);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  try {
    const cfg = { host: '127.0.0.1', port: server.address().port, secure: false, user: 'me@example.com', pass: 'x' };
    assert.equal(await purgeSent(cfg, `HEADER Message-ID ${Imap.quote('<one@kagi>')}`), 1);
    assert.deepEqual(box.sent.map((m) => m.uid), [32], '指定した 1 通だけが消える');
    assert.equal(box.trash.length, 0);
  } finally { server.close(); }
});

test('Gmail 以外で設定が無ければ何もしない。Gmail なら imap.gmail.com を使う', () => {
  assert.equal(new Mailer({ mode: 'smtp', smtp: { host: 'smtp.example.com', user: 'a', pass: 'b' } }, os.tmpdir())._imapConfig(), null);
  assert.equal(new Mailer({ mode: 'smtp', smtp: { host: 'smtp.gmail.com', user: 'a', pass: 'b' } }, os.tmpdir())._imapConfig().host, 'imap.gmail.com');
});
