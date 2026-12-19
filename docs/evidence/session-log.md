# Kasuwa Ledger — session log

Account: <ACCOUNT_ID>
User: Pope (arn:aws:iam::<ACCOUNT_ID>:user/Pope)
Region: us-east-1

## Phase 0 — preflight start
2026-12-18T15:21:47Z

## Phase A - bootstrap start
2026-12-18T15:36:43Z

## Phase B - create prod (plan)
2026-12-18T15:54:14Z

PROD APPLY START - 2026-12-18T16:02:22Z

PROD APPLY COMPLETE - 2026-12-18T16:17:07Z
  instance_id=i-095afdde8cd4ee61a public_ip=44.214.136.76
BLOCKED: DuckDNS token placeholder (len=1) - DNS not updated; port 22 sshd.socket listening (SG-blocked)

## Phase C - first deploy start
2026-12-18T16:31:58Z

PHASE C COMPLETE - 2026-12-18T16:53:55Z - deploy sha-24945cd + HTTPS staging + smoke test PASS

OIDC FIX - 2026-12-18T17:08:37Z
  Root cause: repo uses immutable OIDC subject (repo:owner@id/repo@id:...); trust policies expected classic form.
  Fixed: module + bootstrap vars (github_owner_id=196172008, github_repository_id=1494823767); trust policies updated via aws iam update-assume-role-policy; bootstrap plan = no changes.
  Verified: Infra plan job PASS on PR #13 (commit 46cee67).

## Phase D - workflow deploy start
2026-12-18T17:10:12Z

PHASE D COMPLETE - 2026-12-18T17:26:41Z
  Deploy workflow run 50347188201 SUCCESS; deployed sha-a847c69 (commit a847c69fa2bedb219a8e44e028499e3d346aa75d);
  previous tag recorded: sha-24945cd; production environment approval required; smoke test PASS; /ready 200.

## Phase E - rollback demo start
2026-12-18T17:29:43Z
  PR #15 (demo/break-release): adds BREAK_RELEASE true to api.environment in deploy/compose.yml (reverted after drill)

ROLLBACK DRILL VERIFIED - 2026-12-18T17:43:08Z
  Deploy run 50351431169: broken sha-2e8bf9e failed smoke (/ready 500) -> auto rollback to sha-a847c69 -> post-rollback smoke PASS -> workflow failed by design.
  Revert PR #16 opened (removes BREAK_RELEASE override).

PHASE E COMPLETE - 2026-12-18T17:51:40Z
  Clean revert deploy run 50353169283 SUCCESS (sha-54089db8d8a104ac571d58aef163f32d420975f3), smoke test PASS.

## Phase F - alert drill start
2026-12-18T17:51:56Z

PHASE F alert drill PASS - 2026-12-18T17:55:08Z - KasuwaApiDown fired after 76s, resolved 92s after api restart; api healthy, /ready 200

## Phase G - seed / backup / restore test start
2026-12-18T17:59:13Z

PHASE G COMPLETE - 2026-12-18T18:00:13Z
  seed: products=5 customers=3; backup via systemd unit -> S3 (kasuwa-20261218T175922Z.sql.gz, 2123 bytes, SSE AES256); metric written;
  restore-test: RESULT PASS (6 tables match: alembic_version, customers, debt_payments, products, sale_items, sales).

## Phase I - wrap-up start
2026-12-18T18:02:22Z
  Phase H (production cert / CURL_INSECURE=false) SKIPPED at user request; staging cert remains, CURL_INSECURE=true.

PHASE I COMPLETE - 2026-12-18T18:05:36Z
  docs/SESSION-REPORT.md written; README Live session evidence section added; evidence files 01-10 + links.txt + session-log.md present.

PROD DESTROYED 2026-12-18T18:21:43Z
  terraform destroy in infra/envs/prod: 13 resources destroyed (EC2 i-095afdde8cd4ee61a, EBS vol-08dac0a0feef7f1f1, VPC vpc-0db31d7d967fd3a14, subnet, internet gateway, route table, route, 2 security groups, IAM role kasuwa-prod-ssm-role, inline policy, AmazonSSMManagedInstanceCore attachment, instance profile kasuwa-prod-instance-profile).
  Verification: instance state=terminated; non-terminated Kasuwa-tagged instances=0; volume/VPC/subnet/IGW/route table/security groups/ENI queries all=0.
  EC2 lifetime: 16:02:22Z-18:21:43Z = 2h19m21s (2.3225 h).

