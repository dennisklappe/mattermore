#!/usr/bin/env bash
#
# Runs a built Mattermore image for real and checks what the docs promise:
# more than 250 users can be created, the calls plugin that ships in it is ours
# and is running, it refuses to work without LiveKit (Calls 2 needs one), and
# with a LiveKit server three people really end up in one call.
#
# Usage: ./scripts/e2e.sh [image]
# Requires: docker, node (the call check drives a headless browser).

set -euo pipefail

IMAGE="${1:-mattermore:dev}"
USERS="${USERS:-255}"          # the upstream hard limit is 250
RUN="mm-e2e-$$"
PW='Passw0rd1234!'

cleanup() { docker rm -f "$RUN-mm" "$RUN-db" "$RUN-lk" >/dev/null 2>&1 || true; docker network rm "$RUN" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker network create "$RUN" >/dev/null
docker run -d --name "$RUN-db" --network "$RUN" \
    -e POSTGRES_USER=mmuser -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=mattermost \
    docker.io/library/postgres:17-alpine >/dev/null
for _ in $(seq 1 30); do
    docker exec "$RUN-db" pg_isready -U mmuser -d mattermost >/dev/null 2>&1 && break; sleep 2
done

docker run -d --name "$RUN-mm" --network "$RUN" \
    -e MM_SQLSETTINGS_DRIVERNAME=postgres \
    -e MM_SQLSETTINGS_DATASOURCE="postgres://mmuser:pw@$RUN-db:5432/mattermost?sslmode=disable&connect_timeout=10" \
    -e MM_SERVICESETTINGS_SITEURL=http://localhost:8065 \
    -p 8065:8065 \
    "$IMAGE" >/dev/null

mmctl() { docker exec "$RUN-mm" /mattermost/bin/mmctl --local "$@"; }

echo "==> waiting for the server"
for _ in $(seq 1 60); do mmctl system version >/dev/null 2>&1 && break; sleep 3; done
mmctl system version >/dev/null || { docker logs --tail 40 "$RUN-mm"; echo "server never came up" >&2; exit 1; }

echo "==> creating $USERS users"
created=0
for i in $(seq 1 "$USERS"); do
    if err="$(mmctl user create --email "e2e$i@example.com" --username "e2e$i" --password "$PW" 2>&1)"; then
        created=$((created + 1))
    else
        echo "user $i refused: $err" >&2; break
    fi
done
[ "$created" -eq "$USERS" ] || { echo "FAIL: only $created of $USERS users created" >&2; exit 1; }

echo "==> checking the calls plugin"
# The output lists enabled plugins first, then disabled ones. The plugin starts
# in the background, so give it a minute rather than racing it.
enabled=""
for _ in $(seq 1 20); do
    enabled="$(mmctl plugin list | awk '/^Listing disabled/ {exit} {print}')"
    grep -q "com.mattermost.calls: Calls (Mattermore)" <<<"$enabled" && break
    sleep 3
done
echo "$enabled"
if ! grep -q "com.mattermost.calls: Calls (Mattermore)" <<<"$enabled"; then
    echo "--- plugin list" >&2; mmctl plugin list >&2 || true
    echo "--- server log, plugin lines" >&2; docker logs "$RUN-mm" 2>&1 | grep -i "plugin\|calls" | tail -40 >&2
    echo "FAIL: Mattermore calls plugin is not enabled" >&2; exit 1
fi

echo "==> calls need LiveKit: without one the plugin must say so"
mmctl user create --email e2eadmin@example.com --username e2eadmin --password "$PW" --system-admin >/dev/null
mmctl user create --email e2e-a@example.com --username e2e-a --password "$PW" >/dev/null
mmctl user create --email e2e-b@example.com --username e2e-b --password "$PW" >/dev/null
mmctl team create --name e2e --display-name E2E --email e2eadmin@example.com >/dev/null
mmctl team users add e2e e2eadmin e2e-a e2e-b >/dev/null
mmctl channel create --team e2e --name town --display-name Town >/dev/null
mmctl channel users add e2e:town e2eadmin e2e-a e2e-b >/dev/null

API=http://localhost:8065/api/v4
TOKEN="$(curl -si -X POST "$API/users/login" -d "{\"login_id\":\"e2eadmin\",\"password\":\"$PW\"}" \
    | tr -d '\r' | awk -F': ' 'tolower($1)=="token"{print $2}')"
[ -n "$TOKEN" ] || { echo "FAIL: admin login" >&2; exit 1; }
AUTH="Authorization: Bearer $TOKEN"
CALLS="http://localhost:8065/plugins/com.mattermost.calls"

# The plugin takes a moment after enabling before its routes answer.
for _ in $(seq 1 20); do
    curl -sf -H "$AUTH" "$CALLS/version" >/dev/null && break; sleep 2
done
curl -sf -H "$AUTH" "$CALLS/version" >/dev/null || { echo "FAIL: calls plugin does not answer" >&2; exit 1; }
if curl -sf -H "$AUTH" "$CALLS/config" | grep -Eq '"LiveKitURL": ?"[^"]'; then
    echo "FAIL: LiveKit URL is set on a fresh image, the test would prove nothing" >&2; exit 1
fi
echo "ok: no LiveKit configured on a fresh image (as documented)"

echo "==> installing the headless browser"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
( cd "$WORK" && npm init -y >/dev/null && npm install --silent playwright >/dev/null \
    && npx playwright install --with-deps chromium >/dev/null )
cp "$HERE/e2e-call.mjs" "$WORK/"

echo "==> without LiveKit a call must not start"
if ! ( cd "$WORK" && MM_EXPECT=refuse MM_URL=http://localhost:8065 MM_PASSWORD="$PW" node e2e-call.mjs ); then
    echo "FAIL: a call could be started without LiveKit" >&2; exit 1
fi
echo "ok: no call without LiveKit"

echo "==> starting LiveKit and pointing the plugin at it"
LK_KEY=e2ekey
LK_SECRET="$(od -An -tx1 -N24 /dev/urandom | tr -d ' \n')"   # the plugin wants 32+ characters
LK_YAML="$(mktemp)"
cat > "$LK_YAML" <<YAML
port: 7880
rtc:
  tcp_port: 7881
  udp_port: 7882
  node_ip: 127.0.0.1
keys:
  $LK_KEY: $LK_SECRET
webhook:
  api_key: $LK_KEY
  urls:
    - http://$RUN-mm:8065/plugins/com.mattermost.calls/livekit-webhook
YAML
LK_IMAGE="${LIVEKIT_IMAGE:-docker.io/livekit/livekit-server:v1.13.10}"
docker run -d --name "$RUN-lk" --network "$RUN" \
    -p 7880:7880 -p 7881:7881 -p 7882:7882/udp \
    -v "$LK_YAML:/livekit.yaml:ro" "$LK_IMAGE" --config /livekit.yaml >/dev/null

cfg="$(curl -sf -H "$AUTH" "$API/config")"
printf '%s' "$cfg" | python3 -c '
import json, sys
c = json.load(sys.stdin)
p = c["PluginSettings"]["Plugins"].setdefault("com.mattermost.calls", {})
p["livekiturl"] = "ws://localhost:7880"
p["livekitprivateurl"] = "ws://" + sys.argv[1] + ":7880"
p["livekitapikey"] = sys.argv[2]
p["livekitapisecret"] = sys.argv[3]
json.dump(c, sys.stdout)
' "$RUN-lk" "$LK_KEY" "$LK_SECRET" > "$LK_YAML.cfg"
put="$(curl -s -w '\n%{http_code}' -X PUT -H "$AUTH" "$API/config" -d @"$LK_YAML.cfg")"
[ "${put##*$'\n'}" = 200 ] || { echo "FAIL: could not save plugin config: $put" >&2; exit 1; }

echo "==> the plugin must now report LiveKit as configured"
ok=""
for _ in $(seq 1 20); do
    if curl -sf -H "$AUTH" "$CALLS/config" | grep -Eq '"LiveKitURL": ?"ws://localhost:7880"'; then ok=1; break; fi
    sleep 2
done
[ -n "$ok" ] || { echo "FAIL: plugin config does not show the LiveKit URL" >&2; curl -s -H "$AUTH" "$CALLS/config" >&2; exit 1; }

echo "==> three people join one call in a real browser"
if ! ( cd "$WORK" && MM_EXPECT=connect MM_URL=http://localhost:8065 MM_PASSWORD="$PW" node e2e-call.mjs ); then
    echo "--- LiveKit log" >&2; docker logs --tail 30 "$RUN-lk" >&2 || true
    echo "--- server log, calls lines" >&2; docker logs "$RUN-mm" 2>&1 | grep -i "calls" | tail -30 >&2
    echo "FAIL: three people could not hold a call" >&2; exit 1
fi

echo "PASS: $created users created, calls plugin enabled, needs LiveKit, 3 person call connects"
