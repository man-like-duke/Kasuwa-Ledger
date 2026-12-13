output "plan_role_arn" {
  description = "ARN of the role assumed by Terraform plan jobs."
  value       = aws_iam_role.plan.arn
}

output "deploy_role_arn" {
  description = "ARN of the role assumed by production deploys."
  value       = aws_iam_role.deploy.arn
}

output "oidc_provider_arn" {
  description = "ARN of the GitHub OIDC provider, created here or reused from the account."
  value       = local.oidc_provider_arn
}
