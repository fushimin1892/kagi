'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const net = require('node:net');
const { spawn } = require('node:child_process');

const SERVER_DIR = path.join(__dirname, '..');

function freePort() {
  return new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.unref();
    probe.on('error', reject);
    probe.listen(0, '127.0.0.1', () => {
      const { port } = probe.address();
      probe.close(() => resolve(port));
    });
  });
}

async function startTestServer(overrides = {}, runtime = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-test-'));
  const configFile = path.join(dir, 'config.json');
  const port = await freePort();
  fs.writeFileSync(configFile, JSON.stringify(Object.assign({
    port,
    host: '127.0.0.1',
    requireEmailVerification: true,
    registrationOpen: true,
    integrityRequired: !!runtime.signPublicKey,
    rateLimit: { authPerMinute: 1000, authExpensivePerMinute: 1000, adminPerMinute: 1000, sharePerMinute: 1000, globalPerMinute: 100000, registerPerHour: 1000 },
    // 作業量の証明は、確かめる検査（pow-check.js・app-check.js）でだけ使う
    powBits: 0,
  }, overrides, {
    mail: { mode: 'dev' },
  }), null, 2));

  const child = spawn(process.execPath, ['index.js'], {
    cwd: SERVER_DIR,
    env: Object.assign({}, process.env, {
      KAGI_CONFIG: configFile,
      KAGI_DATA_DIR: path.join(dir, 'data'),
      KAGI_PORT: String(port),
      KAGI_SIGN_PUB: runtime.signPublicKey || path.join(dir, 'unsigned-test.pub.json'),
      KAGI_PUBLIC_DIR: runtime.publicDir || path.join(SERVER_DIR, 'public'),
      KAGI_GUARD_INTERVAL_MS: String(runtime.guardIntervalMs || 60000),
    }),
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let log = '';
  child.stdout.on('data', (b) => { log += b; });
  child.stderr.on('data', (b) => { log += b; });

  const base = `http://127.0.0.1:${port}`;
  let up = false;
  for (let i = 0; i < 100 && child.exitCode === null; i++) {
    try {
      const res = await fetch(`${base}/api/health`);
      if (res.ok || (runtime.allowLocked && res.status === 503)) { up = true; break; }
    } catch {}
    await new Promise((r) => setTimeout(r, 100));
  }

  let stopped = false;
  const stop = () => {
    if (stopped) return;
    stopped = true;
    try { child.kill(); } catch {}
    const rm = () => { try { fs.rmSync(dir, { recursive: true, force: true }); } catch {} };
    if (child.exitCode !== null) rm();
    else child.once('exit', rm);
  };

  if (!up) {
    stop();
    throw new Error(`検証用サーバーが起動しませんでした\n${log}`);
  }
  return { base, port, dataDir: path.join(dir, 'data'), stop, log: () => log };
}

// 作業量の証明を解いて、付けるヘッダーを返す（検査用。サーバーが求めていなければ空）
async function powHeaders(base, purpose) {
  const crypto = require('node:crypto');
  const { leadingZeroBits } = require('../lib/pow');
  const q = await (await fetch(`${base}/api/pow?for=${purpose}`)).json();
  if (!q.bits) return {};
  for (let n = 0; ; n++) {
    const h = crypto.createHash('sha256').update(`${q.challenge}~${n}`).digest();
    if (leadingZeroBits(h) >= q.bits) return { 'x-kagi-pow': `${q.challenge}~${n}` };
  }
}

// 検査で立ち上げたブラウザ（Chrome）を、子プロセスまでまとめて止める。
// Windows では親だけ止めると子が残り、パソコンが重くなって次の検査が失敗することがある
function killTree(child) {
  if (!child || child.exitCode !== null) return;
  if (process.platform === 'win32' && child.pid) {
    try {
      require('node:child_process').spawnSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' });
      return;
    } catch {}
  }
  try { child.kill(); } catch {}
}

module.exports = { startTestServer, powHeaders, killTree };

if (require.main === module) {
  const [cmd, ...args] = process.argv.slice(2);
  if (!cmd) {
    console.error('使い方: node tools/test-server.js <コマンド> [引数...]');
    console.error('        node tools/test-server.js --serve   （URL を 1 行出して、標準入力が閉じるまで動く）');
    process.exit(2);
  }
  if (cmd === '--serve') {
    startTestServer().then((srv) => {
      process.stdout.write(`KAGI_TEST_SERVER ${srv.base}\n`);
      const bye = () => { srv.stop(); setTimeout(() => process.exit(0), 300); };
      process.stdin.on('end', bye);
      process.stdin.on('close', bye);
      process.stdin.resume();
      process.on('SIGTERM', bye);
      process.on('SIGINT', bye);
    }, (err) => {
      console.error(err.message);
      process.exit(1);
    });
    return;
  }
  startTestServer().then((srv) => {
    console.log(`検証用サーバー: ${srv.base}`);
    const child = spawn(cmd, args, {
      stdio: 'inherit',
      shell: process.platform === 'win32',
      env: Object.assign({}, process.env, { KAGI_SERVER: srv.base }),
    });
    child.on('exit', (code) => { srv.stop(); process.exitCode = code === null ? 1 : code; });
  }, (err) => {
    console.error(err.message);
    process.exit(1);
  });
}
