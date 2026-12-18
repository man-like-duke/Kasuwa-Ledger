variable "aws_region" {
  description = "AWS region for the production stack. Must match the region filled into backend.tf."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.aws_region))
    error_message = "aws_region must contain only lowercase letters, digits and hyphens."
  }
}

variable "backups_bucket_name" {
  description = "Name of the backups S3 bucket created by infra/bootstrap (its backups_bucket_name output)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.backups_bucket_name))
    error_message = "backups_bucket_name must be a valid lowercase S3 bucket name."
  }
}

variable "domain_name" {
  description = "DuckDNS domain for the instance, for example kasuwa-ledger.duckdns.org."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.duckdns\\.org$", var.domain_name))
    error_message = "domain_name must be a lowercase DuckDNS subdomain ending in .duckdns.org, for example kasuwa-ledger.duckdns.org."
  }
}

variable "instance_name" {
  description = "Name tag and naming prefix for the production instance and associated resources."
  type        = string
  default     = "kasuwa-prod"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,47}$", var.instance_name))
    error_message = "instance_name must use only lowercase letters, digits and hyphens, start with a letter or digit, and be at most 48 characters."
  }
}

variable "instance_type" {
  description = "EC2 instance type for the production instance."
  type        = string
  default     = "t3.micro"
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

variable "vpc_cidr" {
  description = "IPv4 CIDR block for the production VPC."
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block."
  }
}

variable "public_subnet_cidr" {
  description = "IPv4 CIDR block for the single public subnet."
  type        = string
  default     = "10.0.1.0/24"

  validation {
    condition     = can(cidrhost(var.public_subnet_cidr, 0))
    error_message = "public_subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "ami_ssm_parameter" {
  description = "SSM public parameter that resolves the Ubuntu 24.04 LTS AMI ID."
  type        = string
  default     = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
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

variable "project_tag_value" {
  description = "Value of the Project tag on all resources. Must match the deploy role's SSM tag condition."
  type        = string
  default     = "kasuwa-ledger"
}
