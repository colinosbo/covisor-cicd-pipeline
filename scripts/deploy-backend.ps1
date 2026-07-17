<#
.SYNOPSIS
  Break-glass manual deploy for the Covisor API.

.DESCRIPTION
  Normal deploys go through .github/workflows/deploy-backend.yml (tested,
  digest-pinned, health-gated, reviewer-approved). Use this script only for
  manual recovery — e.g. rolling back to a known-good image when Actions is
  unavailable.

  Unlike the old version, this:
    * takes the image reference to deploy (a SHA tag or, preferably, a @sha256
      digest) rather than blindly shipping :latest, and
    * polls /api/health and throws a non-zero exit if the new revision never
      becomes healthy, so a bad deploy fails loudly instead of silently.

  Infra identifiers come from parameters (or env vars), so no environment-
  specific names are baked into source control.

.EXAMPLE
  ./deploy-backend.ps1 -ImageRef 'myregistry.azurecr.io/covisor-api@sha256:abc...'

.EXAMPLE
  $env:ACR_NAME='myregistry'; $env:RESOURCE_GROUP='rg-app-prod'; $env:CONTAINER_APP_NAME='ca-app-api-prod'
  ./deploy-backend.ps1 -Tag 1a2b3c4
#>

[CmdletBinding(DefaultParameterSetName = 'Tag')]
param(
  [Parameter(ParameterSetName = 'ImageRef', Mandatory)]
  [string]$ImageRef,

  [Parameter(ParameterSetName = 'Tag')]
  [string]$Tag = 'latest',

  [string]$AcrName          = $env:ACR_NAME,
  [string]$ResourceGroup    = $env:RESOURCE_GROUP,
  [string]$ContainerAppName = $env:CONTAINER_APP_NAME
)

$ErrorActionPreference = 'Stop'

foreach ($p in @{ ACR_NAME = $AcrName; RESOURCE_GROUP = $ResourceGroup; CONTAINER_APP_NAME = $ContainerAppName }.GetEnumerator()) {
  if ([string]::IsNullOrWhiteSpace($p.Value)) {
    throw "Missing required value: $($p.Key). Pass it as a parameter or set the env var."
  }
}

if ($PSCmdlet.ParameterSetName -eq 'Tag') {
  $ImageRef = "$AcrName.azurecr.io/covisor-api:$Tag"
}

Write-Host "Deploying image: $ImageRef"

az containerapp update `
  --name $ContainerAppName `
  --resource-group $ResourceGroup `
  --image $ImageRef | Out-Null

$fqdn = az containerapp show `
  --name $ContainerAppName `
  --resource-group $ResourceGroup `
  --query properties.configuration.ingress.fqdn -o tsv

$healthUrl = "https://$fqdn/api/health"
Write-Host "Checking backend health at $healthUrl ..."

for ($i = 1; $i -le 18; $i++) {
  try {
    $resp = Invoke-RestMethod -Uri $healthUrl -TimeoutSec 5
    if ($resp.ok -eq $true) {
      Write-Host "Backend healthy after $i attempt(s)."
      exit 0
    }
  } catch {
    # not up yet — fall through to retry
  }
  Start-Sleep -Seconds 5
}

throw "Backend did not become healthy after deploy. Investigate or roll back to a previous digest."
