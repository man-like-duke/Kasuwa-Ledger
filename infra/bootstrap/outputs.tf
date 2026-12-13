output "state_bucket_name" {
  description = "S3 bucket that stores Terraform state for every stack."
  value       = aws_s3_bucket.state.bucket
}

output "backups_bucket_name" {
  description = "S3 bucket that receives the daily PostgreSQL dumps."
  value       = aws_s3_bucket.backups.bucket
}

output "plan_role_arn" {
  description = "Role assumed by Terraform plan jobs on pull requests."
  value       = module.github_oidc.plan_role_arn
}

output "deploy_role_arn" {
  description = "Role assumed by deploys to the production GitHub environment."
  value       = module.github_oidc.deploy_role_arn
}

output "aws_region" {
  description = "Region all bootstrap resources were created in."
  value       = var.aws_region
}
