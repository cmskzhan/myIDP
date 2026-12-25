#!/usr/bin/env bash
# Limits the public cluster API to your current IP address.
#
#   update-my-ip.sh           Write cluster/my-ip.auto.tfvars only.
#   update-my-ip.sh --apply   Also update the running cluster.
#
# Use CLUSTER_ENV=prod to target myidp-prod (defaults to dev / myidp-dev).
# Use --apply when your IP changes while the cluster is running. Terraform cannot
# do it alone: it must reach the cluster to read ArgoCD, and the old IP blocks it.
#
# Optional: MY_CIDRS="1.2.3.4/32,5.6.7.8/32" skips detection, for example when a
# VPN sends traffic through several addresses.
set -euo pipefail

profile="${AWS_PROFILE_NAME:-myidp}"
region="${AWS_REGION_NAME:-eu-north-1}"
cluster_env="${CLUSTER_ENV:-dev}"
cluster="${CLUSTER_NAME:-myidp-${cluster_env}}"
cluster_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../cluster" && pwd)"

die() { echo "Error: $*" >&2; exit 1; }

apply=false
case "${1:-}" in
  "") ;;
  --apply) apply=true ;;
  *) die "unknown option '$1' (use --apply or nothing)" ;;
esac

cidrs="${MY_CIDRS:-}"
if [[ -z "$cidrs" ]]; then
  ip="$(curl -4 -fsS --max-time 10 https://checkip.amazonaws.com)" || die "could not detect the public IP"
  cidrs="${ip}/32"
fi

octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
IFS=',' read -ra list <<<"$cidrs"
for c in "${list[@]}"; do
  [[ "$c" =~ ^${octet}(\.${octet}){3}/([89]|[12][0-9]|3[0-2])$ ]] || die "invalid or too broad CIDR: '$c'"
done

hcl="$(printf '"%s", ' "${list[@]}")"
cat >"$cluster_dir/my-ip.auto.tfvars" <<EOF
# Written by scripts/update-my-ip.sh. Do not edit.
api_allowed_cidrs = [${hcl%, }]
EOF
echo "Wrote $cluster_dir/my-ip.auto.tfvars: $cidrs"

$apply || exit 0

# Check the account before changing anything.
tfvars_file="$cluster_dir/${cluster_env}.tfvars"
[[ -f "$tfvars_file" ]] || tfvars_file="$cluster_dir/terraform.tfvars"
expected="$(sed -nE 's/^[[:space:]]*aws_account_id[[:space:]]*=[[:space:]]*"([0-9]{12})".*/\1/p' \
  "$tfvars_file" 2>/dev/null || true)"
[[ -n "$expected" ]] || die "aws_account_id not found in $tfvars_file"
actual="$(aws sts get-caller-identity --profile "$profile" --query Account --output text)"
[[ "$actual" == "$expected" ]] || die "profile '$profile' is not for the account in terraform.tfvars"

eks() { aws eks "$@" --profile "$profile" --region "$region" --output text; }

sorted() { tr ',\t ' '\n\n\n' | sed '/^$/d' | sort -u; }
current="$(eks describe-cluster --name "$cluster" --query 'cluster.resourcesVpcConfig.publicAccessCidrs')"
if [[ "$(sorted <<<"$current")" == "$(sorted <<<"$cidrs")" ]]; then
  echo "Cluster '$cluster' already allows this address."
  exit 0
fi

update_id="$(eks update-cluster-config --name "$cluster" \
  --resources-vpc-config "publicAccessCidrs=$cidrs" --query 'update.id')"
echo "Updating cluster '$cluster'. This usually takes a few minutes."

for _ in $(seq 60); do
  status="$(eks describe-update --name "$cluster" --update-id "$update_id" --query 'update.status')"
  case "$status" in
    Successful) echo "Done."; exit 0 ;;
    Failed | Cancelled) die "cluster update $status (update ID $update_id)" ;;
  esac
  sleep "${POLL_SECONDS:-15}"
done
die "timed out waiting for update $update_id"
