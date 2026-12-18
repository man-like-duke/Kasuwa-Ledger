# Infrastructure

Terraform for the AWS account that runs Kasuwa Ledger. The application itself stays in
`deploy/`; this directory owns the state and backups buckets, the budget alarm, the GitHub
OIDC roles, and the production network, security group and EC2 instance.

```
infra/
  bootstrap/            local-state stack applied once: buckets, budget, OIDC roles
  modules/github-oidc/  OIDC provider (optional) and the plan/deploy roles
  modules/network/      one VPC, one public subnet in one AZ, IGW, public route table
  modules/security/     port 80/443 ingress, no SSH, all outbound traffic
  modules/compute/      Ubuntu 24.04 instance, instance role, cloud-init template
  envs/prod/            production stack: S3 backend plus the network/security/compute modules
```

## Apply order

1. **Bootstrap** creates the S3 state bucket, the S3 backups bucket, the monthly budget and the
   two GitHub OIDC roles. It uses local state because the state bucket does not exist yet.
2. **Production** uses the bootstrap state bucket as its S3 backend with S3-native locking
   (`use_lockfile = true`). The `kasuwa-plan` role already has the object permissions the lock
   file needs.

### 1. Bootstrap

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

Save `state_bucket_name` and `backups_bucket_name` from the outputs for the production stack.

### 2. Production

Before applying, create the SSM parameters under `/kasuwa/`. Cloud-init reads
`/kasuwa/duckdns_token` immediately; the deploy workflow needs `/kasuwa/db_password` and
`/kasuwa/secret_key` later. Values are SecureStrings created by hand, never committed.

Fill the two placeholders in `infra/envs/prod/backend.tf` manually; backend blocks cannot read
variables:

| Placeholder | Value |
|---|---|
| `REPLACE_WITH_STATE_BUCKET_NAME` | bootstrap `state_bucket_name` output |
| `REPLACE_WITH_REGION` | region of the state bucket, matching `aws_region` (default `us-east-1`) |

Then copy the variables example and fill the two required inputs:

```powershell
cd infra\envs\prod
Copy-Item terraform.tfvars.example terraform.tfvars
# fill backups_bucket_name (bootstrap output) and domain_name (your DuckDNS name)
terraform init
terraform plan -out prod.tfplan
terraform apply prod.tfplan
terraform output
```

Required `terraform.tfvars` values:

- `backups_bucket_name` — bootstrap `backups_bucket_name` output.
- `domain_name` — lowercase DuckDNS name, for example `kasuwa-ledger.duckdns.org`.

All other variables have defaults; see `terraform.tfvars.example`. `aws_region` must match the
region filled into `backend.tf`. `terraform.tfvars` and `.tfplan` files are gitignored.

Outputs:

| Output | Meaning |
|---|---|
| `instance_id` | EC2 instance ID used as the SSM target |
| `public_ip` | Current public IPv4 address (no EIP; use the DuckDNS name for traffic) |
| `public_dns` | AWS public DNS name of the instance |

### Production architecture

- **Network** (`modules/network`): one VPC, one public subnet pinned to the first AZ suffix `a`
  in the configured region, an internet gateway and a public route table. No NAT gateway, no
  private subnets. The VPC default security group is emptied. `map_public_ip_on_launch` is
  `false`; the instance opts into a public IP explicitly.
- **Security** (`modules/security`): one security group allowing inbound TCP 80 and 443 from
  `0.0.0.0/0` and all outbound traffic. Port 22 is absent and no key pair is created.
