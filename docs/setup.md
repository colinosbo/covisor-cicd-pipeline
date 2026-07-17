# Setup — Wiring the Pipeline to Your Azure Project

The workflows are environment-agnostic: every infrastructure identifier comes from GitHub **Variables** or **Secrets**, so adapting them to a new Azure project means configuring values, not editing YAML.

## 1. Azure resources (assumed to exist)

- An **Azure Container Registry** (private).
- An **Azure Container App** running the API, with external ingress and a `/api/health` endpoint returning `{"ok":true}`.
- An **Azure Static Web App** for the SPA.

## 2. OIDC federated credential (keyless deploys)

Create an app registration GitHub can exchange a short-lived token for — no stored password.

```bash
az ad app create --display-name "covisor-ci"
# note the appId, then:
az ad sp create --id <appId>

# least privilege: Contributor on the production resource group ONLY
az role assignment create \
  --assignee <appId> \
  --role Contributor \
  --scope /subscriptions/<SUBSCRIPTION_ID>/resourceGroups/<RESOURCE_GROUP>
```

Then add a **federated credential** (Portal → Entra → App registrations → your app → Certificates & secrets → Federated credentials → Add → GitHub Actions):
- Organization / repository: your repo
- Entity: **Branch** → `main` (add a second one for **Environment** → `production` if you gate on it)

## 3. GitHub repo configuration

**Settings → Secrets and variables → Actions → Variables:**

| Variable | Example |
| --- | --- |
| `ACR_NAME` | `myregistry` (becomes `myregistry.azurecr.io`) |
| `RESOURCE_GROUP` | `rg-app-prod` |
| `CONTAINER_APP_NAME` | `ca-app-api-prod` |

**Settings → Secrets and variables → Actions → Secrets:**

| Secret | Where it comes from |
| --- | --- |
| `AZURE_CLIENT_ID` | app registration (client) ID |
| `AZURE_TENANT_ID` | your tenant ID |
| `AZURE_SUBSCRIPTION_ID` | your subscription ID |
| `AZURE_STATIC_WEB_APPS_API_TOKEN` | Static Web App → Manage deployment token |

## 4. Protected production environment

**Settings → Environments → New environment → `production`:**
- Add yourself (or a team) as a **required reviewer**.

The backend deploy job declares `environment: production`, so GitHub pauses the run for approval before it touches prod.

## 5. Branch protection (recommended)

**Settings → Branches → add rule for `main`:**
- Require the **CI** status check to pass before merging.

## 6. Verify

Open a PR touching `web/**` → a preview environment should appear. Merge a change under `server/**` → the backend workflow runs the test gate, builds, waits for your approval, deploys the digest, and health-checks it.

---

### Local guard

Run the secret scanner before pushing, or install it as a hook:

```bash
bash scripts/preflight-secret-scan.sh
# or: ln -s ../../scripts/preflight-secret-scan.sh .git/hooks/pre-commit
```
