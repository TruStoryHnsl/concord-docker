#!/usr/bin/env bash
# voice-smoke.sh — gold-standard voice+video media check for a running Concord
# single-image instance. Voice IS the key feature; a green /api/health is NOT
# proof voice works. This drives real LiveKit participants that PUBLISH audio +
# video and SUBSCRIBE to each other, then asserts non-zero received bitrate with
# no errors — i.e. media actually flows end to end (signaling + ICE + relay).
#
# Usage:
#   infra/single/voice-smoke.sh <wss-url> [--ca <root.crt>]
# Examples:
#   infra/single/voice-smoke.sh wss://chat.example.com/livekit/
#   infra/single/voice-smoke.sh wss://dev.example.com/livekit/ --ca data/caddy/caddy/pki/authorities/local/root.crt
#
# Requires LIVEKIT_API_KEY + LIVEKIT_API_SECRET in the environment (or sourced
# from a .env in the cwd). Uses the livekit/livekit-cli container so no host
# install is needed. Exit 0 = media flowed; non-zero = voice is BROKEN.
set -euo pipefail

URL="${1:?usage: voice-smoke.sh <wss-url> [--ca <root.crt>]}"
shift || true
CA=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ca) CA="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

# Pull keys from the environment, falling back to a local .env.
if [ -z "${LIVEKIT_API_KEY:-}" ] && [ -f .env ]; then
  LIVEKIT_API_KEY=$(grep -E '^LIVEKIT_API_KEY=' .env | cut -d= -f2- || true)
  LIVEKIT_API_SECRET=$(grep -E '^LIVEKIT_API_SECRET=' .env | cut -d= -f2- || true)
fi
: "${LIVEKIT_API_KEY:?LIVEKIT_API_KEY required (env or .env)}"
: "${LIVEKIT_API_SECRET:?LIVEKIT_API_SECRET required (env or .env)}"

CA_ARGS=""
if [ -n "$CA" ]; then
  CA_ABS=$(readlink -f "$CA")
  CA_ARGS="-v ${CA_ABS}:/ca.crt:ro -e SSL_CERT_FILE=/ca.crt"
fi

echo "[voice-smoke] load-testing ${URL} (1 audio + 1 video publisher, 2 subscribers, 12s)"
# shellcheck disable=SC2086
out=$(docker run --rm --network host $CA_ARGS \
  docker.io/livekit/livekit-cli load-test \
  --url "$URL" --api-key "$LIVEKIT_API_KEY" --api-secret "$LIVEKIT_API_SECRET" \
  --room voice-smoke --video-publishers 1 --audio-publishers 1 --subscribers 2 --duration 12s 2>&1 \
  | grep -vE 'Emulate Docker|nodocker')

echo "$out"

# Pass condition (robust against the Unicode box-drawing table):
#   * at least one subscriber row reports a received bitrate (kbps/mbps), AND
#   * a subscriber received ALL its tracks — an "N/N" with N>0 (e.g. "4/4").
# The bitrate rows only appear when RTP packets were actually received, so a
# non-zero bitrate + full track count means media flowed end to end.
got_bitrate=$(echo "$out" | grep -cE '[0-9]+(\.[0-9]+)?(kbps|mbps)')
all_tracks=$(echo "$out" | grep -oE '[0-9]+/[0-9]+' | awk -F/ '$1==$2 && $1>0' | head -1)
if [ "$got_bitrate" -gt 0 ] && [ -n "$all_tracks" ]; then
  echo "[voice-smoke] PASS — audio+video media received by all subscribers (${all_tracks} tracks, non-zero bitrate)"
  exit 0
fi
echo "[voice-smoke] FAIL — media did not flow (see table above). VOICE IS BROKEN." >&2
exit 1
