# Network Design

How traffic moves in the IDP: the VPC, subnets, routing, security groups, the Kubernetes networks and network policies. The parameterized Terraform is in [`bootstrap/cluster/`](bootstrap/cluster/network.tf), creating two isolated clusters (`myidp-dev` and `myidp-prod`) with non-overlapping address ranges. Phase 1 builds `myidp-dev` only. **Nothing has been deployed yet.**

## 1. Overview

```mermaid
flowchart TB
    net([Internet])
    you([Your laptop])

    subgraph aws["AWS account, eu-north-1"]
        cp["EKS control plane<br/>in an AWS-managed VPC"]

        subgraph vpc["VPC 10.20.0.0/16 (dev) or 10.21.0.0/16 (prod)"]
            igw["Internet gateway"]
            s3ep["S3 gateway endpoint"]

            subgraph pub["Public subnets, two zones"]
                nodes["Worker nodes and pods<br/>plus control plane interfaces"]
            end

            subgraph priv["Private subnets, two zones"]
                rds[("RDS PostgreSQL")]
            end
        end

        s3[("S3")]
    end

    you -->|"HTTPS, your IP only"| cp
    cp <-->|network interfaces| nodes
    nodes <-->|outbound and replies| igw
    igw <--> net
    nodes -->|port 5432| rds
    nodes --> s3ep --> s3
```

## 2. Address Plan

| Network | `myidp-dev` | `myidp-prod` | Used by | Exists in |
| --- | --- | --- | --- | --- |
| VPC | `10.20.0.0/16` | `10.21.0.0/16` | Everything in AWS for that cluster | AWS |
| Public subnet 1 | `10.20.0.0/20` | `10.21.0.0/20` | Nodes, pods, control plane interfaces | First zone |
| Public subnet 2 | `10.20.16.0/20` | `10.21.16.0/20` | Nodes, pods, control plane interfaces | Second zone |
| Private subnet 1 | `10.20.128.0/24` | `10.21.128.0/24` | RDS | First zone |
| Private subnet 2 | `10.20.129.0/24` | `10.21.129.0/24` | RDS | Second zone |
| Kubernetes services | `172.20.0.0/16` | `172.21.0.0/16` | Service virtual IPs | Inside the cluster only |

- Ranges do not overlap between `dev` and `prod` (leaving the door open for VPC peering later if ever needed).
- A `/20` has 4,091 usable addresses and a `/24` has 251. AWS reserves five in each subnet.
- Two zones are required by both EKS and RDS, even for a single database.
- The service range must not overlap the VPC, and cannot change after the cluster is created.

## 3. Public and Private Subnets

A subnet is **public** if its route table has a route to the internet gateway. That is the only difference.

| | Public | Private |
| --- | --- | --- |
| Route to internet | Yes | No |
| Public IP on launch | Yes | No |
| Contains | Nodes and pods | RDS only |

Databases that run inside the cluster, such as Backstage's Postgres and Valkey, are pods, so they are in the public subnets.

**No NAT gateway.** It is needed only when something in a private subnet must reach the internet, and RDS does not. For production, nodes would move to private subnets behind NAT. One gateway adds about $0.04/hour (about $30/month if always on), plus a fee per GB.

## 4. Routing Tables

Every route table has a `local` route for the whole VPC, added by AWS. It is why nodes can reach the database without any extra route.

| Route table | Destination | Target |
| --- | --- | --- |
| `myidp-<env>-public` | VPC CIDR (`10.20.0.0/16` or `10.21.0.0/16`) | `local` |
| | `0.0.0.0/0` | Internet gateway |
| | S3 address list | S3 gateway endpoint (free) |
| `myidp-<env>-database` | VPC CIDR | `local` |

The S3 endpoint keeps image layer downloads inside AWS, since ECR stores layers in S3.

## 5. Security Groups and Network ACLs

A route gives a path; a security group gives permission. Security groups are **stateful**: replies are allowed automatically.

| Security group | Attached to | Inbound | Outbound |
| --- | --- | --- | --- |
| EKS cluster group (created by EKS) | Nodes, pods, control plane interfaces | Only from itself | All |
| `myidp-<env>-database` | RDS | TCP 5432 from the cluster group | None needed |
| VPC default | Nothing | All rules removed | All rules removed |

**Network ACLs** stay at the AWS default (allow all). They are stateless, so custom rules would need return ports opened by hand, for little benefit here.

