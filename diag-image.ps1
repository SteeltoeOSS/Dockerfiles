#!/usr/bin/env pwsh
# TEMPORARY diagnostic (remove before merge): saves an image from the local Docker
# image store and prints its manifest layers next to the layers its config expects.
param (
    [Parameter(Mandatory)] [string] $Image,
    [Parameter(Mandatory)] [string] $Label
)

Write-Host "===== DIAG [$Label] $Image ====="
docker info --format 'storage driver: {{.Driver}} / {{json .DriverStatus}}'
docker version --format 'docker server: {{.Server.Version}}'

$dir = Join-Path ([System.IO.Path]::GetTempPath()) "diag-$([System.Guid]::NewGuid())"
New-Item -ItemType Directory -Path $dir | Out-Null
try {
    docker save $Image -o (Join-Path $dir "image.tar")
    tar -xf (Join-Path $dir "image.tar") -C $dir
    function Read-Blob([string] $digest) {
        Get-Content (Join-Path $dir "blobs" "sha256" ($digest -replace '^sha256:', '')) -Raw | ConvertFrom-Json
    }

    if (Test-Path (Join-Path $dir "index.json")) {
        $node = (Get-Content (Join-Path $dir "index.json") -Raw | ConvertFrom-Json).manifests[0]
        $manifest = Read-Blob $node.digest
        # Follow nested indexes down to the image manifest.
        while ($manifest.manifests) {
            $node = $manifest.manifests | Where-Object { $_.platform.os -ne 'unknown' } | Select-Object -First 1
            $manifest = Read-Blob $node.digest
        }
        Write-Host "manifest: $($node.digest) ($($manifest.mediaType))"
        $config = Read-Blob $manifest.config.digest
        $diffIds = @($config.rootfs.diff_ids)
        $layers = @($manifest.layers)
        Write-Host "manifest layers: $($layers.Count), config diff_ids: $($diffIds.Count)"
        for ($i = 0; $i -lt [Math]::Max($layers.Count, $diffIds.Count); $i++) {
            $layer = $layers[$i]
            $note = ''
            if ($layer -and $layer.mediaType -notmatch 'gzip|zstd' -and $layer.digest -ne $diffIds[$i]) {
                $note = '  <-- MISMATCH (uncompressed layer digest differs from diff_id)'
            }
            Write-Host ("{0,2} layer {1} {2,10} {3}  diff_id {4}{5}" -f $i, $layer.digest.Substring(7, 12), $layer.size, ($layer.mediaType -replace '.*\.', ''), $diffIds[$i].Substring(7, 12), $note)
        }
    }
    else {
        Write-Host "Not an OCI layout (classic image store); manifest.json:"
        Get-Content (Join-Path $dir "manifest.json") -Raw
    }
}
catch {
    Write-Host "DIAG failed: $_"
}
finally {
    Remove-Item -Recurse -Force $dir -ErrorAction Ignore
}
Write-Host "===== END DIAG [$Label] ====="
