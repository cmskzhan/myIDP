# Terraform installs ArgoCD only. ArgoCD then installs everything else from Git,
# through a per-cluster root app added in roadmap step 2, once the platform repo exists.

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true

  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = var.argocd_chart_version
  timeout    = 600

  values = [yamlencode({
    # Not needed for a single-user PoC: SSO and notifications.
    dex           = { enabled = false }
    notifications = { enabled = false }

    configs = {
      cm = {
        # Added to the chart's default exclusions, not replacing them.
        resourceExclusionsAdditional = [{
          apiGroups = ["*"]
          kinds     = ["ProviderConfigUsage"]
          clusters  = ["*"]
        }]
      }

      # Crossplane adds many resource types, which needs more API requests.
      # Sets ARGOCD_K8S_CLIENT_QPS on the application controller.
      params = {
        "controller.k8s.client.qps" = "300"
      }
    }
  })]

  depends_on = [
    aws_eks_node_group.this,
    aws_eks_addon.coredns,
  ]
}
