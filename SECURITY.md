# Security

Kasuwa Ledger is a portfolio project whose security story is the point. This file states the
security posture, how to report a problem, and the supported/unsupported boundaries. Accepted
trade-offs are listed in `docs/known-limitations.md` and must be kept in sync with this file.

## Reporting a vulnerability

This is a public portfolio repository with no bug bounty and no private disclosure channel.
If you find a real vulnerability that would matter outside this demo (for example a weakness in
the pipeline or the Terraform roles rather than the intentionally unauthenticated API), open an
issue or a PR. Do **not** commit a live secret or a working exploit; the gitleaks gate exists to
catch that.

## Security model

Kasuwa Ledger has **no authentication or authorisation** by design: anyone who can reach the API
can read and write the ledger. It is a single-shop demo that is destroyed between sessions and must
not hold real customer data. The security work is concentrated in the platform around it:

- **No long-lived AWS credentials.** All CI/automation AWS access uses GitHub OIDC
  (`sts:AssumeRoleWithWebIdentity`) into least-privilege roles; the instance has no keys either.
- **No SSH.** The instance has no key pair and no port 22; administration and deploys use SSM
  Session Manager and Run Command.
- **Secrets live in SSM Parameter Store** under `/kasuwa/` (SecureString) and are materialised to
  `/opt/kasuwa/.env` (mode `0600`) at deploy time, never committed, never printed.
- **Loopback-only published ports.** The API (`127.0.0.1:8000`) and Grafana (`127.0.0.1:3000`) are
  the only published ports; Nginx on 80/443 is the single public entry point and `deny all`s
  `/metrics`.
- **Hardened containers.** The API runs as a non-root UID, read-only, with all capabilities
  dropped and `no-new-privileges`; every service has a memory limit.
- **Encrypted, private S3.** Both buckets are versioned, SSE-S3, ACL-disabled, public-access
  blocked, and enforce `SecureTransport`.

## Pipeline gates

| Gate | Tool | Enforces |
|---|---|---|
| Secrets | gitleaks | no committed secrets/tokens |
| Lint + tests | ruff, pytest | style, type/safety rules, 40+ unit tests |
| SAST | semgrep | `eval`/`exec`, shell injection, SQL interpolation, unsafe pickle/YAML, FastAPI debug/CORS |
| SCA | pip-audit | no known-vulnerable pinned dependency |
| Image | trivy | no fixed HIGH/CRITICAL in the built image |
| Dockerfile | hadolint | Dockerfile best practice |
| Terraform | `fmt`, `validate`, Checkov | formatting, valid config, IaC policy |

Actions are pinned by commit SHA; the branch-protection contract (required checks, review,
up-to-date branches) is documented in `docs/branch-protection.md`.

## What is deliberately out of scope

The following are accepted for this project and documented in `docs/known-limitations.md`:

- Application authentication, sessions, roles, CSRF protection and API rate limiting.
- An Alertmanager / notification path (alerts are UI-only, no paging).
- SSE-KMS instead of SSE-S3, S3 access logging and cross-region replication.
- `ReadOnlyAccess` being account-wide for the plan role, and the plan role being able to write the
  state bucket (state locking).
- Base-image digest pinning (documented as mandatory before production-grade use).
- CI apply: Terraform apply is local-only, so CI cannot enforce drift.
