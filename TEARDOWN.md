# Teardown

Destroy the **production** stack, never bootstrap. Bootstrap holds the persistent foundation (the
two `prevent_destroy` S3 buckets, the budget, the OIDC provider and the IAM roles) and is left in
place on purpose — `terraform destroy` there is expected to fail on the `prevent_destroy` buckets.

Run from an operator machine with AWS credentials that can call the Terraform/AWS APIs. Set your
region/account as needed (`us-east-1` is the default used throughout).

## 1. Disable automation first

- `GH` → **Settings** → **Secrets and variables** → **Actions** → set `DEPLOY_ENABLED` to `false`
  (prevents the Deploy/Backup-verify workflows from running against a destroyed host).
- If you are mid-session, take a final backup and run the restore verification so the dumps survive
  (they live in the bootstrap backups bucket):
  ```bash
  bash deploy/scripts/backup.sh          # on the instance, or run the Backup verify workflow
  ```

## 2. Destroy production (ordered)

From `infra/envs/prod` (the stack whose state lives in the bootstrap state bucket):

```bash
cd infra/envs/prod
terraform plan -out prod-destroy.tfplan   # review: only prod resources
terraform apply prod-destroy.tfplan       # or: terraform destroy
```

This removes, in dependency order, the EC2 instance (and its root volume), the instance IAM
role/profile, the security group, and the VPC/subnet/IGW/route table. `delete_on_termination` on the
root volume and `user_data_replace_on_change` on the instance mean nothing lingers.

Do **not** run `terraform destroy` from `infra/bootstrap`. If you must change bootstrap, do it with
a targeted plan and expect `prevent_destroy` to block bucket deletion.

## 3. Verify nothing billable remains

Run every check and expect the result shown. All commands are read-only.

### 3.1 No running or stopped instances

```bash
aws ec2 describe-instances \
  --filters "Name=tag:Project,Values=kasuwa-ledger" \
  --query 'Reservations[].Instances[].[InstanceId,State.Name,Tags[?Key==`Name`].Value|[0]]' \
  --output table
```

Expected: an empty table (no `running`, `stopped`, or `stopping` instances tagged
`Project=kasuwa-ledger`). Also check globally in case a tag was missed:

```bash
aws ec2 describe-instances --query 'Reservations[].Instances[].[InstanceId,State.Name]' --output table
```

### 3.2 No unattached EBS volumes

```bash
aws ec2 describe-volumes \
  --filters "Name=status,Values=available" \
  --query 'Volumes[].[VolumeId,Size,State]' --output table
```

Expected: no `available` (unattached) volumes. A destroyed instance's root volume is gone because
`delete_on_termination = true`; any leftover `available` gp3 volume is a missed billable resource
and should be deleted.

### 3.3 No Elastic IPs

```bash
aws ec2 describe-addresses --query 'Addresses[].[PublicIp,AssociationId,InstanceId]' --output table
```

Expected: empty. The stack never creates `aws_eip`, and the instance's public IPv4 was a
`associate_public_ip_address` address that disappears with the instance.

### 3.4 No NAT gateways

```bash
aws ec2 describe-nat-gateways --filter "Name=state,Values=available,pending" \
  --query 'NatGateways[].[NatGatewayId,State]' --output table
```

Expected: empty. The design has no NAT gateway (single public subnet, all egress via IGW).

### 3.5 No load balancers

```bash
aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,State.Code]' --output table
```

Expected: empty. There is no ELB/ALB/NLB anywhere in the stack.

### 3.6 No VPCs other than any you keep deliberately

```bash
aws ec2 describe-vpcs --filters "Name=tag:Project,Values=kasuwa-ledger" \
  --query 'Vpcs[].[VpcId,State]' --output table
```

Expected: empty (the prod VPC is destroyed). If you keep a separate dev VPC, confirm it is not this
project's tag.

### 3.7 Only the two bootstrap S3 buckets remain

```bash
aws s3api list-buckets --query "Buckets[].Name" --output text
```

Expected: exactly the two bootstrap buckets (plus anything from other projects):

```
<prefix>-tfstate-<account-id>
<prefix>-backups-<account-id>
```

With the default `bucket_prefix = "kasuwa-ledger"` these are
`kasuwa-ledger-tfstate-<account-id>` and `kasuwa-ledger-backups-<account-id>`. The backups bucket
keeps objects for 14 days then expires them; the state bucket keeps versioned state (a few KB of
S3, effectively free).

### 3.8 Confirm the budget alarm is the only cost monitor

```bash
aws budgets describe-budgets --account-id <account-id> --query 'Budgets[].BudgetName' --output text
```

Expected: `kasuwa-ledger-monthly` (free — two alarms per budget are free).

## 4. Result

After teardown the only AWS resources attributable to this project are:

- the two S3 buckets (state + backups) — cents of storage;
- the monthly budget — free;
- the GitHub OIDC provider and the two IAM roles (`kasuwa-plan`, `kasuwa-deploy`) — free.

There is no running/stopped instance, no unattached volume, no Elastic IP, no NAT gateway, no load
balancer, and no VPC. See the Cost section of `README.md` for the steady-state and per-session
numbers.
