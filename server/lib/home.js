'use strict';

const fs = require('node:fs');
const path = require('node:path');

const SERVER_DIR = path.join(__dirname, '..');
const POINTER = path.join(SERVER_DIR, 'kagi-home.txt');

function resolveHome() {
  if (process.env.KAGI_HOME) return path.resolve(process.env.KAGI_HOME);
  try {
    const line = fs.readFileSync(POINTER, 'utf8').replace(/^\uFEFF/, '').trim();
    if (line) return path.resolve(line);
  } catch {}
  return SERVER_DIR;
}

const HOME = resolveHome();

module.exports = {
  HOME,
  CONFIG_FILE: path.join(HOME, 'config.json'),
  DATA_DIR: path.join(HOME, 'data'),
};
