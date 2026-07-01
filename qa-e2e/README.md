# QA end-to-end test — bootstrap-data v2 format

This branch (`qa/bootstrap-v2-e2e`) lets QA **pilot the full bootstrap-data v2 export → import test**
from an already-synced **testnet** node, before the real exporter PR can be opened.

> **Why this is a branch, not a PR.** The exporter PR pins `co.rsk:rskj-core:9.0.4-VETIVER`, which is not
> published yet, so its CI would fail. This branch instead resolves `rskj-core` from **mavenLocal**
> (`9.1.0-SNAPSHOT`), so you build everything locally and nothing depends on the unreleased artifact.
> `exporter/build.gradle` is intentionally different here from the PR branch — do not merge this branch.

## What the test proves

Exporting a synced testnet node's state in the v2 format completes in **bounded memory** with **no 2 GiB
ceiling**, and re-importing the produced snapshot into a fresh node reconstructs the **identical state
root**. That state-root match — against the source node's own root at the exported height — is the pass
condition (this is a consensus-critical path).

## Prerequisites

- **JDK 17**, `git`, `python3`, `unzip`, `curl`.
- A local **rskj** checkout on the **v2 import branch** (PR [rsksmart/rskj#3589](https://github.com/rsksmart/rskj/pull/3589), targeting `VETIVER-9.0.4-rc`). Point `RSKJ_DIR` at it (default `$HOME/workspace/rskj`).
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

Publishes `rskj-core` to mavenLocal (`9.1.0-SNAPSHOT`), builds the rskj fat jar (used by the verify step),
and builds the exporter distribution against mavenLocal.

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
- **`rskj-core:9.1.0-SNAPSHOT` not found:** run `qa-e2e/build.sh` (step 1); it publishes it to mavenLocal.
- **Port clashes:** override `HTTP_PORT` / `RPC_PORT` for `verify-import.sh`.
- **Throwaway everything:** `verify-import.sh` imports into a `mktemp` dir and cleans up on exit; it never
  touches your source node's DB. `run-export.sh` only reads `SRC_DB`.
- The exporter serializes blocks `[TO-3999 .. TO]` plus the full state trie at `TO`.
