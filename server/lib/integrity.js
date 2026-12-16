'use strict';

const fs = require('node:fs');
const path = require('node:path');
const Release = require('./release');

class IntegrityGuard {
  constructor({ publicDir, dataDir, required = true, onLock = () => {} }) {
    this.publicDir = publicDir;
    this.lockFile = path.join(dataDir, 'integrity-lock.json');
    this.required = required;
    this.onLock = onLock;
    this.trustedKey = Release.loadPublicKey();
    this.state = { enabled: required || !!this.trustedKey, locked: false,
      since: 0, checkedAt: 0, problems: [], verified: false };
    if (fs.existsSync(this.lockFile)) {
      this.state.locked = true;
      try {
        const saved = JSON.parse(fs.readFileSync(this.lockFile, 'utf8'));
        this.state.since = saved.since || Date.now();
      } catch { this.state.since = Date.now(); }
      this.state.problems = ['前回の停止を管理者が確認する必要があります'];
    }
  }

  check({ acknowledge = false } = {}) {
    const s = this.state;
    s.checkedAt = Date.now();
    const key = Release.loadPublicKey();
    if (!s.enabled && !key) return s;
    s.enabled = true;
    let result;
    let fileLevel = false;
    try {
      if (!key || !this.trustedKey) {
        result = { ok: false, problems: ['署名の公開鍵がありません。配布設定を確認してください'] };
      } else if (!key.export({ type: 'spki', format: 'der' }).equals(
        this.trustedKey.export({ type: 'spki', format: 'der' }))) {
        result = { ok: false, problems: ['起動後に署名の公開鍵が変更されました'] };
      } else {
        fileLevel = true;
        result = Release.checkRelease(this.publicDir, this.trustedKey);
      }
    } catch {
      fileLevel = true;
      result = { ok: false, problems: ['署名対象のファイルを検証できませんでした'] };
    }
    s.verified = result.ok;
    this.fails = result.ok ? 0 : (this.fails || 0) + 1;
    if (!result.ok && fileLevel && !s.locked && this.fails < 2) {
      s.problems = result.problems.slice(0, 30);
      return s;
    }
    if (result.ok) {
      if (s.locked && !acknowledge) {
        s.problems = ['署名は正常です。管理者の「安全を再確認」で停止を解除してください'];
        return s;
      }
      if (s.locked) {
        try { fs.rmSync(this.lockFile, { force: true }); }
        catch { s.problems = ['停止記録を更新できません。ディスクと権限を確認してください']; return s; }
      }
      s.locked = false;
      s.since = 0;
      s.problems = [];
      return s;
    }
    const newlyLocked = !s.locked;
    s.locked = true;
    s.since ||= Date.now();
    s.problems = result.problems.slice(0, 30);
    try {
      fs.writeFileSync(this.lockFile, JSON.stringify({ since: s.since }));
    } catch {
      s.problems.push('停止記録を保存できません。サービス停止を維持してください');
    }
    if (newlyLocked) this.onLock();
    return s;
  }
}

module.exports = { IntegrityGuard };
