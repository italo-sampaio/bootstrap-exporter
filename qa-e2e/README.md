# QA end-to-end test — bootstrap-data v2 format

This branch (`qa/bootstrap-v2-e2e-9.0.4-rc`) lets QA **pilot the full bootstrap-data v2 export → import test**
from an already-synced **testnet** node, before the real exporter PR can be opened.

> **Supersedes `qa/bootstrap-v2-e2e`.** That branch (`4d40c5f`, 2026-07-01) drifted behind the exporter
> sources it was meant to exercise: it wrote the v2 sections in an order the importer rejects, and it
> referenced a field that is no longer visible. It is kept unchanged because RSKCORE-5744 and RSKCORE-5745
> cite it. Use this branch instead; nothing needs resetting, it is a separate branch.

> **Why this is a branch, not a PR.** The exporter pins `co.rsk:rskj-core:9.0.4-VETIVER`, which is not
> published yet — this e2e is part of the gate for that release — so the PR's CI could not resolve it.
> This branch therefore adds `mavenLocal()` to the exporter's repositories so the dependency resolves from
> a locally-published build. That single added line is the **only** difference from the exporter branch
> that ships: `exporter/src` is verbatim, and the version pin itself is unchanged. Do not merge this branch.

## What the test proves

Exporting a synced testnet node's state in the v2 format completes in **bounded memory** with **no 2 GiB
ceiling**, and re-importing the produced snapshot into a fresh node reconstructs the **identical state
root**. That state-root match — against the source node's own root at the exported height — is the pass
condition (this is a consensus-critical path).

## Prerequisites

- **JDK 17**, **Docker**, `git`, `python3`, `unzip`, `curl`.
  Docker is what builds the exporter — see "A note on the Gradle wrapper" below.
- A local **rskj** checkout at **`d4021fce26a6bcf7e90539f1c926e2cb9607be2b`**, the head of
  `VETIVER-9.0.4-improvements` on the private `rootstock/rskj-private-security-fixes` repo. That is the
  9.0.4 release candidate and the only build this test is about. Point `RSKJ_DIR` at it.
- An **already-synced testnet node** whose DB you can read. You need:
  - its **DB directory** (default `$HOME/.rsk/testnet/database`), and
  - the ability to **stop** it (the exporter opens RocksDB directly and needs the lock free).
- Disk: room for the produced zip (~1.7 GB) plus a throwaway import DB (~3 GB). Heap: ~6 GB for export.

## Steps

All commands are run from the repo root.

### 1. Build (local, no published release needed)

```bash
RSKJ_DIR=/path/to/rskj  qa-e2e/build.sh
```

Publishes `rskj-core` to mavenLocal as `9.0.4-VETIVER`, builds the rskj fat jar (used by the verify step),
and builds the exporter distribution against it.

`build.sh` refuses to continue unless the artifact genuinely came from the release-candidate commit: it
checks the jar's `build.hash`, checks that `ValidateState` is compiled into it, and refuses to publish from
a checkout with uncommitted changes. This matters because **every build of this line publishes under the
same `9.0.4-VETIVER` coordinates** — the version string alone cannot tell the release candidate apart from
any other build, so a stale jar in `~/.m2` would otherwise be picked up silently.

#### A note on the Gradle wrapper

`build.sh` builds the exporter inside `gradle:jdk17` — the same image the production `Dockerfile` uses —
with `~/.m2` mounted, rather than through the checked-in `./gradlew`. The wrapper is pinned to Gradle 6.5,
which predates JDK 17 support. That is not a defect: production builds via `docker build` and runs the
*image's* Gradle, so the wrapper is never consulted there either. Keeping it byte-identical to the exporter
branch is deliberate — this branch changes exactly one line of build configuration and nothing else.

If you build the container by hand, pass `-u gradle`. The image's default user is root, and `mavenLocal()`
would then resolve to `/root/.m2` and miss the artifact you just published.

### 2. Record the ground-truth state root (source node still running)

Pick a target height `TO` a few hundred blocks **behind the tip** (well past any reorg). Then, while the
source node is still up, read its state root at that height:

```bash
qa-e2e/get-stateroot.sh http://<source-node-rpc>:4444 <TO>
# -> 0x....   copy this; it is EXPECT_STATEROOT below
```

### 3. Stop the source node, then export

Stop the node (however it runs — systemd/docker/manual), then:

```bash
SRC_DB=$HOME/.rsk/testnet/database  TO=<TO>  qa-e2e/run-export.sh
# -> ./qa-export-out/bootstrap-data.zip
```

Watch memory during the run: RSS stays bounded (well under the heap) and there is **no** "2 GiB length
ceiling" error. You may restart the source node once export finishes.

### 4. Verify the round-trip

```bash
ZIP=./qa-export-out/bootstrap-data.zip  HEIGHT=<TO>  EXPECT_STATEROOT=0x<from step 2> \
  qa-e2e/verify-import.sh
```

This builds a signed index, serves the zip, imports it into a fresh throwaway node, and prints:

```
RESULT: PASS  (height + state root reconstructed identically from the exported snapshot)
```

`PASS` means the exported v2 snapshot re-imports to the exact state root the source node had at `TO`.

## Scripts

| Script | Purpose |
| --- | --- |
| `build.sh` | Publish rskj-core to mavenLocal + build the rskj fat jar + build the exporter dist. |
| `get-stateroot.sh` | Read the state root at a height from a running node's RPC (the ground truth). |
| `run-export.sh` | Export a **stopped** synced DB in the v2 format → `bootstrap-data.zip`. |
| `verify-import.sh` | Import the produced zip into a fresh node; assert height + state root == source. |
| `BootstrapIndexSigner.java` | Builds the 2-key signed index the node import flow requires. |

## Notes / troubleshooting

- **Node won't export ("lock" / "in use"):** the source node is still running — stop it first.
- **`rskj-core:9.0.4-VETIVER` not found:** run `qa-e2e/build.sh` (step 1); it publishes it to mavenLocal. If it *is* in `~/.m2` but the build still cannot see it, you are building as root in the container — pass `-u gradle`.
- **Port clashes:** override `HTTP_PORT` / `RPC_PORT` for `verify-import.sh`.
- **Throwaway everything:** `verify-import.sh` imports into a `mktemp` dir and cleans up on exit; it never
  touches your source node's DB. `run-export.sh` only reads `SRC_DB`.
- The exporter serializes blocks `[TO-3999 .. TO]` plus the full state trie at `TO`.
