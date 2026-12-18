# Branch protection for `main`

Do this after the first CI run: GitHub only offers status-check names it has seen at least once.

## Option A — classic branch protection (GitHub UI)

1. Open the repository → **Settings** → **Branches**.
2. Under **Branch protection rules**, click **Add branch protection rule**.
3. **Branch name pattern:** `main`.
4. Enable **Require a pull request before merging**.
   - **Required approvals:** `1` (use `0` only if you are the sole contributor and rely on the
     checks below).
   - Enable **Dismiss stale pull request approvals when new commits are pushed**.
   - Enable **Require review from Code Owners** once `CODEOWNERS` no longer contains the
     placeholder handle.
   - Enable **Require conversation resolution before merging**.
5. Enable **Require status checks to pass before merging**.
   - Enable **Require branches to be up to date before merging**.
   - Add these six checks (exact names from `.github/workflows/ci.yml`):

     | Check to select | Job |
     |---|---|
     | `secrets (gitleaks)` | secret scan, full history |
     | `lint-test (ruff, pytest)` | lint + unit tests |
     | `sast (semgrep)` | static analysis |
     | `sca (pip-audit)` | dependency audit |
     | `dockerfile-lint (hadolint)` | Dockerfile lint |
     | `build-scan (trivy)` | image build + HIGH/CRITICAL scan |

     Do **not** add `publish (ghcr)`: it only runs on pushes to `main`.
6. Enable **Do not allow bypassing the above settings**.
7. Enable **Restrict who can push to matching branches** if you want pushes to go through PRs
   only; otherwise at minimum keep force pushes blocked (next step).
8. Leave **Allow force pushes** **unchecked**.
9. Leave **Allow deletions** **unchecked**.
10. Click **Create** (or **Save changes**).

## Option B — rulesets (recommended by GitHub)

1. **Settings** → **Rules** → **Rulesets** → **New branch ruleset**.
2. **Name:** `protect-main`; **Enforcement status:** `Active`.
3. **Bypass list:** leave empty (no admins, no apps).
4. **Target branches:** **Add target** → **Include default branch**.
5. Enable these rules:
   - **Require a pull request before merging** → required approvals `1`, dismiss stale
     approvals, require conversation resolution.
   - **Require status checks to pass** → add the six checks in the table above; enable
     “Require branches to be up to date”.
   - **Block force pushes**.
   - **Restrict deletions**.
   - **Require code scanning results** (optional, once CodeQL/SARIF is added).
6. **Create**.

## Verify the protection

1. Push a trivial commit to a branch and open a PR.
2. Confirm all six checks appear and the merge button is disabled until they pass.
3. Try `git push --force origin main` from a local clone: GitHub must reject it with
   `protected branch hook declined`.
4. Confirm a direct push to `main` is rejected when “Require a pull request” is enabled.

## Make the GHCR package public (after the first successful `publish`)

The `publish` job pushes `ghcr.io/<owner>/<repo>:sha-<full-sha>`. GHCR creates the package
private by default, so a fresh package is not pullable by the instance or by anyone else until
its visibility is changed. Do this once, after the first `push` to `main` has produced an image.

1. Open the repository on GitHub.
2. In the right sidebar, click **Packages** (or go to
   `https://github.com/<owner>?tab=packages` for a personal account, or
   `https://github.com/orgs/<org>/packages` for an organization).
3. Click the `kasuwa-ledger` container package.
4. Click **Package settings** (right sidebar).
5. Scroll to **Danger Zone** → **Change visibility** → **Change visibility**.
6. Choose **Public**, read the warning, type the package name (`kasuwa-ledger`) to confirm, and
   click **I understand the consequences, change package visibility**.
7. Still in **Package settings**, under **Manage access** (or **Manage Actions access**), confirm
   the repository is linked so the `publish` job can keep writing. If it is missing, click
   **Add repository**, select this repository, and grant **Write**.
8. (Optional) Add a description and confirm the package shows the repository link, which comes
   from the `org.opencontainers.image.source` label set in the workflow.

After this, verify anonymously from a machine that is not logged in:

```bash
docker logout ghcr.io
docker pull ghcr.io/<owner>/<repo>:sha-<full-sha>
```

