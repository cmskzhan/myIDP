# Source this script so ~/.myidp.env and working directory stay in your shell:
#   source bootstrap/scripts/startlab.sh
#
# Do NOT use `set -e` here — sourcing it would close your terminal on error.

if [[ ! -f "${HOME}/.myidp.env" ]]; then
  echo "Error: ${HOME}/.myidp.env not found." >&2
  return 1
fi

# shellcheck disable=SC1091
source "${HOME}/.myidp.env"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
BOOTSTRAP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${BOOTSTRAP_DIR}" || return 1

./scripts/update-my-ip.sh || return 1
terraform -chdir=cluster workspace select -or-create dev || return 1
terraform -chdir=cluster plan -var-file=dev.tfvars -out=dev.tfplan || return 1
terraform -chdir=cluster apply dev.tfplan || return 1
aws eks update-kubeconfig --name myidp-dev --region eu-north-1 --profile myidp || return 1

echo "Lab environment ready (myidp-dev)."

# apply argoCD apps and verify they are healthy 
kubectl apply -f ../apps-gitops/clusters/dev/root.yaml
kubectl get applications -n argocd -o custom-columns="NAME:.metadata.name,HEALTH:.status.health.status,SYNC:.status.sync.status"

# get application details for helloworld-app
# kubectl get application helloworld-app -n argocd -o jsonpath='{.status.resources[*].{namespace,name,kind,status}}'
