#!/usr/bin/env bash
set -euo pipefail

usage() {
	cat <<'EOF'
Usage: ./seed_validium_chain_configs.sh <ecosystem_dir> <chain_name> <l1_rpc_url> <l2_http_url> [l2_ws_url]

Create the minimal general.yaml and secrets.yaml files needed for
`zkstack chain init --validium-type no-da` against ZKsync OS local-chain configs.

This helper is intended to run after:
  1. `zkstack ecosystem init --ecosystem-only --validium-type no-da --zksync-os`
  2. before the first `zkstack --chain <name> chain init ...`
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
	usage
	exit 0
fi

if [[ $# -lt 4 || $# -gt 5 ]]; then
	usage >&2
	exit 1
fi

ecosystem_dir="$1"
chain_name="$2"
l1_rpc_url="$3"
l2_http_url="$4"
l2_ws_url="${5:-${l2_http_url/http:\/\//ws:\/\/}}"

chain_dir="$ecosystem_dir/chains/$chain_name"
config_dir="$chain_dir/configs"
general_file="$config_dir/general.yaml"
secrets_file="$config_dir/secrets.yaml"

if [[ ! -d "$config_dir" ]]; then
	echo "expected chain config directory to exist: $config_dir" >&2
	exit 1
fi

for file in "$general_file" "$secrets_file"; do
	if [[ -e "$file" ]]; then
		echo "refusing to overwrite existing file: $file" >&2
		exit 1
	fi
done

cat >"$general_file" <<EOF
api:
  web3_json_rpc:
    http_url: $l2_http_url
    ws_url: $l2_ws_url
EOF

cat >"$secrets_file" <<EOF
l1:
  l1_rpc_url: $l1_rpc_url
EOF

echo "Wrote $general_file"
echo "Wrote $secrets_file"
