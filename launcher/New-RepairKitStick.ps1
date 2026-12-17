<#
.SYNOPSIS
    Creates a RepairKit USB stick (or folder) from an update source:
    github:<owner>/<repo>, or a folder made by dev\Build-Release.ps1.
    Existing config\ files (labor times, settings) are kept.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][string]$Source,
    [string]$PublicKeyPath
)
$ErrorActionPreference = 'Stop'
if (-not $PublicKeyPath) { $PublicKeyPath = Join-Path $PSScriptRoot 'release-key.xml' }
Import-Module (Join-Path $PSScriptRoot 'KitUpdate.psm1') -Force
if (-not (Test-Path -LiteralPath $PublicKeyPath -PathType Leaf)) { throw "No release public key at $PublicKeyPath." }
$publicKey = Get-Content -LiteralPath $PublicKeyPath -Raw
New-Item -ItemType Directory -Path $Target -Force | Out-Null
$layout = Get-KitLayout -Root $Target
$pend = Get-PendingSessionVersion -OutputRoot $layout.Output
if ($pend) {
    Write-Host "The output folder on $Target holds an unfinished session ($($pend.Directory)). Finish or resume it before recreating the stick." -ForegroundColor Red
    exit 1
}
foreach ($d in @($layout.Kit, $layout.Versions, $layout.Config, $layout.Cache, $layout.Tools, $layout.Output)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

$u = Invoke-KitUpdate -Layout $layout -Source $Source -PublicKeyXml $publicKey -LauncherVersion '0.0.0' -InstallLauncher
if (-not $u.Updated -and -not (Get-CurrentKitVersion -Layout $layout)) { throw "Could not install RepairKit: $($u.Reason)" }
Write-Host $u.Reason

$versionPath = Join-Path $layout.Versions (Get-CurrentKitVersion -Layout $layout)
Copy-Item -LiteralPath (Join-Path $versionPath 'RepairKit.cmd') -Destination (Join-Path $layout.Root 'RepairKit.cmd') -Force
$labor = Join-Path $layout.Config 'labor-times.json'
if (-not (Test-Path -LiteralPath $labor)) { Copy-Item -LiteralPath (Join-Path $versionPath 'labor-times.json') -Destination $labor }
$settings = Join-Path $layout.Config 'settings.json'
if (-not (Test-Path -LiteralPath $settings)) {
    [IO.File]::WriteAllText($settings, (ConvertTo-Json -InputObject ([ordered]@{ updateSource = $Source })), [Text.Encoding]::ASCII)
}
Write-Host "RepairKit is ready on $($layout.Root). Double-click RepairKit.cmd to start." -ForegroundColor Green
