'use strict';

const fs = require('node:fs');
const path = require('node:path');

function videoPath(dataDir, userId, videoId) {
  if (!/^[A-Za-z0-9_-]{8,64}$/.test(String(userId))) throw new Error('bad userId');
  if (!/^[A-Za-z0-9_-]{8,64}$/.test(String(videoId))) throw new Error('bad videoId');
  return path.join(dataDir, 'videos', String(userId), `${videoId}.bin`);
}

function ensureDirFor(filePath) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
}

function writeChunkAt(filePath, offset, buf) {
  ensureDirFor(filePath);
  const fd = fs.openSync(filePath, fs.existsSync(filePath) ? 'r+' : 'w+');
  try {
    fs.writeSync(fd, buf, 0, buf.length, offset);
  } finally {
    fs.closeSync(fd);
  }
}

function sizeOf(filePath) {
  try { return fs.statSync(filePath).size; } catch { return 0; }
}

function removeFile(filePath) {
  try { fs.unlinkSync(filePath); return true; } catch { return false; }
}

function dirSize(dir) {
  let total = 0;
  let stack = [dir];
  while (stack.length) {
    const cur = stack.pop();
    let entries;
    try { entries = fs.readdirSync(cur, { withFileTypes: true }); } catch { continue; }
    for (const e of entries) {
      const p = path.join(cur, e.name);
      if (e.isDirectory()) stack.push(p);
      else total += sizeOf(p);
    }
  }
  return total;
}

module.exports = { videoPath, ensureDirFor, writeChunkAt, sizeOf, removeFile, dirSize };
