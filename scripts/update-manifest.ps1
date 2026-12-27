#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Tag = $env:INPUT_TAG,
    [switch]$Force,
    [string]$Repo = 'ayangweb/EcoPaste',
    [string]$ManifestPath = (Join-Path $PSScriptRoot '..\bucket\ecopaste.json')
)

$ErrorActionPreference = 'Stop'

if ($env:INPUT_FORCE -eq 'true') {
    $Force = $true
}

function Invoke-Gh {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $output = & gh @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "gh $($Arguments -join ' ') failed with exit code $LASTEXITCODE"
    }
    return $output
}

function ConvertTo-ManifestJson {
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Manifest
    )

    $json = $Manifest | ConvertTo-Json -Depth 20
    $lines = foreach ($line in ($json -split "`r?`n")) {
        if ($line -match '^( +)(.*)$') {
            (' ' * ($Matches[1].Length * 2)) + $Matches[2]
        } else {
            $line
        }
    }
    return (($lines -join "`n") + "`n")
}

$manifestFullPath = [IO.Path]::GetFullPath($ManifestPath)
$hasManifest = Test-Path -LiteralPath $manifestFullPath

$apiPath = if ($Tag) {
    "repos/$Repo/releases/tags/$($Tag.Trim())"
} else {
    "repos/$Repo/releases/latest"
}

$releaseJson = (Invoke-Gh -Arguments @('api', $apiPath)) -join "`n"
$release = $releaseJson | ConvertFrom-Json

if ($release.draft -or $release.prerelease) {
    throw "Release $($release.tag_name) is a draft or prerelease."
}

$releaseTag = [string]$release.tag_name
if ($releaseTag -notmatch '^v?(\d+\.\d+\.\d+)$') {
    throw "Unsupported release tag '$releaseTag'; expected a stable version such as v1.2.3."
}
$version = $Matches[1]

if ($hasManifest -and -not $Force) {
    try {
        $currentManifest = Get-Content -LiteralPath $manifestFullPath -Raw | ConvertFrom-Json
    } catch {
        throw "Existing manifest is not valid JSON: $($_.Exception.Message)"
    }
    if ([string]$currentManifest.version -eq $version) {
        Write-Host "Manifest is already up to date at version $version."
        exit 0
    }
}

$assetNames = [ordered]@{
    '64bit' = "ecopaste-$version-windows-x64.exe"
    'arm64' = "ecopaste-$version-windows-arm64.exe"
}

$assetsByName = @{}
foreach ($asset in @($release.assets)) {
    $assetsByName[[string]$asset.name] = $asset
}

$missingAssets = New-Object System.Collections.Generic.List[string]
foreach ($arch in $assetNames.Keys) {
    $exeName = $assetNames[$arch]
    foreach ($name in @($exeName, "$exeName.sha256")) {
        $asset = $assetsByName[$name]
        if (-not $asset -or ($asset.state -and $asset.state -ne 'uploaded') -or [int64]$asset.size -le 0) {
            $missingAssets.Add($name)
        }
    }
}

if ($missingAssets.Count -gt 0) {
    $missingList = $missingAssets -join ', '
    if (-not $hasManifest) {
        Write-Host "Release $releaseTag does not provide portable Windows assets yet ($missingList); skipping."
        exit 0
    }
    throw "Release $releaseTag is missing required portable Windows assets: $missingList"
}

