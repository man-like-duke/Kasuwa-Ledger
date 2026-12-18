variable "instance_name" {
  description = "Name tag and prefix for the instance role, profile and SSM instance."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,47}$", var.instance_name))
    error_message = "instance_name must use only lowercase letters, digits and hyphens, start with a letter or digit, and be at most 48 characters."
  }
}

variable "ami_ssm_parameter" {
  description = "SSM public parameter that resolves the Ubuntu 24.04 LTS AMI ID."
  type        = string
  default     = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

variable "instance_type" {
  description = "EC2 instance type."
  type        = string
  default     = "t3.micro"
}

variable "subnet_id" {
  description = "ID of the public subnet in which to launch the instance."
  type        = string
}

variable "security_group_ids" {
  description = "Security group IDs attached to the instance."
  type        = list(string)
}

variable "backups_bucket_name" {
  description = "S3 bucket the instance may list, read and write for backups. No other bucket is accessible."
  type        = string
}

variable "domain_name" {
  description = "DuckDNS domain for the instance, for example kasuwa-ledger.duckdns.org."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.duckdns\\.org$", var.domain_name))
    error_message = "domain_name must be a lowercase DuckDNS subdomain ending in .duckdns.org, for example kasuwa-ledger.duckdns.org."
  }
}

variable "duckdns_parameter_name" {
  description = "SSM SecureString parameter that stores the DuckDNS API token."
  type        = string
  default     = "/kasuwa/duckdns_token"

  validation {
    condition     = can(regex("^/kasuwa/[A-Za-z0-9_./-]+$", var.duckdns_parameter_name))
    error_message = "duckdns_parameter_name must be under /kasuwa/ and contain only letters, digits, underscores, dots, slashes and hyphens."
  }
}

variable "root_volume_size_gb" {
  description = "Size of the encrypted gp3 root volume in GiB."
  type        = number
  default     = 16

  validation {
    condition     = var.root_volume_size_gb >= 8
    error_message = "root_volume_size_gb must be at least 8 GiB."
  }
}

variable "project_tag_value" {
  description = "Value of the Project tag on the instance and volumes. The deploy role targets instances by this tag."
  type        = string
  default     = "kasuwa-ledger"
}
