output "instance_id" {
  description = "ID of the production EC2 instance."
  value       = aws_instance.this.id
}

output "public_ip" {
  description = "Public IPv4 address of the production instance."
  value       = aws_instance.this.public_ip
}

output "public_dns" {
  description = "Public DNS name of the production instance."
  value       = aws_instance.this.public_dns
}
