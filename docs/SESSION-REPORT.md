# Live implementation session report

- **Date:** 2026-12-18 (UTC)
- **Scope:** empty AWS account to a live, monitored, OIDC-deployed Kasuwa Ledger, with rollback,
  alerting, and backup/restore drills executed end to end.
- **Operator:** Pope (`arn:aws:iam::<ACCOUNT_ID>:user/Pope`), account `<ACCOUNT_ID>`, region
  `us-east-1` (account ID redacted; it is recorded only in local operator notes).
- **Session window:** 15:21Z – 18:03Z (~2h41m). Production apply started 16:02:22Z and finished
  16:17:07Z; all follow-on work stayed inside the 3-hour window after the apply.
- **Status:** live phase complete through Phase G; **Phase H (production TLS certificate) skipped
  by choice**. Cleanup completed later on 2026-12-18: production stack destroyed at 18:21:43Z,
  both S3 buckets deleted, all four `/kasuwa/*` SSM parameters removed; the zero-cost IAM roles,
  GitHub OIDC provider and AWS Budget were intentionally retained.

## Outcome at end of live phase (historical)

| Item | Value |
|---|---|
| Public URL | `https://kasuwa-ledger.duckdns.org` (staging Let's Encrypt certificate; valid to 2027-02-20) |
| Deployed image | `ghcr.io/man-like-duke/kasuwa-ledger:sha-54089db8d8a104ac571d58aef163f32d420975f3` (main `54089db`, merge of PR #16) |
| Previous tag (rollback target) | `sha-a847c69fa2bedb219a8e44e028499e3d346aa75d` |
| Instance | `i-095afdde8cd4ee61a` (`t3.micro`, `us-east-1a`, IMDSv2 enforced, SSH port closed) |
| Containers | api, db, grafana, prometheus, node-exporter — all **healthy**; Grafana `/api/health` 200 |
| Data | 5 seeded products, 3 customers, 0 sales |
| Backups | daily `kasuwa-backup.timer` at 02:00 UTC; first S3 dump `kasuwa-20261218T175922Z.sql.gz` (2,123 bytes, SSE AES256) |
| Alerts | `KasuwaApiDown` drilled: fired in 76 s, resolved 92 s after restart |
| Git state | `main` at `54089db`; PRs #13–#16 merged |

**Cleanup result:** the production environment above was later destroyed the same day. The
public URL is no longer served, instance `i-095afdde8cd4ee61a` is terminated, and its EBS volume,
VPC and networking are gone. Both S3 buckets and all `/kasuwa/*` SSM parameters were removed;
only the zero-cost `kasuwa-plan`/`kasuwa-deploy` roles, OIDC provider and monthly budget remain.

## Phase timeline

| Phase | UTC | Result |
|---|---|---|
| 0 — preflight | 15:21–15:36 | Identity, permissions, SSM inventory, OIDC check, GHCR image, `production` environment created |
| A — bootstrap | 15:36–15:54 | `infra/bootstrap` applied: **21 added, 0 changed, 0 destroyed**. Created state/backups buckets, budget, OIDC provider, `kasuwa-plan`/`kasuwa-deploy`. SSM SecureStrings created (`/kasuwa/db_password`, `/kasuwa/secret_key`, `/kasuwa/grafana_admin_password`). GitHub variables set. `backend.tf` configured (local, uncommitted) |
| B — prod stack | 15:54–16:17 | Plan **13 to add** (no EIP/NAT/LB, one `t3.micro`, 16 GiB gp3 encrypted); apply **13 added**. Instance online via SSM. Health captured. DuckDNS token fixed (see findings). SSH disabled on the instance. DNS → `44.214.136.76` |
| C — first deploy | 16:31–16:53 | `deploy.sh sha-24945cd…` via SSM; HTTPS staging certificate issued; HTTP→HTTPS 301; first smoke test **PASS** from the operator machine |
| Interlude — OIDC fix | 17:08 | Immutable OIDC subject fixed; Infra plan job **PASS** on PR #13 |
| D — workflow deploy | 17:10–17:26 | PR #14 merged; `DEPLOY_ENABLED=true`; Deploy run `50347188201` **SUCCESS** after `production` approval; deployed `sha-a847c69…`; smoke PASS |
| E — rollback drill | 17:29–17:51 | PR #15 (`BREAK_RELEASE=true` in compose) merged; run `50351431169` failed smoke at `/ready` 500, **auto-rolled back** to `sha-a847c69…`, post-rollback smoke PASS, workflow red by design. PR #16 reverted; run `50353169283` **SUCCESS** (`sha-54089db…`) |
| F — alert drill | 17:51–17:55 | `KasuwaApiDown` fired 76 s after `api` stopped, resolved 92 s after restart; API healthy; operator confirmed Grafana dashboard over SSM port-forward |
| G — backup/restore | 17:59–18:00 | Seed (5 products, 3 customers); `kasuwa-backup.service` dumped + uploaded to S3 with size verification + success metric; `restore-test.sh` restored into throwaway Postgres: **PASS (6 tables match)** |
| H — production TLS | skipped | User chose to keep the staging certificate; `CURL_INSECURE=true` remains set |
| I — wrap-up | 18:02+ | This report, README evidence section, evidence index, cleanup reminder |

## Bugs found and fixed during the live run

| # | Finding | Symptom | Fix |
|---|---|---|---|
| 1 | `infra/bootstrap/budget.tf` used `notification_type = "FORECAST"` | AWS provider v6.75.0 rejected the enum | Changed to `"FORECASTED"` (PR #13) |
| 2 | Trust policies expected the classic OIDC subject `repo:owner/repo:...` | `Not authorized to perform sts:AssumeRoleWithWebIdentity` on CI plan | The repo issues **immutable** subjects (`use_immutable_subject: true`): `repo:man-like-duke@196172008/Kasuwa-Ledger@1494823767:...`. Added `github_owner_id` / `github_repository_id` module vars with immutable rendering; updated both role trust policies; documented in `infra/README.md`, `docs/branch-protection.md`, `RUNBOOK.md` §11 (PR #13, commit `46cee67`) |
| 3 | Remote SSM commands in workflows used `set -o pipefail` and `[[ ]]` | First SSM deploy failed: `Illegal option -o pipefail` (Ubuntu runs `AWS-RunShellScript` with `dash`) | Rewrote remote commands in `deploy.yml` and `backup-verify.yml` to POSIX `set -eu` / `[ ]` (PR #13) |
| 4 | Instance role lacked `ssm:GetParametersByPath` | `fetch-secrets.sh` failed: `AccessDeniedException` on `/kasuwa/` | Added `ssm:GetParametersByPath` to the compute module IAM policy and applied the in-place update (PR #13) |
| 5 | `/kasuwa/duckdns_token` held a 1-character placeholder | DuckDNS timer failed every 5 min; DNS stuck at the old IP | Operator replaced the SecureString; `kasuwa-duckdns-update.service` triggered; DNS → `44.214.136.76` |
| 6 | `sshd.socket`/`ssh.service` listening on `:22` (SG-blocked) | Contradicted the no-SSH claims | Disabled `ssh.socket` and `ssh.service` on the running instance; **follow-up:** add the same to cloud-init for fresh hosts |
| 7 | `grafana` showed `unhealthy` right after the first compose start | Healthcheck start period | Resolved on later restarts; Grafana is healthy (`/api/health` 200) |

## Evidence index (`docs/evidence/`, plain text, account ID redacted)

| File | Contents |
|---|---|
| `session-log.md` | UTC timestamp at every phase start / milestone |
| `01-bootstrap-outputs.txt` | Bootstrap terraform outputs (buckets, role ARNs) |
| `02-prod-plan.txt` | Production `terraform plan` (13 to add) |
| `03-remote-state-and-lock.txt` | Prod outputs, remote state key, S3 native locking |
| `04-instance-health.txt` | cloud-init, swap, Docker, timers, ports, IMDSv2 check |
| `05-https-staging.txt` | Staging certbot output, 301 redirect, issuer, `/health` 200 |
| `06-first-smoke-test.txt` | First public smoke test (staging TLS, `CURL_INSECURE=true`) |
| `07-workflow-deploy.txt` | Deploy workflow run `50347188201` key lines |
| `08-rollback-demo.txt` | Rollback drill run `50351431169` + clean revert run `50353169283` |
| `09-alert-drill.txt` | Alert drill over SSM: fire 76 s, resolve 92 s |
| `10-backup-restore.txt` | Seed, systemd backup to S3, restore test (6 tables PASS) |
| `12-teardown-verification.txt` | Read-only comparison against baseline: no live Kasuwa instances/volumes/EIPs/NAT/ENIs/VPC/SGs/SSM managed instances |
| `13-zero-aws-footprint.txt` | Final inventory: no billable Kasuwa resources; retained $0 IAM/OIDC/budget and untouched pre-existing resources |
| `14-repo-verification.txt` | Final local checks: ruff, pytest, Terraform fmt/validate, shellcheck, Checkov, gitleaks and repository hygiene |
| `links.txt` | Repository, PR, environment and workflow run links |

`11-https-trusted.txt` was not created because Phase H (production certificate) was skipped.

## Screenshot evidence (local, safe subset)

The operator supplied screenshots from the build and live session. The applicable, secret-free
ones are stored under `docs/evidence/screenshots/` with the text captures; they are local
operator evidence and are not committed by default.

| File | What it shows |
|---|---|
| `screenshots/ci-pipeline-success.png` | GitHub Actions `ci` run #3 passing: gitleaks, ruff/pytest, Semgrep, pip-audit, Hadolint, Trivy and GHCR publish |
| `screenshots/local-restore-test-pass.png` | Local compose restore test: `RESULT: PASS (6 tables match)` |
| `screenshots/local-grafana-dashboard.png` | Local Grafana dashboard: request rate, p95 latency, 5xx ratio and CPU |
| `screenshots/local-alert-drill.png` | Local `KasuwaApiDown` drill: fired in 82 s, resolved 112 s |
| `screenshots/bootstrap-pr.png` | Bootstrap/OIDC pull request #3 and its security scope |
| `screenshots/deploy-initial-success.png` | Deploy #5 success (7m38s) on the initial workflow tag |
| `screenshots/deploy-break-release-failed.png` | Deploy #6 failure on the break-release demo commit; the text evidence records the automatic rollback |
| `screenshots/deploy-clean-revert-success.png` | Deploy #7 success (2m45s) after the revert |
| `screenshots/prod-grafana-dashboard.png` | Production Grafana dashboard during the live session |
| `screenshots/prod-prometheus-disk-query.png` | Prometheus disk-utilization query used during the live session |

One supplied screenshot showed a local `.env` containing a plaintext Grafana admin password and
was deliberately not copied. Obsolete failed-run screenshots, a historical branch-protection view
that no longer matches the repository, and an unrelated model-picker screenshot were also
excluded.

Transaction IDs, account IDs and secret values are not present in any evidence file. Runtime
secrets were stored only in SSM Parameter Store (`/kasuwa/*`); those parameters have since been
deleted.

## Cost

- `t3.micro` on-demand: ~$0.017/hr (≈ $12/month if left running). Billing started 16:02:22Z and
  ended at 18:21:43Z = **2h19m21s (2.3225 h)**, about **$0.04** of EC2 compute.
- 16 GiB gp3 root volume: ~$1.28/month; prorated over 2.3225 h ≈ **$0.004**.
- S3 buckets, budget, OIDC provider, IAM roles, SSM parameters, DuckDNS: free/negligible.
- No Elastic IP, NAT gateway, load balancer or other manually created AWS resources.
- AWS Budget alerts at 80% actual / 100% forecast of **$5/month** to the operator's email —
  **the email subscription still needs the operator's confirmation click** on the SNS invitation
  in the inbox.

## Open items and follow-ups

1. **Phase H skipped (moot after cleanup):** the live site served a Let's Encrypt **staging**
   certificate and `CURL_INSECURE=true`; the environment is now destroyed. For a future deploy,
   run `CERTBOT_STAGING=false` on the instance and set `CURL_INSECURE=false`.
2. **Budget email confirmation** at `dukeprosper17@gmail.com` is still required if the retained
   budget alert is to notify.
3. **Cloud-init:** disable `ssh.socket`/`ssh.service` at boot so fresh hosts do not listen on
   `:22` (the security group already blocks it).
4. **Branch protection** on `main` is not enabled on GitHub yet; the PR flow was followed
   manually. Apply the rules in `docs/branch-protection.md` if the repo becomes public/team.
5. **Remote branch cleanup complete (2026-12-19):** eight merged topic branches were deleted
   from `origin` after explicit approval, and four stale local remote-tracking refs were pruned.
   Open Dependabot PR #8 (`dependabot/pip/python-dependencies-a8a1753d46`) was left untouched.
   Local branches were not deleted.
6. **Local, uncommitted by agreement:** `README.md` updates, `infra/envs/prod/backend.tf` (real
   state bucket — do not commit), `infra/envs/prod/terraform.tfvars`,
   `infra/bootstrap/terraform.tfvars`, `docs/SESSION-REPORT.md`, `docs/evidence/` and its
   `screenshots/` subset. No repository commit was made during cleanup; commit only after
   deciding what belongs in the repository.

## Cleanup completed (2026-12-18)

- **Production stack destroyed at 18:21:43Z** — 13 resources removed by `terraform destroy`
  (instance, volume, VPC, subnet, route table, route, IGW, 2 SGs, prod IAM role/policy/attachment
  and instance profile). Verified with read-only EC2/VPC checks.
- **S3 buckets deleted** — after two failed automated empty-bucket attempts (PowerShell JSON
  quoting and Windows `file://` path handling; no AWS mutation occurred), the operator emptied
  and deleted `kasuwa-ledger-tfstate-<ACCOUNT_ID>` and `kasuwa-ledger-backups-<ACCOUNT_ID>`
  manually; `aws s3api list-buckets` returned `[]`. The remote Terraform state is no longer
  recoverable from AWS.
- **SSM parameters removed** — all four `/kasuwa/*` SecureStrings deleted; zero SSM parameters
  remain.
- **Free resources intentionally retained at operator direction ($0):** IAM roles
  `kasuwa-plan` and `kasuwa-deploy`, the GitHub OIDC provider
  `token.actions.githubusercontent.com`, and the `kasuwa-ledger-monthly` AWS Budget.
- **No billable Kasuwa AWS resource remains.** Details in
  `docs/evidence/12-teardown-verification.txt` and `docs/evidence/13-zero-aws-footprint.txt`.
- **Repository verification (2026-12-19):** ruff check/format, pytest, Terraform fmt/validate,
  shellcheck and Checkov all pass; gitleaks found no leaks. Full results are in
  `docs/evidence/14-repo-verification.txt`. No repository commit was made during cleanup.
