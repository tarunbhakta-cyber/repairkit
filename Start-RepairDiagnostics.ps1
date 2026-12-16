<#
.SYNOPSIS
    One-step repair diagnostics for techs: intake questions, collection, analysis, report.

.DESCRIPTION
    Normally started by double-clicking Run-RepairDiagnostics.cmd. Elevates itself, asks a
    few intake questions, runs Collect-RepairDiagnostics.ps1, then Analyze-RepairDiagnostics.ps1,
    and opens the HTML report. Results are saved in .\diagnostic-output next to this script
    (or on the Desktop if this folder is read-only).

.EXAMPLE
    .\Start-RepairDiagnostics.ps1
    .\Start-RepairDiagnostics.ps1 -Quick -NoPrompt
    .\Start-RepairDiagnostics.ps1 -Full -Ticket 1042 -Symptom "Random restarts while gaming"
#>
[CmdletBinding()]
param(
    [switch]$Quick,
    [switch]$Full,
    [switch]$NoPrompt,
    [string]$Ticket,
    [string]$Symptom,
    [string]$OutputRoot,
    [int]$DaysBack = 30,
    [switch]$NoOpen
)

$ErrorActionPreference = "Continue"
$here = Split-Path -Parent $PSCommandPath

function Wait-ForClose {
    if (-not $NoPrompt) {
        Write-Host ""
        Read-Host "Press Enter to close" | Out-Null
    }
}

function Read-Answer {
    param([string]$Prompt, [string]$Default = "")
    if ($NoPrompt) { return $Default }
    $suffix = if ($Default) { " [$Default]" } else { "" }
    $answer = Read-Host "$Prompt$suffix"
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
    return $answer.Trim()
}

