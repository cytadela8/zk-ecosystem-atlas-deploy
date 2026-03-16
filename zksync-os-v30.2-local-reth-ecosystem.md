# ZKsync OS v30.2 Local Reth Ecosystem

This runbook creates a fresh ZKsync OS `v30.2` ecosystem on top of a local
Dockerized `reth`, deploys two ZKsync OS chains into the same BridgeHub
ecosystem in validium mode, starts one Dockerized `zksync-os-server v0.15.1`
per chain, and verifies the initial L1 commit / prove / execute flow for both
chains.

This guide is Linux-only and was tested on an Ubuntu-style machine.

## Tested revisions

These are the exact revisions used for the end-to-end test behind this document.

| Component | Revision |
| --- | --- |
| Compatibility matrix | `v30.2` from `matter-labs.github.io/zksync-os-scripts/latest/protocol-compatibility.html` |
| `zksync-era` / `zkstack` | `383f48ddcd3ba6bf49666b3fefe78b7cde6f1b40` from branch `zkstack-for-zksync-os` |
| `era-contracts` | `9ddc915c85d1f44c79b5d55e160d384138ed5105` from branch `zksync-os-stable` |
| `zksync-os-server` | `v0.15.1` / `8dd37359018f5b75c3218a4679219075922a4d1d` |
| `foundry-zksync` | `nightly-ae913af65381734ad46c044a9495b67310bc77c4` |
| `anvil` in matrix | `1.5.1` |
| `reth` used by this guide | `ghcr.io/paradigmxyz/reth:v1.8.2` |

Notes:

- The official `v30.2` matrix points `zksync-os-server` to `main`. This runbook
  intentionally pins `v0.15.1` because that is the version you asked to use and
  the version that was verified end to end here.
- The matrix also pins `anvil 1.5.1`, but this runbook does not use Anvil. The
  L1 comes from Dockerized `reth`.
- `reth` is not part of the ZKsync OS compatibility table. `v1.8.2` is the
  exact version that was tested with this flow.

## What the helper scripts do

This directory contains four helper scripts used by the runbook:

- `seed_validium_chain_configs.sh`
  - Writes the minimal `general.yaml` and `secrets.yaml` files that
    `zkstack chain init --validium-type no-da` expects.
  - This is needed because the ZKsync OS `local-chains/v30.2` bundle does not
    ship those two files, but the pinned `zkstack` validium path still tries to
    read them.

- `render_server_configs.sh`
  - Reads each initialized chain's `contracts.yaml`, `wallets.yaml`,
    `ZkStack.yaml`, and `genesis.json`.
  - Writes a full `zksync-os-server` YAML config for that chain.
  - Derives `l1_sender.pubdata_mode` from
    `ZkStack.yaml:l1_batch_commit_data_generator_mode`.
  - Uses `blob_operator.private_key` as `l1_sender.operator_commit_sk` because
    that key is where `zkstack` stores the commit operator for these local
    chains, including validium chains.
- `funder.sh`
  - Sends ETH from the standard localhost rich account to every address found
    in `wallets.yaml` files under an ecosystem directory.
  - This is mostly a recovery tool because `zkstack ecosystem init` and
    `zkstack chain init` already do a `Distributing eth...` step on localhost.
- `checker.sh`
  - Reads the chain diamond proxy from `contracts.yaml`.
  - Polls `getTotalBatchesCommitted()` on L1 until it increases.
  - If the deployer wallet already has L2 funds, it also sends a self-transfer
    to force L2 activity before waiting for the next committed batch.

## 1. Install system dependencies

Run this once:

```bash
sudo apt-get update
sudo apt-get install -y \
  apt-transport-https \
  build-essential \
  ca-certificates \
  clang \
  cmake \
  curl \
  docker-compose-plugin \
  docker.io \
  git \
  jq \
  libpq-dev \
  libssl-dev \
  lld \
  lldb \
  pkg-config \
  protobuf-compiler \
  software-properties-common \
  unzip

sudo usermod -aG docker "$USER"
newgrp docker
```

Install Rust:

```bash
curl https://sh.rustup.rs -sSf | sh -s -- -y
source "$HOME/.cargo/env"
rustup default stable
```

Install Node.js 22 and Yarn 1.22.19:

```bash
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt-get install -y nodejs

corepack enable
corepack prepare yarn@1.22.19 --activate
```

Prepare a user-local bin directory:

```bash
mkdir -p "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
```

## 2. Install `foundry-zksync` and `anvil`

Install the exact `foundry-zksync` nightly from the compatibility matrix:

```bash
tmp_dir="$(mktemp -d)"

curl -L \
  https://github.com/matter-labs/foundry-zksync/releases/download/nightly-ae913af65381734ad46c044a9495b67310bc77c4/foundry_nightly_linux_amd64.tar.gz \
  -o "$tmp_dir/foundry-zksync.tar.gz"

tar -xzf "$tmp_dir/foundry-zksync.tar.gz" -C "$tmp_dir"
install -m 0755 "$tmp_dir/forge" "$HOME/.local/bin/forge"
install -m 0755 "$tmp_dir/cast" "$HOME/.local/bin/cast"

forge --version
cast --version
```

Install `anvil 1.5.1` into the same local bin directory. It is not used by this
runbook, but this keeps the machine aligned with the published matrix:

```bash
anvil_dir="$(mktemp -d)"

curl -L \
  https://github.com/foundry-rs/foundry/releases/download/v1.5.1/foundry_v1.5.1_linux_amd64.tar.gz \
  -o "$anvil_dir/foundry.tar.gz"

tar -xzf "$anvil_dir/foundry.tar.gz" -C "$anvil_dir"
install -m 0755 "$anvil_dir/anvil" "$HOME/.local/bin/anvil"

anvil --version
```

## 3. Clone the compatible repos

This guide assumes you are already inside a clone of `zk-tools`. The helper
scripts below are referenced relative to this repository root:

```bash
export REPO_ROOT="$(pwd)"
export WORKDIR="$HOME/zkos-v30.2-local"
export ECOSYSTEMS_DIR="$WORKDIR/ecosystems"
export ECOSYSTEM_NAME="zkos_v30_2_local"

mkdir -p "$WORKDIR" "$ECOSYSTEMS_DIR"
cd "$WORKDIR"
```

Clone the repos and check out the tested revisions:

```bash
git clone https://github.com/matter-labs/zksync-era.git
git clone https://github.com/matter-labs/era-contracts.git
git clone https://github.com/matter-labs/zksync-os-server.git

git -C zksync-era checkout 383f48ddcd3ba6bf49666b3fefe78b7cde6f1b40
git -C era-contracts checkout 9ddc915c85d1f44c79b5d55e160d384138ed5105
git -C zksync-os-server checkout v0.15.1

git -C zksync-era submodule update --init --recursive
git -C era-contracts submodule update --init --recursive
```

Build and install `zkstack` from the pinned `zksync-era` checkout:

```bash
cargo install \
  --path "$WORKDIR/zksync-era/zkstack_cli/crates/zkstack" \
  --locked \
  --force

zkstack --version
```

## 4. Prepare Docker Compose inputs

The helper scripts and Compose file live in this repository. Create a generated
config directory and the Compose env file:

```bash
mkdir -p "$REPO_ROOT/local-reth-ecosystem/generated"

cat > "$REPO_ROOT/local-reth-ecosystem/docker-compose.env" <<EOF
ZKSYNC_ERA_DIR=$WORKDIR/zksync-era
ECOSYSTEM_DIR=$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME
SERVER_CONFIG_DIR=$REPO_ROOT/local-reth-ecosystem/generated
EOF
```

## 5. Start Dockerized `reth`

Bring up only the `reth` service first:

```bash
docker compose \
  --env-file "$REPO_ROOT/local-reth-ecosystem/docker-compose.env" \
  -f "$REPO_ROOT/local-reth-ecosystem/docker-compose.yml" \
  up -d reth
```

Verify the L1 RPC:

```bash
cast chain-id --rpc-url http://127.0.0.1:8545
```

Expected output:

```text
9
```

## 6. Create the ecosystem and both chains

Move into the workspace for ecosystem creation:

```bash
cd "$ECOSYSTEMS_DIR"
```

Create the ecosystem with a temporary bootstrap chain:

```bash
zkstack ecosystem create \
  --ecosystem-name "$ECOSYSTEM_NAME" \
  --l1-network localhost \
  --link-to-code "$WORKDIR/zksync-era" \
  --chain-name bootstrap \
  --chain-id 271 \
  --prover-mode no-proofs \
  --wallet-creation localhost \
  --l1-batch-commit-data-generator-mode validium \
  --base-token-address 0x0000000000000000000000000000000000000001 \
  --base-token-price-nominator 1 \
  --base-token-price-denominator 1 \
  --set-as-default false \
  --evm-emulator false \
  --start-containers false
```

Why the bootstrap chain exists:

- `zkstack ecosystem create --zksync-os` currently fails before
  `zksync_os_source_files` are populated in `ZkStack.yaml`.
- The tested workaround is:
  1. create the ecosystem with a placeholder non-OS chain,
  2. point the ecosystem at the OS contracts and OS default configs,
  3. create the real ZKsync OS chains afterwards.

Configure the ecosystem to use the ZKsync OS contracts and default configs:

```bash
cd "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME"

zkstack ctm set-ctm-contracts \
  --contracts-src-path "$WORKDIR/era-contracts" \
  --default-configs-src-path "$WORKDIR/zksync-os-server/local-chains/v30.2" \
  --zksync-os
```

