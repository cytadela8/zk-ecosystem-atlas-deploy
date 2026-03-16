# Local Reth Ecosystem Helpers

These helpers support the tested `v30.2` local reth workflow documented in
`zksync-os-v30.2-local-reth-ecosystem.md`.

## Files

- `render_server_configs.sh`
  - Reads `contracts.yaml`, `wallets.yaml`, `ZkStack.yaml`, and `genesis.json`
    from initialized chains.
  - Writes explicit `zksync-os-server v0.15.1` YAML config files.
  - Uses `blob_operator` as the commit signer because the local chain runs in
    blob pubdata mode.
- `funder.sh`
  - Sends ETH from the standard localhost rich account to every address found in
    `wallets.yaml` files under an ecosystem directory.
  - Use this as a recovery step if you regenerate wallets or drain the L1
    operator accounts.
- `checker.sh`
  - Waits for `getTotalBatchesCommitted()` to increase for a given chain.
  - Optionally sends a self-transfer on L2 first if the deployer wallet already
    has L2 funds.
- `docker-compose.yml`
  - Starts Dockerized `reth`, `zkos-chain-a`, and `zkos-chain-b`.
  - The ZKsync OS containers run as `root` because `v0.15.1` cannot create its
    state directories on mounted volumes as the default `app` user.

## Quick Start

```bash
cp local-reth-ecosystem/docker-compose.env.example \
  local-reth-ecosystem/docker-compose.env

mkdir -p local-reth-ecosystem/generated

./local-reth-ecosystem/render_server_configs.sh \
  "$ECOSYSTEM_DIR" \
  ./local-reth-ecosystem/generated \
  chain_a \
  chain_b

docker compose \
  --env-file local-reth-ecosystem/docker-compose.env \
  -f local-reth-ecosystem/docker-compose.yml \
  up -d reth zkos-chain-a zkos-chain-b
```
