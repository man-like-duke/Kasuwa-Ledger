# Public web entry point. Only HTTP and HTTPS are reachable from the internet.
# SSH is intentionally absent: administration and deploys go through SSM Session Manager.
resource "aws_security_group" "web" {
  name        = "${var.name}-web"
  description = "Public HTTP/HTTPS ingress for ${var.name}; no SSH, all outbound traffic allowed."

  vpc_id = var.vpc_id

  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS from anywhere"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Required for Docker Hub, GitHub, DuckDNS, AWS APIs and OS package updates.
  egress {
    description = "All outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.name}-web"
    Project = var.project_tag_value
  }
}
