# Covisor — CI/CD Pipeline

Continuous integration and deployment for **Covisor**, a full-stack personal-finance application. This document describes the pipeline as it stands *after* the hardening pass described in [`decisions.md`](./decisions.md): code moves from a commit on `main` to running in production only after it is tested, scanned, built into an immutable image, deployed by digest, health-checked, and approved.

> **Note on redaction.** Concrete infrastructure identifiers (registry name, container FQDN, resource-group and subscription, region, company name) are not shown. The workflows themselves reference these only through GitHub Actions **Variables** and **Secrets** (`vars.ACR_NAME`, `vars.RESOURCE_GROUP`, `vars.CONTAINER_APP_NAME`, `secrets.AZURE_*`), so nothing environment-specific is hard-coded in version control.

---

## Stack at a glance

| Layer | Technology | How it ships |
| --- | --- | --- |
| Frontend | React + Vite (TypeScript) | Built and deployed to Azure Static Web Apps (with PR previews) |
| Backend | Node.js + Express (TypeScript) | Containerized, pushed to a private registry, run on Azure Container Apps |
| Database | PostgreSQL (Flexible Server) | Managed; schema migrations applied automatically at API boot |
| Registry | Azure Container Registry (private) | Stores `covisor-api` images, tagged by commit SHA |
| CI/CD | GitHub Actions | One CI gate + two deploy workflows + a break-glass script |

The repository is a **monorepo** with two deployable apps:

```
covisor/
├── .github/workflows/
│   ├── ci.yml                 # test + build + scan gate (PRs and main)
│   ├── deploy-backend.yml     # test -> build -> deploy API by digest
│   └── deploy-frontend.yml    # deploy web app + PR preview environments
├── scripts/
│   └── deploy-backend.ps1     # break-glass manual deploy / rollback
├── server/                    # Express API (Dockerized)
│   ├── Dockerfile
│   └── src/ ...
└── web/                       # Vite/React SPA
    └── src/ ...
```

---

## Pipeline overview

Every change is gated by CI first. Deploys are path-scoped so a frontend change never rebuilds the backend and vice versa.

```mermaid
flowchart TD
    PR[Pull request] --> CI[ci.yml: backend tests + web build + image scan]
    CI -->|preview| PREV[web PR preview environment]

    M[Push to main] --> Q{Which paths changed?}
    Q -->|server/**| B[deploy-backend.yml]
    Q -->|web/**| F[deploy-frontend.yml]

    B --> B1[Test gate]
    B1 --> B2[Build image, push by SHA, capture digest]
    B2 --> B3{production environment\nreviewer approval}
    B3 --> B4[Deploy pinned @digest]
    B4 --> B5[Health check /api/health]
    B5 -->|unhealthy| B6[Fail the deploy]

    F --> F1[Azure Static Web Apps deploy]
    F1 --> F2[Global CDN + TLS]
```

---

## The CI gate — `ci.yml`

**Trigger:** every pull request to `main` and every push to `main`.

Three jobs run in parallel:

- **backend** — `npm ci`, `npm run build` (type-check + compile), and `npm test`. The test suite runs in in-memory mode (no `DATABASE_URL` means the app uses an in-memory store), so **no Postgres is needed in CI**. A non-blocking `npm audit --audit-level=high` reports vulnerable dependencies.
- **web** — `npm ci` then `npm run build` (`tsc && vite build`), so a broken type or bad import fails here instead of shipping.
- **image-scan** — builds the production Docker image and runs a Trivy scan, failing on **CRITICAL, fixable** vulnerabilities (`ignore-unfixed: true`).

This gate is the foundation: `deploy-backend.yml` repeats the same test job before it builds anything, so nothing untested can reach the registry or production.

---

## Backend deploy — `deploy-backend.yml`

**Trigger:** push to `main` touching `server/**` (or manual `workflow_dispatch`).

Three sequential jobs, each depending on the previous:

1. **`test`** — the same `npm ci && npm run build && npm test` gate. Fails closed.
2. **`build`** — logs in to Azure via **OIDC federated credentials** (no stored registry password), authenticates to the registry with `az acr login`, then builds and pushes the image tagged with the commit SHA. The step captures the resulting **image digest** as a job output.
3. **`deploy`** — targets the **`production` GitHub Environment**, which enforces a required-reviewer approval before it runs. It updates the Container App to the exact `@sha256:...` **digest** from the build job (never `:latest`), resolves the app's public FQDN dynamically, then **polls `/api/health` for ~90 seconds and fails the deploy if the new revision never reports `{"ok":true}`**.

```yaml
# deploy job (excerpt)
deploy:
  needs: build
  environment: production            # reviewer approval gate
  steps:
    - uses: azure/login@v2           # OIDC — no long-lived secret
      with:
        client-id: ${{ secrets.AZURE_CLIENT_ID }}
        tenant-id: ${{ secrets.AZURE_TENANT_ID }}
        subscription-id: ${{ secrets.AZURE_SUBSCRIPTION_ID }}
    - name: Update Container App to new digest
      run: |
        az containerapp update \
          --name ${{ vars.CONTAINER_APP_NAME }} \
          --resource-group ${{ vars.RESOURCE_GROUP }} \
          --image ${{ vars.ACR_NAME }}.azurecr.io/covisor-api@${{ needs.build.outputs.digest }}
    - name: Health check   # polls /api/health, fails deploy if unhealthy
      run: ...
```

