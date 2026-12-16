'use strict';

// 本番へ出す前に、手元のアプリが署名と 1 バイトも違わないことを確かめる。
// 違うものを出すと、サーバーが止まり、利用者の端末のデータが消える。
const path = require('node:path');
const { loadPublicKey, checkRelease } = require('../lib/release');

const result = checkRelease(path.join(__dirname, '..', 'public'), loadPublicKey());
if (!result.ok) {
  console.error(`署名と違います: ${result.problems.slice(0, 10).join(', ')}`);
  process.exit(1);
}
console.log(`署名と一致しました（版 ${result.version}）`);
