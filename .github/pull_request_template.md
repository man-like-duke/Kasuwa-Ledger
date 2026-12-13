## Summary

<!-- What changed and why. Link the issue if there is one. -->

## Type of change

- [ ] `feat` new behaviour
- [ ] `fix` bug fix
- [ ] `refactor` no behaviour change
- [ ] `docs` documentation only
- [ ] `ci` / `build` / `chore` tooling
- [ ] `infra` Terraform or host change

## Security and cost checklist

- [ ] No secrets, credentials, tokens or `.env` files are added
- [ ] No long-lived AWS keys; AWS access stays on OIDC
- [ ] No new billable AWS resource without a line in `docs/known-limitations.md`
- [ ] Published ports bind to `127.0.0.1` only
- [ ] Containers stay non-root, with memory limits, and fit the 1 GB instance budget
- [ ] Any new `.trivyignore` entry has a comment explaining why, with a review date
- [ ] Deliberate trade-offs are documented in `docs/known-limitations.md`

## Verification

<!-- Commands run and their results. -->

```bash
make lint
make test
```

## Deployment / rollback notes

<!-- Migrations, image tags, new repo variables, rollback steps. -->

## Evidence

<!-- Screenshots, logs, /metrics or report output worth keeping for the portfolio. -->
