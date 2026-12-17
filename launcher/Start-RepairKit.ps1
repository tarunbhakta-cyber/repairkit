<#
.SYNOPSIS
    RepairKit launcher. Checks for a signed update at startup, then starts the right version's console.
    Started by RepairKit.cmd. Options it does not know are passed to the console.
#>
[CmdletBinding()]
param(
    [string]$Root,
    [switch]$NoUpdate,
    [switch]$Rollback,
    [switch]$CopyToLocal,
    [string]$LocalRoot = (Join-Path $env:ProgramData 'RepairKit'),
    [switch]$NoLocalAcl,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$ConsoleArgs = @()
)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $PSCommandPath
Import-Module (Join-Path $here 'KitUpdate.psm1') -Force
if (-not $Root) { $Root = Split-Path -Parent (Split-Path -Parent $here) }
$layout = Get-KitLayout -Root $Root
$launcherVersion = (Get-Content -LiteralPath (Join-Path $here 'launcher-version.txt') -Raw).Trim()
$keyPath = Join-Path $here 'release-key.xml'
$publicKey = $null
if (Test-Path -LiteralPath $keyPath -PathType Leaf) { $publicKey = Get-Content -LiteralPath $keyPath -Raw }
$ConsoleArgs = @($ConsoleArgs | Where-Object { $null -ne $_ })
if ($NoLocalAcl -and -not (Test-KitTestMode)) {
    Write-Host '-NoLocalAcl is only for tests and is not allowed here. The local RepairKit folder is always created with administrator-only permissions.' -ForegroundColor Red
    exit 1
}

if ($Rollback) {
    if (-not (Test-KitWritable -Path $layout.Kit)) {
        Write-Host 'Rollback is not possible on read-only media. Run it from a writable RepairKit stick or folder.' -ForegroundColor Red
        exit 1
    }
    $cur = Get-CurrentKitVersion -Layout $layout
    if (-not $cur) {
        Write-Host 'No RepairKit version is installed here, so there is nothing to roll back.' -ForegroundColor Red
        exit 1
    }
    if (-not ($ConsoleArgs -contains '-Yes')) {
        $a = Read-Host "Roll back RepairKit $cur to the previous version? [y/N]"
        if ($a -notmatch '^[Yy]') { Write-Host 'Rollback cancelled.'; exit 1 }
    }
    $r = Invoke-KitRollback -Layout $layout
    Write-Host $r.Reason
    if ($r.RolledBack) { exit 0 } else { exit 1 }
}

$writable = Test-KitWritable -Path $layout.Kit
$outputRoot = $layout.Output
$cacheRoot = $layout.Cache
$stickCache = $layout.Cache
$runningLocal = $false
if (-not $writable) {
    if ($CopyToLocal) {
        Write-Host "RepairKit is on read-only media. Copying it to $LocalRoot ..." -ForegroundColor Cyan
        $layout = Copy-KitToLocal -Layout $layout -LocalRoot $LocalRoot -NoAcl:$NoLocalAcl
        $writable = $true
        $runningLocal = $true
        $outputRoot = $layout.Output
        $cacheRoot = $layout.Cache
    } else {
        Initialize-KitLocalRoot -LocalRoot $LocalRoot -NoAcl:$NoLocalAcl
        $outputRoot = Join-Path $LocalRoot 'output'
        $cacheRoot = Join-Path $LocalRoot 'cache'
        Write-Host 'RepairKit is running from read-only media, so it cannot update itself here. Use -CopyToLocal to copy it to this PC and update.' -ForegroundColor Yellow
    }
}
$ci = [array]::IndexOf($ConsoleArgs, '-OutputRoot')
if ($ci -ge 0 -and ($ci + 1) -lt $ConsoleArgs.Count) { $outputRoot = $ConsoleArgs[$ci + 1] }
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
$ki = [array]::IndexOf($ConsoleArgs, '-CacheRoot')
if ($ki -ge 0 -and ($ki + 1) -lt $ConsoleArgs.Count) { $cacheRoot = $ConsoleArgs[$ki + 1] }
New-Item -ItemType Directory -Path $cacheRoot -Force | Out-Null

