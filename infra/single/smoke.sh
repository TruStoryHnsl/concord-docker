#!/usr/bin/env bash
# Boot the single image and assert every supervised service is up, then
# kill livekit and assert s6 restarts it while chat stays healthy.
set -euo pipefail
IMG="${1:-concord-single:dev}"
NAME=concord-smoke

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run --rm --name "$NAME" -d --network host \
  -e CONCORD_DOMAIN=chat.example.test -e TURN_SECRET=devsecret \
  -e CONDUWUIT_REGISTRATION_TOKEN=tok -e TLS_MODE=internal_longlived \
  -e SITE_ADDRESS=:8080 -e LIVEKIT_API_KEY=devkey \
  -e LIVEKIT_API_SECRET=devsecret000000000000000000000000 "$IMG"

echo "waiting for health..."
for i in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:8080/api/health >/dev/null 2>&1; then break; fi
  sleep 2
done

echo "== service states =="
for s in conduwuit concord-api caddy livekit coturn; do
  state=$(docker exec "$NAME" s6-svstat "/run/service/$s" || echo "MISSING")
  echo "  $s: $state"
  echo "$state" | grep -q '^up' || { echo "FAIL: $s not up"; exit 1; }
done

echo "== resilience: kill livekit, expect s6 restart =="
pid_before=$(docker exec "$NAME" s6-svstat /run/service/livekit | grep -oE 'pid [0-9]+' | awk '{print $2}')
echo "  livekit pid before kill: ${pid_before:-unknown}"
docker exec "$NAME" pkill -f livekit-server
sleep 5
docker exec "$NAME" s6-svstat /run/service/livekit | grep -q '^up' \
  || { echo "FAIL: livekit not restarted by s6"; exit 1; }
pid_after=$(docker exec "$NAME" s6-svstat /run/service/livekit | grep -oE 'pid [0-9]+' | awk '{print $2}')
echo "  livekit pid after restart: ${pid_after:-unknown}"
curl -fsS http://127.0.0.1:8080/api/health >/dev/null \
  || { echo "FAIL: chat health broke during livekit restart"; exit 1; }

echo "SMOKE PASS"
