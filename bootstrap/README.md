# Bootstrap

Terraform for the base of the IDP. **Reference only so far: it has never been applied to an AWS account.**

| Folder | Creates | Lifetime |
| --- | --- | --- |
| `foundation/` | ECR repositories, GitHub OIDC access, budget alert | Kept |
| `cluster/` | VPC, EKS, nodes, IAM roles, ArgoCD | Destroyed after each session |

## Before the first run

1. Create an AWS CLI profile called `myidp` for the personal account. Use a user or role other than root, and turn on MFA for root.
2. Create the GitHub service repo. `foundation/` needs its numeric ID.
3. Run the commands below from `bootstrap/`.

```bash
./scripts/create-state-bucket.sh <account-id>

cp backend.hcl.example backend.hcl                                  # set the bucket name
cp foundation/terraform.tfvars.example foundation/terraform.tfvars  # replace all placeholders
cp cluster/terraform.tfvars.example cluster/terraform.tfvars        # set the account ID

terraform -chdir=foundation init -backend-config=../backend.hcl
terraform -chdir=foundation plan -out=foundation.tfplan
terraform -chdir=foundation apply foundation.tfplan
```

The budget email in the example is a placeholder. Alerts are lost until it is a real address.

## Start a session

Billing starts here, at about $0.32/hour.

```bash
./scripts/update-my-ip.sh

terraform -chdir=cluster init -backend-config=../backend.hcl        # first time only
terraform -chdir=cluster plan -out=cluster.tfplan
terraform -chdir=cluster apply cluster.tfplan

terraform -chdir=cluster output -raw kubeconfig_command             # run the command it prints
```

## If your IP address changes

`kubectl` and Terraform stop connecting when your public IP changes. Update the running cluster with:

```bash
./scripts/update-my-ip.sh --apply
```

If a VPN sends your traffic through several addresses, set them yourself: `MY_CIDRS="1.2.3.4/32,5.6.7.8/32" ./scripts/update-my-ip.sh --apply`.

## End a session

Terraform does not know about resources that Crossplane or Kubernetes created. Remove those first, or they stay behind and keep costing money.

1. Delete the ArgoCD Applications, then the Crossplane resources. Resources set to be retained must be deleted by hand in AWS.
2. Delete persistent volume claims (`kubectl get pvc -A`) and any `LoadBalancer` services.
3. Run `terraform -chdir=cluster destroy`.
4. In the AWS console, check `eu-north-1` for leftover RDS databases, EBS volumes and load balancers.

## Moving to another AWS account

Change the account ID and profile in `backend.hcl` and both `terraform.tfvars` files, then run `init` again with `-reconfigure`. Company accounts often restrict creating IAM roles, OIDC providers and VPCs, so check those permissions first. A company-owned account must also not trust a personal public repo without approval.
