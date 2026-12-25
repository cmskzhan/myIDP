# myIDP — Project Summary & Context

## Overview

`myIDP` is a conceptual proof-of-concept **Internal Development Platform (IDP)** on AWS (`eu-north-1`, Stockholm). It is **design, documentation, and bootstrap Terraform reference code only** — nothing has been deployed or implemented beyond the bootstrap stacks yet.

Core architecture:

- **Self-service front door:** Backstage (Software Templates, catalog, ArgoCD & Kubernetes status plugins).
- **CI, policy & supply chain:** GitHub Actions + OPA/Conftest (pre-merge Rego checks) + Trivy + Cosign (image scanning and signing) + Amazon ECR (immutable, digest-promoted images).
- **GitOps control plane:** Terraform (bootstrap only) → Amazon EKS + ArgoCD (workload & infra delivery) + Crossplane (`crossplane-contrib` AWS provider, Pipeline Compositions) + Kyverno (`ImageValidatingPolicy`) + External Secrets Operator (ESO) with SSM Parameter Store.
- **Observability:** Prometheus + Grafana (in-cluster, `monitoring` namespace).

**Ownership rule of thumb:** if it goes into the container image, it lives in the **service repo**; if it is applied to the cluster, it lives in the **platform repo** (`myIDP`). ArgoCD deploys only from the platform repo.

## Project Constraints & Operating Model

- **Source control:** **Public GitHub repositories** (one platform repo `myIDP`, plus one repo per service such as `hello-service`). Never commit secrets, AWS account IDs, real emails, API keys, private instance URLs, or generated local Terraform files.
- **AWS account & timeline:** Running on a **new AWS account with free/promotional credits**, initially a **6-month Free plan that can potentially be extended to 12 months (to confirm later)**.
- **Cost & uptime discipline:** Estimated cluster cost is **~$0.32/hour per cluster without RDS** (EKS control plane ~$0.10/h, 2 × `m7i-flex.large` ~$0.20/h, public IPv4 ~$0.01/h, encrypted gp3 disks ~$0.01/h; **~$0.64/hour** if both `dev` and `prod` run simultaneously). Phase 1 runs `myidp-dev` only, tearing down `bootstrap/cluster/` between sessions (while keeping `bootstrap/foundation/`) to stretch credits across the 6–12 month window.
- **Account plan caveat:** Per `README.md`, confirm whether the Free plan can be extended from 6 to 12 months and whether it allows EKS; otherwise use the Paid plan with the pre-credit AWS Budgets alert (`$25/month` default, notifications at 50%/100% actual and 100% forecasted).
- **Tooling & licensing rule:** Prefer open-source or free-to-use tools:
  - Use `crossplane-contrib` AWS provider (not `upbound/` builds, which restrict older versions).
  - Do **not** use `ingress-nginx` (retired); add Envoy Gateway later if needed (use `kubectl port-forward` for now).
  - Use **SSM Parameter Store** standard `SecureString` parameters (free) instead of Secrets Manager ($0.40/secret/month).
  - Use **AWS-managed KMS keys** instead of customer-managed keys ($1/month each).
  - Run **Valkey** in-cluster instead of ElastiCache.
  - Self-host **ArgoCD** instead of EKS managed ArgoCD.
  - **Terraform CLI 1.6+** is BSL-licensed (free for internal/non-competing use).

## Repository Contents

### Existing Files

