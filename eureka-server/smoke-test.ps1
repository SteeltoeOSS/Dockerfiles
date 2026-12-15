#!/usr/bin/env pwsh
#Requires -Version 7.4

# =============================================================================
# eureka-server/smoke-test.ps1: Check that the Eureka dashboard's script and stylesheet are intact.
#   Run by ../smoke-test.ps1 after its own checks pass.
#
#   spring-cloud-netflix-eureka-server 5.1.0 was published with an empty dashboard script and
#   a stylesheet without the Bootstrap styles, while the page itself still returned HTTP 200
#   (https://github.com/spring-cloud/spring-cloud-netflix/issues/4637).
#
#   The test loads the dashboard, then requests every script and stylesheet the page refers
#   to, and fails when one is missing or too small to be real.
# =============================================================================

param (
    [Parameter(Mandatory)] [string] $Image,  # full image reference, e.g. "steeltoe.azurecr.io/eureka-server:dev"
    [int] $MinimumBytes = 20000              # the intact files are about 59 KB (script) and 169 KB (stylesheet)
)

$ErrorActionPreference = 'Stop'

$port     = (Get-Content (Join-Path $PSScriptRoot "metadata" "PORT")).Trim()
$baseUrl  = "http://localhost:$port"
$timeouts = @{ TimeoutSec = 20; OperationTimeoutSeconds = 20 }

Write-Host "Starting dashboard test for $Image"

$containerId = (docker run -d -p "${port}:${port}" $Image).Trim()
Write-Host "Container started: $containerId"

$failure = $null
try {
    $healthy = $false
    for ($i = 1; $i -le 60; $i++) {
        $state = (docker inspect --format '{{.State.Status}} {{.State.Health.Status}}' $containerId).Trim()
        if ($state -eq 'running healthy') { $healthy = $true; break }
        if (-not $state.StartsWith('running')) { break }
        Start-Sleep 2
    }
    if (-not $healthy) { throw "the container did not become healthy (state: $state)" }

    $page = (Invoke-WebRequest -Uri "$baseUrl/" @timeouts).Content
    $assets = @([regex]::Matches($page, '(?:src|href)="([^"]+\.(?:js|css))"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    if ($assets.Count -eq 0) { throw "the dashboard page refers to no script or stylesheet" }

    $problems = foreach ($asset in $assets) {
        $response = Invoke-WebRequest -Uri "$baseUrl/$($asset.TrimStart('/'))" -SkipHttpErrorCheck @timeouts
        $bytes = $response.RawContentLength
        Write-Host "${asset}: HTTP $($response.StatusCode), $bytes bytes"
        if ($response.StatusCode -ne 200) {
            "$asset returned HTTP $($response.StatusCode)"
        } elseif ($bytes -lt $MinimumBytes) {
            "$asset is only $bytes bytes"
        }
    }
    if ($problems) { $failure = $problems -join '; ' }
}
catch {
    $failure = $_.Exception.Message
}
finally {
    docker rm -f $containerId | Out-Null
}

if ($failure) {
    Write-Error "Dashboard test FAILED: $failure"
    exit 1
}

Write-Host "Dashboard test passed"
