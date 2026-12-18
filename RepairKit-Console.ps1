<#
.SYNOPSIS
    RepairKit console runner: scan, approve fixes, repair, verify, customer report.
    The GUI (Plan 3) replaces this for techs. This stays for scripted use and tests.
#>
[CmdletBinding()]
param(
    [string]$Ticket,
    [ValidateSet('Quick', 'Full', 'None')][string]$Scan = 'Quick',
    [string[]]$Fix = @(),
    [switch]$Yes,
    [string]$OverrideReason,
    [string]$Resume,
    [switch]$ListFixes,
    [switch]$SkipRestorePoint,
    [switch]$NoAdminCheck,
    [string]$FixesPath,
    [string]$OutputRoot,
    [string]$ReportFolder,
    [string]$LaborTimesPath,
    [string]$CacheRoot,
    [switch]$RefreshCache,
    [switch]$OfflineForTest
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $PSCommandPath
$kitVersion = $null
$versionFile = Join-Path $here 'VERSION'
if (Test-Path -LiteralPath $versionFile) { $kitVersion = (Get-Content -LiteralPath $versionFile -Raw).Trim() }
foreach ($m in 'Common', 'Snapshot', 'Session', 'FixLibrary', 'FixRunner', 'Safety', 'CustomerReport', 'ToolCache', 'WindowsUpdate', 'Defender', 'WindowsRepair', 'WinGet', 'RemoteAccess', 'ScamSigns') {
    Import-Module (Join-Path $here "engine\$m.psm1") -Force -Global
}
if (-not $FixesPath) { $FixesPath = Join-Path $here 'fixes' }
if ($Resume) {
    # A resumed session keeps the output and labor-time paths the launcher gave it, unless the caller passed others.
    try {
        $peek = Read-RepairSession -Directory $Resume
        $p = $peek.PSObject.Properties['OutputRoot']
        if (-not $PSBoundParameters.ContainsKey('OutputRoot') -and $p -and $p.Value) { $OutputRoot = [string]$p.Value }
        $p = $peek.PSObject.Properties['LaborTimesPath']
        if (-not $PSBoundParameters.ContainsKey('LaborTimesPath') -and $p -and $p.Value) { $LaborTimesPath = [string]$p.Value }
        $p = $peek.PSObject.Properties['CacheRoot']
        if (-not $PSBoundParameters.ContainsKey('CacheRoot') -and $p -and $p.Value) { $CacheRoot = [string]$p.Value }
    } catch { }
}
if (-not $OutputRoot) { $OutputRoot = Join-Path $here 'output' }
if (-not $LaborTimesPath) { $LaborTimesPath = Join-Path $here 'labor-times.json' }
if (-not $CacheRoot) { $CacheRoot = Join-Path $here 'cache' }
$toolCatalog = Join-Path $here 'engine\tool-catalog.json'

$library = @(Get-FixLibrary -Path $FixesPath)

if ($ListFixes) {
    $library | ForEach-Object { [pscustomobject]@{ Id = $_.Id; Risk = $_.Risk; Area = $_.Area; Title = $_.Title } } | Format-Table -AutoSize | Out-String -Width 200 | Write-Output
    exit 0
}

if ($RefreshCache) {
    $offline = $true
    if (-not ($OfflineForTest -and $env:RK_TEST -eq '1')) { $offline = -not (Test-Internet) }
    if ($offline) { Write-Host 'No internet: checking the cached tools only.' -ForegroundColor Yellow }
    try {
        New-Item -ItemType Directory -Path $CacheRoot -Force | Out-Null
        $results = @(Update-KitToolCache -CacheRoot $CacheRoot -CatalogPath $toolCatalog -Offline:$offline)
    } catch {
        Write-Host "Could not refresh the tool cache at ${CacheRoot}: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host 'If the cache is in an administrator-only folder, run RepairKit.cmd from an administrator prompt and try again.' -ForegroundColor Yellow
        exit 1
    }
    $results | ForEach-Object {
        $status = 'Not available'
        if ($_.Available) { $status = 'Ready' }
        [pscustomobject]@{ Id = $_.Id; Status = $status; Version = $_.Version; Note = $_.Reason }
    } | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Output
    if (@($results | Where-Object { -not $_.Available }).Count -gt 0) { exit 1 }
    exit 0
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $NoAdminCheck) {
    Write-Host 'RepairKit must run as Administrator. Use RepairKit.cmd.' -ForegroundColor Red
    exit 1
}

function Confirm-Tech {
    param([string]$Message)
    if ($Yes) { return $true }
    $a = Read-Host "$Message [Y/n]"
    return ($a -eq '' -or $a -match '^[Yy]')
}

# Ends a run that stops before or without running the plan (exit 1 or 2) once a session exists:
# records it as Cancelled, writes the final customer report and saves the session.
$script:rpReason = ''
$script:rpLogged = $false
function Stop-Run {
    param([Parameter(Mandatory)][int]$Code)
    $session.State = 'Cancelled'
    $session.FinishedAt = (Get-Date).ToString('o')
    $ran = @(@($session.Results) | Where-Object { $_ } | ForEach-Object { @($_.Steps) } | Where-Object { $_ -and $_.Status -in 'Completed', 'Failed' })
    $line = 'Service was stopped before any changes were made.'
    if ($ran.Count -eq 0 -and @($session.Attention) -cnotcontains $line) {
        $session.Attention = @(@($session.Attention | Where-Object { $_ }) + $line)
    }
    if ($script:rpReason -and -not $script:rpLogged) {
        Write-ActionLog -Session $session -Record @{ type = 'override'; kind = 'restore-point'; reason = $script:rpReason }
        $script:rpLogged = $true
    }
    Save-RepairSession $session
    $p = Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder -Final
    Save-RepairSession $session
    Write-Host "Customer report: $p" -ForegroundColor Green
    exit $Code
}

$labor = Read-LaborTable -Path $LaborTimesPath
# A stick made before a fix existed has no labor entry for it: take the kit's own entry for fixes the shop table lacks.
$kitLaborPath = Join-Path $here 'labor-times.json'
if ((Test-Path -LiteralPath $kitLaborPath -PathType Leaf) -and ([IO.Path]::GetFullPath($kitLaborPath) -ne [IO.Path]::GetFullPath($LaborTimesPath))) {
    try { $labor = Merge-LaborTable -Shop $labor -Kit (Read-LaborTable -Path $kitLaborPath) } catch { }
}
if (-not $ReportFolder) { $ReportFolder = Get-UserDownloadsFolder -User (Get-InteractiveUser) }
New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null

try {
    # ---- Session: resume or new ----
    $findings = @()
    $flags = [pscustomobject]@{ BackupNow = @(); Bench = @() }
    if ($Resume) {
        $session = Read-RepairSession -Directory $Resume
        Unregister-ResumeTask
        Write-Host "Resuming session $($session.Ticket) after restart." -ForegroundColor Cyan
        $selectedIds = @($session.Plan)
    } else {
        $open = Get-UnfinishedSession -OutputRoot $OutputRoot
        $resumeOpen = $false
        if ($open) {
            if ($Yes) {
                Write-Host "Notice: an unfinished session exists (ticket '$($open.Ticket)', state $($open.State), $($open.Directory)). Not resuming it under -Yes; starting a new session." -ForegroundColor Yellow
            } elseif (Confirm-Tech "An unfinished session ($($open.Ticket), $($open.State)) exists. Resume it instead?") {
                $resumeOpen = $true
            }
        }
        if ($resumeOpen) {
            $session = $open
            Unregister-ResumeTask
            $selectedIds = @($session.Plan)
            $Resume = $session.Directory
        } else {
            $session = New-RepairSession -OutputRoot $OutputRoot -Ticket $Ticket -KitVersion $kitVersion -LaborTimesPath $LaborTimesPath -CacheRoot $CacheRoot
            $session.ScanType = $Scan
            Save-RepairSession $session
        }
    }
    if ($Resume) {
        $findingsFile = Join-Path $session.Directory 'analysis.findings.json'
        if (Test-Path -LiteralPath $findingsFile) {
            $doc = Get-Content -LiteralPath $findingsFile -Raw | ConvertFrom-Json
            $findings = @($doc.findings)
            if ($doc.flags) { $flags = $doc.flags }
        }
        # The run continues, so the note left by an earlier interruption no longer applies.
        $session.Attention = @(@($session.Attention) | Where-Object { $_ -and [string]$_ -cne 'Service was interrupted before completion.' })
    }
    Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder | Out-Null
    Save-RepairSession $session

    # ---- Scan ----
    if (-not $Resume -and $Scan -ne 'None') {
        Write-Host "Running $Scan diagnostic scan..." -ForegroundColor Cyan
        $collectArgs = @{ OutputRoot = (Join-Path $session.Directory 'evidence'); PassThru = $true; Intake = @{ Ticket = $Ticket } }
        if ($Scan -eq 'Full') { $collectArgs.RunHealthChecks = $true }
        $pkg = & (Join-Path $here 'engine\Collect-RepairDiagnostics.ps1') @collectArgs | Where-Object { $_ -and $_.PSObject.Properties['FolderPath'] } | Select-Object -Last 1
        $source = $pkg.FolderPath
        if ($pkg.ZipPath) { $source = $pkg.ZipPath }
        $analysis = & (Join-Path $here 'engine\Analyze-RepairDiagnostics.ps1') -Path $source -OutputPath (Join-Path $session.Directory 'analysis.md') -PassThru | Where-Object { $_ -and $_.PSObject.Properties['FindingsPath'] } | Select-Object -Last 1
        $doc = Get-Content -LiteralPath $analysis.FindingsPath -Raw | ConvertFrom-Json
        $findings = @($doc.findings)
        $flags = $doc.flags
        $session.Attention = @(@($flags.BackupNow) + @($flags.Bench) | Where-Object { $_ } | ForEach-Object { "Hardware check: $_" })
        Save-RepairSession $session
        Write-Host "Most likely cause: $($doc.topCause) (confidence $($doc.confidence))" -ForegroundColor Yellow
        # Remote access and scam check (live, read-only). An error here never stops the session.
        try {
            $scam = Invoke-ScamScan -SessionDirectory $session.Directory
            $bannerColor = 'Red'
            if (-not $scam.Alert) { $bannerColor = 'Yellow' }
            foreach ($line in @($scam.Banner)) { Write-Host $line -ForegroundColor $bannerColor }
            if (-not $scam.Alert -and @($scam.Banner).Count -eq 0) { Write-Host 'Remote access check: nothing suspicious found.' -ForegroundColor Green }
            foreach ($k in @($scam.FindingKeys)) { $findings += [pscustomobject]@{ Key = $k; Cause = 'Remote access / scam'; Score = 0; Text = $k } }
            # Only rule ids and counts are logged; a locked log never hides the banner or the findings.
            try { Write-ActionLog -Session $session -Record (New-ScamScanLogRecord -Scan $scam) } catch { $null = $_ }
        } catch {
            Write-Host "Remote access check could not run: $($_.Exception.Message)" -ForegroundColor Yellow
            try { Write-ActionLog -Session $session -Record @{ type = 'scam-scan'; error = 'scan failed'; exception = $_.Exception.GetType().Name } } catch { $null = $_ }
        }
    }

    # ---- Choose fixes (tech approves) ----
    if (-not $Resume) {
        $recommended = @(Get-RecommendedFixIds -Library $library -FindingKeys @($findings | ForEach-Object { $_.Key }))
        $candidates = @(@($recommended) + @($Fix) | Where-Object { $_ } | Select-Object -Unique)
        # Remote tools and scam changes are handled before anything else (Ruling 19).
        $candidates = @(@($candidates | Where-Object { $_ -like 'Security.*' }) + @($candidates | Where-Object { $_ -notlike 'Security.*' }))
        $selectedIds = @()
        $knownCount = 0
        # Detect needs the same basic context keys a run gives it (it reads TestInternet, Mode and so on).
        $detectContext = @{
            TestInternet = { Test-Internet }
            Mode = 'Repair'
            Unattended = [bool]$Yes
            IncludeFeatureUpdates = $false
            SessionDirectory = $session.Directory
            Findings = $findings
            ToolsDir = (Join-Path $here 'tools')
            ToolCatalogPath = $toolCatalog
            GetTool = { param($Id) Get-KitTool -Id $Id -CacheRoot $CacheRoot -CatalogPath $toolCatalog -Offline:(-not (Test-Internet)) }
        }
        foreach ($id in $candidates) {
            $f = $library | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            if (-not $f) { Write-Host "Unknown fix: $id" -ForegroundColor Red; continue }
            $knownCount++
            $why = ''
            try {
                $d = @(& $f.Detect $detectContext) | Where-Object { $_ -is [hashtable] } | Select-Object -Last 1
                if ($d -and $d.ContainsKey('Why')) { $why = [string]$d['Why'] }
                # Screen-only detail (names, paths): shown in the question, never logged.
                if ($d -and $d.ContainsKey('TechNote') -and $d['TechNote']) { $why = "$why $([string]$d['TechNote'])" }
            } catch { $why = "check failed: $($_.Exception.Message)" }
            if (Confirm-Tech ("Apply '{0}' (risk {1})? {2}" -f $f.Title, $f.Risk, $why)) { $selectedIds += $id }
        }
    }
    if (-not $Resume -and @($Fix).Count -gt 0 -and $knownCount -eq 0) {
        Write-Host "None of the requested fixes exist: $(@($Fix) -join ', '). Use -ListFixes to see valid ids." -ForegroundColor Red
        Stop-Run 1
    }
    if ($selectedIds.Count -eq 0) {
        Write-Host 'No fixes selected.' -ForegroundColor Yellow
        $session.State = 'Completed'; $session.FinishedAt = (Get-Date).ToString('o'); Save-RepairSession $session
        $path = Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder -Final
        Save-RepairSession $session
        Write-Host "Customer report: $path" -ForegroundColor Green
        exit 0
    }
    $plan = @(Resolve-FixPlan -Library $library -SelectedIds $selectedIds)

    # ---- Safety gate ----
    $hasFlags = (@(@($flags.BackupNow) + @($flags.Bench) | Where-Object { $_ }).Count -gt 0)
    $effectiveOverride = $OverrideReason
    $newOverride = [bool]$OverrideReason
    if (-not $effectiveOverride -and $Resume -and $session.Override) { $effectiveOverride = [string]$session.Override }
    $gate = Test-SafetyGate -Flags $flags -OverrideReason $effectiveOverride -Plan $plan
    if (-not $gate.Allowed) {
        Write-Host $gate.Reason -ForegroundColor Red
        if ($Yes) { Stop-Run 2 }
        $reason = Read-Host 'Type a reason to override (or press Enter to stop)'
        if (-not $reason) { Stop-Run 2 }
        $effectiveOverride = $reason
        $newOverride = $true
        $gate = Test-SafetyGate -Flags $flags -OverrideReason $reason -Plan $plan
    }
    if ($hasFlags -and $effectiveOverride -and $newOverride) {
        $session.Override = $effectiveOverride
        Save-RepairSession $session
        Write-ActionLog -Session $session -Record @{ type = 'override'; reason = $effectiveOverride; locked = @($gate.LockedIds) }
    }

    # ---- Restore point ----
    if (-not $Resume -and -not $SkipRestorePoint) {
        $rp = New-SafetyRestorePoint -Description "Before PC service $($session.Ticket)"
        $session.RestorePoint = $rp.Message
        Save-RepairSession $session
        if (-not $rp.Created) {
            Write-Host "Restore point could not be created: $($rp.Message)" -ForegroundColor Red
            if ($Yes) { Stop-Run 2 }
            $reason = Read-Host 'Type a reason to continue without a restore point (or press Enter to stop)'
            if (-not $reason) { Stop-Run 2 }
            $script:rpReason = $reason
            $note = "No restore point: $reason"
            if ($session.Override) { $note = "$($session.Override) | $note" }
            $session.Override = $note
            Save-RepairSession $session
            Write-ActionLog -Session $session -Record @{ type = 'override'; kind = 'restore-point'; reason = $reason }
            $script:rpLogged = $true
        }
    }

    # ---- Run ----
    $context = @{
        SessionDirectory = $session.Directory
        TestInternet = { Test-Internet }
        # Steps marked Confirm need a technician at the keyboard: under -Yes they are declined.
        Confirm = { param($m) if ($Yes) { return $false }; Confirm-Tech $m }
        Log = { param($r) Write-ActionLog -Session $session -Record $r; if ($r.status) { Write-Host ("  {0} {1} {2}" -f $r.fix, $r.step, $r.status) } }
        OnReport = { Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder | Out-Null }
        ToolsDir = (Join-Path $here 'tools')
        CacheRoot = $CacheRoot
        ToolCatalogPath = $toolCatalog
        GetTool = { param($Id) Get-KitTool -Id $Id -CacheRoot $CacheRoot -CatalogPath $toolCatalog -Offline:(-not (Test-Internet)) }
        Findings = $findings
        Mode = 'Repair'
        Unattended = [bool]$Yes
        IncludeFeatureUpdates = $false
        SessionStartedAt = [string]$session.StartedAt
    }
    $state = Invoke-RepairPlan -Session $session -Plan $plan -Context $context -LauncherPath $PSCommandPath -LockedIds $gate.LockedIds
    $final = ($state -eq 'Completed')
    $path = Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder -Final:$final
    Save-RepairSession $session

    foreach ($r in @($session.Results)) { Write-Host ("{0,-22} {1,-13} {2}" -f $r.Id, $r.Status, $r.Message) }
    Write-Host "Customer report: $path" -ForegroundColor Green
    if ($state -eq 'PendingReboot') {
        Write-Host 'A restart is required. RepairKit continues automatically when an administrator signs in; otherwise run RepairKit.cmd and accept Resume.' -ForegroundColor Yellow
        exit 3
    }
    exit 0
} catch {
    Write-Host "RepairKit error: $($_.Exception.Message)" -ForegroundColor Red
    try {
        if ($session) {
            $session.Attention = @(@($session.Attention) + 'Service was interrupted before completion.')
            Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder | Out-Null
            Save-RepairSession $session
        }
    } catch { }
    exit 1
}
