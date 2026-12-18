output "security_group_id" {
  description = "ID of the internet-facing web security group."
  value       = aws_security_group.web.id
}