- **Compute** (`modules/compute`): Ubuntu 24.04 LTS AMI resolved from the Canonical SSM public
  parameter, `t3.micro` by default, IMDSv2 required, encrypted gp3 root volume (16 GiB,
  `delete_on_termination = true`), and tags including `Project = kasuwa-ledger` (used by the
  deploy role's SSM condition). No `aws_eip` resource exists anywhere.
- **Instance role**: `AmazonSSMManagedInstanceCore` plus one inline policy limited to:
  `ssm:GetParameter`/`ssm:GetParameters` on `/kasuwa/*`; `kms:Decrypt` on the AWS-managed
  `alias/aws/ssm` key restricted with `kms:ViaService = ssm.<region>.amazonaws.com`; and
  `s3:ListBucket`, `s3:GetObject`, `s3:PutObject` on the backups bucket only. No delete or
  wildcard bucket permissions.

### Cloud-init decisions

`modules/compute/cloud-init.yaml.tftpl` runs once on first boot and never starts the app.

- **Swap**: creates a 2 GiB `/swapfile`, adds it to `/etc/fstab`, writes
  `/etc/sysctl.d/99-kasuwa-swap.conf` with `vm.swappiness=10`, and applies it immediately.
- **Docker**: installed from Docker's official apt repository (`docker-ce`, CLI, containerd,
  buildx and Compose v2 plugins). The official repository is used instead of `docker.io` for
  the official Compose v2 plugin and current engine; the trade-off is a third-party apt key
  and repository managed outside Ubuntu's archive.
- **AWS CLI v2**: installed with the official installer to `/usr/local/bin/aws` rather than
  snap. This avoids a first-boot snapd seeding delay and is deterministic, but
  unattended-upgrades does not update it.
- **Packages**: `nginx`, `certbot`, `python3-certbot-nginx`, `git`, `jq`, `unzip`, `curl`,
  `ca-certificates` and `unattended-upgrades`.
- **SSM agent**: verifies the preinstalled `amazon-ssm-agent` unit (package or snap unit),
  enables it and waits for it to become active; cloud-init fails loudly if no unit exists.
- **Directories**: `/opt/kasuwa`, `/var/www/certbot` and
  `/var/lib/node_exporter/textfile_collector`.
- **DuckDNS**: `/usr/local/bin/kasuwa-duckdns-update.sh` reads
  `/kasuwa/duckdns_token` from SSM with `--with-decryption` and updates the subdomain derived
  from `domain_name`. A systemd timer runs it once at boot (`OnBootSec=0`) and then every five
  minutes (`OnUnitActiveSec=5min`). The token is not written to disk or command-line arguments;
  the first run may fail before SSM registration finishes and the timer retries.
- **Wait for DNS**: cloud-init installs an inline helper as `/usr/local/bin/kasuwa-wait-for-dns`
  and the repository provides `deploy/scripts/wait-for-dns.sh` (used by `setup-https.sh`). Both
  read the instance public IPv4 via IMDSv2 and poll `getent ahostsv4` until the domain matches
  (300 second default timeout). Cloud-init does **not** run either helper; the first HTTPS
  setup calls the repository script before requesting certificates.
- **Nginx**: installed but stopped, disabled and its stock default site removed after package
  installation. `deploy/scripts/deploy.sh` renders and installs the HTTP or HTTPS template
  (depending on whether a certificate exists) and enables nginx; `setup-https.sh` obtains the
  certificate and switches to HTTPS. No default welcome page is served in the meantime.
- **Unattended upgrades**: writes `/etc/apt/apt.conf.d/20auto-upgrades` and enables
  `unattended-upgrades.service`, `apt-daily.timer` and `apt-daily-upgrade.timer`. No automatic
  reboot is configured.
- **No app start**: no repository clone, Compose pull/up, `.env` or certificate request runs
  at boot.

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
| `kasuwa-plan` | `repo:<owner>@<owner-id>/<repo>@<repo-id>:pull_request` (or the classic `repo:<owner>/<repo>:pull_request` when the IDs are unset) | AWS managed `ReadOnlyAccess`, plus read/write on the state bucket (Terraform lock + state) |
| `kasuwa-deploy` | `repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:production` (or the classic form when the IDs are unset) | `ssm:SendCommand` on `AWS-RunShellScript` and on instances tagged `Project=kasuwa-ledger`, plus command status reads and `ec2:DescribeInstances` |

### Immutable OIDC subjects

GitHub can issue **immutable** subject claims that embed the numeric owner and repository IDs,
for example `repo:man-like-duke@196172008/Kasuwa-Ledger@1494823767:pull_request`. Repositories
created after the rollout use this format by default, and a trust policy written only for the
classic `repo:<owner>/<repo>:...` form then fails with
`Not authorized to perform sts:AssumeRoleWithWebIdentity` even though every name matches.