$settings = Read-KitSettings -Layout $layout
$pending = Get-PendingSessionVersion -OutputRoot $outputRoot
$pendingRoot = $outputRoot
if (-not $writable) {
    # Read-only media: a session may have been started on the stick earlier, or on this PC. Use the newest.
    $stickPending = Get-PendingSessionVersion -OutputRoot $layout.Output
    if ($stickPending -and (-not $pending -or [string]::CompareOrdinal($stickPending.StartedAt, $pending.StartedAt) -gt 0)) {
        $pending = $stickPending
        $pendingRoot = $layout.Output
        Write-Host "The unfinished session is on read-only media and cannot be resumed there. Use -CopyToLocal or a writable stick to resume it. Running its version only." -ForegroundColor Yellow
    }
}
if ($pending) {
    Write-Host "An unfinished session exists ($($pending.Directory)). Skipping the update check so it resumes with the same version." -ForegroundColor Yellow
} elseif ($NoUpdate -or -not $writable) {
    # No update check.
} elseif (-not $publicKey) {
    Write-Host 'Updates are off: this launcher has no release key.' -ForegroundColor Yellow
} elseif (-not $settings.UpdateSource) {
    Write-Host 'Updates are off: no update source in config\settings.json.' -ForegroundColor Yellow
} else {
    Write-Host 'Checking for a RepairKit update...' -ForegroundColor Cyan
    $u = Invoke-KitUpdate -Layout $layout -Source $settings.UpdateSource -PublicKeyXml $publicKey -LauncherVersion $launcherVersion
    $color = 'Gray'
    if ($u.Updated) { $color = 'Green' }
    Write-Host $u.Reason -ForegroundColor $color
    if ($u.LauncherStaged -and -not $u.Updated -and $runningLocal) {
        Write-Host 'This release needs a newer launcher than the one on the stick. Update the stick itself on a writable PC (run New-RepairKitStick.ps1 or start the stick there). The copy on this PC cannot switch launchers.' -ForegroundColor Yellow
        Remove-Item -LiteralPath $layout.LauncherNew -Recurse -Force -ErrorAction SilentlyContinue
    } elseif ($u.LauncherStaged) { Write-Host 'A launcher update is ready. It takes effect the next time RepairKit starts.' -ForegroundColor Yellow }
}

$run = Resolve-RunVersion -Layout $layout -OutputRoot $pendingRoot
if (-not $run.Version) {
    Write-Host 'No RepairKit version is installed here. Create the stick with launcher\New-RepairKitStick.ps1.' -ForegroundColor Red
    exit 1
}
if ($run.Reason) { Write-Host $run.Reason -ForegroundColor Yellow }
if ($pending -and $pending.KitVersion -and -not (@(Get-InstalledKitVersions -Layout $layout) -contains $pending.KitVersion)) {
    Write-Host "The unfinished session started with RepairKit $($pending.KitVersion), which is no longer on this stick, so it will continue with $($run.Version)." -ForegroundColor Yellow
}
Write-Host "Starting RepairKit $($run.Version) from $($run.Path)" -ForegroundColor Cyan

if (-not $writable -or $runningLocal) {
    # Read-only media: bring the stick's pre-filled tool cache to this PC. Tools are re-verified when used, so this adds no trust.
    try {
        $tcModule = Join-Path $run.Path 'engine\ToolCache.psm1'
        if ((Test-Path -LiteralPath $stickCache -PathType Container) -and (Test-Path -LiteralPath $tcModule -PathType Leaf)) {
            Import-Module $tcModule -Force
            if (Get-Command Copy-KitToolCache -ErrorAction SilentlyContinue) {
                $seeded = Copy-KitToolCache -From $stickCache -To $cacheRoot
                if ($seeded -gt 0) { Write-Host "Copied $seeded cached tool(s) from the stick to $cacheRoot" -ForegroundColor Cyan }
            }
        }
    } catch {
        Write-Warning "Could not copy the stick's tool cache: $($_.Exception.Message)"
    }
}

$console = Join-Path $run.Path 'RepairKit-Console.ps1'
$childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $console)
if (-not ($ConsoleArgs -contains '-OutputRoot')) { $childArgs += @('-OutputRoot', $outputRoot) }
$labor = Join-Path $layout.Config 'labor-times.json'
if ((Test-Path -LiteralPath $labor) -and -not ($ConsoleArgs -contains '-LaborTimesPath')) { $childArgs += @('-LaborTimesPath', $labor) }
if (-not ($ConsoleArgs -contains '-CacheRoot')) { $childArgs += @('-CacheRoot', $cacheRoot) }
$childArgs += $ConsoleArgs
# Interactive hand-off: the console is the program the tech is using, so it has no timeout.
& (Join-Path $PSHOME 'powershell.exe') @childArgs
exit $LASTEXITCODE