## 6. Traffic Paths

| From | To | Allowed? | How |
| --- | --- | --- | --- |
| Internet | Nodes or pods | No | No inbound rule |
| Internet | RDS | No | No route and no rule |
| Nodes and pods | Internet (GitHub, image registries) | Yes | Internet gateway, using the node's public IP |
| Pods | Pods | Yes, unless a network policy blocks it | Pod IPs inside the VPC |
| Pods | RDS | Yes, unless a network policy blocks it | `local` route and port 5432 |
| Your laptop | Cluster API | Your IP only | Public API endpoint |
| Nodes | Cluster API | Yes | Private endpoint, inside the VPC |

**When your IP changes,** run `./scripts/update-my-ip.sh --apply` from [`bootstrap/`](bootstrap/README.md) (add `CLUSTER_ENV=prod` to update `myidp-prod`).

## 7. Pod and Service Networking

**Pods** get real VPC addresses from the node's subnet, through the Amazon VPC CNI. Pods talk to each other directly, with no overlay network. Prefix delegation hands each node blocks of 16 addresses, which allows up to 110 pods per node.

**Services** give a group of pods one stable virtual IP and name. The IP comes from `172.20.0.0/16`. It appears in no VPC route table: each node translates it to a real pod IP.

| Address or name | What it is |
| --- | --- |
| `172.20.0.1` | The Kubernetes API, as seen from pods |
| `172.20.0.10` | Cluster DNS (CoreDNS) |
| `<service>.<namespace>.svc.cluster.local` | A Service's DNS name, for example `web.dev` for short |

**The control plane** is run by AWS in its own VPC. It places network interfaces in the public subnets to reach the nodes.

**No service mesh.** Istio is not needed for pods to communicate. Add one later only if you need encryption with a verified identity between services (mTLS) or traffic splitting.

## 8. Network Policies

By default every pod can reach every other pod. `dev` and `prod` are already separated into **two clusters** (`myidp-dev` and `myidp-prod`), so network policies isolate namespaces *within* each cluster (for example, keeping `dev` or `prod` apps separated from `backstage`, `monitoring`, or other namespaces).

### Terraform once, Git for every change

| Task | Tool | When |
| --- | --- | --- |
| Turn enforcement on (`enableNetworkPolicy` on the VPC CNI add-on) | Terraform, in [`eks.tf`](bootstrap/cluster/eks.tf) | Once, when the cluster is built |
| Add, change or remove a policy | Git pull request, synced by ArgoCD | Any time, **no `terraform apply`** |
| Block the traffic | VPC CNI agent on each node | Continuously |

The EKS control plane only stores policy objects. ArgoCD, which runs on the nodes, delivers them from Git. Terraform is outside GitOps because it builds the cluster that GitOps runs on.

The cluster is destroyed after each session, so each new one needs `terraform apply`. ArgoCD then restores the policies from Git, once its root app exists (roadmap step 2).

### Starter policies

These go in `policies/network/` in the platform repo (`dev.yaml` synced only to `myidp-dev`, `prod.yaml` synced only to `myidp-prod`). They are shown for `dev`; repeat them for `prod` with `namespace: prod` and the `prod` DB subnets (`10.21.128.0/24`, `10.21.129.0/24`).

```yaml
# 1. Nothing may connect into dev unless another rule allows it.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: default-deny-ingress, namespace: dev }
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
# 2. Pods in dev may talk to each other.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: allow-same-namespace, namespace: dev }
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {}
---
# 3. Prometheus may collect metrics.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: allow-monitoring, namespace: dev }
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels: { kubernetes.io/metadata.name: monitoring }
---
# 4. Only pods labelled db-access=true may reach the database subnets.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: block-database-by-default, namespace: dev }
spec:
  podSelector:
    matchExpressions:
      - { key: db-access, operator: NotIn, values: ["true"] }
  policyTypes: [Egress]
  egress:
    - to:
        - ipBlock:
            cidr: 0.0.0.0/0
            except: [10.20.128.0/24, 10.20.129.0/24]
        - namespaceSelector: {}
```

### Rules to remember

