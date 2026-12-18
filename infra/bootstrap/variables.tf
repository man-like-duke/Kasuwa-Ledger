variable "aws_region" {
  description = "Region for the state bucket, backups bucket and OIDC roles."
  type        = string
  default     = "us-east-1"
}

variable "bucket_prefix" {
  description = "Prefix for the state and backups bucket names. The account ID is appended so the globally unique names need no random suffix."
  type        = string
  default     = "kasuwa-ledger"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,28}[a-z0-9]$", var.bucket_prefix))
    error_message = "bucket_prefix must be 3-30 characters, use only lowercase letters, digits and hyphens, and start and end with an alphanumeric character."
  }
}

variable "github_owner" {
  description = "GitHub user or organisation that owns the repository allowed to assume the OIDC roles."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+$", var.github_owner))
    error_message = "github_owner must contain only letters, digits and hyphens."
  }
}

variable "github_repo" {
  description = "GitHub repository name (without the owner) allowed to assume the OIDC roles."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]+$", var.github_repo))
    error_message = "github_repo must contain only letters, digits, dots, underscores and hyphens."
  }
}

variable "github_owner_id" {
  description = "Numeric GitHub account ID of github_owner. Set together with github_repository_id to use GitHub's immutable OIDC subject format."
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

variable "create_oidc_provider" {
  description = "Create the GitHub OIDC provider. Set to false when the account already has one from another project; AWS allows only one provider per URL."
  type        = bool
  default     = true
}

variable "budget_limit_usd" {
  description = "Monthly AWS budget limit in USD."
  type        = number
  default     = 5

  validation {
    condition     = var.budget_limit_usd > 0
    error_message = "budget_limit_usd must be greater than zero."
  }
}

variable "budget_email" {
  description = "Email address that receives the 80% actual and 100% forecast budget notifications."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.budget_email))
    error_message = "budget_email must be a valid email address."
  }
}

variable "project_tag_value" {
  description = "Value of the Project tag used by the deploy role's EC2 tag condition."
  type        = string
  default     = "kasuwa-ledger"
}
