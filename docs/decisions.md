# CI/CD — What Changed and Why

A decision log for the hardening pass on the Covisor pipeline. It records the state we started from, the problems found in a critical review, what we changed, and the reasoning. It also honestly notes one criticism that turned out to be wrong on closer inspection.

The paired [`pipeline.md`](./pipeline.md) describes the resulting pipeline as it stands now.

---

## Where we started

The original pipeline was two GitHub Actions workflows plus a manual PowerShell script:

- `deploy-backend.yml` — on push to `main` under `server/**`, build the Docker image and push `:latest` and `:${{ github.sha }}` to the registry using a stored registry **username/password**. It did **not** deploy.
- `deploy-frontend.yml` — on push to `main` under `web/**`, deploy `web/` to Azure Static Web Apps.
- `scripts/deploy-backend.ps1` — a local script that rolled the Container App to `:latest` and printed `/api/health`.

It worked, but it was really *CI without much CD, and CI that skipped testing*. The critical review below drove the changes.

---

## Problems found, and what we did about each

### 1. No test gate — the biggest gap
**Problem.** A full Vitest suite existed under `server/test/` (API, classifier, recurring, refunds, transfers, report scheduling), but nothing in CI ran it. Broken code could compile into an image and ship. For an app touching bank data and payments, that is the first thing to fix.

**Change.** Added `ci.yml`, which runs `npm ci && npm run build && npm test` for the backend and `npm run build` for the web app on every PR and push. `deploy-backend.yml` repeats the same test job as its first stage, so nothing untested can reach the registry.

**Why it was easy to wire.** The API's `makeStore()` falls back to an in-memory store when `DATABASE_URL` is unset, and the tests assert `mode.db == false`. So the suite runs on a bare runner with **no Postgres service** — a clean, fast gate.

### 2. "Deliberate manual promotion" was really just incomplete automation
**Problem.** Promotion to production was a local PowerShell script run from a developer's machine against their personal `az` login. There was no record of who deployed what, no reviewer, no environment protection. Framing that as a safety feature was generous; it was an unfinished CD half.

**Change.** The backend deploy now runs in Actions and targets a **`production` GitHub Environment** with a **required reviewer**. Approval is explicit and recorded, but the mechanics are automated and auditable. The PowerShell script was demoted to an explicit **break-glass / rollback** tool.

### 3. Deploying `:latest` — ambiguous and race-prone
**Problem.** The workflow carefully built a commit-SHA tag and then the deploy shipped `:latest`. `:latest` is the one tag that can point at something you didn't expect if two builds land close together, and it makes "what is actually running?" unanswerable.

**Change.** The build job now outputs the **image digest**, and the deploy pins `...covisor-api@sha256:...`. Fully reproducible; rollback is re-deploying a previous digest.

### 4. The health check checked nothing
**Problem.** The old script curled `/api/health` after updating but ignored the result. If the new revision was unhealthy, it was already live and serving.

**Change.** Both the deploy workflow and the break-glass script now **poll `/api/health` for ~90 seconds and fail** (non-zero exit / failed job) if the app never reports `{"ok":true}`. A bad deploy fails loudly.

### 5. Long-lived registry password
**Problem.** Registry auth used a username/password stored as GitHub secrets — a long-lived credential that can leak and must be rotated.

**Change.** Switched to **OIDC federated credentials** (`azure/login@v2` with `id-token: write`), then `az acr login` for short-lived registry tokens. No registry password or service-principal secret is stored in the repo.

### 6. `npm install` instead of `npm ci` in the Docker build
**Problem.** `npm install` can resolve dependencies differently from `package-lock.json`, so the image wasn't a reproducible build of a known dependency set.

**Change.** Both Docker stages now use `npm ci`, which installs exactly what the lockfile pins and fails if `package.json` and the lockfile have drifted.

### 7. Container ran as root
**Problem.** The production image ran as root — unnecessary privilege for a process that only reads its own code and talks to the network.

**Change.** Added `USER node` (the built-in unprivileged user in the official Node images).

### 8. No supply-chain or dependency scanning
**Problem.** For a fintech app pulling in Plaid, Stripe, and auth libraries, there was no dependency audit and no image vulnerability scan anywhere.

**Change.** `ci.yml` runs `npm audit` (report-only for now) and a **Trivy image scan** that fails on CRITICAL, fixable vulnerabilities. Kept deliberately un-strict at first (report HIGH, block only CRITICAL-fixable) so the gate is useful without blocking on unfixable transitive noise; it can be tightened as the tree is cleaned up.

### 9. Everything went straight to prod with no preview
**Problem.** Frontend changes deployed straight to production with no way to review the built app first.

**Change.** `deploy-frontend.yml` now deploys an **isolated preview environment** for each PR (Static Web Apps native feature) and tears it down when the PR closes. Staging for the backend is noted as a next step rather than implemented, because it needs real infrastructure to exist.

### 10. Infrastructure identifiers hard-coded in workflows
**Problem.** Registry hostname, resource group, and the container FQDN were written directly into the workflow files and script — both a redaction problem and a reuse problem.

**Change.** Infra identifiers now come from GitHub Actions **Variables/Secrets** (`vars.ACR_NAME`, `vars.RESOURCE_GROUP`, `vars.CONTAINER_APP_NAME`, `secrets.AZURE_*`) and the FQDN is resolved at deploy time via `az containerapp show`. Nothing environment-specific is committed.

---

## One criticism I got wrong

During the review I flagged that **database migrations were "disconnected from deploys"** and could cause the app to boot against a mismatched schema. Reading the code (`server/src/store.ts`) corrected me: `makeStore()` calls `store.migrate()` on startup, which creates a `schema_migrations` tracking table and applies only the pending `*.sql` files, idempotently. So migrations **do** ship with the code — a new revision applies them as it boots, and already-applied files are skipped. No change was needed here, and boot-time migration is a reasonable pattern at this scale. Recording the miss because being honest about what was already fine is as useful as fixing what wasn't.

*(One caveat worth noting for the future: because migrations run per-revision at boot, they should stay backward-compatible — additive — so the outgoing revision keeps working during a rolling deploy. That's a discipline to maintain, not a pipeline defect.)*

---

## Net effect

| Concern | Before | After |
| --- | --- | --- |
| Tests before ship | none | required gate (PR + pre-deploy) |
| Promotion to prod | local script, no record | Actions + required-reviewer environment |
| What gets deployed | `:latest` | pinned image digest |
| Bad deploy | silently live | health-gated, fails loudly |
| Registry auth | long-lived password | OIDC short-lived tokens |
| Reproducible build | `npm install` | `npm ci`, both stages |
| Container user | root | non-root `node` |
| Vuln scanning | none | npm audit + Trivy |
| Frontend review | straight to prod | per-PR preview environments |
| Infra identifiers | hard-coded | Variables/Secrets, resolved at runtime |

The remaining known gaps — turning report-only scans into hard gates, adding a real staging environment, and image signing / SBOMs — are listed as next steps in `pipeline.md`.
