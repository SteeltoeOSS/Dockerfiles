#!/usr/bin/env pwsh

# =============================================================================
# build.ps1: build script for SteeltoeOSS Docker images
# =============================================================================

# -----------------------------------------------------------------------------
# help
# -----------------------------------------------------------------------------

<#
    .SYNOPSIS
    Build Steeltoe Docker images

    .DESCRIPTION
    Builds a specified Steeltoe Docker image.

    The image is tagged '<registry>/<image>:<tag>' where <tag> is the value of -Tag if
    specified; otherwise the image's metadata/IMAGE_VERSION when running in GitHub Actions;
    otherwise 'dev' for local builds.

    .PARAMETER Help
    Print this message.

    .PARAMETER List
    List available images.

    .PARAMETER DisableCache
    Disable the Docker build layer cache. Only affects the UAA server; a no-op for the
    Java images, which build from committed source.

    .PARAMETER Name
    Docker image name.

    .PARAMETER Tag
    Override the image tag.

    .PARAMETER Registry
    Set the container registry. Defaults to steeltoe.azurecr.io.

    .PARAMETER SmokeTest
    After building, run smoke-test.ps1 to start the image and verify the health endpoint returns HTTP 200.
#>

# -----------------------------------------------------------------------------
# args
# -----------------------------------------------------------------------------

param (
    [Switch] $Help,
    [Switch] $List,
    [Switch] $DisableCache,
    [Switch] $SmokeTest,
    [String] $Name,
    [String] $Tag,
    [String] $Registry
)

$ErrorActionPreference = 'Stop'

