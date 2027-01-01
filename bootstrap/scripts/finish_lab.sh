#!/usr/bin/env bash
set -euo pipefail

if [[ -f "${HOME}/.myidp.env" ]]; then
  # shellcheck disable=SC1091
  source "${HOME}/.myidp.env"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOOTSTRAP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${BOOTSTRAP_DIR}"

REGION="${AWS_REGION:-eu-north-1}"
PROFILE="${AWS_PROFILE:-myidp}"

echo "==> Checking for resources Terraform does not manage..."
if command -v kubectl >/dev/null 2>&1; then
  kubectl get pvc -A || true
  kubectl get svc -A | grep LoadBalancer || true
fi

echo "==> Destroying myidp-dev cluster (keeping foundation stack)..."
terraform -chdir=cluster workspace select dev
terraform -chdir=cluster destroy -var-file=dev.tfvars

echo "==> Checking for myidp-prod cluster..."
if aws eks list-clusters --region "${REGION}" --profile "${PROFILE}" --query 'clusters' --output text | tr '\t' '\n' | grep -qx 'myidp-prod'; then
  echo "==> Found myidp-prod cluster. Destroying (keeping foundation stack)..."
  terraform -chdir=cluster workspace select prod
  terraform -chdir=cluster destroy -var-file=prod.tfvars
else
  echo "==> myidp-prod cluster not found; skipping."
fi

echo "==> Confirming no leftover billable resources in ${REGION}..."
aws eks list-clusters --region "${REGION}" --profile "${PROFILE}" --query clusters
aws ec2 describe-instances --region "${REGION}" --profile "${PROFILE}" --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId'
aws ec2 describe-volumes --region "${REGION}" --profile "${PROFILE}" --query 'Volumes[].VolumeId'
aws ec2 describe-addresses --region "${REGION}" --profile "${PROFILE}" --query 'Addresses[].PublicIp'
aws elbv2 describe-load-balancers --region "${REGION}" --profile "${PROFILE}" --query 'LoadBalancers[].LoadBalancerName'
aws elb describe-load-balancers --region "${REGION}" --profile "${PROFILE}" --query 'LoadBalancerDescriptions[].LoadBalancerName'
aws rds describe-db-instances --region "${REGION}" --profile "${PROFILE}" --query 'DBInstances[].DBInstanceIdentifier'

echo "Done. Confirm all seven checks above returned []."