$tempDir = Join-Path ([IO.Path]::GetTempPath()) ("ecopaste-scoop-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempDir | Out-Null

try {
    $downloadArgs = @('release', 'download', $releaseTag, '--repo', $Repo, '--dir', $tempDir, '--clobber')
    foreach ($arch in $assetNames.Keys) {
        $exeName = $assetNames[$arch]
        $downloadArgs += @('--pattern', $exeName, '--pattern', "$exeName.sha256")
    }
    Invoke-Gh -Arguments $downloadArgs | Out-Null

    $hashes = [ordered]@{}
    foreach ($arch in $assetNames.Keys) {
        $exeName = $assetNames[$arch]
        $exePath = Join-Path $tempDir $exeName
        $shaPath = "$exePath.sha256"

        if (-not (Test-Path -LiteralPath $exePath) -or -not (Test-Path -LiteralPath $shaPath)) {
            throw "Missing downloaded files for $exeName."
        }

        $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $exePath).Hash.ToLowerInvariant()
        $shaText = (Get-Content -LiteralPath $shaPath -Raw).Trim()
        $shaMatch = [regex]::Match($shaText, '^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$')
        if (-not $shaMatch.Success) {
            throw "Unexpected checksum file format for $exeName.sha256."
        }

        $expectedHash = $shaMatch.Groups[1].Value.ToLowerInvariant()
        $expectedFileName = [IO.Path]::GetFileName($shaMatch.Groups[2].Value.Trim())
        if ($expectedFileName -ne $exeName) {
            throw "Checksum file for $exeName references '$expectedFileName'."
        }
        if ($expectedHash -ne $actualHash) {
            throw "SHA256 mismatch for $exeName`: expected $expectedHash, got $actualHash."
        }

        $asset = $assetsByName[$exeName]
        $actualSize = (Get-Item -LiteralPath $exePath).Length
        if ([int64]$asset.size -ne $actualSize) {
            throw "Size mismatch for $exeName`: release metadata says $($asset.size), downloaded $actualSize bytes."
        }

        $digestProperty = $asset.PSObject.Properties['digest']
        if ($digestProperty -and $digestProperty.Value) {
            $expectedDigest = "sha256:$actualHash"
            if ([string]$digestProperty.Value -ne $expectedDigest) {
                throw "GitHub asset digest mismatch for $exeName`: expected $expectedDigest, got $($digestProperty.Value)."
            }
        }

        $hashes[$arch] = $actualHash
        Write-Host "Verified $exeName ($actualHash)."
    }

    $downloadBase = "https://github.com/$Repo/releases/download/$releaseTag"
    $manifest = [ordered]@{
        version      = $version
        description  = 'Clipboard manager that remembers what you copy — text, images, files and folders'
        homepage     = 'https://github.com/ayangweb/EcoPaste'
        license      = 'Apache-2.0'
        notes        = 'EcoPaste keeps clipboard history and settings in %LOCALAPPDATA%\com.ayangweb.eco-paste; uninstalling does not remove them.'
        architecture = [ordered]@{
            '64bit' = [ordered]@{
                url  = "$downloadBase/ecopaste-$version-windows-x64.exe#/EcoPaste.exe"
                hash = $hashes['64bit']
            }
            arm64   = [ordered]@{
                url  = "$downloadBase/ecopaste-$version-windows-arm64.exe#/EcoPaste.exe"
                hash = $hashes['arm64']
            }
        }
        shortcuts    = @(, @('EcoPaste.exe', 'EcoPaste'))
        pre_uninstall = @(
            "if (`$cmd -eq 'uninstall') {"
            "    Get-Process -Name 'EcoPaste' -ErrorAction SilentlyContinue | Where-Object { `$_.Path -like `"`$scoopdir\apps\ecopaste\*`" } | Stop-Process -Force -ErrorAction SilentlyContinue"
            "    `$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'"
            "    `$runName = 'com.ayangweb.eco-paste'"
            "    `$run = Get-ItemProperty -Path `$runKey -Name `$runName -ErrorAction SilentlyContinue"
            "    if (`$run -and `$run.`$runName -like `"*`$scoopdir\apps\ecopaste\*`") {"
            "        Remove-ItemProperty -Path `$runKey -Name `$runName -ErrorAction SilentlyContinue"
            "        Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' -Name `$runName -ErrorAction SilentlyContinue"
            "    }"
            "    Get-ScheduledTask -TaskName 'EcoPasteAdmin-*' -ErrorAction SilentlyContinue | Where-Object { `$_.Actions.Execute -like `"`$scoopdir\apps\ecopaste\*`" } | Unregister-ScheduledTask -Confirm:`$false -ErrorAction SilentlyContinue"
            "}"
        )
        checkver     = [ordered]@{
            github = 'https://github.com/ayangweb/EcoPaste'
        }
        autoupdate   = [ordered]@{
            architecture = [ordered]@{
                '64bit' = [ordered]@{
                    url = "https://github.com/$Repo/releases/download/v`$version/ecopaste-`$version-windows-x64.exe#/EcoPaste.exe"
                }
                arm64   = [ordered]@{
                    url = "https://github.com/$Repo/releases/download/v`$version/ecopaste-`$version-windows-arm64.exe#/EcoPaste.exe"
                }
            }
            hash         = [ordered]@{
                url = '$url.sha256'
            }
        }
    }

    $manifestText = ConvertTo-ManifestJson -Manifest $manifest
    $parsed = $manifestText | ConvertFrom-Json
    if ([string]$parsed.version -ne $version) {
        throw 'Generated manifest failed validation.'
    }
    foreach ($arch in @('64bit', 'arm64')) {
        $entry = $parsed.architecture.$arch
        if ([string]$entry.url -notmatch '^https://github\.com/ayangweb/EcoPaste/releases/download/v\d+\.\d+\.\d+/ecopaste-\d+\.\d+\.\d+-windows-(x64|arm64)\.exe#/EcoPaste\.exe$') {
            throw "Generated manifest has an unexpected $arch download URL."
        }
        if ([string]$entry.hash -notmatch '^[0-9a-f]{64}$') {
            throw "Generated manifest has an invalid $arch hash."
        }
    }

    $manifestDir = Split-Path -Parent $manifestFullPath
    if (-not (Test-Path -LiteralPath $manifestDir)) {
        New-Item -ItemType Directory -Path $manifestDir | Out-Null
    }
    [IO.File]::WriteAllText($manifestFullPath, $manifestText, [Text.UTF8Encoding]::new($false))
    Write-Host "Updated $manifestFullPath for version $version."
} finally {
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
