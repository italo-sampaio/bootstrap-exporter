#!/usr/bin/env bash
#
# Export the state of a synced testnet node in the bootstrap-data v2 (chunked) format.
#
# IMPORTANT: the source node MUST be stopped before running this — the exporter opens the
# RocksDB directly and will fail if the node still holds the lock.
#
# Required env:
#   SRC_DB   path to the synced testnet DB dir, e.g. $HOME/.rsk/testnet/database
#   TO       block height to export (pick a height a few hundred blocks behind the tip so it is
#            well past any reorg; the exporter also needs blocks [TO-3999 .. TO] present)
# Optional env:
#   OUT      output dir (default ./qa-export-out)         NET   network flag (default --testnet)
#   HEAP     JVM heap (default -Xmx6g)                     EXPORTER_BIN  override launcher path
set -euo pipefail

: "${SRC_DB:?set SRC_DB = the synced testnet DB dir, e.g. \$HOME/.rsk/testnet/database}"
: "${TO:?set TO = the block height to export}"
OUT="${OUT:-$PWD/qa-export-out}"
NET="${NET:---testnet}"
HEAP="${HEAP:--Xmx6g}"
HERE="$(cd "$(dirname "$0")" && pwd)"
EXPORTER_BIN="${EXPORTER_BIN:-$(cd "$HERE/.." && pwd)/exporter/build/install/exporter/bin/exporter}"

[ -x "$EXPORTER_BIN" ] || { echo "exporter not built: $EXPORTER_BIN"; echo "Run qa-e2e/build.sh first."; exit 1; }
[ -d "$SRC_DB" ] || { echo "SRC_DB not found: $SRC_DB"; exit 1; }
mkdir -p "$OUT"

echo "Exporting $NET state at block $TO"
echo "  from : $SRC_DB   (node must be STOPPED)"
echo "  to   : $OUT/bootstrap-data.zip   (heap $HEAP)"
JAVA_OPTS="$HEAP -Dkeyvalue.datasource=rocksdb -Ddatabase.dir=$SRC_DB" \
  "$EXPORTER_BIN" "$TO" -exporter-output "$OUT" $NET

echo "Done."
ls -la "$OUT/bootstrap-data.zip"
echo "inner bin size (bytes): $(unzip -l "$OUT/bootstrap-data.zip" | awk '/bootstrap-data.bin/{print $1; exit}')"
