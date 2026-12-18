data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}

data "aws_ssm_parameter" "ubuntu_ami" {
  name            = var.ami_ssm_parameter
  with_decryption = false
}

# The account's AWS-managed key for SSM SecureString parameters. The instance role is
# allowed to decrypt with this key only through the SSM service; no other KMS key is usable.
data "aws_kms_alias" "ssm" {
  name = "alias/aws/ssm"
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  partition  = data.aws_partition.current.partition

  backups_bucket_arn = "arn:${local.partition}:s3:::${var.backups_bucket_name}"

  common_tags = {
    Name    = var.instance_name
    Project = var.project_tag_value
  }
}

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    sid     = "EC2InstanceAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name                 = "${var.instance_name}-ssm-role"
  description          = "EC2 instance role for ${var.instance_name}: SSM management, /kasuwa/* parameters and backups bucket access."
  assume_role_policy   = data.aws_iam_policy_document.ec2_assume_role.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "instance_minimum" {
  statement {
    sid       = "ReadKasuwaParameters"
    effect    = "Allow"
    actions   = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    resources = ["arn:${local.partition}:ssm:${local.region}:${local.account_id}:parameter/kasuwa/*"]
  }

  statement {
    sid       = "DecryptKasuwaSecureStrings"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [data.aws_kms_alias.ssm.target_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${local.region}.amazonaws.com"]
    }
  }

  statement {
    sid       = "ListBackupsBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [local.backups_bucket_arn]
  }

  statement {
    sid       = "ReadWriteBackups"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${local.backups_bucket_arn}/*"]
  }
}

resource "aws_iam_role_policy" "instance_minimum" {
  name   = "instance-minimum"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.instance_minimum.json
}

resource "aws_iam_instance_profile" "instance" {
  name = "${var.instance_name}-instance-profile"
  role = aws_iam_role.instance.name
}

resource "aws_instance" "this" {
  ami                    = data.aws_ssm_parameter.ubuntu_ami.value
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = var.security_group_ids

  # The subnet does not assign public IPs implicitly; the instance opts in explicitly.
  associate_public_ip_address = true

  iam_instance_profile = aws_iam_instance_profile.instance.name

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_size           = var.root_volume_size_gb
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true

    tags = local.common_tags
  }

  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    aws_region             = local.region
    domain_name            = var.domain_name
    duckdns_parameter_name = var.duckdns_parameter_name
    duckdns_subdomain      = trimsuffix(var.domain_name, ".duckdns.org")
  })

  # Changing the rendered cloud-init replaces the instance instead of leaving a half-applied boot.
  user_data_replace_on_change = true

  tags = local.common_tags
}
