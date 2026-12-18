variable "name" {
  description = "Name prefix for the security group."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]*$", var.name))
    error_message = "name must use only lowercase letters, digits and hyphens, and start with a letter or digit."
  }
}

variable "vpc_id" {
  description = "ID of the VPC that owns the security group."
  type        = string
}

variable "project_tag_value" {
  description = "Value of the Project tag applied to the security group."
  type        = string
  default     = "kasuwa-ledger"
}