Create the first ZKsync OS chain:

```bash
zkstack chain create \
  --chain-name chain_a \
  --chain-id 6565 \
  --prover-mode no-proofs \
  --wallet-creation localhost \
  --l1-batch-commit-data-generator-mode validium \
  --base-token-address 0x0000000000000000000000000000000000000001 \
  --base-token-price-nominator 1 \
  --base-token-price-denominator 1 \
  --set-as-default true \
  --evm-emulator false \
  --zksync-os
```

Create the second ZKsync OS chain in the same ecosystem:

```bash
zkstack chain create \
  --chain-name chain_b \
  --chain-id 6566 \
  --prover-mode no-proofs \
  --wallet-creation localhost \
  --l1-batch-commit-data-generator-mode validium \
  --base-token-address 0x0000000000000000000000000000000000000001 \
  --base-token-price-nominator 1 \
  --base-token-price-denominator 1 \
  --set-as-default false \
  --evm-emulator false \
  --zksync-os
```

## 7. Deploy the ecosystem and initialize both chains

Initialize the ecosystem contracts only:

```bash
zkstack --chain chain_a ecosystem init \
  --deploy-ecosystem true \
  --deploy-paymaster false \
  --deploy-erc20 false \
  --observability false \
  --l1-rpc-url http://127.0.0.1:8545 \
  --validium-type no-da \
  --no-port-reallocation \
  --ecosystem-only \
  --zksync-os
```

Seed the minimal validium config files that `chain init` expects:

```bash
"$REPO_ROOT/local-reth-ecosystem/seed_validium_chain_configs.sh" \
  "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME" \
  chain_a \
  http://127.0.0.1:8545 \
  http://127.0.0.1:3050 \
  ws://127.0.0.1:3050

"$REPO_ROOT/local-reth-ecosystem/seed_validium_chain_configs.sh" \
  "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME" \
  chain_b \
  http://127.0.0.1:8545 \
  http://127.0.0.1:3051 \
  ws://127.0.0.1:3051
```

Initialize `chain_a`:

```bash
zkstack --chain chain_a chain init \
  --deploy-paymaster false \
  --l1-rpc-url http://127.0.0.1:8545 \
  --validium-type no-da \
  --no-port-reallocation
```

Initialize `chain_b`:

```bash
zkstack --chain chain_b chain init \
  --deploy-paymaster false \
  --l1-rpc-url http://127.0.0.1:8545 \
  --validium-type no-da \
  --no-port-reallocation
```

Important detail:

- `zkstack chain init` on this pinned revision does **not** accept `--zksync-os`.
- The OS-specific flag is required on `ctm set-ctm-contracts`,
  `ecosystem init`, and `chain create`, but not on `chain init`.
- In validium mode, `ecosystem init` and `chain init` must also receive
  `--validium-type no-da` for non-interactive local setup.
- `zkstack ecosystem init` must run with `--ecosystem-only` here. On the pinned
  revisions, letting it immediately initialize `chain_a` fails because the
  validium path expects `general.yaml` and `secrets.yaml` to exist first.
- The seeded `general.yaml` / `secrets.yaml` files are a tested workaround for
  the mismatch between `zkstack` validium initialization and the ZKsync OS
  `local-chains/v30.2` config bundle.

## 8. Fund the generated wallets

`zkstack ecosystem init` and `zkstack chain init` already run a localhost
funding step internally. The helper below is still useful as an explicit top-up
or recovery step, and it was tested against this flow:

```bash
"$REPO_ROOT/local-reth-ecosystem/funder.sh" \
  "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME"
```

## 9. Render the two server configs

Generate one explicit `zksync-os-server` config file per initialized chain:

```bash
"$REPO_ROOT/local-reth-ecosystem/render_server_configs.sh" \
  "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME" \
  "$REPO_ROOT/local-reth-ecosystem/generated" \
  chain_a \
  chain_b
```

You should now have:

```text
local-reth-ecosystem/generated/chain_a.yaml
local-reth-ecosystem/generated/chain_b.yaml
```

Each file contains:

- `genesis.bridgehub_address`
- `genesis.bytecode_supplier_address`
- `genesis.chain_id`
- `l1_sender.pubdata_mode` derived from `ZkStack.yaml`
- `l1_sender.operator_commit_sk` from `blob_operator.private_key`
- `l1_sender.operator_prove_sk`
- `l1_sender.operator_execute_sk`
- `sequencer.fee_collector_address`
- file-backed storage under `/data`

## 10. Start both Dockerized `zksync-os-server` instances

Bring up `chain_a` and `chain_b`:

```bash
docker compose \
  --env-file "$REPO_ROOT/local-reth-ecosystem/docker-compose.env" \
  -f "$REPO_ROOT/local-reth-ecosystem/docker-compose.yml" \
  up -d zkos-chain-a zkos-chain-b
```

