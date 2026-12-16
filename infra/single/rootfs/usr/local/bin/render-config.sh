#!/usr/bin/env bash
# Render Concord runtime config from environment variables.
# Source templates: /etc/concord-templates/. Output: /run/concord-config/.
# Persistent admin-edited tuwunel.toml at /data/config/tuwunel.toml wins.
set -euo pipefail

TPL=/etc/concord-templates
OUT=/run/concord-config
mkdir -p "$OUT" /data/conduwuit /data/concord /data/caddy /data/config

: "${CONCORD_DOMAIN:?CONCORD_DOMAIN is required (e.g. chat.example.com)}"
: "${CONDUWUIT_SERVER_NAME:=$CONCORD_DOMAIN}"
: "${TLS_MODE:=letsencrypt_http01}"
: "${ACME_EMAIL:=internal@example.invalid}"
: "${CLOUDFLARE_API_TOKEN:=}"
: "${TURN_DOMAIN:=$CONCORD_DOMAIN}"
: "${PUBLIC_BASE_URL:=https://${CONDUWUIT_SERVER_NAME}}"
: "${SITE_ADDRESS:=:443}"

# --- Caddyfile: env vars are read by Caddy itself via {$VAR}; copy as-is.
cp "$TPL/Caddyfile" "$OUT/Caddyfile"

# --- tuwunel.toml: prefer the persistent admin-edited copy if present.
if [ -f /data/config/tuwunel.toml ]; then
  cp /data/config/tuwunel.toml "$OUT/tuwunel.toml"
else
  cp "$TPL/tuwunel.toml" "$OUT/tuwunel.toml"
  cp "$OUT/tuwunel.toml" /data/config/tuwunel.toml
fi

# --- livekit.yaml: copy as-is; the livekit run script handles node-ip rewrite.
cp "$TPL/livekit.yaml" "$OUT/livekit.yaml"

# --- turnserver.conf: copy as-is; secret + flags are passed on the CLI.
cp "$TPL/turnserver.conf" "$OUT/turnserver.conf"

# --- sslh.conf: substitute the TURN SNI hostname (turn.<domain>).
sed "s/turn\.example\.com/turn.${TURN_DOMAIN}/g" "$TPL/sslh.conf" > "$OUT/sslh.conf"

# --- Secrets bootstrap ---------------------------------------------------
# Operator-provided env wins; else reuse a value persisted from a prior boot;
# else generate a fresh random secret. This means a fresh install needs ONLY
# CONCORD_DOMAIN — no devkey/devsecret/changeme is ever baked into the image.
# Effective values are persisted to /data/secrets.env (0600) so they stay
# stable across restarts, and exported into the s6 container environment so
# every `with-contenv` service (conduwuit, concord-api, livekit, coturn)
# inherits the SAME value (livekit key/secret and the registration token must
# match across services).
SECRETS=/data/secrets.env
gen() { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

if [ -f "$SECRETS" ]; then
  while IFS='=' read -r _k _v; do
    [ -n "$_k" ] || continue
    eval "_cur=\${$_k:-}"
    [ -z "$_cur" ] && eval "$_k=\$_v"
  done < "$SECRETS"
fi

: "${LIVEKIT_API_KEY:=$(gen)}"
: "${LIVEKIT_API_SECRET:=$(gen)}"
: "${CONDUWUIT_REGISTRATION_TOKEN:=$(gen)}"
: "${TURN_SECRET:=$(gen)}"

umask 077
{
  echo "LIVEKIT_API_KEY=$LIVEKIT_API_KEY"
  echo "LIVEKIT_API_SECRET=$LIVEKIT_API_SECRET"
  echo "CONDUWUIT_REGISTRATION_TOKEN=$CONDUWUIT_REGISTRATION_TOKEN"
  echo "TURN_SECRET=$TURN_SECRET"
} > "$SECRETS"
chmod 600 "$SECRETS"
# Each service's run script sources /usr/local/bin/concord-load-secrets to pull
# these in (operator env wins). We persist to /data/secrets.env rather than the
# s6 container_environment because that dir isn't writable from a oneshot in a
# way sibling longruns reliably pick up.

echo "[render-config] wrote config to $OUT (domain=${CONCORD_DOMAIN}, tls=${TLS_MODE}); secrets ready"
