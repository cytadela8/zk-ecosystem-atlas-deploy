#!/usr/bin/env bash
set -euo pipefail

readonly DEFAULT_L1_RPC_URL="http://127.0.0.1:8545"
readonly DEFAULT_FUNDING_AMOUNT="10ether"
readonly DEFAULT_FUNDING_KEY="0x7726827caac94a7f9e1b160f7ea819f172f7b6f9d2a97f99""\
2c38edeab82d4110"

usage() {
	cat <<'EOF'
Usage: ./funder.sh <ecosystem_dir> [amount]

Send ETH from the default localhost rich account to every address found in
wallets.yaml files under the ecosystem directory.

Environment variables:
  L1_RPC_URL           Defaults to http://127.0.0.1:8545
  FUNDING_PRIVATE_KEY  Defaults to the standard localhost rich account key
EOF
}

trim_quotes() {
	local value="$1"
	value="${value%\'}"
	value="${value#\'}"
	value="${value%\"}"
	value="${value#\"}"
	printf '%s' "$value"
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
	usage
	exit 0
fi

if [[ $# -lt 1 || $# -gt 2 ]]; then
	usage >&2
	exit 1
fi

if ! command -v cast >/dev/null 2>&1; then
	echo "cast is required but was not found in PATH" >&2
	exit 1
fi

ecosystem_dir="$1"
funding_amount="${2:-$DEFAULT_FUNDING_AMOUNT}"
l1_rpc_url="${L1_RPC_URL:-$DEFAULT_L1_RPC_URL}"
funding_private_key="${FUNDING_PRIVATE_KEY:-$DEFAULT_FUNDING_KEY}"

if [[ ! -d "$ecosystem_dir" ]]; then
	echo "ecosystem directory does not exist: $ecosystem_dir" >&2
	exit 1
fi

declare -A seen_addresses=()

while IFS= read -r wallet_file; do
	while IFS= read -r raw_address; do
		address="$(trim_quotes "$raw_address")"
		if [[ ! "$address" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
			continue
		fi
		seen_addresses["${address,,}"]="$address"
	done < <(awk '/^[[:space:]]*address:/{print $2}' "$wallet_file")
done < <(find "$ecosystem_dir" -type f -name 'wallets.yaml' | sort)

if [[ ${#seen_addresses[@]} -eq 0 ]]; then
	echo "no addresses found under $ecosystem_dir" >&2
	exit 1
fi

for key in "${!seen_addresses[@]}"; do
	address="${seen_addresses[$key]}"
	echo "Funding $address with $funding_amount"
	cast send "$address" \
		--rpc-url "$l1_rpc_url" \
		--value "$funding_amount" \
		--gas-price 1gwei \
		--private-key "$funding_private_key" \
		>/dev/null
done

echo "Funded ${#seen_addresses[@]} addresses from wallets.yaml files"
