# 0004: Ephemeral production and gated workflows

## Status

Accepted.

## Context

Kasuwa Ledger is a portfolio project with no real customer data. The production
stack in `infra/envs/prod` is a single `t3.micro` with a 16 GiB root volume. The
monthly AWS Budget sends an email warning but is not a spending cap and cannot
stop a runaway instance. Leaving the stack running all month would pay for an
idle demo host, keep an unauthenticated public API online and accumulate drift
that no one is looking at.

The production stack is therefore applied for a recording or review session and
destroyed afterwards with `terraform destroy`. Only the bootstrap layer stays:

- The S3 state bucket, the backups bucket, the monthly budget and the GitHub
  OIDC provider/roles from `infra/bootstrap` (the buckets and an owned OIDC
  provider have `prevent_destroy`).
- The `/kasuwa/*` SSM parameters, which are created by hand and are not managed
  by the production stack.

Everything in the production stack disappears when it is destroyed: the EC2
instance, its root EBS volume (so Docker volumes `db_data`, `prometheus_data`
and `grafana_data`), `/opt/kasuwa/repo`, `/opt/kasuwa/.env`,
`/opt/kasuwa/.previous_tag`, Let's Encrypt certificates, host Nginx state, the
DuckDNS timer's host copy and the dynamic public IP. A fresh `terraform apply`
creates a clean Ubuntu host with cloud-init but no application release, no
database and no certificate. A new public IP may need a DuckDNS update, and
HTTPS must be set up again with `deploy/scripts/setup-https.sh` in an SSM
session.

That lifecycle makes always-on automation misleading:

- A `workflow_run` deploy triggered by CI is only useful if an instance exists
  when CI finishes on `main`. After a destroy and recreate, the relevant CI run
  already happened in the past, so no `workflow_run` fires. The operator needs a
  manual `workflow_dispatch` with an explicit `sha-<40 hex>` tag to deploy the
  release to the fresh host.
- Any scheduled deploy or backup verification would fail for most of the month
  while the instance is intentionally absent, creating noise that hides real
  failures. A backup verification must be run while the host exists and has a
  recent dump to restore.
- A deploy triggered while production is destroyed fails at instance discovery.
  That is the right behaviour when someone expects production to be up, but it
  is the wrong default when production is deliberately down.

## Decision

Production is session-scoped and the GitHub workflows are gated to match:

1. **Repository gate.** Both `.github/workflows/deploy.yml` and
   `.github/workflows/backup-verify.yml` have a job-level
   `if: vars.DEPLOY_ENABLED == 'true'` condition (the deploy job also requires
   a successful `workflow_run` push or a manual dispatch). When
   `DEPLOY_ENABLED` is `false` or unset, the job is skipped rather than run and
   failing. The operator sets it to `true` after `terraform apply` creates a
   production host and back to `false` before `terraform destroy`.
2. **Deploy triggers.** `deploy.yml` runs on completed `CI` workflow runs only
   when the triggering event was a `push` to `main` with conclusion `success`
   (pull-request runs and failed CI are skipped), or manually via
   `workflow_dispatch` with an input tag matching `^sha-[0-9a-f]{40}$`.
   `workflow_dispatch` is the path used after recreating an ephemeral host.
   The commit SHA is validated before checkout or use in any command, and the
   job checks out the exact commit CI built.
3. **Manual backup verification.** `backup-verify.yml` has only a
   `workflow_dispatch` trigger and no schedule. It runs
   `deploy/scripts/restore-test.sh` on the instance over SSM and fails when a
   restored table's row count does not match the live database.
4. **Production environment.** Both jobs use `environment: production`. The
   environment should require reviewers, and the `kasuwa-deploy` OIDC role
   trusts only `repo:<owner>/<repo>:environment:production`. AWS credentials
   come from OIDC with `id-token: write`; no repository secrets or long-lived
   AWS keys are used. The repository variables are `DEPLOY_ENABLED`,
   `AWS_DEPLOY_ROLE_ARN`, `AWS_REGION` and `DOMAIN`.
5. **One instance, one deploy.** Deploy jobs discover the instance with
   `ec2:DescribeInstances` filtered by `Project=kasuwa-ledger` and
   `instance-state-name=running`, and fail clearly on zero or multiple matches.
   Commands go through SSM Run Command (`AWS-RunShellScript`) to the single
   tagged host; concurrency group `cd-production` never cancels an in-progress
   rollout. If the deploy or the runner smoke test fails, `rollback.sh` is sent
   through SSM, smoke-tested again, and the workflow remains failed.

The mechanics of the SSM execution, host scripts and rollback are described in
`docs/decisions/0001-ssm-over-ssh.md`. The exact variable and environment setup
is in `docs/branch-protection.md`.

## Consequences

- Idle cost stays limited to the persistent bootstrap resources instead of a
  running instance, and every session starts from a known clean host.
- Host-local state is intentionally disposable: database data, Prometheus and
  Grafana history, certificates, the previous release tag and the Git checkout
  are lost on destroy. Database dumps in the backups bucket survive the session
  (subject to the bucket's 14-day lifecycle) and can be restored manually, but
  the restore workflow itself is only a verification, not an automatic recovery.
- A freshly created host has no HTTPS certificate, so the runner's
  `https://$DOMAIN` smoke test cannot pass until `setup-https.sh` has run in an
  SSM session. The first deploy on a fresh host installs the HTTP site and
  stack; after `setup-https.sh`, a manual `workflow_dispatch` deploy reruns and
  validates HTTPS. On a host that already has a production certificate, normal
  deploys do not touch certbot.
- CI-triggered deploys are best-effort for a live session. A push whose CI run
  completes after the host was destroyed will fail or be skipped; the operator
  must redeploy explicitly after the next apply. That limitation is accepted
  because production is not continuously available.
- Backup verification is a conscious manual step before destroying a host;
  nothing runs it on a timer. This avoids false failures while destroyed but
  relies on the operator remembering to run it.
- `DEPLOY_ENABLED` is a safety switch, not a security boundary. Anyone who can
  edit repository variables can set it, so the production environment review
  and the `kasuwa-deploy` OIDC trust policy remain the actual access controls.
- Rollback only works on a host that has a successful previous deploy to record
  in `/opt/kasuwa/.previous_tag`; a fresh host has no rollback target. The
  rollback caveat about backward-compatible migrations in
  `docs/known-limitations.md` still applies.

## Alternatives considered

- **Leave production running permanently.** Rejected: it pays for an idle
  demo, keeps the unauthenticated API exposed and avoids exercising the
  clean-rebuild path. The budget alert would only warn, not stop spending.
- **Stop the instance instead of destroying it.** Rejected: the root EBS volume,
  public IP, certificates and old stack still linger and cost money, while the
  host is not actually clean.
- **Run every CI completion and let the deploy fail when no instance exists.**
  Rejected: routine failures while production is intentionally absent would
  obscure real deploy failures and encourage ignoring red runs.
- **Schedule backup verification anyway.** Rejected: most scheduled runs would
  find no instance. A manual trigger makes the operator assert that production
  exists before spending time on a restore test.
- **Destroy bootstrap too.** Rejected: the state bucket, backups bucket and OIDC
  roles are the persistent foundation; losing the backups bucket or state would
  discard data needed across sessions, and the OIDC provider may be shared with
  other projects in the account.
