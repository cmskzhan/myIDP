# Setup an IDP in AWS

## Creating an internal development platform

The architecture treats Backstage as the self-service front door, GitHub Actions + OPA as the shift-left verification and artifact-signing boundary, and EKS + ArgoCD + Crossplane as a declarative GitOps control plane for both workloads and AWS infrastructure.

### Scope & Assumptions

- **Purpose:** conceptual proof only, not production.
- **Source control:** public repository. No secrets, account details, API keys, etc.
- **AWS:** `eu-north-1` and two EKS clusters, `myidp-dev` and `myidp-prod`, in a new AWS account with free/promotional credits (6 months initially, potentially extendable to 12 months — to confirm). Phase 1 runs only the `dev` cluster, torn down between sessions to control cost.
- **Status:** design and reference code only. Nothing is implemented or deployed yet.
- **Cost rule:** Preferrably open source or free to use tools. EKS and a small AWS budget are accepted; see [Cost & Licensing](#5-cost--licensing).

### Initial Decisions

These are the defaults in [`bootstrap/`](bootstrap/README.md). See [Network Design](network.md) for routing, pod and service networking, and network policies.

| Area | Decision |
| --- | --- |
| Region | `eu-north-1` (Stockholm) |
| VPC | `myidp-dev-vpc` (`10.20.0.0/16`) and `myidp-prod-vpc` (`10.21.0.0/16`), two Availability Zones each, no NAT gateway |
| Public subnets (nodes) | `10.20.0.0/20`, `10.20.16.0/20` (`dev`); `10.21.0.0/20`, `10.21.16.0/20` (`prod`) |
| Private subnets (RDS) | `10.20.128.0/24`, `10.20.129.0/24` (`dev`); `10.21.128.0/24`, `10.21.129.0/24` (`prod`), no internet route |
| Kubernetes service range | `172.20.0.0/16` (`dev`); `172.21.0.0/16` (`prod`) |
| Network ACLs | AWS default (allow all); security groups control access |
| Security groups | Nodes: nothing inbound from the internet. RDS: port 5432 from nodes only |
| EKS clusters | `myidp-dev` and `myidp-prod` (Phase 1: `dev` only), Kubernetes 1.36, 2 × `m7i-flex.large`, 30 GB disk each |
| Cluster API access | Private, plus public from your current IP only, set by [`update-my-ip.sh`](bootstrap/scripts/update-my-ip.sh) |
| Network policies | Enforced by the VPC CNI; app namespaces (`dev` on `myidp-dev`, `prod` on `myidp-prod`) deny incoming traffic from other namespaces |
| Platform namespaces | `argocd`, `crossplane-system`, `kyverno`, `external-secrets`, `monitoring`, `backstage` |
| App namespaces | `dev` (on `myidp-dev`), `prod` (on `myidp-prod`) |
| ECR repositories | `myidp/<service>` |
| Secrets path | `/myidp/<env>/<service>/<key>` (each cluster can read only its own `<env>`) |
| App AWS resources | Names start with `myidp-<env>-app-`; each cluster's Crossplane cannot touch anything else |
| State bucket | `myidp-tfstate-<account-id>` |
| Tags | `Project`, `Environment`, `Owner`, `ManagedBy`, `Stack` |
| Budget alert | $25/month, counted before credits |

**Why there is no NAT gateway.** A NAT gateway is needed only when something in a private subnet must reach the internet. Nodes are in public subnets and use the free internet gateway; inbound internet traffic is blocked by their security group. The private subnets hold only RDS, which needs no outbound internet access. Traffic between nodes and RDS stays inside the VPC.

Moving nodes to private subnets would be better for production. One NAT gateway would add about $0.04/hour (about $1.60 for 40 hours, $30/month if always on), plus a fee per GB.

The subnets are destroyed with the cluster. An RDS instance that is still there blocks `terraform destroy`, so delete it first.

## 1. End-to-End Flow

```mermaid
flowchart TD
    dev([Developer])
    bs["1. Backstage<br/>Software Templates"]

    subgraph github["GitHub"]
        svc["Service repo"]
        ci["2. Application CI<br/>tests, lint, OPA"]
        build["3. Build, scan, push, sign<br/>GitHub Actions with OIDC"]
        digest["4. Digest PR<br/>dev: auto-merge<br/>prod: manual merge"]
        infrapr["Platform repo PR<br/>XRs and ArgoCD manifests"]
        gate["2. Infra CI<br/>OPA / Conftest"]
        platform["Platform repo<br/>main branch"]
    end

    tf["0. Terraform bootstrap<br/>VPC, EKS, ECR, OIDC, IAM, ArgoCD"]
    ecr[("Amazon ECR<br/>image and signature")]

    subgraph eks["EKS cluster (myidp-dev / myidp-prod)"]
        argo["ArgoCD"]
        xp["5. Crossplane"]
        kyv{"6. Kyverno<br/>signed by our workflow?"}
        eso["External Secrets Operator"]
        app["Application workload"]
        obs["7. Feedback<br/>Prometheus, Grafana,<br/>status in Backstage"]
    end

    ssm[("SSM Parameter Store")]
    aws[("AWS resources<br/>RDS, S3, IAM")]

    dev -->|picks a template| bs
    bs -->|creates| svc
    dev -->|pushes code| svc
    bs -->|opens| infrapr
    svc -->|pull request| ci
    ci -->|merge to main| build
    build -->|push| ecr
    build -->|opens| digest
    infrapr --> gate
    gate -->|review and merge| platform
    digest -->|checks pass, merge| platform
    platform -->|sync| argo
    tf -.->|creates| eks
    argo -->|applies XRs| xp
    argo -->|deploys by digest| kyv
    ecr -.->|signature| kyv
    xp -->|reconciles| aws
    kyv -->|admits| app
    ssm --> eso
    eso -->|secrets| app
    app -->|connects| aws
    app -.->|metrics and health| obs
```

The numbers match the steps below. Step 8 (rollback and retire) is left out of the diagram to keep it readable.

0. **Bootstrap (Terraform, run by hand):** Creates the VPC, EKS cluster (`myidp-dev` or `myidp-prod`), ECR repositories, GitHub OIDC provider, and IAM roles, then installs ArgoCD. A per-cluster ArgoCD root app installs everything else from Git. Crossplane never manages the cluster it runs on.
1. **Scaffold (Backstage):** Developers pick an app or infra Software Template. Backstage creates the service repo and opens PRs in the platform repo for infrastructure (Crossplane composite resources) and deployment (ArgoCD manifests).
2. **CI & Policy Gate (GitHub Actions + OPA):** Pull requests run unit tests, lint, and OPA (via Conftest / Rego) against Kubernetes manifests, Crossplane XRs, and CI/workflow metadata.
3. **Build, Scan, Push & Sign (ECR):** On merge to main, Actions authenticates via OIDC (no static AWS keys), builds an immutable digest-tagged image, scans it, pushes to Amazon ECR, and attaches provenance/signatures (e.g., Cosign/SLSA).
4. **Promote (digest PR):** Application CI opens a PR in the platform repo that updates only the image digest.
   - **dev:** merges automatically once the required checks pass.
   - **prod:** a second PR carries the same digest and is merged by hand. Images are never rebuilt for prod.
5. **Infra Reconciliation (Crossplane on EKS):** ArgoCD syncs Crossplane XR manifests (using mode: Pipeline / Composition Functions on current Crossplane v2.x releases); Crossplane reconciles AWS resources (RDS, S3, IAM) via Pod Identity/IRSA.
6. **Workload Delivery (ArgoCD on EKS):** ArgoCD deploys the app referencing the ECR digest, wiring runtime config/secrets via External Secrets Operator. Kyverno admits only images signed by our own workflow.
7. **Feedback:** Backstage shows sync status and workload health; Prometheus and Grafana provide metrics.
8. **Rollback & Retire:**
   - **Rollback:** revert the digest PR.
   - **Retire:** a Backstage template opens the removal PRs. Deleting stored data is a separate, reviewed step.

**Startup order:** within one ArgoCD Application, sync waves and XR health checks hold the app back until its database is ready. Sync waves do not order separate Applications, so apps must also retry their connections.

### Which CI does what

| Pipeline | Runs on | Opens a PR? | Who applies the change |
| --- | --- | --- | --- |
| Application CI | Service repo | Yes, the digest PR | ArgoCD, after merge |
| Infra CI | Platform repo, Crossplane XRs | No, it validates PRs from people or Backstage | ArgoCD, after merge |
| Terraform checks | Platform repo, `bootstrap/` | No | You, with `terraform plan` and `apply` |

Application CI needs to write to another repo, which the built-in `GITHUB_TOKEN` cannot do. It uses a GitHub App token that lasts one hour and is limited to the platform repo. Backstage uses a separate GitHub App with its own permissions.

## 2. Layer-by-Layer Design

### A. Bootstrap (Terraform)

- **Two stacks:** `foundation/` holds what must survive (ECR, GitHub OIDC access, budget alert). `cluster/` is a parameterized stack deployed via Terraform workspaces (`dev`, `prod`) into separate VPCs and EKS clusters (`myidp-dev`, `myidp-prod`) that can be destroyed after each session. See the [runbook](bootstrap/README.md).
- **State:** Keep it in a private, versioned S3 bucket, created once before the first run. Use Terraform 1.11+ with S3 locking; DynamoDB-based locking is deprecated.

  ```hcl
  terraform {
    required_version = ">= 1.11"
    backend "s3" {
      bucket       = "myidp-tfstate-<account-id>"
      key          = "cluster/terraform.tfstate" # or foundation/
      region       = "eu-north-1"
      use_lockfile = true
    }
  }
  ```

- **Ownership boundary:** Terraform owns the network, cluster, and base IAM. Crossplane owns resources that belong to a service. Nothing is managed by both.
- **Teardown:** Delete Crossplane-managed AWS resources before running `terraform destroy`; otherwise they stay behind and keep costing money. Resources set to be retained must be deleted by hand.

### B. Backstage (App & Infra Scaffolding)

- **Golden Path Templates:** Split templates into Service (creates the service repo with runtime and CI, and opens a platform repo PR with a `values.yaml` per environment for the shared Helm chart) and Backing Resource (Postgres, queue, bucket) so teams can compose without duplicating boilerplate. Add a Retire Service template.
- **Catalog & Ownership:** Auto-register Component, API, Resource, and Group entities with `spec.system` and on-call annotations.
- **Guardrailed Inputs:** Constrain instance classes, regions, and data-classification enums in template parameters—then still re-verify in OPA so PR edits cannot bypass limits.
- **Developer Feedback:** Use the ArgoCD and Kubernetes plugins so developers can see their deployment without cluster access.

### C. GitHub Actions + OPA (Policy & Supply Chain)

- **Two Enforcement Points:**
  - **Pre-merge (Conftest + Rego):** Enforce tagging standards, private-only DB flags, encryption, approved base images, and resource quotas on Crossplane XRs and K8s YAML. Render charts with `helm template` first, because OPA must check the final YAML, not the values.
  - **Admission / Cluster-side (Kyverno):** Catch out-of-band `kubectl` edits, and verify image signatures with an `ImageValidatingPolicy` that checks the signing workflow's identity. Start in `Audit`, then switch to `Deny`. Do not write new policies with the legacy `ClusterPolicy` type.
- **ECR Publishing Rules:** Tag with `sha-<commit>` + semver/release tags, enforce ECR immutability, scan on push, and promote environments by updating the image digest in the platform repo.
- **Public Repo Safety:**
  - Never run code from forks under `pull_request_target`.
  - Limit the AWS role's trust policy to a specific repo and the `main` branch or a named environment. Repos created after July 15, 2026 have [numeric IDs in the OIDC subject](https://docs.github.com/en/actions/reference/security/oidc), so a trust policy using names alone is rejected.
  - Pin third-party actions by commit SHA.
  - Require CODEOWNERS review for policies and workflows.

### D. EKS + ArgoCD + Crossplane (CD & Control Plane)

- **Control Plane Isolation:** Run Crossplane and ArgoCD in dedicated namespaces with strict RBAC so app teams can only create scoped XRs/namespaces. A dedicated management cluster is a later step for multi-cluster fleets.
- **Crossplane Permissions:** Limit the provider's IAM role to the services in use, and require a permissions boundary on every role it creates. Without one, Crossplane could create an admin role.
- **Crossplane Packages:** Use the community `crossplane-contrib` AWS provider, and install only the service providers you need.
- **ArgoCD + Crossplane Tuning:**
  - Annotation-based resource tracking is the default from ArgoCD 3.0; set `application.resourceTrackingMethod: annotation` only on older versions.
  - Exclude noisy transient objects like `ProviderConfigUsage`.
  - Use ArgoCD 3.1+ for built-in Crossplane health checks.
  - Raise `ARGOCD_K8S_CLIENT_QPS` (e.g., `300`) when managing many Crossplane CRDs.
  - Use sync waves (e.g., `-1` root apps, `0` providers/XRDs, `1` ProviderConfig/RBAC, `2+` XRs and workloads).
- **Composition Model:** Prefer Crossplane XRDs + Compositions (`mode: Pipeline`) with versioned Functions over raw provider manifests so platform teams can evolve underlying AWS APIs without breaking app PRs.
- **Secrets:** Store them in SSM Parameter Store as standard `SecureString` parameters and sync them with External Secrets Operator. Crossplane v2 composite resources no longer publish connection secrets themselves; the composition must create one explicitly, in the app's own namespace.
- **Protecting Stateful Resources:** Apply all three to databases and buckets where supported:
  - Crossplane `managementPolicies: ["Create", "Observe", "Update", "LateInitialize"]`, which leaves out `Delete`.
  - ArgoCD annotation `argocd.argoproj.io/sync-options: Prune=false,Delete=false` on the XR.
  - RDS deletion protection.

## 3. Reference Repo Topology & Policy Snippet

There is one platform repo, plus one repo per service.

- **Platform repo:** this repo (`myIDP`), shown as `platform/` below. Only `bootstrap/` and the docs exist so far; later roadmap phases add the other folders.
- **Service repo:** one app's code and its CI (test, lint, build, scan, push, sign, open the digest PR). None exists yet.

**The rule:** if it goes into the image, it lives in the service repo. If it is applied to the cluster, it lives in the platform repo. ArgoCD deploys only from the platform repo.

For example, with `hello-service`:

| What | File or folder | Repo |
| --- | --- | --- |
| Code that reads `GREETING` and exposes `/metrics` | `src/` | Service |
| How the image is built | `Dockerfile` | Service |
| `GREETING` value, replicas, image digest | `apps-gitops/<env>/hello-service/values.yaml` | Platform |
| The app's own alerts and dashboard | Same `values.yaml` | Platform |
| Deployment and Service templates, shared by all services | `charts/service/` | Platform |
| Prometheus and Grafana settings, shared dashboards and alerts | `observability/` | Platform |

**How many PRs a change needs:**

| Change | Service repo | Platform repo |
| --- | --- | --- |
| Change an existing setting | None | 1 |
| Change code only | 1 | Digest PRs only, opened by CI |
| Add a new setting that the code must read | 1 for the code | 1 for the value, plus the digest PRs |

For a new setting, merge the value first or give the code a default, so the order does not matter.

```text
platform/                       # Platform repo
├── bootstrap/
│   ├── foundation/             # Terraform, kept: ECR, OIDC, budget
│   ├── cluster/                # Terraform, per session: VPC, EKS, IAM, ArgoCD
│   └── scripts/                # State bucket, IP address update
├── backstage/                  # Backstage app, templates, catalog-info.yaml
├── policies/
│   ├── opa/                    # Rego rules + tests (xr_security.rego, k8s_baseline.rego)
│   ├── network/                # NetworkPolicy files, synced by ArgoCD
│   └── kyverno/                # Admission policies, image signature checks
├── charts/
│   └── service/                # Helm chart shared by every service
├── observability/              # Prometheus and Grafana values, shared dashboards and alerts
├── crossplane/                 # XRDs, Compositions, provider config
├── infra-gitops/               # Crossplane XRs (env-scoped)
│   └── <env>/<service>/
└── apps-gitops/                # ArgoCD Applications / ApplicationSets + digests
    ├── clusters/
    │   └── <env>/
    │       ├── root.yaml       # Root app for myidp-<env>, applied by hand once per cluster
    │       └── ...             # Cluster-scoped apps (namespaces, network policies, app sets)
    ├── platform/               # Shared platform tools and observability manifests
    └── <env>/<service>/
        └── values.yaml         # Settings, image digest, the app's alerts and dashboard

<service>/                      # One repo per service
├── src/
├── Dockerfile
├── catalog-info.yaml
└── .github/workflows/cicd.yml
```

`policies/opa/xr_security.rego` (OPA 1.x syntax). Omitted fields are denied; a plain `input.spec.storageEncrypted != true` would silently allow them.

```rego
package platform.crossplane.rds

allowed_classes := {"db.t4g.micro", "db.t4g.small"}

is_postgres if input.kind == "XPostgreSQLInstance"

# object.get supplies a failing default, so an omitted field is denied, not skipped.
deny contains msg if {
  is_postgres
  object.get(input, ["spec", "storageEncrypted"], false) != true
  msg := "RDS/PostgreSQL composite resources must enable storage encryption"
}

deny contains msg if {
  is_postgres
  class := object.get(input, ["spec", "instanceClass"], "<missing>")
  not class in allowed_classes
  msg := sprintf("Disallowed instance class: %v", [class])
}
```

`policies/opa/xr_security_test.rego`, run with `opa test policies/opa`:

```rego
package platform.crossplane.rds_test

import data.platform.crossplane.rds

xr(spec) := {"kind": "XPostgreSQLInstance", "spec": spec}

test_valid if count(rds.deny) == 0 with input as xr({"storageEncrypted": true, "instanceClass": "db.t4g.micro"})
test_unencrypted if count(rds.deny) == 1 with input as xr({"storageEncrypted": false, "instanceClass": "db.t4g.micro"})
test_missing_encryption if count(rds.deny) == 1 with input as xr({"instanceClass": "db.t4g.micro"})
test_bad_class if count(rds.deny) == 1 with input as xr({"storageEncrypted": true, "instanceClass": "db.m5.large"})
test_missing_class if count(rds.deny) == 1 with input as xr({"storageEncrypted": true})
test_missing_spec if count(rds.deny) == 2 with input as {"kind": "XPostgreSQLInstance"}
```

## 4. Critical Failure Modes & Mitigations

| Failure Mode | Why It Happens | Mitigation |
| --- | --- | --- |
| ArgoCD / Crossplane sync loops | Mutating webhooks or status fields trigger endless diffs. | Ignore volatile status/metadata fields in ArgoCD; use server-side apply & health checks. |
| Destructive infra rollbacks | Reverting a GitOps commit deletes an XR and cascades to stateful AWS resources. | Leave `Delete` out of `managementPolicies`, set ArgoCD `Prune=false,Delete=false`, and enable RDS deletion protection; separate PR review gates for `infra-gitops/`. |
| Policy drift via direct PRs | Engineers edit YAML after Backstage scaffolding to bypass UI defaults. | Make OPA/Conftest a required GitHub branch-protection check on all repos, not just Backstage-generated ones. |
| Policy bypass via omitted fields | A Rego rule that reads a missing field is undefined, so it denies nothing. | Read fields with `object.get` and a failing default; test missing fields. |
| Secret sprawl | Connection secrets leak across namespaces. | Store credentials in SSM Parameter Store and sync with ESO, using a SecretStore scoped to each namespace rather than broad cluster secrets. |
| Unsigned or foreign images run | Images are signed, but nothing checks the signature. | Verify the signing workflow's identity at admission with Kyverno. |
| IAM privilege escalation | Crossplane can create IAM roles more powerful than its own. | Require a permissions boundary, enforced in the provider role's IAM policy. |
| Malicious fork PR | Public repos accept PRs from anyone. | No secrets or AWS access for fork PRs; restrict the OIDC trust policy; pin actions by SHA. |
| Surprise AWS bill | The cluster is left running, or resources remain after teardown. | AWS Budgets alert, a teardown checklist, and tags on every resource. |

## 5. Cost & Licensing

**Not everything is free.** The tools have no licence cost, but several AWS items besides EKS are billed. Prices below are for `eu-north-1`, taken from the AWS public price list in December 2026 where available.

### Tools

| Licence | Tools |
| --- | --- |
| Open source (Apache-2.0) | Backstage, ArgoCD, Crossplane and its community AWS provider, OPA, Conftest, Kyverno, External Secrets Operator, Cosign, Trivy, Prometheus, Envoy Gateway |
| Open source (other) | Grafana (AGPL-3.0), Valkey (BSD-3-Clause) |
| Free to use, not open source | Terraform CLI 1.6+ (Business Source License). It restricts paid products that compete with Terraform's commercial versions, which this project is not. |

- **Crossplane AWS provider:** the `upbound/` builds [restrict older versions](https://docs.upbound.io/manuals/packages/policies/) without a subscription, so use `crossplane-contrib`.
- **ingress-nginx:** do not use it; it is [retired](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/).

### Services

| Item | Free? | PoC choice |
| --- | --- | --- |
| [GitHub Actions and branch protection](https://docs.github.com/en/get-started/learning-about-github/githubs-plans) | Yes, for public repos | Standard runners only |
| [EKS control plane](https://aws.amazon.com/eks/pricing/) | No: $0.10/hour, or $0.60/hour in extended support | Stay on a version in standard support |
| Nodes and disks | No: $0.102/hour per node | 2 × `m7i-flex.large` |
| [Public IPv4](https://aws.amazon.com/vpc/pricing/) | No: $0.005/hour each | One per node |
| [NAT gateway](https://aws.amazon.com/vpc/pricing/) | No: $0.046/hour + data | Skip: nodes in public subnets with no inbound internet access |
| [Load balancer](https://aws.amazon.com/elasticloadbalancing/pricing/) | No: about $25/month with its two public IPs, plus usage | Skip: use `kubectl port-forward`; add Envoy Gateway later |
| [ECR private](https://aws.amazon.com/ecr/pricing/) | 500 MB/month for the first year | Lifecycle rule to expire old images; basic scanning plus Trivy |
| [Secrets Manager](https://aws.amazon.com/secrets-manager/pricing/) | No: $0.40/secret/month | Use [SSM Parameter Store](https://aws.amazon.com/systems-manager/pricing/) standard parameters, which are free |
| [KMS](https://aws.amazon.com/kms/pricing/) | Customer keys are $1/month each | Use AWS managed keys |
| [RDS](https://aws.amazon.com/rds/postgresql/pricing/) | Assume no: $0.016/hour + storage | `db.t4g.micro`, only while testing |
| Redis (ElastiCache) | Assume no | Run Valkey in the cluster |
| [EKS managed ArgoCD](https://aws.amazon.com/eks/pricing/) | No: hourly fee | Self-host ArgoCD |

### Estimate

About **$0.32/hour per cluster** without RDS (about **$0.64/hour** if both `dev` and `prod` run at the same time): control plane $0.10, two nodes $0.20, public IPs $0.01, and disks about $0.01.

| Usage (single cluster) | Approximate cost |
| --- | --- |
| 40 hours/month | $13/month |
| Always on | $234/month |
| $25 budget | 78 hours |
| $100 of AWS credits | 310 hours |

**Account plan:** new accounts get $100 in credits. Up to $100 more is [earned by completing activities](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans-activities.html), not paid out after a waiting period. The [Free plan](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/free-tier-plans.html) normally runs for six months (potentially extendable to 12 months — to be confirmed) or until credits run out, and it is unconfirmed whether it allows EKS. Confirm the plan terms or use the Paid plan with the pre-credit budget alert.

## 6. Roadmap

Build one working path first, then automate it. **Follow the [step-by-step guide](steps.md)** for the exact commands and checks.

1. **Bootstrap:** Terraform state, VPC, EKS, ECR, OIDC, budget alert. Prove that teardown works.
2. **GitOps:** ArgoCD and the root app.
3. **First service:** CI to ECR, digest PR, running in `dev`, then promoted to `prod`.
4. **Guardrails:** Conftest as a required check, image signing, Kyverno in `Audit` and then `Deny`.
5. **Infrastructure:** Crossplane with an S3 bucket first, then RDS.
6. **Observability:** Prometheus and Grafana.
7. **Self-service:** Backstage last, once the path it automates works by hand.

**Later, beyond the PoC:** separate management cluster, multi-AZ, backup and restore drills, SSO, progressive delivery (Argo Rollouts), cost reporting (OpenCost), and DORA metrics.