Because every image is addressable by both SHA tag and digest, **rollback is just re-deploying a previous digest** — which is exactly what the break-glass script does.

---

## Frontend deploy — `deploy-frontend.yml`

**Trigger:** push to `main` touching `web/**`, and pull-request events touching `web/**`.

- **Push to main** → the `Azure/static-web-apps-deploy` action installs, runs the Vite build, and publishes `web/dist/` to Azure Static Web Apps (global CDN, automatic TLS).
- **PR opened/updated** → the same action deploys an **isolated preview environment** on a throwaway URL and comments the link on the PR, so reviewers can click through the real built app before merge.
- **PR closed** → a `close_preview` job tears the preview environment down.

Routing between the SPA and the API is handled by `web/staticwebapp.config.json`: unmatched routes fall back to `index.html`, and `/api/*` is rewritten to the backend container.

---

## Backend build — the Dockerfile

Multi-stage build so the production image ships only runtime code:

```dockerfile
# Stage 1: build
FROM node:22-alpine AS builder
WORKDIR /app
COPY package*.json ./
RUN npm ci                                   # reproducible: matches the lockfile
COPY . .
RUN npm run build && cp -r src/migrations dist/migrations

# Stage 2: production — no devDependencies, no build tools
FROM node:22-alpine
WORKDIR /app
ENV NODE_ENV=production                      # forces prod auth, rejects dev bypass
ENV PORT=3000
COPY package*.json ./
RUN npm ci --omit=dev
COPY --from=builder /app/dist ./dist
USER node                                    # drop root
EXPOSE 3000
CMD ["npm", "start"]
```

Key properties: two stages keep the compiler and dev dependencies out of production; `npm ci` (not `npm install`) makes builds reproducible against `package-lock.json`; `NODE_ENV=production` is baked in so the app rejects the development auth bypass at boot; the container runs as the unprivileged **`node`** user; and schema migrations are bundled into `dist/` so they travel with the image. A `.dockerignore` excludes `node_modules`, `dist`, `.git`, and all `.env*` files from the build context.

---

## Database migrations

Migrations live in `server/src/migrations/*.sql` and are applied **automatically when the API boots**. The app records applied files in a `schema_migrations` table and skips anything already applied, so migrations are idempotent and never double-run. Because a new container revision runs pending migrations as it starts, schema changes ship *with* the code that needs them — there is no separate, out-of-band migration step to forget.

---

## Manual promotion / rollback — `deploy-backend.ps1`

Normal deploys are fully automated through Actions. The PowerShell script is a **break-glass tool** for recovery when Actions is unavailable — most importantly, rolling back to a known-good digest. It takes the image reference (a SHA tag or, preferably, a `@sha256` digest) as a parameter, reads infra identifiers from parameters or environment variables (nothing hard-coded), rolls the Container App, and **polls `/api/health`, throwing a non-zero exit if the app never becomes healthy**.

---

## Secrets management

No credential is committed. Secrets are split by where they are used.

**GitHub Actions — Secrets** (deploy-time identity):

| Secret | Purpose |
| --- | --- |
| `AZURE_CLIENT_ID` / `AZURE_TENANT_ID` / `AZURE_SUBSCRIPTION_ID` | OIDC federated login to Azure — no long-lived password |
| `AZURE_STATIC_WEB_APPS_API_TOKEN` | Deploy the frontend |
| `GITHUB_TOKEN` | Auto-provided; posts status / preview comments |

**GitHub Actions — Variables** (non-secret infra names): `ACR_NAME`, `RESOURCE_GROUP`, `CONTAINER_APP_NAME`.

**Cloud secret store** (injected into the running API as `secretref` env vars, never plain text): database connection string, third-party API keys and webhook signing secrets, the token-encryption key and audit salt, and the identity-provider (JWKS / audience / issuer) values.

Supporting hygiene: `.env*` is git-ignored and excluded from the Docker build context; registry auth uses short-lived tokens from `az acr login`; the image runs as non-root with `NODE_ENV=production`.

---

## Required one-time setup (outside the repo)

These configure the platform side the workflows assume:

1. **Azure OIDC federated credential** for the GitHub repo, with a service principal scoped `Contributor` on the production resource group only. Provides `AZURE_CLIENT_ID` / `AZURE_TENANT_ID` / `AZURE_SUBSCRIPTION_ID`.
2. **GitHub Environment `production`** with a required reviewer, so the backend deploy pauses for approval.
3. **Repo Variables** `ACR_NAME`, `RESOURCE_GROUP`, `CONTAINER_APP_NAME` and the secrets above.

---

## Possible next steps

- Promote `npm audit` and the HIGH-severity Trivy findings from report-only to hard gates once the dependency tree is clean.
- Add a **staging** Container App and deploy there automatically before requiring approval to production.
- Emit an SBOM per image and sign images (cosign) for supply-chain provenance.
