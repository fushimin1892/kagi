(() => {
  'use strict';

  const GSAP_SRC = '/vendor/gsap-3.15.0.min.js';
  const LENIS_SRC = '/vendor/lenis-1.3.26.min.js';
  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
  const finePointer = window.matchMedia('(pointer: fine)');

  const style = document.createElement('style');
  style.textContent = [
    'html.lenis, html.lenis body { height: auto; }',
    '.lenis.lenis-smooth { scroll-behavior: auto !important; }',
    '.lenis.lenis-stopped { overflow: hidden; }',
  ].join('\n');
  document.head.append(style);

  const idle = (fn) => ('requestIdleCallback' in window
    ? window.requestIdleCallback(fn, { timeout: 800 })
    : window.setTimeout(fn, 1));

  const loadScript = (src) => new Promise((resolve, reject) => {
    const tag = document.createElement('script');
    tag.src = src;
    tag.async = true;
    tag.onload = resolve;
    tag.onerror = reject;
    document.head.append(tag);
  });

  let gsapPromise = null;
  const gsap = () => {
    if (reduced.matches) return Promise.resolve(null);
    gsapPromise ??= loadScript(GSAP_SRC).then(() => window.gsap || null).catch(() => null);
    return gsapPromise;
  };

  async function reveal(targets) {
    const list = Array.from(targets || []);
    const g = await gsap();
    if (!g || !list.length) return;
    g.fromTo(list, { opacity: 0, y: 14 }, {
      opacity: 1, y: 0, duration: 0.5, ease: 'power2.out', stagger: 0.06, clearProps: 'transform,opacity',
    });
  }

  async function flash(target) {
    if (!target) return;
    const g = await gsap();
    if (!g) return;
    g.fromTo(target, { boxShadow: '0 0 0 2px rgba(127, 166, 255, 0.9)' }, {
      boxShadow: '0 0 0 0 rgba(127, 166, 255, 0)', duration: 1.4, ease: 'power2.out', clearProps: 'boxShadow',
    });
  }

  function smoothScroll() {
    if (reduced.matches || !finePointer.matches) return;
    loadScript(LENIS_SRC).then(() => {
      if (typeof window.Lenis === 'function') new window.Lenis({ autoRaf: true, lerp: 0.12 });
    }).catch(() => {});
  }

  window.kagiMotion = { reveal, flash };

  idle(() => {
    gsap();
    smoothScroll();
  });
})();
