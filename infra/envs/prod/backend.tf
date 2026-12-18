terraform {
  backend "s3" {
    bucket       = "REPLACE_WITH_STATE_BUCKET_NAME"
    key          = "prod/terraform.tfstate"
    region       = "REPLACE_WITH_REGION"
    encrypt      = true
    use_lockfile = true
  }
}
