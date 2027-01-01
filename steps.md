# Step-by-Step Guide

The [roadmap](README.md#6-roadmap) as exact steps. Do them in order, and do not continue until each **Check** passes.

| Phase | State of this guide |
| --- | --- |
| [1. Bootstrap](#phase-1-bootstrap) | Exact commands |
| [2. GitOps](#phase-2-gitops) | Exact commands |
| [3. First service](#phase-3-first-service) | App design, repo layout, credentials & steps (done) |
| [4. Guardrails](#phase-4-guardrails) | Policy, signing & admission design, repo layout & steps (code to be written) |
| [5 to 7](#phases-5-to-7-still-to-build) | Ordered tasks only; the code for them is not written yet |

**Nothing here has been run against a real AWS account yet.** If a result differs from the guide, stop and find out why.

## Setup prerequisites

| Item | Why it matters |
| --- | --- |
| New AWS account with credits & CLI sign-in | 6-month Free plan (potentially extendable to 12 months — to confirm) or Paid plan with credits; verify EKS eligibility |
| Permission to create IAM roles, OIDC providers, VPCs and EKS | Terraform needs all four |
| Public GitHub repos (`myIDP` and `hello-service`) | `foundation/` trusts the `github.com` OIDC issuer using numeric owner/repo IDs; public repos need no ArgoCD read credentials |

**Costs:** steps 1.1 to 1.7 cost almost nothing. From [step 1.8](#step-18-build-the-cluster-billing-starts) you pay about **$0.32/hour per cluster** (~$0.64/hour if both `dev` and `prod` run at once) until you [destroy the cluster](#step-110-destroy-the-cluster-end-of-every-session). Phase 1 builds `myidp-dev` only.

## Which part builds what

| Folder | Creates | Built in |
| --- | --- | --- |
| `bootstrap/foundation/` | ECR, GitHub OIDC access, budget alert | Step 1.6, once |
| `bootstrap/cluster/` | VPC, subnets, EKS, nodes, ArgoCD (per environment via Terraform workspaces `dev`, `prod`) | Step 1.8, every session |

The VPC is **not** in `foundation/`, so do not look for it until step 1.8.

---

# Phase 1: Bootstrap

## Step 1.1: Prepare your AWS account

Use the new AWS account with free/promotional credits (6 months initially, potentially extendable to 12 months — confirm plan terms and EKS availability before provisioning). You need:

- The 12-digit AWS account ID, without dashes.
- An approved CLI credential method (e.g., IAM Identity Center / SSO). Never use root or commit a key to this repo.
- Permission to create the resources listed in [Which part builds what](#which-part-builds-what).

## Step 1.2: Check your tools

```bash
terraform version      # 1.11 or newer
aws --version          # version 2
kubectl version --client
helm version --short
gh --version
```

**Check:** every command prints a version. `kubectl` should be 1.35, 1.36 or 1.37, to match the 1.36 cluster.

## Step 1.3: Connect the AWS CLI

Set up a CLI profile named `myidp`, using the sign-in method from step 1.1, with region `eu-north-1`.

**Check:**

```bash
env -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY -u AWS_SESSION_TOKEN \
  aws sts get-caller-identity --profile myidp
```

`Account` is your AWS account ID. If not, stop.

## Step 1.4: Create the service repo

Create a **public** GitHub repository named `hello-service` under your GitHub account (the same owner as this public `myIDP` platform repo). **Never commit secrets, account IDs, real emails, API keys, or local `.tfvars`/`backend.hcl` files to either repo.**

## Step 1.5: Save your settings

**1.5.a Create a settings file** outside the repo. Replace the placeholder values **before** running it.

```bash
cat > ~/.myidp.env <<'EOF'
export AWS_ACCOUNT_ID="000000000000"        # <-- your 12-digit account ID
export BUDGET_EMAIL="you@example.com"       # <-- a mailbox you read
export GH_HOST="github.com"
export PLATFORM_REPO_URL="https://github.com/<your-github-user>/myIDP.git"

unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
export AWS_PROFILE=myidp
export AWS_REGION=eu-north-1
export AWS_PAGER=""
EOF
```

**1.5.b Load it. Do this in every new terminal:**

```bash
source ~/.myidp.env
cd <path-to-this-repo>/bootstrap
```

**Check:** this prints `OK`.

```bash
[ "$(aws sts get-caller-identity --query Account --output text)" = "$AWS_ACCOUNT_ID" ] && echo OK || echo "WRONG ACCOUNT, STOP"
```

**1.5.c Create the Terraform state bucket** (once):

```bash
./scripts/create-state-bucket.sh "$AWS_ACCOUNT_ID"
```

**Check:** it ends with `Ready.`

**1.5.d Create the local config files.** This fills in the account ID, GitHub IDs and email for you. Git ignores all three files.

```bash
GITHUB_OWNER="$(gh api user --jq .login)"
GITHUB_OWNER_ID="$(gh api user --jq .id)"
REPO_ID="$(gh api "repos/$GITHUB_OWNER/hello-service" --jq .id)"

cat > backend.hcl <<EOF
bucket  = "myidp-tfstate-$AWS_ACCOUNT_ID"
region  = "eu-north-1"
profile = "myidp"
EOF

cat > foundation/terraform.tfvars <<EOF
aws_account_id  = "$AWS_ACCOUNT_ID"
github_owner    = "$GITHUB_OWNER"
github_owner_id = $GITHUB_OWNER_ID

services = {
  hello-service = {
    repo    = "hello-service"
    repo_id = $REPO_ID
  }
}

budget_limit_usd = 25
budget_email     = "$BUDGET_EMAIL"
EOF

cat > cluster/dev.tfvars <<EOF
aws_account_id        = "$AWS_ACCOUNT_ID"
environment           = "dev"
vpc_cidr              = "10.20.0.0/16"
public_subnet_cidrs   = ["10.20.0.0/20", "10.20.16.0/20"]
database_subnet_cidrs = ["10.20.128.0/24", "10.20.129.0/24"]
service_cidr          = "172.20.0.0/16"
EOF
```

When you are ready to build `myidp-prod`, copy `cluster/prod.tfvars.example` to `cluster/prod.tfvars` (it uses `10.21.0.0/16` and `172.21.0.0/16` so CIDRs never overlap).

**Check:** every value is filled in, with no `000000000000` or `example.com`.

```bash
cat backend.hcl foundation/terraform.tfvars cluster/dev.tfvars
```

## Step 1.6: Build the foundation (once)

Creates ECR, GitHub OIDC access and the budget alert.

**1.6.a Init**

```bash
terraform -chdir=foundation init -backend-config=../backend.hcl
```

**Check:** `Terraform has been successfully initialized!`

**1.6.b Plan** (changes nothing)

```bash
terraform -chdir=foundation plan -out=foundation.tfplan
```

**Check:** `Plan: 6 to add, 0 to change, 0 to destroy.`

**1.6.c Apply**

```bash
terraform -chdir=foundation apply foundation.tfplan
```

**Check:** `Apply complete! Resources: 6 added`

## Step 1.7: Verify the foundation

| What | Command | Expected |
| --- | --- | --- |
| ECR | `aws ecr describe-repositories --query 'repositories[].repositoryName'` | `myidp/hello-service` |
| OIDC | `aws iam list-open-id-connect-providers` | One ARN ending in `token.actions.githubusercontent.com` |
| CI role | `aws iam get-role --role-name myidp-github-hello-service --query Role.Arn` | An ARN |
| Budget | `aws budgets describe-budgets --account-id "$AWS_ACCOUNT_ID" --query 'Budgets[].[BudgetName,BudgetLimit.Amount]'` | `myidp-monthly`, `25` |

The budget only sends **emails**. It does not stop spending.

## Step 1.8: Build the cluster (billing starts)

**1.8.a Check the CPU quota.** New accounts can have a low limit.

```bash
aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A --query Quota.Value
```

**Check:** `4` or more, since the two nodes use 4 vCPUs. If it is lower, request 8 and wait for approval:

```bash
aws service-quotas request-service-quota-increase --service-code ec2 --quota-code L-1216C47A --desired-value 8
```

**1.8.b Allow your current IP address**

```bash
./scripts/update-my-ip.sh
```

**Check:** it prints `Wrote ... my-ip.auto.tfvars` with your public IP. If you use a VPN, keep it in the same state (on or off) for the whole session.

**1.8.c Init, select workspace, plan, apply.** Phase 1 builds `myidp-dev` only. The apply usually takes 15 to 20 minutes. Do not close the terminal.

```bash
terraform -chdir=cluster init -backend-config=../backend.hcl
terraform -chdir=cluster workspace select -or-create dev
terraform -chdir=cluster plan -var-file=dev.tfvars -out=dev.tfplan
terraform -chdir=cluster apply dev.tfplan
```

**Check:** the plan says `41 to add, 0 to change, 0 to destroy`, and the apply ends with `Apply complete!`

To create `myidp-prod` later, switch to workspace `prod` and pass `-var-file=prod.tfvars`.

**If the apply fails halfway,** some resources exist and are billing. Fix the cause and repeat plan and apply, or go to [step 1.10](#step-110-destroy-the-cluster-end-of-every-session).

## Step 1.9: Verify the cluster

**1.9.a Network**

```bash
VPC_ID="$(aws ec2 describe-vpcs --filters Name=tag:Name,Values=myidp-dev-vpc --query 'Vpcs[0].VpcId' --output text)"
echo "$VPC_ID"

aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" --output table \
  --query 'Subnets[].{Name:Tags[?Key==`Name`]|[0].Value,CIDR:CidrBlock,Zone:AvailabilityZone,PublicIP:MapPublicIpOnLaunch}'

aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$VPC_ID" --query 'NatGateways[].NatGatewayId'
```

**Check:** a `vpc-...` ID, an empty NAT gateway list (`[]`), and four subnets:

| Name | CIDR | PublicIP |
| --- | --- | --- |
| `myidp-dev-public-1` | `10.20.0.0/20` | True |
| `myidp-dev-public-2` | `10.20.16.0/20` | True |
| `myidp-dev-database-1` | `10.20.128.0/24` | False |
| `myidp-dev-database-2` | `10.20.129.0/24` | False |

**1.9.b EKS**

```bash
aws eks describe-cluster --name myidp-dev --query 'cluster.[status,version,resourcesVpcConfig.publicAccessCidrs]'
aws eks list-addons --cluster-name myidp-dev
```

**Check:** `ACTIVE`, `1.36`, only your own IP, and five add-ons.

**1.9.c Connect kubectl**

```bash
aws eks update-kubeconfig --name myidp-dev --region eu-north-1 --profile myidp
kubectl config current-context
kubectl get nodes
kubectl get pods -A
```

**Check:** the context ends in `cluster/myidp-dev`, two nodes are `Ready`, and all pods are `Running` or `Completed`.

**1.9.d Open ArgoCD**

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl port-forward -n argocd svc/argocd-server 8080:443
```

Open <https://localhost:8080>, accept the certificate warning, and sign in as `admin` with the printed password. Press `Ctrl+C` to stop the port-forward.

**Check:** you see an empty applications page.

## Step 1.10: Destroy the cluster (end of every session)

Phase 1 is finished only once this works. Load your settings first (step 1.5.b).

**1.10.a Look for things Terraform does not know about**

```bash
kubectl get pvc -A
kubectl get svc -A | grep LoadBalancer
```

**Check:** both find nothing. Otherwise delete what is listed, or it keeps billing. From phase 5, delete the Crossplane resources first too.

**1.10.b Destroy**

```bash
terraform -chdir=cluster workspace select dev
terraform -chdir=cluster destroy -var-file=dev.tfvars
```

Read the list, then type `yes`. **Check:** `Destroy complete!` Repeat with workspace `prod` and `-var-file=prod.tfvars` if `myidp-prod` is running.

**Never run `destroy` in `foundation/`** at the end of a session.

**1.10.c Confirm nothing is left**

```bash
aws eks list-clusters --query clusters
aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId'
aws ec2 describe-volumes --query 'Volumes[].VolumeId'
aws ec2 describe-addresses --query 'Addresses[].PublicIp'
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
aws elb describe-load-balancers --query 'LoadBalancerDescriptions[].LoadBalancerName'
aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'
```

**Check:** all seven print `[]`, assuming the account has no other projects in this region.

## Every later session

```bash
source ~/.myidp.env
cd <path-to-this-repo>/bootstrap
./scripts/update-my-ip.sh
terraform -chdir=cluster workspace select -or-create dev
terraform -chdir=cluster plan -var-file=dev.tfvars -out=dev.tfplan
terraform -chdir=cluster apply dev.tfplan
aws eks update-kubeconfig --name myidp-dev --region eu-north-1 --profile myidp
kubectl apply -f <path-to-this-repo>/apps-gitops/clusters/dev/root.yaml     # after phase 2 is done
```

Finish with step 1.10.

## If something goes wrong

| Problem | Fix |
| --- | --- |
| `profile 'myidp' is not for account ...` | Wrong account ID or credentials. Repeat steps 1.3 and 1.5. |
| `No valid credential sources found` | Run `source ~/.myidp.env`, then repeat the check in 1.5.b. |
| `EntityAlreadyExists` for the OIDC provider | The account already has one. Do not delete it if something else uses it; import it into Terraform instead. |
| `VcpuLimitExceeded` | Request more quota (step 1.8.a). |
| `kubectl` or Terraform times out | Your IP changed. Run `./scripts/update-my-ip.sh --apply`. |
| `Error acquiring the state lock` | Make sure no other Terraform is running, then `terraform -chdir=<folder> force-unlock <lock-id>`. |
| `Saved plan is stale` | Run the plan again, then apply. |
| Destroy stops with `DependencyViolation` | Something is still in the VPC, usually a load balancer or database. Delete it (step 1.10.c finds it), then destroy again. |

---

# Phase 2: GitOps

Needs a running `myidp-dev` cluster (steps 1.8 and 1.9). ArgoCD is already installed. Here you tell it to follow your public Git repo.

## Step 2.1: Create the files

```bash
source ~/.myidp.env
cd <path-to-this-repo>
mkdir -p apps-gitops/clusters/dev policies/network
```

**2.1.a Root app for `myidp-dev`:** ArgoCD follows everything in `apps-gitops/clusters/dev/`.

```bash
cat > apps-gitops/clusters/dev/root.yaml <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
spec:
  project: default
  source:
    repoURL: $PLATFORM_REPO_URL
    targetRevision: main
    path: apps-gitops/clusters/dev
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated: { prune: true, selfHeal: true }
EOF
```

**2.1.b Namespace:** `Prune=false` stops a bad commit from deleting it.

```bash
cat > apps-gitops/clusters/dev/namespaces.yaml <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: dev
  annotations: { argocd.argoproj.io/sync-options: Prune=false }
EOF
```

**2.1.c Network policies app**

```bash
cat > apps-gitops/clusters/dev/network-policies.yaml <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: network-policies
  namespace: argocd
spec:
  project: default
  source:
    repoURL: $PLATFORM_REPO_URL
    targetRevision: main
    path: policies/network
    directory:
      include: dev.yaml
  destination:
    server: https://kubernetes.default.svc
  syncPolicy:
    automated: { prune: true, selfHeal: true }
EOF
```

**2.1.d Network policies:** copied from the starter policies in [network.md](network.md#starter-policies).

```bash
awk '/^# 1\. Nothing may/{p=1} /^```/{p=0} p' network.md > policies/network/dev.yaml
```

**Check:** prints `4`.

```bash
grep -c 'namespace: dev' policies/network/dev.yaml
```

When adding `myidp-prod`, mirror these files under `apps-gitops/clusters/prod/` and add `policies/network/prod.yaml` with `prod` DB subnets (`10.21.128.0/24`, `10.21.129.0/24`).

## Step 2.2: Push the files

ArgoCD reads GitHub, not your laptop.

```bash
git add apps-gitops policies
git commit -m "Add ArgoCD dev root app and network policies"
git push
```

## Step 2.3: Start the root app

This is the only manifest you apply by hand. Repeat it for each new cluster.

```bash
kubectl apply -f apps-gitops/clusters/dev/root.yaml
```

**Check:** within a few minutes, `root` and `network-policies` are both `Synced` and `Healthy`, and there are four policies in `dev`.

```bash
argocd app list
kubectl get applications -n argocd -o custom-columns="NAME:.metadata.name,HEALTH:.status.health.status,SYNC:.status.sync.status"
kubectl get networkpolicy -n dev
```

If one stays `Unknown`, run `kubectl describe application <name> -n argocd`. The usual cause is a wrong repo URL or branch name.

## Step 2.4: Prove the network policies work

```bash
kubectl create deployment web -n dev --image=nginxinc/nginx-unprivileged:stable --port=8080
kubectl expose deployment web -n dev --port=8080
kubectl rollout status deployment/web -n dev

# From dev: must print an HTML page
kubectl run probe -n dev --rm -i --restart=Never --image=busybox:1.37 -- wget -qO- -T 3 http://web.dev:8080

# From another namespace in the same cluster: must FAIL with a timeout
kubectl create namespace other
kubectl run probe -n other --rm -i --restart=Never --image=busybox:1.37 -- wget -qO- -T 3 http://web.dev:8080

kubectl delete namespace other
kubectl delete deployment,service web -n dev
```

## Step 2.5: Prove ArgoCD repairs changes

```bash
kubectl delete networkpolicy allow-monitoring -n dev
sleep 30
kubectl get networkpolicy allow-monitoring -n dev
```

**Check:** the policy is back. Phase 2 is finished; end the session with [step 1.10](#step-110-destroy-the-cluster-end-of-every-session).

---

# Phase 3: First service

Needs a working `myidp-dev` cluster with Phase 2 finished (`root` and `network-policies` synced), plus the [`hello-service`](https://github.com/cmskzhan/hello-service) public repo and `foundation/` already applied. The code and workflows below are **not written yet** — this section defines the app design, repo layout, credential plan, and step order before implementation.

## Step 3.1: Design the app and prepare `hello-service`

### App description

`hello-service` is a small **Streamlit news search web app**:

- Provides a simple UI with a **search keyword** text box, a **date range picker**, and a **Search** button (served on port `8501`).
- Connects to **MEGA.nz** storage using `MegaNZClient` (`dataStorage2megaNZ.py`) to list `.md` files whose filenames contain a date (`YYYY-MM-DD`, `YYYY_MM_DD`, or `YYYYMMDD`).
- Downloads only the files matching the selected date range into a temporary directory, performs case-insensitive line matching (grep-style), and renders the matching markdown news lines.
- Reads credentials from environment variables (`MEGA_EMAIL`, `MEGA_PASSWORD`) and uses Streamlit caching so it does not re-login or re-download on every rerun.
- In Phase 5, the storage backend can be swapped to or paired with **RDS PostgreSQL** (Crossplane) and **SSM Parameter Store** (External Secrets Operator) without changing the deployment model.

### Files needed in the `hello-service` repo

Move only the runtime code from the temporary `hello-app/` folder in `myIDP` (do **not** commit `hello-app/` to `myIDP`), then add tests, container files, and CI:

```text
hello-service/
├── app.py                        # Streamlit UI, date parsing, grep search, caching
├── dataStorage2megaNZ.py         # Reusable MEGA.nz client (login, list, download)
├── requirements.txt              # streamlit, mega.py (+ pytest/ruff in dev or separate file)
├── tests/
│   └── test_search.py            # Unit tests for filename date parsing & grep matching
├── Dockerfile                    # Runs streamlit on 0.0.0.0:8501 as a non-root user
├── .dockerignore                 # Exclude .git, .venv, tests, *credential*.json, .env
├── .gitignore                    # Ignore .venv, __pycache__, *credential*.json, .env
├── README.md                     # How to run locally & required env vars
└── .github/
    └── workflows/
        └── cicd.yml              # PR checks (test/lint) and main build/push/digest PR
```

Later in Phase 7, Backstage adds `catalog-info.yaml` to this repo.

**Do NOT copy into `hello-service`:** `megaNZ_credential.json`, `.venv/`, downloaded `.md` files, or any AWS account IDs.

### How to manage credentials

Do **not** keep `megaNZ_credential.json` in either Git repo or bake it into the Docker image. Also do **not** put runtime app credentials into GitHub Actions secrets — GitHub secrets are for **CI/build-time** use only, not for apps running inside EKS.

| Where / when | Runtime credentials (`MEGA_EMAIL`, `MEGA_PASSWORD`) | CI / build credentials |
| --- | --- | --- |
| **Local laptop** | Export `MEGA_EMAIL` and `MEGA_PASSWORD` in your shell, or keep a gitignored `megaNZ_credential.json` locally | Not needed |
| **Phase 3 (EKS, before ESO)** | Create a Kubernetes `Secret` manually in `dev` (and later `prod`) via `kubectl create secret generic`; reference it in the Helm chart by **secret name only** | **GitHub Actions Secrets** (repo settings): `AWS_ROLE_ARN` (OIDC role from `foundation/` output), `ECR_REPOSITORY`, and later (step 3.5) the GitHub App ID & private key. Keeps account IDs out of the public workflow YAML |
| **Phase 5 (EKS + ESO)** | Store as standard `SecureString` parameters in **SSM Parameter Store** (`/myidp/<env>/hello-service/mega-email` and `mega-password`, free); **External Secrets Operator** syncs them into the same K8s `Secret` name automatically — zero app code change | Same as Phase 3 |

Example one-time secret creation for Phase 3 (values stay out of Git):

```bash
kubectl -n dev create secret generic hello-service-mega \
  --from-literal=MEGA_EMAIL="<your-mega-email>" \
  --from-literal=MEGA_PASSWORD="<your-mega-password>"
```

**Done when:**

- Unit tests pass locally (`pytest`).
- Image builds cleanly and runs locally: `docker run --rm -p 8501:8501 -e MEGA_EMAIL=... -e MEGA_PASSWORD=... hello-service:local`.
- Opening <http://localhost:8501> lets you search by keyword and date range.
- `git status` in `hello-service` shows no credential files, `.env`, or account IDs.

*(Note: for automated container health probes in Kubernetes, Streamlit provides `/_stcore/health` on port `8501`.)*

## Step 3.2: Add pull request CI workflow

- In `hello-service/.github/workflows/cicd.yml`, run linting (e.g., `ruff`) and unit tests (`pytest`) on every pull request.
- Never run fork code under `pull_request_target`, and pin third-party GitHub Actions by commit SHA.
- **Done when:** a test PR shows a green check.

## Step 3.3: Add build & push workflow on `main`

- Store `AWS_ROLE_ARN` (from `terraform -chdir=bootstrap/foundation output github_role_arns`) and `ECR_REPOSITORY` (`<account-id>.dkr.ecr.eu-north-1.amazonaws.com/myidp/hello-service`) as **GitHub Actions Secrets** in `hello-service` (so your AWS account ID stays out of the public workflow file).
- On push to `main`:
  1. Assume `AWS_ROLE_ARN` using GitHub OIDC (`permissions: id-token: write`, no static AWS keys).
  2. Build the container image and tag it `sha-<commit>`.
  3. Scan the image with Trivy.
  4. Push to Amazon ECR (`myidp/hello-service`) and capture the immutable `sha256:...` digest.
- **Done when:** the image appears in ECR with no AWS access keys stored in GitHub.

## Step 3.4: Create the shared Helm chart and ArgoCD `ApplicationSet` in `myIDP`

- Add `charts/service/` — a reusable Helm chart rendering `Deployment`, `Service`, and optional `envFrom` secret references / probes.
  - Set `containerPort: 8501` and Service `port: 8501` (with EKS VPC CNI `enableNetworkPolicy`, the **Service port must equal the container port**).
  - Use `/_stcore/health` on port `8501` for readiness/liveness probes.
  - Reference `hello-service-mega` by name in `envFrom` (no secret values in Git).
- Add `apps-gitops/dev/hello-service/values.yaml` (and `apps-gitops/prod/hello-service/values.yaml` when ready for `prod`) containing the image repository, image digest, replica count, port `8501`, and secret name.
- Add an `ApplicationSet` under `apps-gitops/clusters/dev/` (and later `prod/`) that discovers `apps-gitops/<env>/*/values.yaml` and deploys using `charts/service/`.
- Create the `hello-service-mega` K8s `Secret` in `dev` (see step 3.1) before testing live searches.
- **Done when:** ArgoCD lists `hello-service` as `Synced` and `Healthy`, and `kubectl port-forward -n dev svc/hello-service 8501:8501` opens the app.

## Step 3.5: Create a GitHub App for digest PRs

- Create a GitHub App restricted to the `myIDP` repo only, with write access to **Contents** and **Pull requests** (do not reuse this app for Backstage later).
- Store the App ID and private key as GitHub Actions secrets in `hello-service`.
- **Done when:** a workflow can mint a short-lived token and open a PR in `myIDP`.

## Step 3.6: Open and auto-merge the `dev` digest PR from CI

- Extend the `main` workflow in `hello-service` to open a PR in `myIDP` updating only the image digest in `apps-gitops/dev/hello-service/values.yaml`.
- Enable auto-merge once required checks pass.
- **Done when:** a push to `hello-service` `main` rolls out to `myidp-dev` automatically.

## Step 3.7: Promote the same digest to `prod` (manual merge)

- From the same CI run (never rebuilding the image), open a second PR updating only the image digest in `apps-gitops/prod/hello-service/values.yaml`.
- Review and merge it manually.
- **Done when:** `dev` and `prod` run the exact same `sha256:...` digest.

## Step 3.8: Practise rollback

- Revert the `prod` digest PR in `myIDP`.
- **Done when:** ArgoCD reconciles the previous digest and the older version is running again.

---

# Phase 4: Guardrails

Needs Phase 3 finished (`hello-service` running in `myidp-dev` via digest from `apps-gitops/dev/hello-service/values.yaml`, and promoted to `prod` in `apps-gitops/prod/hello-service/values.yaml`). Note the current state of `myIDP` before starting:

- **Default branch is `master`** (used by ArgoCD `targetRevision`, `foundation/` OIDC trust policy, and digest PRs).
- **Kyverno `3.10.0` is already installed** by ArgoCD (`apps-gitops/clusters/dev/kyverno.yaml` and `apps-gitops/clusters/prod/kyverno.yaml`) for the `rewrite-ecr-registry` `MutatingPolicy` in `policies/kyverno/`. Do **not** reinstall it in Phase 4.
- **`values.yaml` uses the placeholder host `ecr.internal/myidp/hello-service`** so your AWS account ID stays out of Git; Kyverno rewrites it at Pod `CREATE` time using the out-of-band `kyverno/registry-config` ConfigMap.
- **Both `clusters/dev/kyverno-policies.yaml` and `clusters/prod/kyverno-policies.yaml` sync the entire `policies/kyverno/` directory** with no `include:` filter yet. Keep that in mind before switching any policy to `Deny` (see [step 4.7](#step-47-switch-imagevalidatingpolicy-to-deny-mode)).

The policies, workflows, and `CODEOWNERS` below are **not written yet** — this section defines the guardrail design, file layout, interaction with Phase 3, and step order before implementation.

### Files added or updated in Phase 4

```text
myIDP/
├── .github/
│   ├── CODEOWNERS                         # Review gates for policies, workflows, charts, bootstrap
│   └── workflows/
│       └── policy.yml                     # PR checks: opa test + helm template + conftest
├── policies/
│   ├── opa/
│   │   ├── xr_security.rego               # Crossplane RDS rules (ready ahead of Phase 5)
│   │   ├── xr_security_test.rego          # Unit tests incl. missing-field cases
│   │   ├── k8s_baseline.rego              # Rendered chart checks (digest, LB, securityContext, ports)
│   │   └── k8s_baseline_test.rego         # Unit tests incl. missing-field cases
│   └── kyverno/
│       ├── rewrite-ecr-registry.yaml      # Existing (Phase 3): MutatingPolicy
│       └── verify-image-signature.yaml    # New (Phase 4): ImageValidatingPolicy (Audit -> Deny)
├── bootstrap/
│   ├── foundation/main.tf                 # Review ECR lifecycle countNumber (currently 5)
│   └── cluster/iam.tf                     # Optional dedicated Pod Identity role for Kyverno
└── apps-gitops/
    └── clusters/
        ├── dev/kyverno-policies.yaml      # Optional directory.include if staging Audit vs Deny
        └── prod/kyverno-policies.yaml

hello-service/
└── .github/workflows/cicd.yml             # Add keyless Cosign signing by digest on master push
```

### How the two enforcement layers fit together

| Layer | Runs where | Catches | Policy API |
| --- | --- | --- | --- |
| **Shift-left (pre-merge)** | GitHub Actions on `myIDP` PRs | Misconfigured `values.yaml`, Helm templates, and (Phase 5) Crossplane XRs before merge | OPA 1.x Rego via `opa test` + `conftest` |
| **Admission (cluster-side)** | Kyverno `3.10.0` in EKS on Pod `CREATE` | Unsigned/foreign images, out-of-band `kubectl` runs, and bypassed PRs | `policies.kyverno.io/v1` `ImageValidatingPolicy` |

*(Never run new Kyverno policies with the legacy `ClusterPolicy` API.)*

## Step 4.1: Add OPA/Rego rules and unit tests in `policies/opa/`

Use **OPA 1.x syntax** (`if`, `contains`, `in`). Always read fields with `object.get(input, [...], <failing-default>)` so omitted fields are **denied**, not silently skipped.

- **`policies/opa/xr_security.rego` + `xr_security_test.rego`:** add the Crossplane RDS rules from [README.md](README.md#3-reference-repo-topology--policy-snippet) (`storageEncrypted == true`, allowed `instanceClass` set) so they are ready before Phase 5.
- **`policies/opa/k8s_baseline.rego` + `k8s_baseline_test.rego`:** enforce the actual contract of `charts/service/` on rendered `Deployment` and `Service` manifests:
  - Block `Service` objects with `spec.type == "LoadBalancer"` (public + ~$25/month).
  - Require every container image in a `Deployment` to use an immutable `@sha256:` digest (reject mutable tags and `:latest`).
  - Require container images to start with `ecr.internal/myidp/` (matching the Phase 3 placeholder convention so account IDs stay out of Git) or a future explicit allowlist.
  - Require pod/container hardening matching `charts/service/values.yaml`: `runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `capabilities.drop` includes `ALL`, and `automountServiceAccountToken: false`.
  - Require `resources.requests` (`cpu`, `memory`) and `resources.limits` (`cpu`, `memory`) on every container.
  - Verify `Service` port equals `containerPort` (required by EKS VPC CNI `enableNetworkPolicy`; note `charts/service/` uses named `targetPort: http`, so resolve or check both values).
  - Test valid, invalid, **and omitted-field** cases in `*_test.rego`.

*(Optional quick check: install `opa` and `conftest` locally — e.g. `brew install opa conftest` — before writing the workflow.)*

**Done when:**

- `opa test policies/opa -v` passes with zero failures.
- Rendering `hello-service` locally passes Conftest:

```bash
helm template hello-service charts/service -f apps-gitops/dev/hello-service/values.yaml \
  | conftest test -p policies/opa -
helm template hello-service charts/service -f apps-gitops/prod/hello-service/values.yaml \
  | conftest test -p policies/opa -
```

## Step 4.2: Run OPA & Conftest on `myIDP` PRs and make it a required check

- Create `.github/workflows/policy.yml` in `myIDP`:
  - Trigger on `pull_request` targeting `master` (never `pull_request_target` on a public repo).
  - Set minimal `permissions: { contents: read }`.
  - Pin every third-party GitHub Action by **full commit SHA** (not mutable tags like `@v4`).
  - Steps:
    1. Run `opa test policies/opa -v`.
    2. Loop over every `apps-gitops/dev/*/values.yaml` and `apps-gitops/prod/*/values.yaml`, run `helm template <service> charts/service -f <values-file>`, and pipe into `conftest test -p policies/opa -` (Conftest must inspect rendered YAML, not raw `values.yaml`).
    3. Fail if any `values.yaml` under `apps-gitops/` contains a 12-digit AWS account ID pattern instead of `ecr.internal/` (optional defense-in-depth check).
    4. *(Placeholder for Phase 5)* Also run `conftest test -p policies/opa` against `infra-gitops/`.
- In GitHub repository settings (**Settings → Branches → Branch protection rules** for `master`):
  - Require pull requests before merging.
  - Enable **Require status checks to pass before merging** and select the job name from `.github/workflows/policy.yml`.
- Confirm **auto-merge for `dev` digest PRs** (step 3.6) still succeeds once the required check is active (digest PRs only change `digest: sha256:...` and should pass cleanly).

**Done when:**

- A normal PR (and a `dev` digest PR) turns the Conftest check green.
- A throwaway test PR that sets `service.type: LoadBalancer` or omits `digest` fails the check and **cannot be merged** (close it without merging).

## Step 4.3: Add `CODEOWNERS` for policies and workflows

- Create `.github/CODEOWNERS` in `myIDP` covering sensitive platform paths:
  - `/.github/`
  - `/policies/`
  - `/charts/service/`
  - `/bootstrap/`
  - `/apps-gitops/clusters/`
  - *(Add `/crossplane/` and `/infra-gitops/prod/` in Phase 5.)*
- **Do NOT add `/apps-gitops/dev/` to `CODEOWNERS`** — otherwise Phase 3's CI auto-merge for `dev` digest PRs (step 3.6) will block waiting for human review. Leave `/apps-gitops/prod/` for manual merge as configured in step 3.7.
- Note for a **single-owner GitHub account**: GitHub does not let the PR author approve their own PR, so enabling *Require review from Code Owners* on `master` can block your own PRs unless you bypass protection or add a second reviewer. Decide explicitly whether to keep `CODEOWNERS` as an automatic review-request marker for now or enforce it with admin bypass.

**Done when:**

- Opening a test PR that touches `policies/` or `.github/` automatically requests review from the listed owner (close without merging).

## Step 4.4: Sign images with Cosign (keyless OIDC) in `hello-service`

- Use **keyless Cosign** (GitHub Actions OIDC + Sigstore Fulcio/Rekor) so there is **no long-lived signing private key** to store or rotate. Because `hello-service` is public, recording the repo/workflow identity in the Rekor transparency log is fine.
- Update `hello-service/.github/workflows/cicd.yml` on the `master` push job:
  - Confirm `permissions:` includes `id-token: write` (already present for AWS OIDC).
  - Install Cosign using `sigstore/cosign-installer` pinned by **full commit SHA**.
  - Immediately after pushing to ECR and capturing `DIGEST` (step 3.3), sign **by immutable digest** (never by mutable tag):

```bash
cosign sign --yes "${ECR_REPOSITORY}@${DIGEST}"
```

- **Check the ECR lifecycle policy before signing:** in `bootstrap/foundation/main.tf`, `countNumber` is currently `5` (even though the rule description says `"Keep the 20 newest images"`). Cosign stores signatures as `.sig` tags or OCI referrers in the same ECR repository, which count toward total images and can cause an aggressive limit of `5` to expire an active image or its signature. Raise `countNumber` (e.g., to `20`) and run `terraform -chdir=bootstrap/foundation plan && apply` if needed.
- Verify the signed digest from your laptop (no AWS credentials needed in the command beyond `aws ecr get-login-password` for ECR pull access):

```bash
aws ecr get-login-password --region eu-north-1 --profile myidp \
  | docker login --username AWS --password-stdin "${AWS_ACCOUNT_ID}.dkr.ecr.eu-north-1.amazonaws.com"

cosign verify \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com" \
  --certificate-identity-regexp "^https://github.com/cmskzhan/hello-service/\\.github/workflows/cicd\\.yml@refs/heads/master$" \
  "${AWS_ACCOUNT_ID}.dkr.ecr.eu-north-1.amazonaws.com/myidp/hello-service@<sha256-digest>"
```

- Let CI open the new digest PR for `dev` (and merge it to `prod`) so both environments run a **signed** digest before turning on Kyverno verification.

**Done when:**

- `cosign verify` exits `0` and prints the signature payload matching `hello-service`'s `cicd.yml@refs/heads/master` workflow identity.

## Step 4.5: Verify Kyverno & configure ECR read access

Kyverno `3.10.0` is **already deployed** by ArgoCD (`apps-gitops/clusters/dev/kyverno.yaml` and `prod/kyverno.yaml`). Here you confirm it is healthy and can read private ECR signatures (and reach Sigstore endpoints to verify keyless signatures).

- **Confirm Kyverno is running:**

```bash
kubectl get pods -n kyverno
kubectl get mutatingpolicies
```

- **ECR read access for `kyverno-admission-controller`:**
  - The EKS node role (`myidp-<env>-node` in `bootstrap/cluster/iam.tf`) already attaches `AmazonEC2ContainerRegistryPullOnly`. Test first whether Kyverno can read ECR image manifests/signatures via the node role (no extra IAM needed).
  - If you want least-privilege Pod Identity parity with `external-secrets` and `crossplane`, add a `kyverno` entry to `aws_iam_role.pod` and `aws_eks_pod_identity_association.this` in `bootstrap/cluster/iam.tf` targeting `namespace = "kyverno"`, `service_account = "kyverno-admission-controller"`, scoped to ECR read actions (`ecr:GetAuthorizationToken`, `ecr:BatchCheckLayerAvailability`, `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer`, `ecr:DescribeImages`) on `arn:aws:ecr:eu-north-1:<account-id>:repository/myidp/*`.
  - Confirm outbound HTTPS works from nodes to ECR and Sigstore (`tuf-repo-cdn.sigstore.dev`, `rekor.sigstore.dev`) — nodes are in public subnets with internet egress and no NAT gateway.
- **Interaction with `rewrite-ecr-registry`:**
  - In Kubernetes admission control, **all mutating webhooks run before all validating webhooks**. So when a Pod is created with `ecr.internal/myidp/hello-service@sha256:...`, Kyverno's `MutatingPolicy` (`rewrite-ecr-registry`) rewrites it to `<account-id>.dkr.ecr.eu-north-1.amazonaws.com/myidp/hello-service@sha256:...` **before** `ImageValidatingPolicy` runs.
  - Because the `Deployment` object itself still stores `ecr.internal/...` (so ArgoCD stays `Synced`/`Healthy`), scope `ImageValidatingPolicy` to **`pods` on `CREATE`** only — do **not** validate `deployments` or background-scan unmutated `Deployment` specs, or they will fail on the placeholder host.

**Done when:**

- All four Kyverno pods (`admission`, `background`, `cleanup`, `reports`) are `Running` and Ready, and `rewrite-ecr-registry` is active.

## Step 4.6: Add `ImageValidatingPolicy` in `Audit` mode

- Create `policies/kyverno/verify-image-signature.yaml` using **`policies.kyverno.io/v1` `ImageValidatingPolicy`** (the `kyverno-policies` ArgoCD Application syncs `policies/kyverno/` automatically):
  - `matchConstraints`:
    - `namespaceSelector`: target app namespaces (`dev`, `prod`) — exclude `kube-system`, `kyverno`, `argocd`.
    - `resourceRules`: `apiGroups: [""]`, `resources: ["pods"]`, `operations: ["CREATE"]`.
  - `validationActions: ["Audit"]` (start non-blocking so you can inspect reports without breaking deployments).
  - `failurePolicy: Ignore` while tuning in `Audit` mode.
  - Configure `attestors` for **keyless Cosign** verification:
    - OIDC issuer: `https://token.actions.githubusercontent.com`
    - Subject regex matching `hello-service`'s signing workflow on `master` (keep it structured so new services added in Phase 7 can be matched cleanly).
    - Do **not** hardcode your AWS account ID in the policy YAML — match on the repository path (`*/myidp/*`) or reference `kyverno/registry-config` if restricting to your registry host.
  - Verify `autogen` / policy scoping does **not** flag unmutated `Deployment` objects still holding `ecr.internal/...`.
- Commit and push to `master`; wait for ArgoCD `kyverno-policies` to report `Synced` and `Healthy`.
- **Test both signed and unsigned images in `dev`:**
  1. Restart the signed `hello-service` deployment and confirm it passes:

     ```bash
     kubectl rollout restart deployment/hello-service -n dev
     kubectl rollout status deployment/hello-service -n dev
     ```

  2. Run an unsigned test pod in `dev` (it **must start** in `Audit` mode, and be **reported** as a violation):

     ```bash
     kubectl run unsigned-test -n dev --restart=Never --image=busybox:1.37 -- sleep 60
     kubectl get pod unsigned-test -n dev
     sleep 15
     kubectl get policyreport -n dev -o wide
     kubectl describe policyreport -n dev
     kubectl delete pod unsigned-test -n dev
     ```

  3. If Kyverno logs any ECR auth or Sigstore TUF errors (`kubectl logs -n kyverno -l app.kubernetes.io/component=admission-controller --tail=100`), fix them before moving to step 4.7.

**Done when:**

- The `unsigned-test` pod runs in `Audit` mode and produces a `fail` entry in `PolicyReport`.
- The signed `hello-service` pod produces a `pass` entry (no signature violation).

## Step 4.7: Switch `ImageValidatingPolicy` to `Deny` mode

- Update `policies/kyverno/verify-image-signature.yaml` to set `validationActions: ["Deny"]`.
- **Staged rollout caveat:** because both `apps-gitops/clusters/dev/kyverno-policies.yaml` and `apps-gitops/clusters/prod/kyverno-policies.yaml` currently sync the whole `policies/kyverno/` directory, switching `verify-image-signature.yaml` to `Deny` affects **both** clusters when synced. If you want `dev` in `Deny` while `prod` stays in `Audit` first, either split into `policies/kyverno/dev/` and `policies/kyverno/prod/` (or use `directory.include`) before merging.
- **Availability note:** `apps-gitops/clusters/<env>/kyverno.yaml` runs `admissionController.replicas: 1` for PoC cost reasons. Keep `kube-system`, `kyverno`, and `argocd` excluded via `namespaceSelector`, and decide intentionally whether to use `failurePolicy: Fail` (stricter security) or `Ignore` (prevents a single Kyverno pod restart from blocking `dev` pod creation).
- Commit and push to `master`; wait for ArgoCD `kyverno-policies` to sync.
- **Test in `dev`:**
  1. Confirm the signed `hello-service` pod still rolls out cleanly:

     ```bash
     kubectl rollout restart deployment/hello-service -n dev
     kubectl rollout status deployment/hello-service -n dev
     ```

  2. Confirm an unsigned pod is now **rejected** by admission control:

     ```bash
     kubectl run unsigned-test -n dev --restart=Never --image=busybox:1.37 -- sleep 30
     ```

     *(Expected: API server denies creation with an error referencing `verify-image-signature`.)*

*(Note: once `Deny` is active in `dev`, ad-hoc unsigned test pods like the `busybox` probe in [step 2.4](#step-24-prove-the-network-policies-work) will also be rejected — that confirms the guardrail is working.)*

**Done when:**

- An unsigned image is rejected in `dev`, signed `hello-service` stays `Healthy`, and you end the session cleanly with `source bootstrap/scripts/finish_lab.sh` (or [step 1.10](#step-110-destroy-the-cluster-end-of-every-session)).

---

# Phases 5 to 7: still to build

These need code that is not in the repo yet. Write the exact commands for a phase when its code exists, so that they can be tested.

## Phase 5: Infrastructure

| Step | Do | Done when |
| --- | --- | --- |
| 5.1 | Install Crossplane through ArgoCD | Its pods are running |
| 5.2 | Install the community S3 provider, with service account `provider-aws` | The provider is `Healthy` |
| 5.3 | Add an XRD and Composition for a bucket named `myidp-<env>-app-*` | A PR creates the bucket |
| 5.4 | Delete the test bucket through Git | It is gone from AWS |
| 5.5 | Install External Secrets Operator, with service account `external-secrets` | A test parameter under `/myidp/dev/` becomes a Kubernetes Secret |
| 5.6 | Add the RDS provider, XRD and Composition, using the subnet group and security group from Terraform | An app labelled `db-access=true` connects |
| 5.7 | Practise teardown with a database | Step 1.10.c prints `[]` everywhere |

## Phase 6: Observability

| Step | Do | Done when |
| --- | --- | --- |
| 6.1 | Install Prometheus and Grafana in `monitoring` through ArgoCD, with their settings in `observability/` and the scheduler, controller manager and etcd jobs off | Both open with `kubectl port-forward` |
| 6.2 | Turn on ArgoCD metrics and scrape `hello-service` | All targets are `UP` |
| 6.3 | Add a shared dashboard in `observability/`, and one app alert in the `values.yaml` of `hello-service`, rendered by the chart | They return after a cluster rebuild |

## Phase 7: Self-service

| Step | Do | Done when |
| --- | --- | --- |
| 7.1 | Create the Backstage app in `backstage/` and run it locally | It opens in a browser |
| 7.2 | Create a separate GitHub App for Backstage | You can sign in |
| 7.3 | Add `backstage` to `services` in `foundation/terraform.tfvars`, then plan and apply | ECR has `myidp/backstage` |
| 7.4 | Build its image and deploy it with Postgres through ArgoCD | It opens with `kubectl port-forward` |
| 7.5 | Add the ArgoCD and Kubernetes plugins | `hello-service` shows its live status |
| 7.6 | Add the New Service template | A new service reaches `dev` using only the form and PR merges |
| 7.7 | Add the Backing Resource and Retire Service templates | Both open correct PRs |

Each new service also needs an entry in `services` and a `foundation/` apply, for its ECR repository and CI role.
