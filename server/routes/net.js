'use strict';

// 利用者が自分の「いまの接続」を確かめるための窓口。サーバーから見えた IP アドレスと、その国を、
// 問い合わせた本人にその場で返すだけで、保存も記録もしない（アクセスログも 500 番台以外は書かない）。
// 国はこのサーバーの中の対応表で引く（IP を外のサービスへ送らない）。
// Tor（.onion）から来たときは、サーバーに届くのは Tor の中継だけなので、IP も国も返さない

const U = require('../lib/util');
const A = require('../lib/auth');
const { clientIp } = require('../lib/ratelimit');
const { GeoIP } = require('../lib/geoip');

function viaOnion(req) {
  return /\.onion(:\d+)?$/i.test(String(req.headers.host || ''));
}

function register(app) {
  const geo = new GeoIP(app.dataDir);
  // 起動を遅らせないよう、対応表はあとから用意する
  setTimeout(() => { geo.ensure(); }, 5000).unref();

  app.get('/api/net/me', async (req, res) => {
    A.requireUser(app.store, req);
    const tor = viaOnion(req);
    const ip = tor ? null : String(clientIp(req, app.config.trustProxy) || '').replace(/^::ffff:/, '') || null;
    const country = ip ? await geo.country(ip) : null;
    U.json(res, 200, { via: tor ? 'tor' : 'direct', ip, country });
  });
}

module.exports = { register };
