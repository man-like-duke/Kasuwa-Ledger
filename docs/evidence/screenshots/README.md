# Screenshot evidence

These screenshots document the build and live session. The matching text captures in
`docs/evidence/` remain the authoritative record; the screenshots are visual supplements.

| File | What it shows |
|---|---|
| `ci-pipeline-success.png` | GitHub Actions `ci` run #3 passing: gitleaks, ruff/pytest, Semgrep, pip-audit, Hadolint, Trivy and GHCR publish. |
| `local-restore-test-pass.png` | Local compose restore test finishing with `RESULT: PASS (6 tables match)`. |
| `local-grafana-dashboard.png` | Local Grafana dashboard: request rate, p95 latency, 5xx ratio and CPU usage. |
| `local-alert-drill.png` | Local `KasuwaApiDown` alert drill: fired in 82 s, resolved 112 s after restart. |
| `bootstrap-pr.png` | Pull request #3, the bootstrap stack and GitHub OIDC module, with its security scope. |
| `deploy-initial-success.png` | Deploy #5 success (7m38s) on the initial workflow tag. |
| `deploy-break-release-failed.png` | Deploy #6 failure on the break-release demo commit. The automatic rollback is recorded in `../08-rollback-demo.txt`. |
| `deploy-clean-revert-success.png` | Deploy #7 success (2m45s) after the clean revert. |
| `prod-grafana-dashboard.png` | Production Grafana dashboard during the live session. |
| `prod-prometheus-disk-query.png` | Prometheus Explore query for filesystem utilization during the live session. |