Only make the package public if the image contains no secrets. It is built from this repository
and `deploy/.env` is excluded by `app/Dockerfile.dockerignore`, so no credentials are baked in.

## Add repository variables

`ci.yml` needs **no** repository variables: it uses the automatic `GITHUB_TOKEN` and
`github.*` context. The deploy, backup-verification and infrastructure workflows read the
variables below; the host compose stack gets its runtime values from SSM Parameter Store, not
GitHub variables. Add the required variables before enabling those workflows.

1. Open the repository → **Settings** → **Secrets and variables** → **Actions**.
2. Select the **Variables** tab (not **Secrets**).
3. Click **New repository variable** once per row below.

   | Variable | Example value | Consumed by |
   |---|---|---|
   | `DEPLOY_ENABLED` | `true` or `false` | gate for deploy and backup-verify; set `false` while production is destroyed |
   | `AWS_DEPLOY_ROLE_ARN` | `arn:aws:iam::123456789012:role/kasuwa-deploy` | OIDC role assumed by deploy and backup-verify; the ARN is an identifier, not a credential |
   | `AWS_PLAN_ROLE_ARN` | `arn:aws:iam::123456789012:role/kasuwa-plan` | OIDC role assumed by `infra.yml` for pull-request plans; plan is skipped until this is set |
   | `AWS_REGION` | `us-east-1` | region for OIDC, EC2 discovery, SSM calls and the Terraform plan (defaults to `us-east-1` for `infra.yml`) |
   | `DOMAIN` | `kasuwa-ledger.duckdns.org` | runner smoke test URL (`https://$DOMAIN`) and the production Terraform `domain_name` |
   | `CURL_INSECURE` | `true` or `false` | passed to `smoke-test.sh` so a staging certificate is accepted; set `false` once production TLS is trusted |
   | `TF_STATE_BUCKET_NAME` | `kasuwa-ledger-tfstate-123456789012` | optional: overrides the default Terraform state bucket name derived from the account ID |
   | `TF_BACKUPS_BUCKET_NAME` | `kasuwa-ledger-backups-123456789012` | optional: overrides the default backups bucket name derived from the account ID |

   For the plan workflow the state and backups bucket names default to the deterministic
   `kasuwa-ledger-*-<account-id>` names created by `infra/bootstrap`; set the two optional
   bucket overrides only if bootstrap was applied with a different `bucket_prefix` or account
   layout.

   Also create the GitHub `production` environment with required reviewers; the
   `kasuwa-deploy` role trusts only the `environment:production` OIDC subject.

   If the repository issues **immutable** OIDC subjects (`use_immutable_subject: true`, the
   default for newer repositories), the subject is
   `repo:<owner>@<owner-id>/<repo>@<repo-id>:...` instead of `repo:<owner>/<repo>:...`. Check with
   `gh api repos/<owner>/<repo>/actions/oidc/customization/sub` and set `github_owner_id` plus
   `github_repository_id` in `infra/bootstrap/terraform.tfvars` when it is enabled. Otherwise the
   trust policies never match and OIDC fails with
   `Not authorized to perform sts:AssumeRoleWithWebIdentity`.

4. Do **not** create `GITHUB_TOKEN`; it is injected automatically.
5. `GITLEAKS_LICENSE` is a **secret**, not a variable, and only required when this repository
   belongs to an organization. Add it under the **Secrets** tab for an org repo; personal
   accounts do not need it.
6. AWS access uses OIDC: store no `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY` anywhere.

`infra.yml` posts or updates one pull-request comment per PR using the automatic
`GITHUB_TOKEN`; it needs `pull-requests: write` only on the `plan` job. The workflow never
applies Terraform changes. Until `AWS_PLAN_ROLE_ARN`, `DOMAIN` and the state backend exist, the
plan job posts a skip comment and the `fmt`, `validate` and `checkov` jobs still run.

## Notes

- Check names include the parentheses exactly as displayed in the workflow.
- Required checks only appear after the workflow has run once on a PR.
- `CODEOWNERS` assigns every path to `@man-like-duke`; update it if ownership changes.
