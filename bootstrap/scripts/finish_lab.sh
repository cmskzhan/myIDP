#!/usr/bin/env bash
set -euo pipefail

if [[ -f "${HOME}/.myidp.env" ]]; then
  # shellcheck disable=SC1091
  source "${HOME}/.myidp.env"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BOOTSTRAP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${BOOTSTRAP_DIR}"

echo "==> Checking for resources Terraform does not manage..."
if command -v kubectl >/dev/null 2>&1; then
  kubectl get pvc -A || true
  kubectl get svc -A | grep LoadBalancer || true
fi

echo "==> Destroying myidp-dev cluster (keeping foundation stack)..."
terraform -chdir=cluster workspace select dev
terraform -chdir=cluster destroy -var-file=dev.tfvars

echo "==> Confirming no leftover billable resources in eu-north-1..."
aws eks list-clusters --region eu-north-1 --profile myidp --query clusters
aws ec2 describe-instances --region eu-north-1 --profile myidp --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId'
aws ec2 describe-volumes --region eu-north-1 --profile myidp --query 'Volumes[].VolumeId'
aws ec2 describe-addresses --region eu-north-1 --profile myidp --query 'Addresses[].PublicIp'
aws elbv2 describe-load-balancers --region eu-north-1 --profile myidp --query 'LoadBalancers[].LoadBalancerName'
aws elb describe-load-balancers --region eu-north-1 --profile myidp --query 'LoadBalancerDescriptions[].LoadBalancerName'
aws rds describe-db-instances --region eu-north-1 --profile myidp --query 'DBInstances[].DBInstanceIdentifier'

echo "Done. Confirm all seven checks above returned []."
