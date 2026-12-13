variable "github_owner" {
  description = "GitHub user or organisation that owns the repository allowed to assume the roles."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+$", var.github_owner))
    error_message = "github_owner must contain only letters, digits and hyphens."
  }
}

variable "github_repo" {
  description = "GitHub repository name (without the owner) allowed to assume the roles."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]+$", var.github_repo))
    error_message = "github_repo must contain only letters, digits, dots, underscores and hyphens."
  }
}

variable "state_bucket_name" {
  description = "Name of the S3 bucket that stores Terraform state."
  type        = string
}

variable "create_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set to false to reuse an existing provider owned by another project."
  type        = bool
  default     = true
}

variable "project_tag_value" {
  description = "Value of the Project tag that gates ssm:SendCommand on EC2 instances."
  type        = string
  default     = "kasuwa-ledger"
}
