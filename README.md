<div align="center">

# 🚀 Production CI/CD Pipeline — Case Study

### Tested, scanned, digest-pinned, reviewer-gated, health-checked deployments for a full-stack fintech app on Azure.

*GitHub Actions · Docker · Azure Container Apps · Azure Static Web Apps · OIDC · Trivy*

<br>

![GitHub Actions](https://img.shields.io/badge/CI%2FCD-GitHub%20Actions-2088FF?logo=githubactions&logoColor=white)
![Docker](https://img.shields.io/badge/Build-Docker%20multi--stage-2496ED?logo=docker&logoColor=white)
![Azure](https://img.shields.io/badge/Deploy-Azure%20Container%20Apps-0078D4?logo=microsoftazure&logoColor=white)
![Auth](https://img.shields.io/badge/Cloud%20auth-OIDC%20(no%20stored%20secret)-5C2D91)
![Scan](https://img.shields.io/badge/Security-Trivy%20image%20scan-1904DA?logo=aqua&logoColor=white)
![License](https://img.shields.io/badge/License-MIT-blue)

</div>

---

## What this repo is

This is a **case study of a real CI/CD pipeline** I designed for **Covisor**, a full-stack personal-finance application (TypeScript API + React SPA) running on Azure. It contains the actual workflow definitions, the container build, the deploy tooling, and a written record of how the pipeline was hardened from a naive "build and hope" setup into a tested, auditable, reversible deployment system.

The application source itself lives in a private repo — this project is about the **DevOps engineering**: how code gets from a commit to production safely.

> Infrastructure identifiers (registry, resource group, container FQDN) are referenced only through GitHub Actions Variables/Secrets, never hard-coded — so these are the real files, unredacted in structure but free of environment specifics.

---

## The pipeline at a glance

```mermaid
flowchart TD
    PR[Pull request] --> CI["ci.yml<br/>backend tests · web build · Trivy image scan"]
    CI -->|web change| PREV[Ephemeral PR preview environment]

    M[Push to main] --> Q{Changed paths}
    Q -->|server/**| B["deploy-backend.yml"]
    Q -->|web/**| F["deploy-frontend.yml"]

    subgraph Backend CD
      B --> T[Test gate]
      T --> BLD[Build image · push by SHA · capture digest]
      BLD --> ENV{"production environment<br/>required reviewer"}
      ENV --> DEP["Deploy pinned @sha256 digest"]
      DEP --> HC[Health check /api/health]
      HC -->|unhealthy| FAIL[Fail the deploy]
    end

    F --> SWA[Azure Static Web Apps · global CDN + TLS]
```

**Design in one sentence:** every change is tested and scanned before it can build, every production deploy is an immutable image digest approved by a human and verified by a health check, and cloud access uses short-lived OIDC tokens instead of stored credentials.

---

## Highlights

| Capability | How |
| --- | --- |
| ✅ **Test gate** | Vitest suite + type-check run on every PR *and* again before any image is built. Runs with no database (in-memory mode), so it's fast and hermetic. |
| 🔒 **Keyless cloud auth** | `azure/login` via **OIDC federated credentials** — no long-lived registry password or service-principal secret in the repo. |
| 📌 **Immutable deploys** | Images are pushed by commit SHA; the deploy pins the resulting **`@sha256` digest** (never `:latest`), so what runs in prod is exactly what was tested. |
| 👤 **Human-gated releases** | Production deploy targets a GitHub **Environment with a required reviewer** — approvals are explicit and audited. |
| ❤️ **Health-gated rollout** | After deploy, the pipeline polls `/api/health` and **fails the deploy** if the new revision never becomes healthy. |
| 🧪 **Vulnerability scanning** | **Trivy** scans the built image; `npm audit` reports vulnerable dependencies. |
| 🌿 **Ephemeral previews** | Every frontend PR gets an isolated preview environment, torn down on close. |
| 📦 **Path-scoped** | Monorepo-aware triggers — a frontend change never rebuilds the backend, and vice versa. |
| 🔁 **One-command rollback** | A break-glass script re-deploys any previous digest and re-verifies health. |

---

## What's in here

```
.
├── .github/workflows/
│   ├── ci.yml                 # test + build + image scan (PRs and main)
│   ├── deploy-backend.yml     # test → build → digest-pinned, gated deploy
│   └── deploy-frontend.yml    # SPA deploy + ephemeral PR previews
├── docker/
│   └── Dockerfile             # multi-stage, non-root, reproducible (npm ci)
├── scripts/
│   ├── deploy-backend.ps1     # break-glass manual deploy / rollback
│   └── preflight-secret-scan.sh   # local guard: block commits containing secrets
├── examples/
│   ├── server.env.example
│   └── web.env.production.example
└── docs/
    ├── pipeline.md            # how the whole pipeline works (deep dive)
    ├── decisions.md           # what was hardened and WHY (before/after)
    └── setup.md               # wiring OIDC, environments, variables & secrets
```

---

## The hardening story (why it looks like this)

This pipeline didn't start out good. It began as *CI without CD, and CI that skipped testing.* The [decisions log](docs/decisions.md) documents each problem and fix honestly — including one criticism that turned out to be wrong on closer inspection. The short version:

| Concern | Before | After |
| --- | --- | --- |
| Tests before ship | none | required gate (PR + pre-deploy) |
| Promotion to prod | local script, no record | Actions + required-reviewer environment |
| What gets deployed | `:latest` | pinned image digest |
| Bad deploy | silently live | health-gated, fails loudly |
| Cloud auth | long-lived password | OIDC short-lived tokens |
| Reproducible build | `npm install` | `npm ci`, both stages |
| Container user | root | non-root |
| Vuln scanning | none | `npm audit` + Trivy |
| Frontend review | straight to prod | per-PR preview environments |

📖 **[docs/pipeline.md](docs/pipeline.md)** — full walkthrough · **[docs/decisions.md](docs/decisions.md)** — the reasoning · **[docs/setup.md](docs/setup.md)** — how to wire it up.

---

## Tech

**GitHub Actions** (CI/CD orchestration) · **Docker** multi-stage build · **Azure Container Apps** (API runtime) · **Azure Static Web Apps** (SPA + preview envs) · **Azure Container Registry** · **OIDC federated identity** · **Trivy** (image scanning) · **Vitest** (the test gate) · **PowerShell** + **Bash** tooling.

---

## Reusing this

The workflows are parameterized through repo **Variables** (`ACR_NAME`, `RESOURCE_GROUP`, `CONTAINER_APP_NAME`) and **Secrets** (`AZURE_CLIENT_ID/TENANT_ID/SUBSCRIPTION_ID`, `AZURE_STATIC_WEB_APPS_API_TOKEN`), so they can be adapted to another Azure project without touching the YAML. See **[docs/setup.md](docs/setup.md)**.

## License

[MIT](LICENSE)

<div align="center">
<sub>A DevOps engineering case study. The pipeline is real; environment specifics are redacted.</sub>
</div>
