variable "environment" {
  description = "Cluster environment (dev or prod)."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "project" {
  description = "Name prefix for all resources."
  type        = string
  default     = "myidp"
}

variable "owner" {
  description = "Value of the Owner tag."
  type        = string
  default     = "platform"
}

variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "aws_profile" {
  description = "AWS CLI profile. Kept separate from other profiles."
  type        = string
  default     = "myidp"
}

variable "aws_account_id" {
  description = "Account to deploy into. Terraform stops if the credentials belong to another one."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be 12 digits."
  }
}

variable "api_allowed_cidrs" {
  description = "Addresses that may reach the public cluster API. Written by scripts/update-my-ip.sh."
  type        = list(string)

  validation {
    condition = length(var.api_allowed_cidrs) > 0 && alltrue([
      for c in var.api_allowed_cidrs : can(cidrhost(c, 0)) && !endswith(c, "/0")
    ])
    error_message = "Give at least one valid CIDR, and do not open the API to the whole internet."
  }
}

# --- Network --------------------------------------------------------------------

variable "vpc_cidr" {
  description = "VPC CIDR block. Must not overlap between dev and prod clusters."
  type        = string
  default     = "10.20.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Node subnets, one per Availability Zone."
  type        = list(string)
  default     = ["10.20.0.0/20", "10.20.16.0/20"]
}

variable "database_subnet_cidrs" {
  description = "RDS subnets with no internet route, one per Availability Zone."
  type        = list(string)
  default     = ["10.20.128.0/24", "10.20.129.0/24"]
}

variable "service_cidr" {
  description = "Kubernetes service range. Must not overlap the VPC or the other cluster."
  type        = string
  default     = "172.20.0.0/16"
}

# --- Cluster --------------------------------------------------------------------

variable "kubernetes_version" {
  description = "Keep this in EKS standard support; extended support costs six times more."
  type        = string
  default     = "1.36"
}

variable "node_instance_type" {
  type    = string
  default = "m7i-flex.large"
}

variable "node_count" {
  type    = number
  default = 2
}

variable "node_disk_gb" {
  type    = number
  default = 30
}

variable "argocd_chart_version" {
  type    = string
  default = "10.20.14"
}
