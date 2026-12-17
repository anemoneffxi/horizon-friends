#!/usr/bin/env bash
# Runs every test: relay (Node + local workerd) and addon (LuaJIT).
# Needs: node 18+, luajit, lua-socket, lua-sec, python3, openssl.
set -u
cd "$(dirname "$0")/.."
ROOT=$(pwd)
FAIL=0
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill -- -"$p" 2>/dev/null || kill "$p" 2>/dev/null; done; }
trap cleanup EXIT

echo "== relay: end-to-end tests"
(cd relay && npm test --silent) || FAIL=1

echo "== addon: helpers"
luajit tests/test_util.lua | tail -1
[ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1

echo "== addon: saved data"
luajit tests/test_store.lua | tail -1
[ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1

echo "== addon: HTTP client"
# Throwaway test certificates (valid 2 days): make them if missing or about to expire.
if [ ! -f tests/tls/server.pem ] || ! openssl x509 -checkend 3600 -noout -in tests/tls/server.pem >/dev/null 2>&1; then
  (cd tests/tls &&
   openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 2 -subj "/CN=Friends Test CA" 2>/dev/null &&
   openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj "/CN=relay.test" 2>/dev/null &&
   printf "subjectAltName=DNS:relay.test,DNS:*.wild.test\n" > san.ext &&
   openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out server.pem -days 2 -extfile san.ext 2>/dev/null)
fi
grep -q "relay.test" /etc/hosts || echo "(add '127.0.0.1 relay.test wrong.test a.wild.test b.c.wild.test' to /etc/hosts for the TLS checks)"
setsid python3 tests/tls/server.py 19443 19080 > /tmp/friends-tls.log 2>&1 &
PIDS+=($!)
sleep 1.5
luajit tests/test_http.lua 19443 19080 | tail -1
[ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1

echo "== addon: relay client + full addon in a fake Ashita"
PERSIST=$(mktemp -d)
(cd relay && CLOUDFLARE_CF_FETCH_ENABLED=false WRANGLER_SEND_METRICS=false CI=1 setsid ./node_modules/.bin/wrangler dev \
  --ip 127.0.0.1 --port 18899 --persist-to "$PERSIST" --log-level warn \
  --var ADMIN_KEY:test-admin-key-123 --var RELAY_KEY:test-relay-key --var MIN_SYNC_MS:500 \
  --var REG_PER_IP_HOUR:1000 --var REQ_PER_IP_MIN:100000 \
  --var LATEST_ADDON_VERSION:9.0.0 --var UPDATE_URL:https://example.com/friends > /tmp/friends-relay.log 2>&1 &)
for _ in $(seq 1 120); do curl -sf http://127.0.0.1:18899/v2/health >/dev/null && break; sleep 0.5; done
# setsid may fork, so $! isn't reliable: look the relay up by its command line (it leads its own process group).
RELAY_PID=$(pgrep -f -- "wrangler dev --ip 127.0.0.1 --port 18899" | head -1)
[ -n "$RELAY_PID" ] && PIDS+=("$RELAY_PID")
luajit tests/test_relay_client.lua 18899 | tail -1
[ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1
luajit tests/test_addon_smoke.lua 18899 | tail -1
[ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1
rm -rf "$PERSIST"

for f in addon/friends/*.lua; do luajit -bl "$f" > /dev/null || { echo "syntax error: $f"; FAIL=1; }; done

# Optional: check ImGui calls against Ashita's own binding (needs a clone of AshitaXI/Ashita-v4beta).
if [ -n "${ASHITA_REPO:-}" ] && [ -d "$ASHITA_REPO" ]; then
  echo "== addon: ImGui API check"
  python3 tests/check_imgui_api.py "$ASHITA_REPO" || FAIL=1
fi

if [ "$FAIL" -eq 0 ]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; fi
exit $FAIL
