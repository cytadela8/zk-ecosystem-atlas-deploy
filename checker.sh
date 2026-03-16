#!/usr/bin/env bash
set -euo pipefail

readonly DEFAULT_L1_RPC_URL="http://127.0.0.1:8545"
readonly DEFAULT_TIMEOUT_SECS=180

usage() {
	cat <<'EOF'
Usage: ./checker.sh <ecosystem_dir> <chain_name> <l2_rpc_url> [timeout_secs]

Wait until the chain starts committing L1 batches.

Environment variables:
  L1_RPC_URL  Defaults to http://127.0.0.1:8545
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

extract_nested_value() {
	local file="$1"
	local section="$2"
	local key="$3"
	awk -v section="$section" -v key="$key" '
    $1 == section ":" { in_section=1; next }
    in_section && /^[^[:space:]]/ { in_section=0 }
    in_section && $1 == key ":" { print $2; exit }
  ' "$file"
}

extract_wallet_value() {
	local file="$1"
	local section="$2"
	local key="$3"
	awk -v section="$section" -v key="$key" '
    $1 == section ":" { in_section=1; next }
    in_section && /^[^[:space:]]/ { in_section=0 }
    in_section && $1 == key ":" { print $2; exit }
  ' "$file"
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
	usage
	exit 0
fi

if [[ $# -lt 3 || $# -gt 4 ]]; then
	usage >&2
	exit 1
fi

if ! command -v cast >/dev/null 2>&1; then
	echo "cast is required but was not found in PATH" >&2
	exit 1
fi

ecosystem_dir="$1"
chain_name="$2"
l2_rpc_url="$3"
timeout_secs="${4:-$DEFAULT_TIMEOUT_SECS}"
l1_rpc_url="${L1_RPC_URL:-$DEFAULT_L1_RPC_URL}"

chain_dir="$ecosystem_dir/chains/$chain_name"
contracts_file="$chain_dir/configs/contracts.yaml"
wallets_file="$chain_dir/configs/wallets.yaml"

if [[ ! -f "$contracts_file" || ! -f "$wallets_file" ]]; then
	echo "expected initialized chain config files under $chain_dir" >&2
	exit 1
fi

diamond_proxy="$(
	trim_quotes "$(extract_nested_value "$contracts_file" "l1" "diamond_proxy_addr")"
)"
deployer_address="$(
	trim_quotes "$(extract_wallet_value "$wallets_file" "deployer" "address")"
)"
deployer_private_key="$(
	trim_quotes "$(extract_wallet_value "$wallets_file" "deployer" "private_key")"
)"
fee_account_address="$(
	trim_quotes "$(extract_wallet_value "$wallets_file" "fee_account" "address")"
)"
fee_account_private_key="$(
	trim_quotes "$(extract_wallet_value "$wallets_file" "fee_account" "private_key")"
)"
operator_address="$(
	trim_quotes "$(extract_wallet_value "$wallets_file" "operator" "address")"
)"
operator_private_key="$(
	trim_quotes "$(extract_wallet_value "$wallets_file" "operator" "private_key")"
)"

if [[ -z "$diamond_proxy" || -z "$deployer_address" || -z "$deployer_private_key" ]]; then
	echo "failed to extract checker inputs from $chain_dir" >&2
	exit 1
fi

initial_batches="$(
	cast call "$diamond_proxy" 'getTotalBatchesCommitted()(uint256)' --rpc-url "$l1_rpc_url"
)"
initial_block="$(cast block-number --rpc-url "$l2_rpc_url")"

echo "Initial state for $chain_name"
echo "  L2 block number: $initial_block"
echo "  L1 committed batches: $initial_batches"

activity_sender_label=""
activity_sender_address=""
activity_sender_private_key=""

for candidate in \
	"deployer:$deployer_address:$deployer_private_key" \
	"fee_account:$fee_account_address:$fee_account_private_key" \
	"operator:$operator_address:$operator_private_key"; do
	IFS=":" read -r candidate_label candidate_address candidate_private_key <<<"$candidate"
	if [[ -z "$candidate_address" || -z "$candidate_private_key" ]]; then
		continue
	fi

	candidate_balance="$(
		cast balance "$candidate_address" --rpc-url "$l2_rpc_url" 2>/dev/null || echo 0
	)"
	if [[ "$candidate_balance" == "0" ]]; then
		continue
	fi

	activity_sender_label="$candidate_label"
	activity_sender_address="$candidate_address"
	activity_sender_private_key="$candidate_private_key"
	break
done

if [[ -n "$activity_sender_address" ]]; then
	echo "Sending a self-transfer from $activity_sender_label $activity_sender_address to force L2 activity"
	cast send "$activity_sender_address" \
		--rpc-url "$l2_rpc_url" \
		--private-key "$activity_sender_private_key" \
		--value 1 \
		>/dev/null || true
else
	echo "No funded local L2 wallet found; waiting for natural chain activity"
fi

deadline=$((SECONDS + timeout_secs))
latest_batches="$initial_batches"
latest_block="$initial_block"

while ((SECONDS < deadline)); do
	latest_batches="$(
		cast call "$diamond_proxy" 'getTotalBatchesCommitted()(uint256)' \
			--rpc-url "$l1_rpc_url" 2>/dev/null || echo "$latest_batches"
	)"
	latest_block="$(
		cast block-number --rpc-url "$l2_rpc_url" 2>/dev/null || echo "$latest_block"
	)"

	if ((latest_batches > initial_batches)); then
		echo "Validation succeeded for $chain_name"
		echo "  L2 block number: $initial_block -> $latest_block"
		echo "  L1 committed batches: $initial_batches -> $latest_batches"
		exit 0
	fi

	sleep 2
done

echo "Timed out waiting for committed batches on $chain_name" >&2
echo "  Last observed L2 block number: $latest_block" >&2
echo "  Last observed committed batches: $latest_batches" >&2
exit 1
