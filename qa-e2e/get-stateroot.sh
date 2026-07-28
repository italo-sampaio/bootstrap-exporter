#!/usr/bin/env bash
#
# Print the state root of a block at the given height, read from a RUNNING node's RPC.
# Run this against the source (synced) node BEFORE stopping it for export — it is the
# ground-truth the import-verify step compares against.
#
# Usage: qa-e2e/get-stateroot.sh <rpc-url> <height-decimal>
#   e.g. qa-e2e/get-stateroot.sh http://localhost:4444 7780000
set -euo pipefail

RPC="${1:?usage: get-stateroot.sh <rpc-url> <height>}"
H="${2:?usage: get-stateroot.sh <rpc-url> <height>}"
HEX="0x$(printf '%x' "$H")"

curl -s -X POST -H 'Content-Type: application/json' \
  -d "{\"jsonrpc\":\"2.0\",\"method\":\"eth_getBlockByNumber\",\"params\":[\"$HEX\",false],\"id\":1}" "$RPC" \
  | sed 's/.*"stateRoot":"\([^"]*\)".*/\1/'
