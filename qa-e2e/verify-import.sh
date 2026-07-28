#!/usr/bin/env bash
#
# Import a produced bootstrap-data.zip into a FRESH throwaway node and assert that the
# reconstructed height + state root match the source node's at the exported height.
#
# Reproduces the real rskj node import flow with no trust in any prior step: it builds a valid
# signed index for the zip (2 secp256k1 trusted keys; the importer forces a minimum of 2
# verifications), serves it over HTTP, runs a fresh node importing into a THROWAWAY DB, then
# checks eth_blockNumber == HEIGHT and the block's stateRoot == EXPECT_STATEROOT.
#
# Required env:
#   ZIP               the produced bootstrap-data.zip (from run-export.sh)
#   HEIGHT            the exported block height (same value used as TO)
#   EXPECT_STATEROOT  source node stateRoot at HEIGHT (0x...; see get-stateroot.sh)
# Optional env:
#   JAR   rskj fat jar (default: newest rskj-core-*-all.jar under RSKJ_DIR/rskj-core/build/libs)
#   RSKJ_DIR (default $HOME/workspace/rskj)   NET (default --testnet)   HEAP (default -Xmx5g)
#   HTTP_PORT (default 8899)   RPC_PORT (default 4544)
set -euo pipefail

: "${ZIP:?set ZIP = the produced bootstrap-data.zip}"
: "${HEIGHT:?set HEIGHT = the exported block height}"
: "${EXPECT_STATEROOT:?set EXPECT_STATEROOT = source node stateRoot at HEIGHT (0x...)}"
HERE="$(cd "$(dirname "$0")" && pwd)"
RSKJ_DIR="${RSKJ_DIR:-$HOME/workspace/rskj}"
JAR="${JAR:-$(ls -t "$RSKJ_DIR"/rskj-core/build/libs/rskj-core-*-all.jar 2>/dev/null | head -1 || true)}"
NET="${NET:---testnet}"
HEAP="${HEAP:--Xmx5g}"
HTTP_PORT="${HTTP_PORT:-8899}"
RPC_PORT="${RPC_PORT:-4544}"

[ -f "$ZIP" ] || { echo "ZIP not found: $ZIP"; exit 1; }
[ -n "$JAR" ] && [ -f "$JAR" ] || { echo "rskj fat jar not found (set JAR or run qa-e2e/build.sh): '$JAR'"; exit 1; }
EXPECT_BN_HEX="0x$(printf '%x' "$HEIGHT")"

WORK="$(mktemp -d /tmp/qa-import.XXXXXX)"
DOCROOT="$WORK/srv"; DB="$WORK/db/testnet"; CONF="$WORK/import.conf"; BUILD="$WORK/build"
mkdir -p "$DOCROOT" "$WORK/db" "$BUILD"
HTTP_PID=""; NODE_PID=""
cleanup(){ [ -n "$NODE_PID" ] && kill "$NODE_PID" 2>/dev/null || true
           [ -n "$HTTP_PID" ] && kill "$HTTP_PID" 2>/dev/null || true
           rm -rf "$WORK"; }
trap cleanup EXIT

echo "== snapshot integrity =="
sha256sum "$ZIP"
unzip -t "$ZIP" | tail -1

echo "== build signed index (2 trusted keys) =="
javac --release 17 -cp "$JAR" -d "$BUILD" "$HERE/BootstrapIndexSigner.java"
cp "$ZIP" "$DOCROOT/bootstrap-data.zip"
SIGN_OUT="$(cd "$DOCROOT" && java -cp "$JAR:$BUILD" BootstrapIndexSigner "$DOCROOT/bootstrap-data.zip" "$HEIGHT" "$DOCROOT")"
mapfile -t KEYS < <(printf '%s\n' "$SIGN_OUT" | awk '/^04/{print}')
[ "${#KEYS[@]}" -eq 2 ] || { echo "FAIL: expected 2 keys from the signer"; exit 1; }

echo "== serve docroot on :$HTTP_PORT =="
( cd "$DOCROOT" && exec python3 -m http.server "$HTTP_PORT" ) >"$WORK/httpd.log" 2>&1 &
HTTP_PID=$!
sleep 1

cat > "$CONF" <<EOF
database { import {
    enabled = true
    url = "http://localhost:$HTTP_PORT/"
    trusted-keys = ["${KEYS[0]}","${KEYS[1]}"]
} }
peer { discovery.enabled = false, active = [] }
rpc.providers.web.http.port = $RPC_PORT
rpc.providers.web.http.bind_address = "localhost"
rpc.providers.web.http.hosts = ["*"]
EOF

echo "== run node import into throwaway DB ($DB) =="
java $HEAP -Dkeyvalue.datasource=rocksdb -Ddatabase.dir="$DB" \
     -Drsk.conf.file="$CONF" -cp "$JAR" co.rsk.Start $NET \
     >"$WORK/node.log" 2>&1 &
NODE_PID=$!

RPC="http://localhost:$RPC_PORT"
rpc(){ curl -s -m 5 -X POST -H 'Content-Type: application/json' -d "$1" "$RPC"; }
echo "== wait for node to import + serve (tail: $WORK/node.log) =="
bn=""
for i in $(seq 1 360); do
  kill -0 "$NODE_PID" 2>/dev/null || { echo "FAIL: node process exited early"; tail -40 "$WORK/node.log"; exit 1; }
  bn="$(rpc '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' | grep -o '"result":"[^"]*"' || true)"
  [ -n "$bn" ] && break
  sleep 10
done
[ -n "$bn" ] || { echo "FAIL: node never served RPC"; tail -40 "$WORK/node.log"; exit 1; }

GOT_BN="$(printf '%s' "$bn" | sed 's/.*"result":"\([^"]*\)".*/\1/')"
GOT_SR="$(rpc "{\"jsonrpc\":\"2.0\",\"method\":\"eth_getBlockByNumber\",\"params\":[\"$EXPECT_BN_HEX\",false],\"id\":1}" \
          | sed 's/.*"stateRoot":"\([^"]*\)".*/\1/')"

echo "----------------------------------------------------------------"
echo "eth_blockNumber : got=$GOT_BN  expect=$EXPECT_BN_HEX"
echo "stateRoot       : got=$GOT_SR"
echo "                  expect=$EXPECT_STATEROOT"
if [ "$GOT_BN" = "$EXPECT_BN_HEX" ] && [ "$GOT_SR" = "$EXPECT_STATEROOT" ]; then
  echo "RESULT: PASS  (height + state root reconstructed identically from the exported snapshot)"
else
  echo "RESULT: FAIL"
  exit 1
fi
