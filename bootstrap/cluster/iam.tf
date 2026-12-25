# --- Cluster and nodes --------------------------------------------------------------

resource "aws_iam_role" "cluster" {
  name = "${local.name}-cluster"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "eks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_iam_role" "node" {
  name = "${local.name}-node"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEKS_CNI_Policy",
    "AmazonEC2ContainerRegistryPullOnly",
  ])

  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/${each.value}"
}

# --- Pod Identity roles ---------------------------------------------------------------

resource "aws_iam_role" "pod" {
  for_each = toset(["ebs-csi", "external-secrets", "crossplane"])

  name = "${local.name}-${each.value}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Principal = { Service = "pods.eks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.aws_account_id }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.pod["ebs-csi"].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEBSCSIDriverPolicyV2"
}

# These links are inactive until the matching service accounts exist (roadmap step 5).
# The Crossplane provider needs a DeploymentRuntimeConfig that names its service
# account "provider-aws"; the default name is generated.
resource "aws_eks_pod_identity_association" "this" {
  for_each = {
    external-secrets = { namespace = "external-secrets", service_account = "external-secrets" }
    crossplane       = { namespace = "crossplane-system", service_account = "provider-aws" }
  }

  cluster_name    = aws_eks_cluster.this.name
  namespace       = each.value.namespace
  service_account = each.value.service_account
  role_arn        = aws_iam_role.pod[each.key].arn
}

# --- External Secrets: read /myidp/<env>/* from Parameter Store -------------------------

data "aws_iam_policy_document" "external_secrets" {
  statement {
    sid = "ReadProjectParameters"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
    ]
    resources = ["arn:aws:ssm:${var.region}:${var.aws_account_id}:parameter/${var.project}/${var.environment}/*"]
  }

  statement {
    sid       = "ListParameterNames"
    actions   = ["ssm:DescribeParameters"]
    resources = ["*"] # This action does not support resource limits.
  }
}

resource "aws_iam_role_policy" "external_secrets" {
  name   = "read-parameters"
  role   = aws_iam_role.pod["external-secrets"].id
  policy = data.aws_iam_policy_document.external_secrets.json
}

# --- Crossplane: manages only resources named myidp-<env>-app-* -------------------------

locals {
  app_prefix = "${local.name}-app-"
  app_roles  = "arn:aws:iam::${var.aws_account_id}:role/${local.app_prefix}*"
}

# The most that any role created by Crossplane can ever do.
data "aws_iam_policy_document" "app_boundary" {
  statement {
    sid = "AppBuckets"
    actions = [
      "s3:DeleteObject",
      "s3:GetObject",
      "s3:ListBucket",
      "s3:PutObject",
    ]
    resources = [
      "arn:aws:s3:::${local.app_prefix}*",
      "arn:aws:s3:::${local.app_prefix}*/*",
    ]
  }
}

resource "aws_iam_policy" "app_boundary" {
  name        = "${local.name}-boundary"
  description = "Permissions boundary for roles created by Crossplane in ${var.environment}"
  policy      = data.aws_iam_policy_document.app_boundary.json
}

data "aws_iam_policy_document" "crossplane" {
  # Bucket-level ARN covers bucket lifecycle and configuration. Add /* only if
  # Crossplane itself manages objects inside buckets (app roles already have /*
  # via app_boundary).
  statement {
    sid       = "AppBuckets"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::${local.app_prefix}*"]
  }

  statement {
    sid = "AppDatabases"
    actions = [
      "rds:AddTagsToResource",
      "rds:CreateDBInstance",
      "rds:DeleteDBInstance",
      "rds:ListTagsForResource",
      "rds:ModifyDBInstance",
      "rds:RebootDBInstance",
      "rds:RemoveTagsFromResource",
    ]
    resources = [
      "arn:aws:rds:${var.region}:${var.aws_account_id}:db:${local.app_prefix}*",
      "arn:aws:rds:${var.region}:${var.aws_account_id}:snapshot:${local.app_prefix}*",
      "arn:aws:rds:${var.region}:${var.aws_account_id}:subgrp:${aws_db_subnet_group.this.name}",
      "arn:aws:rds:${var.region}:${var.aws_account_id}:pg:default.*",
      "arn:aws:rds:${var.region}:${var.aws_account_id}:og:default:*",
    ]
  }

  statement {
    sid = "Lookups"
    actions = [
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSubnets",
      "ec2:DescribeVpcs",
      "rds:Describe*",
    ]
    resources = ["*"]
  }

  # A new account needs this once, for its first RDS database.
  statement {
    sid       = "RdsServiceRole"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${var.aws_account_id}:role/aws-service-role/rds.amazonaws.com/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["rds.amazonaws.com"]
    }
  }

  # Roles can only be created or given permissions while the boundary is attached.
  # Nothing here allows removing the boundary or editing its policy.
  statement {
    sid = "AppRolesWithBoundary"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRolePolicy",
      "iam:PutRolePermissionsBoundary",
      "iam:PutRolePolicy",
    ]
    resources = [local.app_roles]

    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.app_boundary.arn]
    }
  }

  statement {
    sid = "AppRoleUpkeep"
    actions = [
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:ListRolePolicies",
      "iam:ListRoleTags",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:UpdateRole",
    ]
    resources = [local.app_roles]
  }
}

resource "aws_iam_role_policy" "crossplane" {
  name   = "manage-app-resources"
  role   = aws_iam_role.pod["crossplane"].id
  policy = data.aws_iam_policy_document.crossplane.json
}
