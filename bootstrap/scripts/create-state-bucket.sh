#!/usr/bin/env bash
# Creates the private, versioned S3 bucket that holds Terraform state. Run once.
#
#   create-state-bucket.sh <12-digit-account-id>
set -euo pipefail

profile="${AWS_PROFILE_NAME:-myidp}"
region="${AWS_REGION_NAME:-eu-north-1}"
expected="${1:-}"

die() { echo "Error: $*" >&2; exit 1; }

[[ "$expected" =~ ^[0-9]{12}$ ]] || die "usage: $0 <12-digit-account-id>"
actual="$(aws sts get-caller-identity --profile "$profile" --query Account --output text)"
[[ "$actual" == "$expected" ]] || die "profile '$profile' is not for account $expected"

bucket="myidp-tfstate-${expected}"
s3api() { aws s3api "$@" --profile "$profile" --region "$region"; }

if s3api head-bucket --bucket "$bucket" --expected-bucket-owner "$expected" >/dev/null 2>&1; then
  echo "Bucket $bucket already exists; checking its settings."
else
  s3api create-bucket --bucket "$bucket" \
    --create-bucket-configuration "LocationConstraint=$region" >/dev/null
fi

s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
s3api put-bucket-versioning --bucket "$bucket" --versioning-configuration Status=Enabled

echo "Ready. Put this in backend.hcl: bucket = \"$bucket\""
