'use strict';

const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');

const TARGET = new Set(['.js', '.mjs', '.wasm', '.json', '.html', '.css', '.ttf', '.otf', '.svg', '.frag']);
const MIN_BYTES = 1024;

function* walk(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, entry.name);
    if (entry.isDirectory()) yield* walk(p);
    else yield p;
  }
}

const root = path.resolve(process.argv[2] || path.join(__dirname, '..', 'public', 'app'));
let before = 0;
let after = 0;
let count = 0;
for (const file of walk(root)) {
  if (!TARGET.has(path.extname(file).toLowerCase())) continue;
  const raw = fs.readFileSync(file);
  if (raw.length < MIN_BYTES) continue;
  const br = zlib.brotliCompressSync(raw, {
    params: {
      [zlib.constants.BROTLI_PARAM_QUALITY]: 11,
      [zlib.constants.BROTLI_PARAM_SIZE_HINT]: raw.length,
    },
  });
  const gz = zlib.gzipSync(raw, { level: 9 });
  fs.writeFileSync(`${file}.br`, br);
  fs.writeFileSync(`${file}.gz`, gz);
  before += raw.length;
  after += br.length;
  count += 1;
}
const mb = (n) => (n / 1024 / 1024).toFixed(1);
console.log(`圧縮しました: ${count} ファイル  ${mb(before)} MB → ${mb(after)} MB (brotli)`);
