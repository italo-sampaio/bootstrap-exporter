#!/usr/bin/env bash
#
# Build everything the QA e2e needs, against the 9.0.4 release candidate.
#
#   1) ensure co.rsk:rskj-core:9.0.4-VETIVER is in the local Maven cache AND that it
#      was built from the release-candidate commit (provenance is asserted, not assumed)
#   2) build the rskj-core fat jar (used by the import-verify step)
#   3) build the exporter distribution against that artifact
#
# Step 3 runs inside the same container image the production Dockerfile uses, so the
# exporter is compiled by the toolchain that actually ships it. The repo's checked-in
# Gradle wrapper is deliberately NOT used: it is pinned to 6.5, which predates JDK 17
# support. Production never consults it either — the Dockerfile runs the image's Gradle —
# so this branch keeps the wrapper byte-identical to the exporter branch and builds
# through the image instead.
#
# Prereqs: Docker, git, python3, unzip, curl.
set -euo pipefail

# --- the one build that matters for this release candidate -------------------
# Head of VETIVER-9.0.4-improvements. There is no published 9.0.4 yet — this e2e is part
# of the gate for it — so the artifact must come from this commit and nothing else. A
# same-coordinates jar built from any other commit is a false pass: every build of this
# line publishes under the identical version string.
RC_COMMIT="d4021fce26a6bcf7e90539f1c926e2cb9607be2b"
RC_STAMP="d4021fce2"                 # build-info.properties records an abbreviated hash
RSKJ_VERSION="9.0.4-VETIVER"
GRADLE_IMAGE="gradle:jdk17@sha256:cd50c1a698a2d3ef4a3c4bdd1d6076de4027a19cb8254cc2df2305c18b7776dd"

HERE="$(cd "$(dirname "$0")" && pwd)"
EXPORTER_DIR="$(cd "$HERE/.." && pwd)"
M2_DIR="${M2_DIR:-$HOME/.m2}"
ARTIFACT_DIR="$M2_DIR/repository/co/rsk/rskj-core/$RSKJ_VERSION"
ARTIFACT_JAR="$ARTIFACT_DIR/rskj-core-$RSKJ_VERSION.jar"
RSKJ_DIR="${RSKJ_DIR:-}"

command -v docker >/dev/null || { echo "FATAL: docker is required (step 3 builds in $GRADLE_IMAGE)"; exit 1; }

# --- 1) rskj-core -> mavenLocal ----------------------------------------------
if [ -n "$RSKJ_DIR" ]; then
  [ -d "$RSKJ_DIR" ] || { echo "FATAL: RSKJ_DIR not found: $RSKJ_DIR"; exit 1; }
  actual_commit="$(cd "$RSKJ_DIR" && git rev-parse HEAD)"
  if [ "$actual_commit" != "$RC_COMMIT" ]; then
    echo "FATAL: RSKJ_DIR is not at the release-candidate commit."
    echo "  expected: $RC_COMMIT"
    echo "  actual:   $actual_commit"
    exit 1
  fi
  dirty="$(cd "$RSKJ_DIR" && git status --porcelain)"
  if [ -n "$dirty" ]; then
    # build-info.properties stamps the COMMIT, not the tree: uncommitted edits would be
    # compiled in while the provenance check below still reads green.
    echo "FATAL: RSKJ_DIR has uncommitted changes; they would be built into the jar:"
    echo "$dirty"
    exit 1
  fi
  echo "== 1) publish rskj-core $RSKJ_VERSION -> mavenLocal (from $RC_STAMP) =="
  ( cd "$RSKJ_DIR" && ./gradlew :rskj-core:publishToMavenLocal -x test )
else
  echo "== 1) RSKJ_DIR unset — using the rskj-core already in $ARTIFACT_DIR =="
fi

[ -f "$ARTIFACT_JAR" ] || {
  echo "FATAL: $ARTIFACT_JAR not found."
  echo "Point RSKJ_DIR at an rskj checkout at $RC_COMMIT, or install that build into $M2_DIR."
  exit 1
}

# --- provenance gate ---------------------------------------------------------
# Two independent checks. The stamp says which commit claimed to build it; the class
# presence says which sources actually got compiled. Coordinates alone prove neither.
echo "== provenance of $ARTIFACT_JAR =="
stamp="$(unzip -p "$ARTIFACT_JAR" build-info.properties 2>/dev/null | tr -d ' \t' | sed -n 's/^build\.hash=//p')"
echo "   build.hash = ${stamp:-<absent>}"
case "$stamp" in
  "$RC_STAMP"*) ;;
  *) echo "FATAL: jar was not built from $RC_COMMIT (build.hash=${stamp:-<absent>})."
     echo "Rebuild it from that commit; a same-version jar from elsewhere is not the artifact under test."
     exit 1 ;;
esac
# NB: matched in-shell rather than via `| grep -q`. Under `set -o pipefail` grep -q exits
# on the first hit, unzip dies of SIGPIPE, and the pipeline reports failure on a jar that
# actually contains the class — a false red.
jar_listing="$(unzip -l "$ARTIFACT_JAR")"
if [[ "$jar_listing" == *"co/rsk/cli/tools/ValidateState.class"* ]]; then
  echo "   ValidateState present  (import-hardening sources compiled in)"
else
  echo "FATAL: ValidateState is absent from the jar — the stamp says $RC_STAMP but the"
  echo "compiled classes predate it. Rebuild rskj-core from $RC_COMMIT."
  exit 1
fi

# --- 2) rskj fat jar (import-verify node) ------------------------------------
if [ -n "$RSKJ_DIR" ]; then
  echo "== 2) build rskj-core fat jar (for the import-verify node) =="
  ( cd "$RSKJ_DIR" && ./gradlew :rskj-core:fatJar -x test )
  JAR="$(ls -t "$RSKJ_DIR"/rskj-core/build/libs/rskj-core-*-all.jar | head -1)"
  echo "   rskj fat jar: $JAR"
else
  echo "== 2) skipped (RSKJ_DIR unset) — supply the matching fat jar to verify-import.sh =="
fi

# --- 3) exporter dist, built by the production toolchain ---------------------
echo "== 3) build exporter dist in $GRADLE_IMAGE (mavenLocal mounted) =="
# -u gradle is required, not cosmetic: the image's default user is root, so mavenLocal()
# would look in /root/.m2, miss the artifact, and fall through to deps.rsklabs.io (403).
# The gradle user is uid 1000, so build outputs stay owned by the invoking user.
docker run --rm \
  -u gradle \
  -v "$EXPORTER_DIR/exporter":/home/gradle/project \
  -v "$M2_DIR":/home/gradle/.m2 \
  -w /home/gradle/project \
  "$GRADLE_IMAGE" \
  gradle --no-daemon clean installDist test
echo "   exporter launcher: $EXPORTER_DIR/exporter/build/install/exporter/bin/exporter"

echo
echo "OK. Next steps (see qa-e2e/README.md):"
echo "  1. record the source node's state root:  qa-e2e/get-stateroot.sh <rpc-url> <TO>"
echo "  2. stop the source node, then export:     SRC_DB=... TO=... qa-e2e/run-export.sh"
echo "  3. verify:  ZIP=... HEIGHT=<TO> EXPECT_STATEROOT=0x... qa-e2e/verify-import.sh"