PHASE 4 - S3 buckets - 2026-12-18T18:24Z-18:45Z
  Two automated empty-bucket attempts failed before any AWS mutation (PowerShell JSON quoting; Windows file:// path handling). Per the fail-twice rule, stopped.
  User manually emptied and deleted both Kasuwa buckets; verified via aws s3api list-buckets => [] (no buckets remain).

PHASE 5 COMPLETE - 2026-12-18T18:52Z
  Deleted all four /kasuwa/* SSM parameters: /kasuwa/db_password, /kasuwa/secret_key, /kasuwa/grafana_admin_password, /kasuwa/duckdns_token.
  Verification: /kasuwa/* remaining=[]; all SSM parameters remaining=[].

PHASES 6-7 - IAM/OIDC/budget retained by user decision - 2026-12-18T18:58Z
  User directed that the zero-cost IAM roles (kasuwa-plan, kasuwa-deploy), the GitHub OIDC provider and the kasuwa-ledger-monthly budget be left in place.
  No deletion commands were run against these resources.

PHASE 8 INVENTORY - 2026-12-18T19:06:44Z
  Live EC2=0 (terminated i-095afdde8cd4ee61a record remains transiently); volumes=0; EIPs=0; NAT=0; ENIs=0; Kasuwa VPC/SGs=0; S3 buckets=0; SSM parameters=0; SSM managed instances=0; instance profiles=0.
  Retained at zero cost: IAM roles kasuwa-plan/kasuwa-deploy; OIDC provider token.actions.githubusercontent.com; budget kasuwa-ledger-monthly.
  Pre-existing and untouched: default VPC vpc-05cf4a82b14f9c360 + default SG, IAM user Pope, AWS service-linked roles (incl. AWSServiceRoleForResourceExplorer).

PHASE 9 - REPOSITORY HYGIENE - 2026-12-19T05:39Z
  gitleaks full history: 24 non-merge commits scanned across all refs, no leaks found.
  gitleaks docs scan: 0 findings. No real account ID, key, token or secret assignment in docs/README/evidence.
  Tracked sensitive-file check: no tfstate, .terraform, terraform.tfvars or .env tracked.
  Screenshot review: 10 applicable, secret-free images copied to docs/evidence/screenshots/; a screenshot with a plaintext local credential was excluded.

PHASE 10 - VERIFICATION - 2026-12-19T05:39Z
  ruff check PASS; ruff format --check PASS (35 files); pytest PASS (41 tests); terraform fmt PASS;
  terraform validate PASS in bootstrap and prod; shellcheck v0.12.0 PASS (9 scripts);
  checkov 3.4.15 PASS (157 passed, 0 failed, 0 skipped).
  GitHub variables: DEPLOY_ENABLED=false, CURL_INSECURE=false. main branch protection not enabled (HTTP 404).
  Branch audit: 8 merged remote heads and 1 unmerged Dependabot head; no branch deleted without approval.

PHASE 11 - FINAL REPORT
  No repository commit was made. Cleanup, verification and evidence are ready for operator review.

FINAL READ-ONLY AWS RE-CHECK - 2026-12-19T05:48:39Z
  non-terminated EC2=0; volumes=0; EIPs=0; NAT=0; ENIs=0; Kasuwa-tagged VPCs/SGs=0; snapshots=0; instance profiles=0; S3 buckets=0; SSM parameters=0; SSM managed instances=0.
  Retained unchanged at zero cost: roles kasuwa-plan, kasuwa-deploy; GitHub OIDC provider; budget kasuwa-ledger-monthly.
  Terminated instance record i-095afdde8cd4ee61a had expired from the EC2 API. No AWS mutation was performed by this recheck.

BRANCH CLEANUP COMPLETE - 2026-12-19T06:02Z
  Deleted 8 merged remote branches from origin: demo/break-release, docs/runbook-oidc-troubleshooting, feat/backup-restore, feat/infra-bootstrap, feat/infra-prod, feat/monitoring-stack, fix/deploy-curl-insecure-and-budget-enum, revert/break-release-demo.
  Pruned 4 stale remote-tracking refs: dependabot/docker_compose/deploy/compose-images-de740e0368, dependabot/pip/python-dependencies-55f8edaae8, docs/finish-project, feat/infra-plan-workflow.
  Left untouched: open PR #8 branch dependabot/pip/python-dependencies-a8a1753d46 and all local branches.
  Remaining remote heads: main and the PR #8 branch only. No repository commit was made.
