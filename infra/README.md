# Infrastructure

Terraform for the AWS account that runs Kasuwa Ledger. The application itself stays in
`deploy/`; this directory owns the state bucket, the backups bucket, the budget alarm and the
GitHub OIDC roles.

```
infra/
  bootstrap/            local-state stack, applied once by a human
  modules/github-oidc/  OIDC provider (optional) and the plan/deploy roles
```

## Apply order

1. **Bootstrap** creates the S3 state bucket, the S3 backups bucket, the monthly budget and the
   two GitHub OIDC roles. It uses local state because the state bucket does not exist yet.
2. Every later stack (`infra/envs/...`) uses the bootstrap state bucket as its S3 backend with
   S3-native locking (`use_lockfile = true`). The `kasuwa-plan` role already has the object
   permissions the lock file needs.

```powershell
cd infra\bootstrap
Copy-Item terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars
terraform init
terraform plan -out bootstrap.tfplan
terraform apply bootstrap.tfplan
terraform output
```

`terraform.tfvars` and `terraform.tfstate*` are gitignored. Keep a copy of
`infra/bootstrap/terraform.tfstate` somewhere safe: it is the only record of the bootstrap
resources and there is no remote lock or backup for it.

Both buckets and an OIDC provider created by this stack have `prevent_destroy`. `terraform
destroy` is expected to fail until those lifecycle blocks are removed deliberately.

## GitHub OIDC provider ownership

AWS permits exactly one OIDC provider per URL per account. The GitHub URL
(`https://token.actions.githubusercontent.com`) is commonly shared by every project in an
account.

- `create_oidc_provider = true` (default): this stack owns the provider.
- `create_oidc_provider = false`: the provider already exists (created by another project), and
  this stack reads it with a data source instead of creating a duplicate.

If the provider already exists and the variable is left at `true`, `terraform apply` fails with
`EntityAlreadyExists`. That failure is safe: nothing is modified or deleted. Set the variable to
`false` and re-apply.

The resource has `prevent_destroy`, so this stack can never delete a provider that another
project trusts. Treat `create_oidc_provider` as a one-time ownership decision; changing it from
`true` to `false` after creation is rejected rather than silently deleting the resource.

## Roles

| Role | Trust subject | Permissions |
|---|---|---|
| `kasuwa-plan` | `repo:<owner>/<repo>:pull_request` | AWS managed `ReadOnlyAccess`, plus read/write on the state bucket (Terraform lock + state) |
| `kasuwa-deploy` | `repo:<owner>/<repo>:environment:production` | `ssm:SendCommand` on `AWS-RunShellScript` and on instances tagged `Project=kasuwa-ledger`, plus command status reads and `ec2:DescribeInstances` |

Create the GitHub `production` environment with required reviewers before wiring the deploy
workflow. The environment subject is only issued for jobs that reference that environment.

The deploy role can only send commands to instances tagged `Project=kasuwa-ledger`. The
instance created by the later compute stack must carry that tag, or deploys will fail closed.

## Broad permissions

`ReadOnlyAccess` is account-wide, and the three command/instance read actions need
`Resource: "*"`. See `docs/known-limitations.md` for the exact reasoning, the state-write risk on
the plan role, and the fact that a budget notification is not a spending cap.

## Validation

```powershell
terraform fmt -recursive -check infra
cd infra\bootstrap
terraform init -backend=false
terraform validate
checkov -d ..\..\infra --config-file ..\..\infra\.checkov.yaml
```

`init -backend=false` downloads the provider and writes `.terraform.lock.hcl`; the lock file is
committed. No AWS credentials are needed for `validate`.
