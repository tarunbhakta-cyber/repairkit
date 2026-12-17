<#
.SYNOPSIS
    Builds a signed RepairKit release into a folder: manifest.json, manifest.sig, repairkit-<ver>.zip.
    The folder is a valid update source by itself (a share or a master stick can serve it).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutDir,
    [string]$Version,
    [string]$ContainerName = 'RepairKit-Release',
    [string]$PrivateKeyXml,
    [string]$PublicKeyPath,
    [string]$LauncherVersion,
    [string]$MinLauncher = '1.0.0',
    [string]$RepoRoot
)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
Import-Module (Join-Path $PSScriptRoot 'ReleaseSigning.psm1') -Force
Import-Module (Join-Path $RepoRoot 'engine\Common.psm1') -Force
Import-Module (Join-Path $RepoRoot 'launcher\KitUpdate.psm1') -Force
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not $Version) { $Version = (Get-Content -LiteralPath (Join-Path $RepoRoot 'VERSION') -Raw).Trim() }
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version '$Version' must look like 1.2.3." }
if ($MinLauncher -notmatch '^\d+\.\d+\.\d+$') { throw "MinLauncher '$MinLauncher' must look like 1.2.3." }
if ($LauncherVersion -and $LauncherVersion -notmatch '^\d+\.\d+\.\d+$') { throw "LauncherVersion '$LauncherVersion' must look like 1.2.3." }
$keyFile = $PublicKeyPath
if (-not $keyFile) { $keyFile = Join-Path $RepoRoot 'launcher\release-key.xml' }
if (-not (Test-Path -LiteralPath $keyFile -PathType Leaf)) { throw "No release public key at $keyFile. Run dev\New-SigningKey.ps1 first." }

$git = Invoke-Tool -FilePath 'git' -ArgumentList @('-C', $RepoRoot, 'ls-files') -TimeoutSec 60
if ($git.ExitCode -ne 0) { throw "git ls-files failed: $($git.Output)" }
$excluded = '^(tests|docs|dev|\.superpowers)/|^\.git'
$tracked = @(([string]$git.Output) -split "`r?`n" | Where-Object { $_ -and $_ -notmatch $excluded })

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$stage = Join-Path $OutDir "stage-$Version"
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    foreach ($f in $tracked) {
        $src = Join-Path $RepoRoot ($f -replace '/', '\')
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { continue }
        $dst = Join-Path $stage ($f -replace '/', '\')
        New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
        Copy-Item -LiteralPath $src -Destination $dst
    }
    $ascii = [Text.Encoding]::ASCII
    [IO.File]::WriteAllText((Join-Path $stage 'VERSION'), "$Version`n", $ascii)
    New-Item -ItemType Directory -Path (Join-Path $stage 'launcher') -Force | Out-Null
    Copy-Item -LiteralPath $keyFile -Destination (Join-Path $stage 'launcher\release-key.xml') -Force
    if ($LauncherVersion) { [IO.File]::WriteAllText((Join-Path $stage 'launcher\launcher-version.txt'), "$LauncherVersion`n", $ascii) }
    $launcherVersionText = (Get-Content -LiteralPath (Join-Path $stage 'launcher\launcher-version.txt') -Raw).Trim()

    $fileEntries = @(Get-ChildItem -LiteralPath $stage -Recurse -File | ForEach-Object {
        [ordered]@{
            path = $_.FullName.Substring($stage.Length + 1) -replace '\\', '/'
            sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    } | Sort-Object { $_.path })
    $launcherEntries = @($fileEntries | Where-Object { $_.path -like 'launcher/*' } | ForEach-Object {
        [ordered]@{ path = $_.path.Substring('launcher/'.Length); sha256 = $_.sha256 }
    })

    $zipName = "repairkit-$Version.zip"
    $zipPath = Join-Path $OutDir $zipName
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath, [IO.Compression.CompressionLevel]::Optimal, $false)

    $manifest = [ordered]@{
        schema = 1
        version = $Version
        released = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
        minLauncher = $MinLauncher
        zip = [ordered]@{ name = $zipName; sha256 = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant() }
        files = $fileEntries
        launcher = [ordered]@{ version = $launcherVersionText; files = $launcherEntries }
        tools = @()
    }
    $manifestPath = Join-Path $OutDir 'manifest.json'
    $sigPath = Join-Path $OutDir 'manifest.sig'
    [IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $manifest -Depth 6), (New-Object Text.UTF8Encoding($false)))
    # Fail loudly on anything the launcher would reject, before signing.
    $null = Read-ReleaseManifest -Path $manifestPath
    if ($PrivateKeyXml) {
        New-ReleaseSignature -DataPath $manifestPath -SignaturePath $sigPath -PrivateXml $PrivateKeyXml
    } else {
        New-ReleaseSignature -DataPath $manifestPath -SignaturePath $sigPath -ContainerName $ContainerName
    }
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}

[pscustomobject]@{ Version = $Version; OutDir = $OutDir; ZipPath = $zipPath; ManifestPath = $manifestPath; SignaturePath = $sigPath }
