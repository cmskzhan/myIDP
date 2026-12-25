# Bootstrap

Terraform for the base of the IDP. **Reference only so far: it has never been applied to an AWS account.**

| Folder | Creates | Lifetime |
| --- | --- | --- |
| `foundation/` | ECR repositories, GitHub OIDC access, budget alert | Kept |
| `cluster/` | VPC, EKS, nodes, IAM roles, ArgoCD (per environment via workspaces `dev`, `prod`) | Destroyed after each session |

The [step-by-step guide](../steps.md) is the long version.

## Before the first run

1. Create an AWS CLI profile called `myidp`.
2. Create the public service repo on GitHub. `foundation/` needs its numeric ID.
3. Run the commands below from `bootstrap/`.

```bash
./scripts/create-state-bucket.sh <account-id>

cp backend.hcl.example backend.hcl                                  # set the bucket name
cp foundation/terraform.tfvars.example foundation/terraform.tfvars  # replace all placeholders
cp cluster/dev.tfvars.example cluster/dev.tfvars                    # set the account ID
# cp cluster/prod.tfvars.example cluster/prod.tfvars                # when ready for prod

terraform -chdir=foundation init -backend-config=../backend.hcl
terraform -chdir=foundation plan -out=foundation.tfplan
terraform -chdir=foundation apply foundation.tfplan
```

The budget email in the example is a placeholder. Alerts are lost until it is a real address.

## Start a session

Billing starts here, at about **$0.32/hour per cluster** (~$0.64/hour if both `dev` and `prod` run at once). Phase 1 uses `dev` only.

```bash
./scripts/update-my-ip.sh

terraform -chdir=cluster init -backend-config=../backend.hcl        # first time only
terraform -chdir=cluster workspace select -or-create dev
terraform -chdir=cluster plan -var-file=dev.tfvars -out=dev.tfplan
terraform -chdir=cluster apply dev.tfplan

terraform -chdir=cluster output -raw kubeconfig_command             # run the command it prints
```

To build `myidp-prod`, select the `prod` workspace and pass `-var-file=prod.tfvars` instead.

## If your IP address changes

`kubectl` and Terraform stop connecting when your public IP changes. Update the running cluster with:

```bash
./scripts/update-my-ip.sh --apply                      # updates myidp-dev
CLUSTER_ENV=prod ./scripts/update-my-ip.sh --apply     # updates myidp-prod
```

If a VPN sends your traffic through several addresses, set them yourself: `MY_CIDRS="1.2.3.4/32,5.6.7.8/32" ./scripts/update-my-ip.sh --apply`.

## End a session

Terraform does not know about resources that Crossplane or Kubernetes created. Remove those first, or they stay behind and keep costing money.

1. Delete the ArgoCD Applications, then the Crossplane resources. Resources set to be retained must be deleted by hand in AWS.
2. Delete persistent volume claims (`kubectl get pvc -A`) and any `LoadBalancer` services.
3. Run `terraform -chdir=cluster workspace select dev && terraform -chdir=cluster destroy -var-file=dev.tfvars` (and repeat for `prod` if running).
4. In the AWS console, check `eu-north-1` for leftover RDS databases, EBS volumes and load balancers.

## Moving to another AWS account

Change the account ID and profile in `backend.hcl` and the `*.tfvars` files, then run `init` again with `-reconfigure`. Ensure the IAM principal has permissions to create IAM roles, OIDC providers, VPCs, and EKS clusters.
