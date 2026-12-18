module "github_oidc" {
  source = "../modules/github-oidc"

  github_owner         = var.github_owner
  github_repo          = var.github_repo
  github_owner_id      = var.github_owner_id
  github_repository_id = var.github_repository_id
  state_bucket_name    = aws_s3_bucket.state.bucket
  create_oidc_provider = var.create_oidc_provider
  project_tag_value    = var.project_tag_value
}
