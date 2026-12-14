#!/usr/bin/env pwsh
#Requires -Version 7.4

# =============================================================================
# smoke-test.ps1: Start a built image, wait for its Docker health check, and clean up.
#   Reads PORT and HEALTH_PATH from <image>/metadata/.
#   Then runs <image>/smoke-test.ps1, if the image has one, for checks of its own.
#   With -Pull, the local copy of the image is removed and the image is pulled from the
#   registry first. Use that after a push, to check the image as others will get it.
#   On the machine that built the image, Docker may reuse layers it still holds, so this
#   does not replace a pull by a separate tool (CI uses Podman for that).
# =============================================================================

param (
    [Parameter(Mandatory)] [string] $Name,      # image slug, e.g. "config-server"
    [Parameter(Mandatory)] [string] $Registry,  # e.g. "steeltoe.azurecr.io"
    [Parameter(Mandatory)] [string] $Tag,       # e.g. "4.3.1" or "dev"
    [switch] $Pull,                             # test the image as pulled from the registry
    [int] $MaxAttempts = 60,
    [int] $DelaySeconds = 3
)

$ErrorActionPreference = 'Stop'

$imagesDirectory = Split-Path -Parent $PSCommandPath
$port            = (Get-Content (Join-Path $imagesDirectory $Name "metadata" "PORT")).Trim()
$healthPathFile  = Join-Path $imagesDirectory $Name "metadata" "HEALTH_PATH"
if (Test-Path $healthPathFile) {
    $healthPath = (Get-Content $healthPathFile).Trim()
} else {
    $healthPath = "/actuator/health"
}

$image = "$Registry/${Name}:$Tag"
$url   = "http://localhost:${port}${healthPath}"

Write-Host "Starting smoke test for $image"
Write-Host "Health endpoint: $url"

if ($Pull) {
    # Remove the local copy first: pulling a tag that is already present with the same
    # digest downloads and verifies nothing.
    docker image rm --force $image 2>&1 | Out-Null
    Write-Host "Pulling $image"
    docker pull $image
    if ($LASTEXITCODE -ne 0) {
        Write-Error "Smoke test FAILED: could not pull $image"
        exit 1
    }
}

$containerId = (docker run -d -p "${port}:${port}" $image).Trim()
Write-Host "Container started: $containerId"

# The image carries its own HEALTHCHECK (see healthcheck.Dockerfile). Wait for Docker to
# report the container as healthy, which is what "docker compose up --wait" relies on,
# then confirm the endpoint is also reachable through the published port.
$failure = $null
try {
    $healthy = $false
    for ($i = 1; $i -le $MaxAttempts; $i++) {
        $state = (docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' $containerId).Trim()
        Write-Host "attempt ${i}: container is $state"
        $status, $health = $state -split ' '
        if ($health -eq 'none') {
            $failure = "the image defines no HEALTHCHECK"
            break
        }
        if ($status -ne 'running') {
            $failure = "the container stopped (status: $status)"
            break
        }
        if ($health -eq 'healthy') {
            $healthy = $true
            break
        }
        Start-Sleep $DelaySeconds
    }

    if ($healthy) {
        $response = Invoke-WebRequest -Uri $url -TimeoutSec 5 -SkipHttpErrorCheck
        Write-Host "GET ${url}: HTTP $($response.StatusCode)"
        if ($response.StatusCode -ne 200) {
            $failure = "$url returned HTTP $($response.StatusCode)"
        }
    }
    elseif (-not $failure) {
        $failure = "the container was not healthy after $MaxAttempts attempts"
    }
}
catch {
    $failure = $_.Exception.Message
}
finally {
    if ($failure) {
        Write-Host "----- health check log -----"
        docker inspect --format '{{json .State.Health}}' $containerId
    }
    Write-Host "----- container logs -----"
    docker logs $containerId
    docker rm -f $containerId | Out-Null
}

if ($failure) {
    Write-Error "Smoke test FAILED: $failure"
    exit 1
}

Write-Host "Smoke test passed"

# An image can add checks of its own in <image>/smoke-test.ps1.
$imageSmokeTest = Join-Path $imagesDirectory $Name "smoke-test.ps1"
if (Test-Path $imageSmokeTest) {
    & $imageSmokeTest -Image $image
    if ($LASTEXITCODE -ne 0) {
        exit 1
    }
}