try {

    # -----------------------------------------------------------------------------
    # impl
    # -----------------------------------------------------------------------------

    if ($Registry) {
        $DockerOrg = $Registry
    }
    else {
        $DockerOrg = "steeltoe.azurecr.io"
    }

    if ($Help) {
        Get-Help $PSCommandPath -Detailed
        return
    }

    if ($Name -And $List) {
        throw "-Name and -List are mutually exclusive"
    }

    $ImagesDirectory = Split-Path -Parent $PSCommandPath

    if ($List) {
        Get-ChildItem -Path $ImagesDirectory -Directory | Where-Object { !$_.Name.StartsWith(".") -And $_.Name -NE "workspace" } | Select-Object Name
        return
    }

    if (!$Name) {
        throw "Name not specified; run with -Help for help"
    }

    $ImageDirectory = Join-Path $ImagesDirectory $Name
    if (!(Test-Path $ImageDirectory)) {
        throw "Unknown image $Name; run with -List to list available images"
    }

    $UsingPodman = $false
    if (!(Get-Command "docker" -ErrorAction SilentlyContinue)) {
        if (Get-Command "podman" -ErrorAction SilentlyContinue) {
            Write-Host "Adding docker alias for podman"
            Set-Alias "docker" "podman"
            $UsingPodman = $true
        }
        else {
            throw "'docker' command not found"
        }
    }

    if (Test-Path (Join-Path $ImageDirectory "metadata")) {
        $Version = Get-Content (Join-Path $ImageDirectory "metadata" "IMAGE_VERSION")
    }
    else {
        throw "No metadata found for $Name"
    }

    if ($Tag) {
        $ImageNameWithTag = "$DockerOrg/${Name}:$Tag"
    }
    elseif ($env:GITHUB_ACTIONS -eq "true") {
        $ImageNameWithTag = "$DockerOrg/${Name}:$Version"
    }
    else {
        $ImageNameWithTag = "$DockerOrg/${Name}:dev"
    }

    Write-Host "This image will be available as: $ImageNameWithTag"

    if ($Name -eq "uaa-server") {
        $Dockerfile = Join-Path $ImageDirectory Dockerfile
        if (!(Test-Path $Dockerfile)) {
            throw "No Dockerfile for $Name (expected $Dockerfile)"
        }

        if ($DisableCache) {
            Write-Host "Disabling Docker build cache"
            $NoCacheArg = "--no-cache"
        }
        else {
            $NoCacheArg = ""
        }

        $docker_command = "docker build $NoCacheArg -t $ImageNameWithTag $ImageDirectory --build-arg SERVER_VERSION=$Version"
        Write-Host $docker_command
        Invoke-Expression $docker_command
    }
    else {
        $supportedImages = @("config-server", "eureka-server", "spring-boot-admin")
        if ($Name -notin $supportedImages) {
            Write-Host "$Name is not currently supported by this script"
            exit 2
        }

        $workPath = "workspace"
        if (!(Test-Path $workPath)) {
            New-Item -ItemType Directory -Path $workPath | Out-Null
        }
        Push-Location $workPath
        try {
            $serverName = $Name -replace '-', ''
            $Version = Get-Content (Join-Path $ImageDirectory "metadata" "IMAGE_VERSION")

            Write-Host "Building server: $Name@$Version"
            Write-Host "Source files: $ImageDirectory/source"
            Write-Host "Working directory: $PWD"

            # Ensure clean workspace
            Remove-Item -Recurse -Force $serverName -ErrorAction Ignore
            if (Test-Path $serverName) {
                throw "Failed to remove existing workspace $serverName"
            }

            # Copy source from committed directory
            $sourceDir = Join-Path $ImageDirectory "source"
            if (!(Test-Path $sourceDir)) {
                throw "Source directory not found at $sourceDir. Run update-project.ps1 first."
            }

            Copy-Item -Path $sourceDir -Destination $serverName -Recurse -Force

            # gradle-wrapper.jar is not committed to source; download it from the Gradle GitHub repo
            $wrapperJarPath = Join-Path $serverName "gradle" "wrapper" "gradle-wrapper.jar"
            $wrapperPropertiesPath = Join-Path $serverName "gradle" "wrapper" "gradle-wrapper.properties"
            $wrapperPropertiesContent = Get-Content $wrapperPropertiesPath -Raw
            if ($wrapperPropertiesContent -match 'distributionUrl=.*gradle-(\d+(?:\.\d+)+)-') {
                $gradleVersion = $Matches[1]
            }
            else {
                throw "Could not determine Gradle version from $wrapperPropertiesPath"
            }

            if (!(Test-Path $wrapperJarPath)) {
                Write-Host "Downloading gradle-wrapper.jar for Gradle $gradleVersion..."
                Invoke-WebRequest `
                    -Uri "https://raw.githubusercontent.com/gradle/gradle/v$gradleVersion/gradle/wrapper/gradle-wrapper.jar" `
                    -OutFile $wrapperJarPath `
                    -UseBasicParsing
            }

            # Validate the wrapper jar against Gradle's published checksum so a tampered or
            # truncated download can never run on a build machine (supply-chain integrity).
            $shaContent = (Invoke-WebRequest `
                -Uri "https://services.gradle.org/distributions/gradle-$gradleVersion-wrapper.jar.sha256" `
                -UseBasicParsing).Content
            if ($shaContent -is [byte[]]) {
                $shaContent = [System.Text.Encoding]::ASCII.GetString($shaContent)
            }
            $expectedSha = $shaContent.Trim().ToLower()
            $actualSha = (Get-FileHash -Algorithm SHA256 -Path $wrapperJarPath).Hash.ToLower()
            if ($actualSha -ne $expectedSha) {
                throw "gradle-wrapper.jar checksum mismatch for Gradle $gradleVersion (expected $expectedSha, got $actualSha)"
            }
            Write-Host "Verified gradle-wrapper.jar checksum ($actualSha)"

            Push-Location $serverName
            try {
                # Ensure gradlew is executable (git does not preserve the execute bit on Windows)
                if ($IsLinux -or $IsMacOS) {
                    & chmod +x gradlew
                }

                # Build the image
                # Use the commit timestamp as the image creation date so identical source
                # produces an identical image digest. Falls back to the build.gradle default
                # (a fixed epoch) when git or commit metadata is unavailable.
                $gradleArgs = @("bootBuildImage", "--imageName=$ImageNameWithTag")
                if (Get-Command git -ErrorAction SilentlyContinue) {
                    $createdDate = (& git -C $ImagesDirectory show -s --format=%cI HEAD 2>$null)
                    if ($LASTEXITCODE -eq 0 -and $createdDate) {
                        $gradleArgs += "-PimageCreatedDate=$($createdDate.Trim())"
                    }
                }
                if ($env:GITHUB_ACTIONS -eq "true") {
                    $gradleArgs += "--no-daemon"
                }

                ./gradlew @gradleArgs
            }
            finally {
                Pop-Location
            }
        }
        finally {
            Pop-Location  # workspace
        }
    }

    if ($LASTEXITCODE -ne 0) {
        throw "Image build failed with exit code $LASTEXITCODE"
    }

    # TEMPORARY diagnostic (remove before merge)
    if ($env:GITHUB_ACTIONS -eq "true") {
        & "$ImagesDirectory/diag-image.ps1" -Image $ImageNameWithTag -Label "before health check layer"
    }

    # Add the health check layer (healthcheck.Dockerfile) on top of the image that was just
    # built. bootBuildImage cannot set a HEALTHCHECK, so this is a separate step, and the
    # UAA server goes through it as well so all images get the same health check.
    $healthPort = (Get-Content (Join-Path $ImageDirectory "metadata" "PORT")).Trim()
    $healthPathFile = Join-Path $ImageDirectory "metadata" "HEALTH_PATH"
    if (Test-Path $healthPathFile) {
        $healthPath = (Get-Content $healthPathFile).Trim()
    }
    else {
        $healthPath = "/actuator/health"
    }

    # Use the commit timestamp as the image creation date, like the bootBuildImage step,
    # and fall back to the same fixed epoch (1980-01-01) when git is unavailable.
    $sourceDateEpoch = "315532800"
    if (Get-Command git -ErrorAction SilentlyContinue) {
        $commitEpoch = (& git -C $ImagesDirectory show -s --format=%ct HEAD 2>$null)
        if ($LASTEXITCODE -eq 0 -and $commitEpoch) {
            $sourceDateEpoch = $commitEpoch.Trim()
        }
    }

    $healthCheckArgs = @(
        "build",
        "--file", (Join-Path $ImagesDirectory "healthcheck.Dockerfile"),
        "--tag", $ImageNameWithTag,
        "--build-arg", "BASE_IMAGE=$ImageNameWithTag",
        "--build-arg", "HEALTH_PORT=$healthPort",
        "--build-arg", "HEALTH_PATH=$healthPath",
        "--build-arg", "SOURCE_DATE_EPOCH=$sourceDateEpoch"
    )
    if ($UsingPodman) {
        # Podman builds OCI-format images by default, and that format has no HEALTHCHECK.
        $healthCheckArgs += @("--format", "docker")
    }
    # The build context is an empty directory: the Dockerfile copies nothing from it.
    $healthCheckContext = Join-Path ([System.IO.Path]::GetTempPath()) "steeltoe-healthcheck-$([System.Guid]::NewGuid())"
    New-Item -ItemType Directory -Path $healthCheckContext | Out-Null
    try {
        Write-Host "Adding health check: http://localhost:${healthPort}${healthPath}"
        docker @healthCheckArgs $healthCheckContext
        if ($LASTEXITCODE -ne 0) {
            throw "Adding the health check failed with exit code $LASTEXITCODE"
        }
    }
    finally {
        Remove-Item -Recurse -Force $healthCheckContext -ErrorAction Ignore
    }

    if ($SmokeTest) {
        $resolvedTag = ($ImageNameWithTag -split ':')[-1]
        & "$ImagesDirectory/smoke-test.ps1" -Name $Name -Registry $DockerOrg -Tag $resolvedTag
    }
}
catch {
    Write-Error "Build failed: $_"
    exit 1
}

