#!/usr/bin/env pwsh
#Requires -Version 7.4

# =============================================================================
# spring-boot-admin/smoke-test.ps1: Check that Spring Boot Admin can proxy actuator requests.
#   Run by ../smoke-test.ps1 after its own checks pass.
#
#   The container's own health check does not cover this: Spring Boot Admin proxies actuator
#   requests to registered applications through Netty, and Netty can run out of direct memory
#   while /actuator/health still reports UP (see customizations/build.gradle.append).
#
#   The test registers Spring Boot Admin with itself, sends concurrent requests for its own
#   actuator endpoints through the instance proxy, and fails when a request fails or the
#   container log contains OutOfDirectMemoryError.
#
#   How much direct memory Netty uses depends on the number of processors, so the JVM is told
#   it has 32. That makes the result the same on a small CI runner as on a large workstation.
# =============================================================================

param (
    [Parameter(Mandatory)] [string] $Image,  # full image reference, e.g. "steeltoe.azurecr.io/spring-boot-admin:dev"
    [int] $Processors = 32,
    [int] $Rounds = 3,
    [int] $RequestsPerEndpoint = 10
)

$ErrorActionPreference = 'Stop'

$port      = (Get-Content (Join-Path $PSScriptRoot "metadata" "PORT")).Trim()
$baseUrl   = "http://localhost:$port"
$endpoints = @('health', 'conditions', 'loggers', 'configprops')

Write-Host "Starting proxy test for $Image ($Processors processors)"

# These endpoints are exposed only for this test, to have responses of a realistic size to proxy.
$containerId = (docker run -d -p "${port}:${port}" `
    -e "JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=$Processors" `
    $Image "--management.endpoints.web.exposure.include=$($endpoints -join ',')").Trim()
Write-Host "Container started: $containerId"

# -TimeoutSec only covers the wait for the response headers. Without -OperationTimeoutSeconds
# a response that stalls partway, which is how this failure shows up, would hang the test.
$timeouts = @{ TimeoutSec = 20; OperationTimeoutSeconds = 20 }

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

    # Inside the container, Spring Boot Admin reaches itself on localhost.
    $registration = @{
        name          = 'self'
        managementUrl = "$baseUrl/actuator"
        healthUrl     = "$baseUrl/actuator/health"
        serviceUrl    = "$baseUrl/"
    } | ConvertTo-Json
    $instanceId = (Invoke-RestMethod -Method Post -Uri "$baseUrl/instances" -ContentType 'application/json' -Body $registration @timeouts).id
    Write-Host "Registered instance $instanceId"

    # Wait until Spring Boot Admin has detected the instance's endpoints.
    $detected = @()
    for ($i = 1; $i -le 30; $i++) {
        $instance = Invoke-RestMethod -Uri "$baseUrl/instances/$instanceId" -Headers @{ Accept = 'application/json' } @timeouts
        $detected = @($instance.endpoints.id)
        if (-not ($endpoints | Where-Object { $_ -notin $detected })) { break }
        Start-Sleep 1
    }
    $missing = @($endpoints | Where-Object { $_ -notin $detected })
    if ($missing) { throw "endpoints not detected: $($missing -join ', ')" }

    $urls = foreach ($n in 1..$RequestsPerEndpoint) {
        foreach ($endpoint in $endpoints) { "$baseUrl/instances/$instanceId/actuator/$endpoint" }
    }
    $failed = 0
    foreach ($round in 1..$Rounds) {
        $statuses = $urls | ForEach-Object -ThrottleLimit $urls.Count -Parallel {
            $timeouts = $using:timeouts
            try {
                (Invoke-WebRequest -Uri $_ -Headers @{ Accept = 'application/json' } -SkipHttpErrorCheck @timeouts).StatusCode
            } catch {
                0  # no response
            }
        }
        $notOk = @($statuses | Where-Object { $_ -ne 200 })
        Write-Host "round ${round}: $($statuses.Count - $notOk.Count) of $($statuses.Count) proxied requests returned HTTP 200"
        $failed += $notOk.Count
    }

    Start-Sleep 2
    $errorCount = @(docker logs $containerId 2>&1 | Select-String -SimpleMatch 'OutOfDirectMemoryError').Count
    if ($errorCount -gt 0) {
        $failure = "the container log contains OutOfDirectMemoryError ($errorCount lines); $failed proxied requests failed"
    } elseif ($failed -gt 0) {
        $failure = "$failed proxied requests failed"
    }
}
catch {
    $failure = $_.Exception.Message
}
finally {
    if ($failure) {
        Write-Host "----- container logs (last 60 lines) -----"
        docker logs --tail 60 $containerId
    }
    docker rm -f $containerId | Out-Null
}

if ($failure) {
    Write-Error "Proxy test FAILED: $failure"
    exit 1
}

Write-Host "Proxy test passed"