| Path | Purpose |
| --- | --- |
| `.gitignore` | Ignores `.terraform/`, `*.tfstate*`, `*.tfplan`, `crash.log`, `*.tfvars`, `backend.hcl`, and `.env`. |
| `README.md` | Master design doc: scope, initial decisions, end-to-end flow (0–8), layer-by-layer architecture, target repo topology, OPA 1.x Rego example + tests, failure modes, cost & licensing, 7-phase roadmap. |
| `network.md` | Network design: two-cluster VPC/subnet CIDR plan, routing, SGs/NACLs, VPC CNI prefix delegation & `enableNetworkPolicy`, starter `NetworkPolicy` YAML, platform component access, exposure rules. |
| `steps.md` | Step-by-step execution guide with verification checks: exact commands for Phase 1 (Bootstrap) and Phase 2 (GitOps); ordered task checklists for Phases 3–7. |
| `bootstrap/README.md` | Short Terraform runbook for `foundation/` and `cluster/` (workspaces `dev`, `prod`), session start/stop, IP updates, and switching AWS accounts. |
| `bootstrap/backend.hcl.example` | S3 backend config template (`bucket`, `region`, `profile`), shared by both Terraform stacks. |
| `bootstrap/scripts/create-state-bucket.sh` | One-time script creating the private, versioned S3 state bucket `myidp-tfstate-<account-id>` (public access blocked). |
| `bootstrap/scripts/update-my-ip.sh` | Detects current public IPv4 (or accepts `MY_CIDRS`), writes `bootstrap/cluster/my-ip.auto.tfvars`, and with `--apply` updates live EKS `publicAccessCidrs` (defaults to `myidp-dev`; set `CLUSTER_ENV=prod` for `myidp-prod`). |
| `bootstrap/foundation/` | Persistent Terraform stack (kept across sessions): `main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`, `terraform.tfvars.example`, `.terraform.lock.hcl`. |
| `bootstrap/cluster/` | Parameterized ephemeral Terraform stack (workspaces `dev` and `prod`, created/destroyed per session): `network.tf`, `eks.tf`, `iam.tf`, `argocd.tf`, `variables.tf`, `outputs.tf`, `versions.tf`, `dev.tfvars.example`, `prod.tfvars.example`, `.terraform.lock.hcl`. |

### Planned Directories (Not Yet Created)

- `backstage/` — Backstage app, Software Templates, `catalog-info.yaml`.
- `policies/opa/` — Rego policies and `opa test` unit tests.
- `policies/network/` — Kubernetes `NetworkPolicy` manifests synced by ArgoCD.
- `policies/kyverno/` — Admission policies (`ImageValidatingPolicy`, LB restrictions).
- `charts/service/` — Shared Helm chart for all services.
- `observability/` — Prometheus/Grafana values, shared dashboards, and alerts.
- `crossplane/` — XRDs, Compositions (`mode: Pipeline`), ProviderConfig, DeploymentRuntimeConfig.
- `infra-gitops/<env>/<service>/` — Environment-scoped Crossplane XRs.
- `apps-gitops/` — `clusters/<env>/root.yaml` (applied manually once per cluster), `platform/` (shared platform tools & observability), and `<env>/<service>/values.yaml` (config, image digest, app alerts/dashboard).

## Key Architectural Decisions

