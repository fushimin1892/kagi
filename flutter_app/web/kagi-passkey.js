'use strict';
// Face ID・指紋（パスキー）でロック解除するための秘密を、端末の中だけで取り出す（WebAuthn の PRF 拡張）。
// 何もサーバーに送らない。取り出した 32 バイトの秘密で、端末に置いたデータの鍵を包む・開く（session.dart）
(() => {
  const b64 = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf)));
  const unb64 = (s) => Uint8Array.from(atob(s), (ch) => ch.charCodeAt(0));
  const random = (n) => crypto.getRandomValues(new Uint8Array(n));
  const prfOf = (cred) => {
    const ext = cred && cred.getClientExtensionResults ? cred.getClientExtensionResults() : {};
    return ext && ext.prf && ext.prf.results && ext.prf.results.first;
  };
  const unsupported = () => Object.assign(
    new Error('この端末・ブラウザは Face ID・指紋でのロック解除に対応していません'),
    { name: 'NotSupportedError' },
  );

  const get = async (id, salt) => {
    const cred = await navigator.credentials.get({
      publicKey: {
        challenge: random(32),
        rpId: location.hostname,
        allowCredentials: [{ type: 'public-key', id }],
        userVerification: 'required',
        timeout: 60000,
        extensions: { prf: { eval: { first: salt } } },
      },
    });
    const out = prfOf(cred);
    if (!out) throw unsupported();
    return b64(out);
  };

  window.kagiPasskey = {
    async supported() {
      if (!window.PublicKeyCredential || !navigator.credentials) return false;
      try {
        return await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
      } catch {
        return false;
      }
    },
    // 登録。作った時点で秘密が返らない端末は secret を空で返す（もう一度 Face ID を求めて unlock で取る）
    async enroll() {
      const salt = random(32);
      const cred = await navigator.credentials.create({
        publicKey: {
          challenge: random(32),
          rp: { name: 'Kagi', id: location.hostname },
          user: { id: random(16), name: 'Kagi', displayName: 'Kagi のロック解除' },
          pubKeyCredParams: [{ type: 'public-key', alg: -7 }, { type: 'public-key', alg: -257 }],
          authenticatorSelection: {
            authenticatorAttachment: 'platform',
            residentKey: 'preferred',
            userVerification: 'required',
          },
          timeout: 60000,
          extensions: { prf: { eval: { first: salt } } },
        },
      });
      const ext = cred.getClientExtensionResults ? cred.getClientExtensionResults() : {};
      if (!ext.prf || ext.prf.enabled === false) throw unsupported();
      const first = prfOf(cred);
      return { id: b64(cred.rawId), salt: b64(salt), secret: first ? b64(first) : '' };
    },
    async unlock(idB64, saltB64) {
      return get(unb64(idB64), unb64(saltB64));
    },
  };
})();
