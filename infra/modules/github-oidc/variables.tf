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

variable "github_owner_id" {
  description = "Numeric GitHub account ID of github_owner. Set together with github_repository_id to use GitHub's immutable OIDC subject format (repo:OWNER@ID/REPO@ID:...), which survives renames and transfers."
  type        = string
  default     = ""

  validation {
    condition     = var.github_owner_id == "" || can(regex("^[0-9]+$", var.github_owner_id))
    error_message = "github_owner_id must be empty or contain only digits."
  }
}

variable "github_repository_id" {
  description = "Numeric GitHub repository ID of github_repo. Set together with github_owner_id to use GitHub's immutable OIDC subject format."
  type        = string
  default     = ""

  validation {
    condition     = var.github_repository_id == "" || can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "github_repository_id must be empty or contain only digits."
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