| Area | Decision (from `bootstrap/` & docs) |
| --- | --- |
| Region | `eu-north-1` (Stockholm) |
| Terraform | `>= 1.11`, S3 backend with native `use_lockfile = true` (no DynamoDB), `hashicorp/aws ~> 6.75`, `hashicorp/helm ~> 3.3`, `allowed_account_ids` safeguard |
| Persistent stack (`foundation/`) | ECR repos `myidp/<service>` (immutable, scan on push, keep 20 newest); GitHub OIDC provider (`token.actions.githubusercontent.com`) + per-service push roles; AWS Budgets `$25/month` pre-credit email alert |
| OIDC subject format | Uses numeric IDs (`repo:<owner>@<owner_id>/<repo>@<repo_id>:ref:refs/heads/main`) for GitHub repos created after July 15, 2026 |
| Ephemeral stack (`cluster/`) | Two isolated VPCs (`myidp-dev-vpc` `10.20.0.0/16`, `myidp-prod-vpc` `10.21.0.0/16`) via Terraform workspaces (`dev`, `prod`), 2 AZs each, **no NAT gateway**, free S3 Gateway Endpoint |
| Subnets | `dev`: public `10.20.0.0/20`, `10.20.16.0/20`, private (RDS) `10.20.128.0/24`, `10.20.129.0/24`. `prod`: public `10.21.0.0/20`, `10.21.16.0/20`, private (RDS) `10.21.128.0/24`, `10.21.129.0/24` |
| Security groups & NACLs | Default NACLs (allow all). VPC default SG emptied. Nodes: no inbound from internet. RDS SG (`myidp-<env>-database`): TCP 5432 from EKS cluster SG only |
| EKS clusters | `myidp-dev` and `myidp-prod` (Phase 1: `dev` only), Kubernetes `1.36`, `upgrade_policy.support_type = "STANDARD"` (avoids 6× extended support fee), auth mode `API`, private + current-IP-only public endpoint, service CIDR `172.20.0.0/16` (`dev`) / `172.21.0.0/16` (`prod`) |
| Nodes | Managed node group `default`: 2 × `m7i-flex.large` (`min=1, desired=2, max=3`), `AL2023_x86_64_STANDARD`, 30 GB encrypted `gp3`, IMDSv2 required with `http_put_response_hop_limit = 1` |
| EKS add-ons | Pre-node: `vpc-cni` (`enableNetworkPolicy = "true"`, `ENABLE_PREFIX_DELEGATION = "true"`, `WARM_PREFIX_TARGET = "1"`), `kube-proxy`, `eks-pod-identity-agent`. Post-node: `coredns`, `aws-ebs-csi-driver` (`hostNetwork = true`, Pod Identity) |
| Pod Identity roles | Per cluster (`myidp-<env>-*`): `ebs-csi` (`ebs-csi-controller-sa`), `external-secrets` (`external-secrets` ns/sa, read `/myidp/<env>/*` SSM params only), `crossplane` (`crossplane-system/provider-aws`, scoped to `myidp-<env>-app-*` only) |
| IAM guardrail | Each cluster's Crossplane can create/modify `myidp-<env>-app-*` IAM roles only with permissions boundary `myidp-<env>-boundary` attached (scoped to bucket + `/*` object actions on `myidp-<env>-app-*`) |
| ArgoCD | Installed per cluster by Terraform (`argo-cd` Helm chart `10.20.14`); Dex & notifications disabled; excludes `ProviderConfigUsage`; `controller.k8s.client.qps = "300"`. Everything else installed by ArgoCD via `apps-gitops/clusters/<env>/root.yaml` |
| Network isolation | Two separate clusters separate `dev` and `prod`. Inside each cluster, VPC CNI enforces `NetworkPolicy`: the app namespace (`dev` or `prod`) denies ingress by default, allows same-namespace and `monitoring` scrapes, and blocks DB subnet egress unless labelled `db-access=true`. Note EKS rule: Service port must equal container port |
| Stateful protection | Three layers: omit `Delete` from Crossplane `managementPolicies`, ArgoCD `Prune=false,Delete=false`, and RDS deletion protection |
| Naming & tags | Secrets `/myidp/<env>/<service>/<key>`; app AWS resources `myidp-<env>-app-*`; state bucket `myidp-tfstate-<account-id>`; default tags `Project`, `Environment`, `Owner`, `ManagedBy`, `Stack` |

## End-to-End Flow

0. **Bootstrap (Terraform):** `foundation/` once, `cluster/` per session; ArgoCD root app applied once per cluster.
1. **Scaffold (Backstage):** Developer selects a Service / Backing Resource / Retire template; Backstage creates the service repo and opens platform repo PRs.
2. **CI & Policy Gate (GitHub Actions + OPA):** PRs run tests, lint, and Conftest/Rego (after `helm template` rendering).
3. **Build, Scan, Push & Sign (ECR):** Merge to `main` assumes AWS role via OIDC (no static keys), builds, scans (Trivy + ECR basic scan), pushes `sha-<commit>`, and signs (Cosign).
4. **Promote (Digest PR):** Service CI uses a scoped GitHub App token (not `GITHUB_TOKEN`) to open a digest-only PR in `myIDP` (`dev`: auto-merge; `prod`: manual merge; never rebuilt).
5. **Infra Reconciliation (Crossplane):** Each cluster's ArgoCD syncs XRs (`mode: Pipeline` Compositions); Crossplane manages AWS resources (`myidp-<env>-app-*`).
6. **Workload Delivery (ArgoCD + ESO + Kyverno):** ArgoCD deploys by digest; ESO syncs SSM secrets per namespace; Kyverno `ImageValidatingPolicy` verifies signing workflow identity (`Audit` → `Deny`).
7. **Feedback:** Backstage status plugins, Prometheus metrics, Grafana dashboards (`kubectl port-forward`).
8. **Rollback & Retire:** Revert digest PR for rollback; Retire template opens removal PRs (data deletion is a separate reviewed step).

