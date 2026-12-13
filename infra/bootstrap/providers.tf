provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = var.project_tag_value
      ManagedBy = "terraform"
      Stack     = "kasuwa-bootstrap"
    }
  }
}

data "aws_caller_identity" "current" {}
