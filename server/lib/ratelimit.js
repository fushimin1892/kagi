'use strict';

const { fail } = require('./util');

class RateLimiter {
  constructor(rules) {
    this.rules = rules;
    this.buckets = new Map();
    const timer = setInterval(() => this.sweep(), 60 * 1000);
    if (timer.unref) timer.unref();
  }

  sweep() {
    const now = Date.now();
    for (const [key, bucket] of this.buckets) {
      if (bucket.resetAt <= now) this.buckets.delete(key);
    }
  }

  // 接続元（IP アドレス）では数えない。サーバー全体で数える（大量の悪用は、作業量の証明と
  // アカウントごとの制限で止める）
  check(pathname, opts) {
    const now = Date.now();
    for (const rule of this.rules) {
      if (!rule.test(pathname)) continue;
      if (rule.name === 'all' && opts && opts.skipAll) continue;
      const key = rule.name;
      let bucket = this.buckets.get(key);
      if (!bucket || bucket.resetAt <= now) {
        bucket = { count: 0, resetAt: now + rule.windowMs };
        this.buckets.set(key, bucket);
      }
      bucket.count += 1;
      // soft の決まりは止めない。上限を超えたら、呼び出し側が作業量の証明を求める（busy）
      if (bucket.count > rule.limit && !rule.soft) {
        const wait = Math.ceil((bucket.resetAt - now) / 1000);
        fail(429, 'rate_limited', `アクセスが多すぎます。${wait} 秒ほど待ってからお試しください。`);
      }
    }
  }

  // その決まりの上限を、いま超えているか
  busy(name) {
    const rule = this.rules.find((r) => r.name === name);
    const bucket = this.buckets.get(name);
    return !!rule && !!bucket && bucket.resetAt > Date.now() && bucket.count > rule.limit;
  }

  stats() {
    return { tracked: this.buckets.size };
  }
}

// ログイン前に scrypt を計算する入り口（新規登録は別に、いつも作業量の証明を求めている）
const EXPENSIVE_AUTH = /^\/api\/auth\/(?:params|login|resend|recovery\/begin|recovery\/finish)$/;

function defaultLimiter(config) {
  const r = (config && config.rateLimit) || {};
  return new RateLimiter([
    // パスワードの総当たりは、アカウントごとの試行制限と管理者ログインの 5 回ロックで止める。
    // ここはサーバー全体の上限（使う人全員の合計）
    {
      name: 'auth',
      test: (p) => p.startsWith('/api/auth/') && !EXPENSIVE_AUTH.test(p),
      limit: r.authPerMinute || 6000,
      windowMs: 60 * 1000,
    },
    // ログイン前に scrypt を計算する入り口。計算の間はサーバー全体が止まるので、ここだけ少なくする
    // （1 回のログインで params と login の 2 回数える）。超えても全員を止めず、作業量の証明を解いた人だけ通す
    // （接続元は覚えない。攻撃する側にだけ計算の手間がかかる。index.js）
    {
      name: 'auth-expensive',
      test: (p) => EXPENSIVE_AUTH.test(p),
      limit: r.authExpensivePerMinute || 240,
      windowMs: 60 * 1000,
      soft: true,
    },
    // 通信量の偽装は月の転送量に数えないので、上限をすり抜けて転送量を使わせられないように絞る
    {
      name: 'cover',
      test: (p) => p === '/api/cover',
      limit: r.coverPerMinute || 1200,
      windowMs: 60 * 1000,
    },
    // 管理画面は 5 秒ごとに 4 か所を読み直すので、ログインとは別枠で数える
    {
      name: 'admin',
      test: (p) => p.startsWith('/api/admin/'),
      limit: r.adminPerMinute || 600,
      windowMs: 60 * 1000,
    },
    {
      name: 'share',
      test: (p) => (p.startsWith('/api/s/') && !p.endsWith('/data')) || p.startsWith('/s/'),
      limit: r.sharePerMinute || 20000,
      windowMs: 60 * 1000,
    },
    // シークレットチャットの中継はログイン無しで使うので、受け箱と招待は作業量の証明を求め、全体の上限も置く
    {
      name: 'relay-create',
      test: (p) => p === '/api/relay/boxes' || p === '/api/relay/invites',
      limit: r.relayCreatePerHour || 3000,
      windowMs: 60 * 60 * 1000,
    },
    {
      name: 'security-warning',
      test: (p) => p.startsWith('/api/security/'),
      limit: r.securityPerMinute || 120,
      windowMs: 60 * 1000,
    },
    {
      name: 'all',
      test: () => true,
      limit: r.globalPerMinute || 30000,
      windowMs: 60 * 1000,
    },
  ]);
}

function clientIp(req, trustProxy) {
  if (trustProxy) {
    // 手前のプロキシ（Caddy）が付け足した最後の値を使う。先頭は利用者が自由に書けるので、
    // それを信じると値を変えるだけでアクセス上限をすり抜けられてしまう
    const header = req.headers['x-forwarded-for'];
    if (header) {
      const parts = String(header).split(',').map((s) => s.trim()).filter(Boolean);
      const last = parts[parts.length - 1];
      if (last) return last;
    }
  }
  return (req.socket && req.socket.remoteAddress) || 'unknown';
}

module.exports = { RateLimiter, defaultLimiter, clientIp, EXPENSIVE_AUTH };
