data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  github_oidc_url      = "https://token.actions.githubusercontent.com"
  github_oidc_audience = "sts.amazonaws.com"

  account_id       = data.aws_caller_identity.current.account_id
  region           = data.aws_region.current.region
  state_bucket_arn = "arn:aws:s3:::${var.state_bucket_name}"

  plan_role_name   = "kasuwa-plan"
  deploy_role_name = "kasuwa-deploy"

  # GitHub can issue immutable subject claims that embed the numeric owner and
  # repository IDs (repo:OWNER@OWNER_ID/REPO@REPO_ID:...). Repositories created
  # after the rollout use that format by default, and a trust policy written for
  # the classic `repo:OWNER/REPO:...` form then fails with AccessDenied. Supplying
  # both IDs switches the trust policies to the immutable form.
  immutable_subject = var.github_owner_id != "" && var.github_repository_id != ""
  repo_subject = (
    local.immutable_subject
    ? "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repo}@${var.github_repository_id}"
    : "repo:${var.github_owner}/${var.github_repo}"
  )

  # var.create_oidc_provider is an ownership decision, not a toggle to flip after the
  # fact: the resource has prevent_destroy, so changing true -> false is rejected
  # instead of deleting a provider that other projects may also trust.
  oidc_provider_arn = (
    var.create_oidc_provider
    ? aws_iam_openid_connect_provider.github[0].arn
    : data.aws_iam_openid_connect_provider.github[0].arn
  )
}

# AWS allows exactly one OIDC provider per URL per account. When another project
# already owns the GitHub provider, set create_oidc_provider = false and this stack
# reads it instead of trying to create a duplicate (which AWS rejects).
resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 1 : 0

  url            = local.github_oidc_url
  client_id_list = [local.github_oidc_audience]

  # Never let destroying this stack remove a provider that other projects trust.
  lifecycle {
    prevent_destroy = true
  }
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1

  url = local.github_oidc_url
}

# ------------------------------------------------------------------------- plan role
data "aws_iam_policy_document" "plan_assume_role" {
  statement {
    sid     = "GitHubPullRequestOIDC"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = [local.github_oidc_audience]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${local.repo_subject}:pull_request"]
    }
  }
}

resource "aws_iam_role" "plan" {
  name                 = local.plan_role_name
  description          = "Read-only access plus state bucket locking for Terraform plan on pull requests."
  assume_role_policy   = data.aws_iam_policy_document.plan_assume_role.json
  max_session_duration = 3600
}

# Deliberately broad: ReadOnlyAccess covers every service in the account, including
# resources that belong to other projects. See docs/known-limitations.md.
resource "aws_iam_role_policy_attachment" "plan_read_only" {
  role       = aws_iam_role.plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan_state_access" {
  statement {
    sid    = "StateBucketList"
    effect = "Allow"

    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
    ]

    resources = [local.state_bucket_arn]
  }

  statement {
    sid    = "StateObjectReadWrite"
    effect = "Allow"

    # PutObject creates terraform.tfstate.tflock and new state versions;
    # DeleteObject removes the lock when the run completes.
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
    ]

    resources = ["${local.state_bucket_arn}/*"]
  }
}

resource "aws_iam_role_policy" "plan_state_access" {
  name   = "state-bucket-access"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan_state_access.json
}

# ----------------------------------------------------------------------- deploy role
data "aws_iam_policy_document" "deploy_assume_role" {
  statement {
    sid     = "GitHubProductionEnvironmentOIDC"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = [local.github_oidc_audience]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${local.repo_subject}:environment:production"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  name                 = local.deploy_role_name
  description          = "Runs the production deploy command over SSM on instances tagged Project=${var.project_tag_value}."
  assume_role_policy   = data.aws_iam_policy_document.deploy_assume_role.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "SendShellDocument"
    effect    = "Allow"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${local.region}::document/AWS-RunShellScript"]
  }

  statement {
    sid       = "SendToProjectInstances"
    effect    = "Allow"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${local.region}:${local.account_id}:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Project"
      values   = [var.project_tag_value]
    }
  }

  # These actions do not support resource-level permissions in IAM. Resource "*" is
  # unavoidable: GetCommandInvocation reads command output, ListCommandInvocations
  # lists invocations, and DescribeInstances cannot be scoped by tag or instance.
  # GetCommandInvocation can therefore read output produced by other principals in
  # this account; a dedicated account is the only real isolation. Documented in
  # docs/known-limitations.md.
  statement {
    sid    = "CommandObservability"
    effect = "Allow"

    actions = [
      "ssm:GetCommandInvocation",
      "ssm:ListCommandInvocations",
      "ec2:DescribeInstances",
    ]

    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "deploy-over-ssm"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}