# ---------------------------------------------------------------------------------------------
# Elevate
# ---------------------------------------------------------------------------------------------

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    Write-Host "Administrator rights are needed for accurate results. Requesting elevation..." -ForegroundColor Yellow
    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"")
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [System.Management.Automation.SwitchParameter]) {
            if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" }
        } else {
            $argList += "-$($kv.Key)"
            $argList += "`"$($kv.Value -replace '"', "'")`""
        }
    }
    try {
        Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs -WorkingDirectory $here -ErrorAction Stop | Out-Null
        return
    } catch {
        Write-Warning "Elevation was cancelled or failed: $($_.Exception.Message)"
        $go = Read-Answer "Continue WITHOUT admin rights? Results will be incomplete (y/N)" "N"
        if ($go -notmatch "^[Yy]") { Wait-ForClose; return }
    }
}

try { $Host.UI.RawUI.WindowTitle = "Repair Diagnostics" } catch { }

Write-Host ""
Write-Host "==============================================" -ForegroundColor Cyan
Write-Host "  Repair Diagnostics" -ForegroundColor Cyan
Write-Host "  Read-only: nothing on this PC is changed." -ForegroundColor Cyan
Write-Host "==============================================" -ForegroundColor Cyan
Write-Host ""

# ---------------------------------------------------------------------------------------------
# Output location
# ---------------------------------------------------------------------------------------------

if (-not $OutputRoot) { $OutputRoot = Join-Path $here "diagnostic-output" }
try {
    New-Item -ItemType Directory -Path $OutputRoot -Force -ErrorAction Stop | Out-Null
    $probe = Join-Path $OutputRoot (".write-test-" + [guid]::NewGuid().ToString("N"))
    [System.IO.File]::WriteAllText($probe, "x")
    Remove-Item -LiteralPath $probe -Force
} catch {
    $OutputRoot = Join-Path ([Environment]::GetFolderPath("Desktop")) "RepairDiagnostics"
    New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    Write-Host "Script folder is not writable; saving results to $OutputRoot" -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------------------------
# Intake
# ---------------------------------------------------------------------------------------------

if (-not $NoPrompt) {
    Write-Host "Intake (press Enter to skip any question)" -ForegroundColor White
    Write-Host ""
}
$intake = [ordered]@{
    Ticket = if ($Ticket) { $Ticket } else { Read-Answer "Ticket / customer name" }
    Symptom = if ($Symptom) { $Symptom } else { Read-Answer "What is the problem? (e.g. blue screens, freezes, random shutdowns, slow)" }
    Started = Read-Answer "When did it start?"
    Pattern = Read-Answer "Constant or intermittent? When does it happen? (gaming, on battery, at startup...)"
    RecentChanges = Read-Answer "Recent changes? (updates, new software/hardware, drops, spills, power outage)"
    AlreadyTried = Read-Answer "What has already been tried?"
    Technician = Read-Answer "Technician"
    IntakeTime = (Get-Date).ToString("yyyy-MM-dd HH:mm")
}

if ($Full) {
    $runHealth = $true
} elseif ($Quick) {
    $runHealth = $false
} else {
    Write-Host ""
    Write-Host "Scan type:" -ForegroundColor White
    Write-Host "  [F] Full  - adds Windows health checks (SFC, DISM, chkdsk scan). 15-30 minutes. Most accurate."
    Write-Host "  [Q] Quick - logs, hardware, storage, crashes. About 3-6 minutes."
    $choice = Read-Answer "Choose F or Q" "F"
    $runHealth = ($choice -notmatch "^[Qq]")
}

Write-Host ""
Write-Host "Tip: keep laptops plugged in and leave the PC alone until this finishes." -ForegroundColor DarkGray
Write-Host ""

# ---------------------------------------------------------------------------------------------
# Collect
# ---------------------------------------------------------------------------------------------

$collector = Join-Path $here "engine\Collect-RepairDiagnostics.ps1"
$analyzer = Join-Path $here "engine\Analyze-RepairDiagnostics.ps1"
foreach ($required in $collector, $analyzer) {
    if (-not (Test-Path -LiteralPath $required)) {
        Write-Host "Missing file: $required. Copy the whole repair folder, not just this script." -ForegroundColor Red
        Wait-ForClose
        return
    }
}

$collectArgs = @{
    OutputRoot = $OutputRoot
    DaysBack = $DaysBack
    Intake = $intake
    PassThru = $true
}
if ($runHealth) { $collectArgs.RunHealthChecks = $true }

$result = & $collector @collectArgs | Where-Object { $_ -and $_.PSObject.Properties.Name -contains "FolderPath" } | Select-Object -Last 1
if (-not $result) {
    Write-Host "Collection did not finish. See messages above." -ForegroundColor Red
    Wait-ForClose
    return
}

# ---------------------------------------------------------------------------------------------
# Analyze
# ---------------------------------------------------------------------------------------------

Write-Host ""
Write-Host "Analyzing..." -ForegroundColor Cyan
$package = if ($result.ZipPath) { $result.ZipPath } else { $result.FolderPath }
$analyzeArgs = @{ Path = $package; PassThru = $true }
if ($result.ZipPath) {
    $analyzeArgs.OutputPath = [System.IO.Path]::ChangeExtension($result.ZipPath, ".analysis.md")
}
$analysis = & $analyzer @analyzeArgs | Where-Object { $_ -and $_.PSObject.Properties.Name -contains "HtmlPath" } | Select-Object -Last 1

Write-Host ""
Write-Host "==============================================" -ForegroundColor Green
Write-Host "  Done" -ForegroundColor Green
Write-Host "==============================================" -ForegroundColor Green
if ($analysis) {
    Write-Host "  Most likely cause : $($analysis.TopCause)"
    Write-Host "  Confidence        : $($analysis.Confidence)"
    Write-Host "  Report            : $($analysis.HtmlPath)"
}
Write-Host "  Evidence package  : $package"
Write-Host ""
Write-Host "Keep the package with the ticket. Re-run after the repair to confirm the errors stopped." -ForegroundColor DarkGray

if ($analysis -and -not $NoOpen) {
    try { Invoke-Item -LiteralPath $analysis.HtmlPath } catch { }
}

Wait-ForClose
