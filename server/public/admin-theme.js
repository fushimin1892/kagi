// 管理画面の表示（自動 / ライト / ダーク）。画面を描く前に読み、ちらつかないようにする。
// 選んだ表示はこのブラウザにだけ覚える（サーバーには送らない）
(() => {
  'use strict';
  const KEY = 'kagi-admin-theme';
  const root = document.documentElement;
  const metas = () => document.querySelectorAll('meta[name="theme-color"]');

  function apply(mode) {
    if (mode === 'light' || mode === 'dark') root.dataset.theme = mode;
    else delete root.dataset.theme;
    // ブラウザの上の帯の色も合わせる（自動のときは meta の media に任せる）
    const fixed = mode === 'light' ? '#F3F5F9' : mode === 'dark' ? '#0B0E14' : null;
    for (const m of metas()) {
      if (!m.dataset.auto) m.dataset.auto = m.content;
      m.content = fixed || m.dataset.auto;
    }
  }

  let saved = '';
  try { saved = localStorage.getItem(KEY) || ''; } catch {}
  apply(saved);

  window.kagiAdminTheme = {
    get() {
      let v = '';
      try { v = localStorage.getItem(KEY) || ''; } catch {}
      return v === 'light' || v === 'dark' ? v : 'system';
    },
    set(mode) {
      try {
        if (mode === 'light' || mode === 'dark') localStorage.setItem(KEY, mode);
        else localStorage.removeItem(KEY);
      } catch {}
      apply(mode);
    },
  };
  document.addEventListener('DOMContentLoaded', () => apply(window.kagiAdminTheme.get()));
})();