Check which format the repository uses:

```bash
gh api repos/<owner>/<repo>/actions/oidc/customization/sub
# use_immutable_subject=true  -> supply the IDs
# use_immutable_subject=false -> the classic form is correct
```

When the repository uses immutable subjects, set `github_owner_id` and `github_repository_id`
(both must be set) in `infra/bootstrap/terraform.tfvars`; the module then renders the immutable
form. The IDs are the `owner.id` and `id` fields of `gh api repos/<owner>/<repo>`. They are public
identifiers, not secrets, and they keep the trust policy valid across renames and transfers.

Create the GitHub `production` environment with required reviewers before wiring the deploy
workflow. The environment subject is only issued for jobs that reference that environment.

The deploy role can only send commands to instances tagged `Project=kasuwa-ledger`; the compute
stack applies that tag to the instance, or deploys fail closed.

## Broad permissions

`ReadOnlyAccess` is account-wide, and the three command/instance read actions need
`Resource: "*"`. See `docs/known-limitations.md` for the exact reasoning, the state-write risk on
the plan role, the public-subnet/instance trade-offs and the fact that a budget notification is
not a spending cap.

## Post-apply verification

From an operator machine with the Session Manager plugin installed and AWS credentials that can
call SSM:

```powershell
aws ssm describe-instance-information `
  --region us-east-1 `
  --query "InstanceInformationList[?InstanceId=='<instance_id>']" `
  --output table

aws ssm start-session --target <instance_id> --region us-east-1
```

`describe-instance-information` should show `PingStatus` as `Online` and the Ubuntu platform
name/version. Inside the session run:

```bash
cloud-init status --long
swapon --show
free -h
cat /proc/sys/vm/swappiness
grep '^/swapfile ' /etc/fstab
docker --version && docker compose version
systemctl is-active docker
/usr/local/bin/aws --version
ls -ld /opt/kasuwa /var/www/certbot /var/lib/node_exporter/textfile_collector
systemctl is-active amazon-ssm-agent || systemctl is-active snap.amazon-ssm-agent.amazon-ssm-agent.service
systemctl list-timers kasuwa-duckdns-update.timer --all
systemctl status kasuwa-duckdns-update.timer --no-pager
journalctl -u kasuwa-duckdns-update.service -n 20 --no-pager
getent ahostsv4 <domain_name>
apt-config dump APT::Periodic::Unattended-Upgrade
systemctl is-enabled nginx || true
```

Expected: `cloud-init status` is `done`, swap is active at 2 GiB with swappiness `10`, Docker
and the Compose v2 plugin report versions, the DuckDNS timer is enabled and its service journal
shows an `OK` update, `getent` resolves the domain to `public_ip`, nginx is inactive/disabled
waiting for the first deploy, and the DuckDNS/SSM timers are listed. If the first DuckDNS run
happened before SSM registration or parameter creation completed, wait up to five minutes and
check the journal again.

## Validation

```powershell
terraform fmt -recursive -check infra
cd infra\bootstrap
terraform init -backend=false
terraform validate
cd ..\envs\prod
terraform init -backend=false
terraform validate
cd ..\..\..
uvx --from checkov checkov -d infra --config-file infra/.checkov.yaml --compact
```

`init -backend=false` downloads the providers and writes each stack's `.terraform.lock.hcl`;
the lock files are committed. No AWS credentials are needed for `validate`. Do not run
`terraform apply` without replacing the backend placeholders and supplying the required
`terraform.tfvars` values.

On pull requests touching `infra/**`, `.github/workflows/infra.yml` runs the same `fmt`,
`validate` and Checkov checks and posts a plan-only `terraform plan` for `infra/envs/prod` to
the pull request. There is no apply job in CI; see `docs/known-limitations.md`. The plan uses
the `AWS_PLAN_ROLE_ARN` and `DOMAIN` repository variables documented in
`docs/branch-protection.md`; before bootstrap has been applied it posts a skip comment while
the static checks still run and report.
