output "kubeconfig_command" {
  description = "Run this to connect kubectl to the cluster."
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.this.name} --region ${var.region} --profile ${var.aws_profile}"
}

output "argocd_ui_command" {
  description = "Run this, then open https://localhost:8080."
  value       = "kubectl port-forward -n argocd svc/argocd-server 8080:443"
}

output "database_subnet_group" {
  value = aws_db_subnet_group.this.name
}

output "database_security_group_id" {
  value = aws_security_group.database.id
}

output "app_permissions_boundary_arn" {
  description = "Every IAM role created by a Crossplane Composition must use this boundary."
  value       = aws_iam_policy.app_boundary.arn
}
