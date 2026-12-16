#!/bin/sh
# .onion の https 用の証明書を作る・作り直す。install.sh と kagi-onion-cert.timer（月に 1 回）から動く。
# - 鍵（key.pem）は一度作ったら変えない。アプリは鍵（公開鍵）で照合するので、証明書を作り直しても入れ直さなくてよい
# - 証明書の有効期限は 397 日（iPhone は、期限の長すぎる証明書を受け付けない）。残り 60 日を切ったら作り直す
set -eu

CERTDIR=/etc/caddy/kagi-onion
KAGI_HOME=${KAGI_HOME:-/var/lib/kagi}
ONION=$(cat /var/lib/tor/kagi/hostname 2>/dev/null || true)
[ -n "$ONION" ] || exit 0

install -d -m 750 -o root -g caddy "$CERTDIR"
if [ ! -s "$CERTDIR/key.pem" ]; then
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$CERTDIR/key.pem"
  chown root:caddy "$CERTDIR/key.pem"
  chmod 640 "$CERTDIR/key.pem"
fi

renew=0
if [ ! -s "$CERTDIR/cert.pem" ]; then
  renew=1
elif ! openssl x509 -in "$CERTDIR/cert.pem" -noout -text 2>/dev/null | grep -q "DNS:$ONION"; then
  renew=1
elif ! openssl x509 -in "$CERTDIR/cert.pem" -noout -checkend $((60 * 86400)) >/dev/null 2>&1; then
  # 残り 60 日を切った
  renew=1
elif openssl x509 -in "$CERTDIR/cert.pem" -noout -checkend $((398 * 86400)) >/dev/null 2>&1; then
  # 以前の 10 年ものなど、期限が長すぎる
  renew=1
fi

if [ "$renew" = 1 ]; then
  openssl req -x509 -new -key "$CERTDIR/key.pem" -days 397 \
    -subj "/CN=$ONION" -addext "subjectAltName=DNS:$ONION" \
    -addext "extendedKeyUsage=serverAuth" \
    -out "$CERTDIR/cert.pem.new"
  chown root:caddy "$CERTDIR/cert.pem.new"
  chmod 644 "$CERTDIR/cert.pem.new"
  mv "$CERTDIR/cert.pem.new" "$CERTDIR/cert.pem"
  if [ -d "$KAGI_HOME" ]; then
    install -o kagi -g kagi -m 644 "$CERTDIR/cert.pem" "$KAGI_HOME/onion-cert.pem"
  fi
  systemctl reload caddy 2>/dev/null || true
fi
exit 0