## Public Repo Security Rules

- Never run untrusted fork code under `pull_request_target`.
- Restrict OIDC trust policies to specific repo numeric IDs and `main` (or named environments).
- Pin third-party GitHub Actions by commit SHA.
- Require branch protection with OPA/Conftest checks and CODEOWNERS on policies and workflows.
- Write Rego rules using `object.get` with failing defaults (avoid silent bypass when fields are omitted) and test missing fields.
- Block `type: LoadBalancer` Services by default (public + ~$25/month).

## Roadmap Summary

| Phase | Scope | Status |
| --- | --- | --- |
| 1. Bootstrap | State bucket, `foundation/`, `cluster/`, verify teardown | Terraform & exact commands written (not yet run) |
| 2. GitOps | `root.yaml`, `dev`/`prod` namespaces, `NetworkPolicy` sync & drift test | Exact commands written (not yet run) |
| 3. First service | `hello-service`, OIDC ECR push, shared Helm chart, ApplicationSet, digest PRs | Tasks outlined; code not written |
| 4. Guardrails | OPA/Conftest required checks, CODEOWNERS, Cosign, Kyverno (`Audit` → `Deny`) | Tasks outlined; code not written |
| 5. Infrastructure | Crossplane + `crossplane-contrib` S3/RDS, ESO + SSM, teardown drill | Tasks outlined; code not written |
| 6. Observability | Prometheus + Grafana, ArgoCD/app scraping, shared dashboard & app alert | Tasks outlined; code not written |
| 7. Self-service | Backstage app, GitHub App, plugins, Service / Backing Resource / Retire templates | Tasks outlined; code not written |

## Open Items to Confirm

1. **AWS account plan & EKS eligibility:** The new AWS Free plan starts at 6 months (potentially extendable to 12 months — to confirm later). Verify plan extension and EKS availability before provisioning.
2. **Crossplane S3 IAM scope:** `bootstrap/cluster/iam.tf` grants `s3:*` on bucket-level ARNs (`arn:aws:s3:::myidp-<env>-app-*`). Add `/*` only if Crossplane itself manages objects inside buckets (app roles already receive both bucket and `/*` object ARNs via `myidp-<env>-boundary`). If `provider-aws-s3` needs `s3:ListAllMyBuckets` during reconciliation, add a narrowly scoped statement for that action on `*` during Phase 5.
3. **External documentation:** Architecture, Flow, Network, and Steps are also tracked as standard pages under the external Confluence parent page *Internal development platform*. Keep private workspace links out of this public repo.

## Working Conventions

- **Never mix Terraform and GitOps ownership** of the same resource.
- **Never run `terraform destroy` in `bootstrap/foundation/`** at the end of a session.
- **Select the right Terraform workspace (`dev` or `prod`) and `-var-file=<env>.tfvars`** for `bootstrap/cluster/`.
- **Before `terraform -chdir=bootstrap/cluster destroy -var-file=<env>.tfvars`**, delete ArgoCD apps/Crossplane resources (including retained AWS resources), PVCs, and any `LoadBalancer` Services, then verify zero leftover EKS/EC2/EBS/EIP/ELB/RDS resources in `eu-north-1`.
- **When changing public IP / VPN state**, run `bootstrap/scripts/update-my-ip.sh --apply` (add `CLUSTER_ENV=prod` for `myidp-prod`).
- **Keep this repo clean for public visibility** — verify `git diff` contains no account IDs, emails, keys, tokens, or `.tfvars`/`backend.hcl`/`*.tfplan` files before staging or committing.
