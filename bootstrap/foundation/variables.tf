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
  description = "AWS CLI profile. Kept separate from any company profiles."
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

variable "github_owner" {
  description = "GitHub user or organisation that owns the service repos."
  type        = string
}

variable "github_owner_id" {
  description = "Numeric ID of the GitHub owner."
  type        = number
}

variable "services" {
  description = "Services that publish images, keyed by service name. repo_id is the numeric GitHub repository ID."
  type = map(object({
    repo    = string
    repo_id = number
  }))
}

variable "budget_limit_usd" {
  type    = number
  default = 25
}

variable "budget_email" {
  description = "Receives budget alerts. Must be a real mailbox, or the alerts are lost."
  type        = string
}