- **Policies only add access.** There is no "deny" rule in a `NetworkPolicy`, so one broad allow reopens everything. The OPA check on pull requests should reject broad rules.
- **Anyone who can set the label gets database access.** The OPA check should also control which apps may use `db-access: "true"`. The database password is still required.
- **Service port must equal container port** for Services that policies apply to. This is an [EKS limit](https://docs.aws.amazon.com/eks/latest/userguide/cni-network-policy.html).
- **Pods created by hand** are grouped by the name before the last hyphen, and may share rules. Pods from Deployments are not a problem.
- **New pods are briefly unrestricted** while their rules load. A [strict mode](https://docs.aws.amazon.com/eks/latest/userguide/cni-network-policy-configure.html) closes this gap but needs rules for every connection.
- **Only Linux nodes** enforce policies, not Fargate or Windows.

### Check it works on the cluster

With an app listening on Service `web` in `dev` (on `myidp-dev`), a request from another namespace such as `other` should time out:

```bash
kubectl create namespace other
kubectl run probe -n other --rm -i --restart=Never --image=busybox:1.37 -- wget -qO- -T 3 http://web.dev:8080
kubectl delete namespace other
```

The same probe with `-n dev` should succeed.

## 9. Platform Component Access

### Images and ECR

The **running Backstage app does not need access to ECR.** Its image is pushed by CI and pulled by the node, like any other service.

| Who | Does what | Path | Permission |
| --- | --- | --- | --- |
| GitHub Actions | Pushes the Backstage image to `myidp/backstage` | Internet to ECR | OIDC role for the platform repo |
| Node | Pulls the image before starting the pod | Internet gateway to ECR; image layers through the S3 endpoint | Node role (pull only) |
| Backstage pod | Nothing | None | None |

- Network policies do not affect image pulls, because the node does the pulling, not the pod.
- To create the repository and CI role, add a `backstage` entry to `services` in `bootstrap/foundation/terraform.tfvars`, with the platform repo's name and ID. This is a Terraform change.
- If you later add a Backstage plugin that lists ECR images, the pod will need its own read-only IAM role through Pod Identity.

### Backstage connections

| Backstage connects to | How |
| --- | --- |
| GitHub | Internet gateway |
| ArgoCD | `argocd-server.argocd` inside the cluster |
| Kubernetes API | `172.20.0.1`, with a read-only service account |
| Its Postgres | Inside the `backstage` namespace |

No policy blocks these, because only each cluster's app namespace (`dev` on `myidp-dev`, `prod` on `myidp-prod`) denies incoming traffic. You reach Backstage itself with `kubectl port-forward`.

### Prometheus metrics

Prometheus **pulls** metrics: it connects to each target, and the reply is allowed automatically.

| Target | Allowed by |
| --- | --- |
| App pods in `dev` and `prod` | Starter policy 3, `allow-monitoring`, which you need in both namespaces |
| ArgoCD | ArgoCD's own policies, which accept the metrics port from any namespace |
| Node metrics and kubelet | The cluster security group; network policies do not cover processes on the node's network |
| Kubernetes API server | The API endpoint |

- **Without policy 3, scraping `dev` and `prod` fails.** It allows every port from `monitoring`; add a `ports` list to narrow it.
- AWS runs the scheduler, controller manager and etcd, so turn off the default scrape jobs for them.
- ArgoCD needs its metrics Services switched on in its Helm values before Prometheus can find them.
- Open Grafana with `kubectl port-forward`.

### Policies that come with Helm charts

Charts can install their own network policies, and these are now enforced too. The ArgoCD chart adds four: its server accepts any connection, while Redis and the repo server accept only ArgoCD components (plus metrics). Check a chart's policies when something cannot connect.

## 10. Exposing an App

Nothing is reachable from the internet by default.

| Option | Reachable by | Cost |
| --- | --- | --- |
| `kubectl port-forward svc/<name> 8080:<port> -n <namespace>` | Only you | Free |
| Load balancer | The internet | About $0.034/hour with its two public IPs, plus usage (about $25/month if always on) |

- A Service of `type: LoadBalancer` is **open to the whole internet by default**. Block it with a Kyverno policy unless approved.
- An ALB needs the AWS Load Balancer Controller, which the Terraform does not install yet. Without it, you get a Classic load balancer.
- Delete load balancers before `terraform destroy`, or they keep billing and can block the destroy.

## 11. What to Change Where

| Change | Where |
| --- | --- |
| VPC, subnets, routes, security groups, service range | Terraform, `bootstrap/cluster/` |
| Turning network policy enforcement on or off | Terraform, `eks.tf` |
| Network policies, Services, app exposure | Git, synced by ArgoCD |
| Your IP address for API access | `scripts/update-my-ip.sh` |
