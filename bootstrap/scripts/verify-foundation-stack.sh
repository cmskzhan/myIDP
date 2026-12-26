#!/usr/bin/env bash
set -euo pipefail

# Load local project settings if present
if [[ -f "$HOME/.myidp.env" ]]; then
  # shellcheck disable=SC1091
  source "$HOME/.myidp.env"
fi

PROFILE="${AWS_PROFILE:-myidp}"
REGION="${AWS_REGION:-eu-north-1}"
ACCOUNT_ID="${AWS_ACCOUNT_ID:-$(aws sts get-caller-identity --profile "$PROFILE" --query Account --output text)}"

failed=0
pass() { echo "[PASS] $*"; }
fail() { echo "[FAIL] $*"; failed=1; }

echo "Checking foundation stack in account $ACCOUNT_ID ($REGION, profile=$PROFILE)..."
echo

# 1. ECR repo: myidp/hello-service
echo "--- 1. ECR Repository ---"
echo "  run aws ecr describe-repositories --profile $PROFILE --region $REGION --repository-names myidp/hello-service"

if ecr_out="$(aws ecr describe-repositories \
  --profile "$PROFILE" \
  --region "$REGION" \
  --repository-names myidp/hello-service \
  --query 'repositories[0].{name:repositoryName,mutability:imageTagMutability,scanOnPush:imageScanningConfiguration.scanOnPush}' \
  --output json 2>/dev/null)"; then
  echo "$ecr_out"
  mutability="$(echo "$ecr_out" | grep -o '"IMMUTABLE"' || true)"
  scan="$(echo "$ecr_out" | grep -o '"scanOnPush": true' || true)"
  if [[ -n "$mutability" && -n "$scan" ]]; then
    pass "ECR repo myidp/hello-service exists (IMMUTABLE, scanOnPush=true)"
  else
    fail "ECR repo exists but mutability or scanOnPush differs from expected"
  fi
else
  fail "ECR repo myidp/hello-service not found"
fi
echo

# 2. OIDC provider ending in token.actions.githubusercontent.com
echo "--- 2. GitHub OIDC Provider ---"
echo "  run aws iam list-open-id-connect-providers --profile $PROFILE --query 'OpenIDConnectProviderList[?ends_with(Arn, `token.actions.githubusercontent.com`)].Arn | [0]' --output text"
oidc_arn="$(aws iam list-open-id-connect-providers \
  --profile "$PROFILE" \
  --query 'OpenIDConnectProviderList[?ends_with(Arn, `token.actions.githubusercontent.com`)].Arn | [0]' \
  --output text)"
if [[ -n "$oidc_arn" && "$oidc_arn" != "None" ]]; then
  echo "$oidc_arn"
  pass "OIDC provider found ending in token.actions.githubusercontent.com"
else
  fail "OIDC provider ending in token.actions.githubusercontent.com not found"
fi
echo

# 3. CI role: myidp-github-hello-service (+ inline policy ecr-push)
echo "--- 3. GitHub CI IAM Role ---"
echo "  run aws iam get-role --profile $PROFILE --role-name myidp-github-hello-service --query 'Role.Arn' --output text"
if role_arn="$(aws iam get-role \
  --profile "$PROFILE" \
  --role-name myidp-github-hello-service \
  --query 'Role.Arn' \
  --output text 2>/dev/null)"; then
  echo "$role_arn"
  pass "IAM role myidp-github-hello-service exists"
  if aws iam get-role-policy \
    --profile "$PROFILE" \
    --role-name myidp-github-hello-service \
    --policy-name ecr-push >/dev/null 2>&1; then
    pass "Inline policy ecr-push attached to myidp-github-hello-service"
  else
    fail "Inline policy ecr-push missing on myidp-github-hello-service"
  fi
else
  fail "IAM role myidp-github-hello-service not found"
fi
echo

# 4. Budget: myidp-monthly with limit 25 USD
echo "--- 4. AWS Budget ---"
echo "  run aws budgets describe-budget --profile $PROFILE --account-id $ACCOUNT_ID --budget-name myidp-monthly --query 'Budget.{name:BudgetName,amount:BudgetLimit.Amount,unit:BudgetLimit.Unit,includeCredit:CostTypes.IncludeCredit}' --output json"
if budget_out="$(aws budgets describe-budget \
  --profile "$PROFILE" \
  --account-id "$ACCOUNT_ID" \
  --budget-name myidp-monthly \
  --query 'Budget.{name:BudgetName,amount:BudgetLimit.Amount,unit:BudgetLimit.Unit,includeCredit:CostTypes.IncludeCredit}' \
  --output json 2>/dev/null)"; then
  echo "$budget_out"
  limit="$(aws budgets describe-budget \
    --profile "$PROFILE" \
    --account-id "$ACCOUNT_ID" \
    --budget-name myidp-monthly \
    --query 'Budget.BudgetLimit.Amount' \
    --output text)"
  # Match "25" or "25.0" / "25.00"
  if [[ "$limit" =~ ^25(\.0+)?$ ]]; then
    pass "Budget myidp-monthly exists with limit $limit USD"
  else
    fail "Budget myidp-monthly limit is $limit (expected 25)"
  fi
else
  fail "Budget myidp-monthly not found"
fi

echo
if [[ "$failed" -eq 0 ]]; then
  echo "All IDP-14 foundation checks PASSED."
else
  echo "One or more IDP-14 checks FAILED."
  exit 1
fi