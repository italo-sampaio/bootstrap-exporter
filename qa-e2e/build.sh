#!/usr/bin/env bash
#
# Build everything the QA e2e needs, entirely locally — no published 9.0.4-VETIVER required.
#   1) publish rskj-core (v2 import branch) to mavenLocal as 9.1.0-SNAPSHOT
#   2) build the rskj-core fat jar (used by the import-verify step)
#   3) build the exporter distribution against mavenLocal
#
# Prereqs: JDK 17, and a local rskj checkout on the v2 import branch (PR rsksmart/rskj#3589,
# targeting VETIVER-9.0.4-rc). Point RSKJ_DIR at it.
set -euo pipefail

RSKJ_DIR="${RSKJ_DIR:-$HOME/workspace/rskj}"
HERE="$(cd "$(dirname "$0")" && pwd)"
EXPORTER_DIR="$(cd "$HERE/.." && pwd)"

[ -d "$RSKJ_DIR" ] || { echo "RSKJ_DIR not found: $RSKJ_DIR"; echo "Set RSKJ_DIR to your rskj checkout on the v2 import branch."; exit 1; }

echo "== rskj checkout: $RSKJ_DIR (branch: $(cd "$RSKJ_DIR" && git rev-parse --abbrev-ref HEAD)) =="

echo "== 1) publish rskj-core -> mavenLocal (9.1.0-SNAPSHOT) =="
( cd "$RSKJ_DIR" && ./gradlew :rskj-core:publishToMavenLocal )

echo "== 2) build rskj-core fat jar (for the import-verify node) =="
( cd "$RSKJ_DIR" && ./gradlew :rskj-core:fatJar )
JAR="$(ls -t "$RSKJ_DIR"/rskj-core/build/libs/rskj-core-*-all.jar | head -1)"
echo "   rskj fat jar: $JAR"

echo "== 3) build exporter dist (resolves rskj-core from mavenLocal) =="
( cd "$EXPORTER_DIR/exporter" && ./gradlew clean installDist )
echo "   exporter launcher: $EXPORTER_DIR/exporter/build/install/exporter/bin/exporter"

echo
echo "OK. Next steps (see qa-e2e/README.md):"
echo "  1. record the source node's state root:  qa-e2e/get-stateroot.sh <rpc-url> <TO>"
echo "  2. stop the source node, then export:     SRC_DB=... TO=... qa-e2e/run-export.sh"
echo "  3. verify:  ZIP=... HEIGHT=<TO> EXPECT_STATEROOT=0x... qa-e2e/verify-import.sh"
