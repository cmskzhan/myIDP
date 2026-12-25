# Step-by-Step Guide

The [roadmap](README.md#6-roadmap) as exact steps. Do them in order, and do not continue until each **Check** passes.

| Phase | State of this guide |
| --- | --- |
| [1. Bootstrap](#phase-1-bootstrap) | Exact commands |
| [2. GitOps](#phase-2-gitops) | Exact commands |
| [3 to 7](#phases-3-to-7-still-to-build) | Ordered tasks only; the code for them is not written yet |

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
kubectl get applications -n argocd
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

# Phases 3 to 7: still to build

These need code that is not in the repo yet. Write the exact commands for a phase when its code exists, so that they can be tested.

## Phase 3: First service

| Step | Do | Done when |
| --- | --- | --- |
| 3.1 | Add a small web app, tests and a `Dockerfile` to `hello-service` | It runs locally with `docker run` |
| 3.2 | Add a pull request workflow: tests and lint | A test PR shows a green check |
| 3.3 | Add a build workflow on `main`: assume the OIDC role, build, scan, push `sha-<commit>` | The image is in ECR, with no AWS keys stored in GitHub |
| 3.4 | Create the shared Helm chart in `charts/service/`, add `values.yaml` under `apps-gitops/dev/hello-service/` and `apps-gitops/prod/hello-service/`, and add an ApplicationSet per cluster under `apps-gitops/clusters/<env>/` | Each cluster's ArgoCD lists its app |
| 3.5 | Create a GitHub App limited to `myIDP`, with write access to contents and pull requests | A workflow can open a PR in `myIDP` |
| 3.6 | Open the `dev` digest PR from CI, with auto-merge after checks | A push to `main` reaches `dev` by itself |
| 3.7 | Open the `prod` PR with the same digest and merge it by hand | `dev` and `prod` run the same digest |
| 3.8 | Revert the `prod` PR | The previous version is running again |

## Phase 4: Guardrails

| Step | Do | Done when |
| --- | --- | --- |
| 4.1 | Add the [Rego rules and tests](README.md#3-reference-repo-topology--policy-snippet) to `policies/opa/` | `opa test policies/opa` passes |
| 4.2 | On every `myIDP` PR, render the charts with `helm template`, run Conftest on the result, and make it a required check | A PR that breaks a rule cannot be merged |
| 4.3 | Add CODEOWNERS for policies and workflows | Changes to them request a review |
| 4.4 | Sign images with Cosign in the build workflow | `cosign verify` passes for the digest |
| 4.5 | Install Kyverno through ArgoCD, with ECR read access | Its pods are running |
| 4.6 | Add the signature policy in `Audit` | Unsigned images are reported, signed ones are not |
| 4.7 | Switch it to `Deny` | An unsigned image is rejected in `dev` |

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
