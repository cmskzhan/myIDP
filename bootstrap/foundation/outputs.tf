output "ecr_repository_urls" {
  value = { for name, repo in aws_ecr_repository.service : name => repo.repository_url }
}

output "github_role_arns" {
  description = "Use as role-to-assume in each service's GitHub Actions workflow."
  value       = { for name, role in aws_iam_role.github_ecr_push : name => role.arn }
}
