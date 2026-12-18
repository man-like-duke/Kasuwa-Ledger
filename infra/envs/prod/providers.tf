provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project_tag_value
      ManagedBy   = "terraform"
      Stack       = "kasuwa-prod"
      Environment = "production"
    }
  }
}