Check that all three services are up:

```bash
docker compose \
  --env-file "$REPO_ROOT/local-reth-ecosystem/docker-compose.env" \
  -f "$REPO_ROOT/local-reth-ecosystem/docker-compose.yml" \
  ps
```

Tail the logs while the servers start:

```bash
docker compose \
  --env-file "$REPO_ROOT/local-reth-ecosystem/docker-compose.env" \
  -f "$REPO_ROOT/local-reth-ecosystem/docker-compose.yml" \
  logs -f --tail=100 zkos-chain-a zkos-chain-b
```

Why the Compose file runs the OS containers as `root`:

- The `ghcr.io/matter-labs/zksync-os-server:v0.15.1` image defaults to user
  `app` (`uid=10001`).
- On mounted Docker volumes, `v0.15.1` failed with
  `Failed to create directories for internal config file: Permission denied`.
- Running the containers as `root` is the simplest tested fix for this local
  development flow.

## 11. Validate the chain RPCs

Confirm both L2 RPC endpoints are alive:

```bash
cast chain-id --rpc-url http://127.0.0.1:3050
cast chain-id --rpc-url http://127.0.0.1:3051
```

Confirm the servers can answer a simple block query:

```bash
cast block-number --rpc-url http://127.0.0.1:3050
cast block-number --rpc-url http://127.0.0.1:3051
```

## 12. Validate that both chains commit L1 batches

Run the helper checker for `chain_a`:

```bash
"$REPO_ROOT/local-reth-ecosystem/checker.sh" \
  "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME" \
  chain_a \
  http://127.0.0.1:3050
```

Run the helper checker for `chain_b`:

```bash
"$REPO_ROOT/local-reth-ecosystem/checker.sh" \
  "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME" \
  chain_b \
  http://127.0.0.1:3051
```

Notes:

- `checker.sh` waits for the committed batch counter to increase from its
  initial value.
- It is most useful immediately after server startup, before the first batches
  have already committed.

If you want to inspect the L1 batch counters directly, the diamond proxies are
stored in `chains/<chain_name>/configs/contracts.yaml`. For example:

```bash
cast call \
  "$(awk '/diamond_proxy_addr:/{print $2; exit}' \
    "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME/chains/chain_a/configs/contracts.yaml")" \
  'getTotalBatchesCommitted()(uint256)' \
  --rpc-url http://127.0.0.1:8545

cast call \
  "$(awk '/diamond_proxy_addr:/{print $2; exit}' \
    "$ECOSYSTEMS_DIR/$ECOSYSTEM_NAME/chains/chain_b/configs/contracts.yaml")" \
  'getTotalBatchesCommitted()(uint256)' \
  --rpc-url http://127.0.0.1:8545
```

## 13. Common failure modes

### `ecosystem create --zksync-os` fails before the ecosystem exists

Use the bootstrap-chain workaround from this runbook. The tested flow is:

1. `ecosystem create` without `--zksync-os`
2. `zkstack ctm set-ctm-contracts --zksync-os`
3. `zkstack chain create --zksync-os` for the real chains

### `zkstack chain init --zksync-os` fails with `unexpected argument`

Do not pass `--zksync-os` to `zkstack chain init` on this pinned revision.

### `zkstack ecosystem init` or `zkstack chain init` fails in validium mode with
missing `general.yaml`, `secrets.yaml`, or `api.web3_json_rpc.http_url`

Use the tested validium flow from this runbook:

1. `zkstack --chain chain_a ecosystem init ... --ecosystem-only --validium-type no-da --zksync-os`
2. `seed_validium_chain_configs.sh` for every real chain
3. `zkstack --chain <name> chain init ... --validium-type no-da`

### `zksync-os-server` fails with missing `operator_*` keys

Do not rely on `general.zkstack_cli_config_dir` alone in `v0.15.1`.
`l1_sender.operator_commit_sk`, `operator_prove_sk`, and
`operator_execute_sk` must be present directly in the rendered config.

### `zksync-os-server` panics with `Pubdata mode doesn't correspond to pricing mode from the l1`

Use the current `render_server_configs.sh`. The rendered config must set
`l1_sender.pubdata_mode: Validium` for validium chains.

### `zksync-os-server` fails with `Permission denied` under `/data`

Use the provided Compose file. It runs the OS containers as `root`, which is
the tested fix for local volume permissions with `v0.15.1`.

## 14. Cleanup

Stop everything and remove the Docker volumes:

```bash
docker compose \
  --env-file "$REPO_ROOT/local-reth-ecosystem/docker-compose.env" \
  -f "$REPO_ROOT/local-reth-ecosystem/docker-compose.yml" \
  down -v
```
