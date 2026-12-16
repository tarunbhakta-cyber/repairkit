<#
.SYNOPSIS
    Scores a repair-diagnostics package and writes a Markdown + HTML report.

.DESCRIPTION
    Reads a package from Collect-RepairDiagnostics.ps1 (folder or ZIP), weighs the evidence
    per suspected cause and writes:
      <package>.analysis.md    plain-text report
      <package>.analysis.html  report for the tech (opened by the launcher)

    Scoring rules:
      * Only warnings/errors count (informational events are ignored).
      * Repeated events are grouped: repeats raise the score, up to 3x one event.
      * Events older than 14 days before collection count for less.
      * Findings that checked out clean are listed as evidence against.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Path,

    # Markdown output path. The HTML report is written next to it.
    [string]$OutputPath,

    # Open the HTML report when done.
    [switch]$Open,

    # Return an object with report paths and the headline result.
    [switch]$PassThru
)

$ErrorActionPreference = "Continue"
Set-StrictMode -Off

# ---------------------------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------------------------

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath)) { return $null }
    try {
        # Assign first: Windows PowerShell 5.1 emits a top-level JSON array as ONE object,
        # and outputting the variable unrolls it into its items.
        $data = Get-Content -LiteralPath $FilePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $data
    } catch {
        $null
    }
}

function Read-TextFile {
    param([Parameter(Mandatory)][string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath)) { return $null }
    # sfc/DISM output captured through PowerShell often contains UTF-16 NUL padding.
    (Get-Content -LiteralPath $FilePath -Raw) -replace "`0", ""
}

function ConvertTo-DateSafe {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value }
    $s = [string]$Value
    if ($s -match "Date\((-?\d+)") {
        return [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$Matches[1]).LocalDateTime
    }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) {
        return $parsed.ToLocalTime()
    }
    return $null
}

function Format-Date {
    param($Date)
    if ($null -eq $Date) { return "" }
    $Date.ToString("yyyy-MM-dd HH:mm")
}

function Get-EventLevel {
    # 1 Critical, 2 Error, 3 Warning, 4 Information, 0 unknown (old packages).
    param($Event)
    if ($null -ne $Event.Level -and [string]$Event.Level -ne "") { return [int]$Event.Level }
    switch -Regex ([string]$Event.LevelDisplayName) {
        "Critical" { return 1 }
        "Error" { return 2 }
        "Warning" { return 3 }
        "Information|Verbose" { return 4 }
    }
    return 0
}

function Get-ShortText {
    param([string]$Text, [int]$Max = 220)
    $t = ($Text -replace "\s+", " ").Trim()
    if ($t.Length -gt $Max) { return $t.Substring(0, $Max) + "..." }
    $t
}

function Test-IsHealthy {
    param($Status)
    if ($null -eq $Status -or [string]$Status -eq "") { return $true }
    # Older packages may contain raw CIM enum values: 0 = Healthy.
    $text = [string]$Status
    return ($text -eq "Healthy" -or $text -eq "0")
}

# Common bugcheck codes. Event 1001 messages contain the hex code, not the name.
$BugCheckNames = @{
    0x0A = "IRQL_NOT_LESS_OR_EQUAL"; 0x1A = "MEMORY_MANAGEMENT"; 0x1E = "KMODE_EXCEPTION_NOT_HANDLED"
    0x3B = "SYSTEM_SERVICE_EXCEPTION"; 0x4E = "PFN_LIST_CORRUPT"; 0x50 = "PAGE_FAULT_IN_NONPAGED_AREA"
    0x7A = "KERNEL_DATA_INPAGE_ERROR"; 0x7B = "INACCESSIBLE_BOOT_DEVICE"; 0x7E = "SYSTEM_THREAD_EXCEPTION_NOT_HANDLED"
    0x9F = "DRIVER_POWER_STATE_FAILURE"; 0xA0 = "INTERNAL_POWER_ERROR"; 0xC2 = "BAD_POOL_CALLER"
    0xD1 = "DRIVER_IRQL_NOT_LESS_OR_EQUAL"; 0xEF = "CRITICAL_PROCESS_DIED"; 0xF4 = "CRITICAL_OBJECT_TERMINATION"
    0x101 = "CLOCK_WATCHDOG_TIMEOUT"; 0x116 = "VIDEO_TDR_FAILURE"; 0x117 = "VIDEO_TDR_TIMEOUT_DETECTED"
    0x119 = "VIDEO_SCHEDULER_INTERNAL_ERROR"; 0x124 = "WHEA_UNCORRECTABLE_ERROR"; 0x133 = "DPC_WATCHDOG_VIOLATION"
    0x139 = "KERNEL_SECURITY_CHECK_FAILURE"; 0x13A = "KERNEL_MODE_HEAP_CORRUPTION"; 0x154 = "UNEXPECTED_STORE_EXCEPTION"
    0x19 = "BAD_POOL_HEADER"; 0x1000007E = "SYSTEM_THREAD_EXCEPTION_NOT_HANDLED"; 0x1000008E = "KERNEL_MODE_EXCEPTION_NOT_HANDLED"
}

function Get-BugCheckName {
    param([string]$Message)
    if ($Message -match "(?i)bug\s*check (?:was|code)?:?\s*0x([0-9a-f]+)") {
        $code = [Convert]::ToInt64($Matches[1], 16)
        foreach ($key in $BugCheckNames.Keys) {
            if ([long]$key -eq $code) { return $BugCheckNames[$key] }
        }
        return ("0x{0:X}" -f $code)
    }
    if ($Message -match "\b([A-Z][A-Z_]{8,})\b") { return $Matches[1] }
    return "UNKNOWN"
}

function Get-ExpandedInputPath {
    param([Parameter(Mandatory)][string]$InputPath)
    $resolved = Resolve-Path -LiteralPath $InputPath -ErrorAction Stop
    $item = Get-Item -LiteralPath $resolved.Path
    if ($item.PSIsContainer) {
        return [pscustomobject]@{ Root = $item.FullName; IsTemp = $false; Source = $item }
    }
    if ($item.Extension -ieq ".zip") {
        $temp = Join-Path ([System.IO.Path]::GetTempPath()) ("RepairDiagAnalyze-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $temp -Force | Out-Null
        Expand-Archive -LiteralPath $item.FullName -DestinationPath $temp -Force
        return [pscustomobject]@{ Root = $temp; IsTemp = $true; Source = $item }
    }
    throw "Input must be a diagnostic folder or .zip file."
}

# ---------------------------------------------------------------------------------------------
# Evidence model
# ---------------------------------------------------------------------------------------------

$Causes = @(
    "Storage hardware", "RAM", "CPU or motherboard", "GPU or display", "Thermal or power",
    "Driver or software", "OS corruption", "Malware or unwanted software"
)
$HardwareCauses = @("Storage hardware", "RAM", "CPU or motherboard", "GPU or display", "Thermal or power")

$script:Findings = New-Object System.Collections.Generic.List[object]
$script:Clean = New-Object System.Collections.Generic.List[string]
$script:Notes = New-Object System.Collections.Generic.List[string]
$script:Flags = @{
    BackupNow = [System.Collections.Generic.List[string]]::new()
    Bench = [System.Collections.Generic.List[string]]::new()
}
$script:Multipliers = @{}

function Add-Finding {
    param(
        [Parameter(Mandatory)][string]$Cause,
        [Parameter(Mandatory)][int]$Points,
        [Parameter(Mandatory)][string]$Text,
        [string]$Key,
        $Time
    )
    if (-not $Key) { $Key = $Text }
    $script:Findings.Add([pscustomobject]@{
        Cause = $Cause
        Points = $Points
        Key = $Key
        Text = $Text
        Time = (ConvertTo-DateSafe $Time)
    })
}

function Add-Clean { param([string]$Text) $script:Clean.Add($Text) }
function Add-Note { param([string]$Text) $script:Notes.Add($Text) }
function Add-Flag {
    param([ValidateSet("BackupNow", "Bench")][string]$Flag, [string]$Text)
    if (-not $script:Flags[$Flag].Contains($Text)) { $script:Flags[$Flag].Add($Text) }
}

# ---------------------------------------------------------------------------------------------
# Load package
# ---------------------------------------------------------------------------------------------

$expanded = Get-ExpandedInputPath -InputPath $Path
$root = $expanded.Root
if (-not $OutputPath) {
    if ($expanded.IsTemp) {
        # Write next to the ZIP, not inside the temporary extraction folder that gets deleted.
        $OutputPath = Join-Path $expanded.Source.DirectoryName ($expanded.Source.BaseName + ".analysis.md")
    } else {
        $OutputPath = Join-Path $root "analysis-report.generated.md"
    }
}
$HtmlPath = [System.IO.Path]::ChangeExtension($OutputPath, ".html")
$FindingsPath = [System.IO.Path]::ChangeExtension($OutputPath, ".findings.json")

$metadata = Read-JsonFile (Join-Path $root "collection-metadata.json")
$intake = Read-JsonFile (Join-Path $root "intake.json")
$hardware = Read-JsonFile (Join-Path $root "hardware-and-os.json")
$storage = Read-JsonFile (Join-Path $root "storage-health.json")
$batteryInfo = Read-JsonFile (Join-Path $root "battery-health.json")
$security = Read-JsonFile (Join-Path $root "software-security.json")
$events = @(Read-JsonFile (Join-Path $root "events\high-signal-system-events.json") | Where-Object { $_ })
$reliability = @(Read-JsonFile (Join-Path $root "reliability-history.json") | Where-Object { $_ })

$collectedAt = if ($metadata) { ConvertTo-DateSafe $metadata.collectedAt } else { $null }
if (-not $collectedAt) { $collectedAt = Get-Date }
$daysBack = if ($metadata -and $metadata.daysBack) { [int]$metadata.daysBack } else { 30 }
$packageName = if ($expanded.IsTemp) { $expanded.Source.BaseName } else { Split-Path $root -Leaf }

if ($metadata -and $metadata.isAdministrator -eq $false) {
    Add-Note "Package was collected WITHOUT administrator rights: SMART data, some logs and health checks are missing. Confidence is reduced; re-run with Run-RepairDiagnostics.cmd."
}
if (-not $metadata -or -not $metadata.runHealthChecks) {
    Add-Note "Windows health checks (SFC/DISM/chkdsk) were not run, so OS corruption may be under-scored. Choose the Full scan in the launcher to include them."
}
if ($events.Count -eq 0) {
    Add-Note "No high-signal events were found in the package (either a clean log or the event collection failed)."
}

# ---------------------------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------------------------

$usbDiskNames = @()
if ($storage) {
    foreach ($pd in @($storage.physicalDisk | Where-Object { $_ })) {
        if ([string]$pd.BusType -match "USB|7") { $usbDiskNames += [string]$pd.FriendlyName }
    }

    $badDisk = $false
    foreach ($disk in @($storage.disk | Where-Object { $_ })) {
        $external = [string]$disk.BusType -match "USB"
        if (-not (Test-IsHealthy $disk.HealthStatus)) {
            $badDisk = $true
            if ($external) {
                Add-Finding "Storage hardware" 8 "External USB disk $($disk.FriendlyName) reports health $($disk.HealthStatus) (not the internal drive)."
            } else {
                Add-Finding "Storage hardware" 35 "Disk $($disk.Number) $($disk.FriendlyName) reports health: $($disk.HealthStatus)." -Key "disk-health-$($disk.Number)"
                Add-Flag BackupNow "Disk $($disk.FriendlyName) reports $($disk.HealthStatus)."
            }
        }
        $opStatus = @($disk.OperationalStatus) -join ", "
        # 0xD002 = Online, 2 = OK in raw enum form.
        if ($opStatus -and $opStatus -notmatch "^(Online|OK|Healthy|Offline|2|53250)(, (Online|OK|Healthy|Offline|2|53250))*$") {
            Add-Finding "Storage hardware" 12 "Disk $($disk.Number) $($disk.FriendlyName) operational status: $opStatus."
        }
    }

    foreach ($pd in @($storage.physicalDisk | Where-Object { $_ })) {
        $external = $usbDiskNames -contains [string]$pd.FriendlyName
        if (-not (Test-IsHealthy $pd.HealthStatus)) {
            $badDisk = $true
            $pts = if ($external) { 8 } else { 35 }
            Add-Finding "Storage hardware" $pts "Physical disk $($pd.FriendlyName) reports health: $($pd.HealthStatus)." -Key "disk-health-$($pd.FriendlyName)"
            if (-not $external) { Add-Flag BackupNow "Physical disk $($pd.FriendlyName) reports $($pd.HealthStatus)." }
        }
        $opStatus = @($pd.OperationalStatus) -join ", "
        if ($opStatus -and $opStatus -notmatch "^(OK|2)(, (OK|2))*$") {
            Add-Finding "Storage hardware" 14 "Physical disk $($pd.FriendlyName) operational status: $opStatus."
        }
    }

    foreach ($smart in @($storage.smartFailurePredictStatus | Where-Object { $_ })) {
        if ($smart.PredictFailure -eq $true) {
            $badDisk = $true
            Add-Finding "Storage hardware" 45 "SMART predicts drive failure ($($smart.InstanceName), reason $($smart.Reason))." -Key "smart-$($smart.InstanceName)"
            Add-Flag BackupNow "SMART predicts imminent drive failure."
        }
    }

    foreach ($rel in @($storage.reliability | Where-Object { $_ })) {
        $name = if ($rel.FriendlyName) { $rel.FriendlyName } else { "disk $($rel.DeviceId)" }
        if ($usbDiskNames -contains [string]$name) { continue }
        foreach ($prop in "ReadErrorsUncorrected", "WriteErrorsUncorrected") {
            $value = $rel.$prop
            if ($null -ne $value -and [double]$value -gt 0) {
                $badDisk = $true
                Add-Finding "Storage hardware" 25 "$name has $value $prop (data the drive could not recover)."
                Add-Flag BackupNow "$name has uncorrectable read/write errors."
            }
        }
        foreach ($prop in "ReadErrorsTotal", "WriteErrorsTotal") {
            $value = $rel.$prop
            if ($null -ne $value -and [double]$value -gt 0) {
                Add-Finding "Storage hardware" 8 "$name reliability counter $prop = $value."
            }
        }
        # Temperature and Wear are normally non-zero on healthy drives: only score real thresholds.
        if ($null -ne $rel.Temperature -and [double]$rel.Temperature -ge 70) {
            Add-Finding "Storage hardware" 6 "$name temperature is $($rel.Temperature) C (hot)."
            Add-Finding "Thermal or power" 4 "$name temperature is $($rel.Temperature) C (poor airflow?)."
        }
        if ($null -ne $rel.Wear -and [double]$rel.Wear -ge 80) {
            $pts = if ([double]$rel.Wear -ge 95) { 25 } else { 10 }
            Add-Finding "Storage hardware" $pts "$name SSD wear (percentage used) is $($rel.Wear)%."
            if ([double]$rel.Wear -ge 95) { Add-Flag BackupNow "$name SSD is at $($rel.Wear)% of rated wear." }
        }
    }

    foreach ($vol in @($storage.volume | Where-Object { $_ -and $_.DriveLetter })) {
        $letter = [string]$vol.DriveLetter
        if ($vol.HealthStatus -and -not (Test-IsHealthy $vol.HealthStatus)) {
            Add-Finding "OS corruption" 10 "Volume ${letter}: file system health is $($vol.HealthStatus) (needs chkdsk)."
            Add-Finding "Storage hardware" 4 "Volume ${letter}: file system health is $($vol.HealthStatus)."
        }
        if ($letter -eq "C" -and $vol.Size -and [double]$vol.Size -gt 0) {
            $freeGB = [math]::Round([double]$vol.SizeRemaining / 1GB, 1)
            $freePct = [double]$vol.SizeRemaining / [double]$vol.Size
            if ($freeGB -lt 10 -or $freePct -lt 0.08) {
                Add-Finding "Driver or software" 10 "C: has only $freeGB GB free ($([math]::Round($freePct * 100))%). Low space causes update failures, slowness and crashes."
            }
        }
    }

    if (-not $badDisk -and @($storage.physicalDisk | Where-Object { $_ }).Count -gt 0) {
        Add-Clean "All physical disks report Healthy with no SMART failure prediction or uncorrectable errors."
    }
}

# ---------------------------------------------------------------------------------------------
# Optional health checks (collector -RunHealthChecks)
# ---------------------------------------------------------------------------------------------

$sfc = Read-TextFile (Join-Path $root "command-output\sfc-verifyonly.txt")
if ($sfc) {
    if ($sfc -match "found integrity violations") {
        Add-Finding "OS corruption" 30 "SFC /verifyonly found integrity violations in Windows system files."
    } elseif ($sfc -match "did not find any integrity violations") {
        Add-Clean "SFC found no system file integrity violations."
    }
}
$dismCorrupt = $false
foreach ($dismFile in "dism-checkhealth.txt", "dism-scanhealth.txt") {
    $dism = Read-TextFile (Join-Path $root "command-output\$dismFile")
    if (-not $dism) { continue }
    if ($dism -match "component store is repairable|component store cannot be repaired|corruption was detected") {
        $dismCorrupt = $true
        $pts = if ($dism -match "cannot be repaired") { 40 } else { 30 }
        Add-Finding "OS corruption" $pts "DISM reports component store corruption ($dismFile)." -Key "dism-corrupt"
    }
}
if (-not $dismCorrupt -and (Read-TextFile (Join-Path $root "command-output\dism-scanhealth.txt")) -match "No component store corruption detected") {
    Add-Clean "DISM found no component store corruption."
}
$chkdsk = Read-TextFile (Join-Path $root "command-output\chkdsk-scan.txt")
if ($chkdsk) {
    if ($chkdsk -match "(\d+) KB in bad sectors" -and [int]$Matches[1] -gt 0) {
        Add-Finding "Storage hardware" 25 "chkdsk /scan reports $($Matches[1]) KB in bad sectors."
        Add-Flag BackupNow "chkdsk found bad sectors."
    }
    if ($chkdsk -match "found problems|found corruption|errors found|Windows has scanned the file system and found problems") {
        Add-Finding "OS corruption" 12 "chkdsk /scan found file system problems (fix offline with chkdsk /f after a backup)."
    } elseif ($chkdsk -match "found no problems") {
        Add-Clean "chkdsk /scan found no file system problems."
    }
}

# ---------------------------------------------------------------------------------------------
# Events
# ---------------------------------------------------------------------------------------------

$bugcheckNamesSeen = @{}
$sawWhea = $false
$sawPowerLoss = $false
$script:sawWuFailure = $false
$memDiagPassed = $null
$crashApps = @{}
$crashModules = @{}
$storageProviderRegex = "^(disk|Ntfs|Microsoft-Windows-Ntfs|stornvme|storahci|iaStor\w*|nvme|volmgr|partmgr)$"
$gpuProviderRegex = "^(Display|nvlddmkm|amdkmdag|amdwddmg|igfx|igfxn)$"
$systemModules = "^(ntdll\.dll|KERNELBASE\.dll|ucrtbase\.dll|msvcrt\.dll|unknown|kernel32\.dll|clr\.dll|coreclr\.dll)$"

# Shutdown requests (1074) and clean boots (6005), oldest first. Used to tell a real power loss
# from a requested shutdown that never completed (Fast Startup / a driver hanging shutdown).
$powerTimeline = @($events | Where-Object { ([int]$_.Id -eq 1074 -and [string]$_.ProviderName -eq "User32") -or ([int]$_.Id -eq 6005 -and [string]$_.ProviderName -eq "EventLog") } |
    ForEach-Object { [pscustomobject]@{ Time = (ConvertTo-DateSafe $_.TimeCreated); Kind = $(if ([int]$_.Id -eq 1074) { "shutdown" } else { "boot" }) } } |
    Where-Object { $_.Time } | Sort-Object Time)
function Test-ShutdownNeverCompleted {
    param($DirtyBootTime)
    if (-not $DirtyBootTime -or $powerTimeline.Count -eq 0) { return $false }
    $before = @($powerTimeline | Where-Object { $_.Time -lt $DirtyBootTime.AddMinutes(-1) })
    if ($before.Count -eq 0) { return $false }
    return ($before[-1].Kind -eq "shutdown")
}
$fastStartupOn = ($metadata -and $metadata.fastStartupEnabled -eq $true)

foreach ($event in $events) {
    $provider = [string]$event.ProviderName
    $id = [int]$event.Id
    $level = Get-EventLevel $event
    $isProblem = ($level -le 3)   # includes 0 (unknown) for old packages
    $fullMessage = [string]$event.Message
    $message = Get-ShortText $fullMessage
    $time = ConvertTo-DateSafe $event.TimeCreated
    $line = "$(Format-Date $time) $provider ${id}: $message"

    # ---- WHEA hardware errors ----
    if ($provider -match "WHEA") {
        if (-not $isProblem) { continue }
        if ($id -in 1, 18, 20) {
            $sawWhea = $true
            if ($fullMessage -match "(?i)memory") {
                Add-Finding "RAM" 35 "Fatal WHEA memory error. $line" -Key "whea-fatal-mem" -Time $time
            } else {
                Add-Finding "CPU or motherboard" 35 "Fatal WHEA hardware error (machine check). $line" -Key "whea-fatal" -Time $time
            }
            Add-Flag Bench "Fatal WHEA hardware errors are logged."
        } elseif ($id -eq 47) {
            $sawWhea = $true
            Add-Finding "RAM" 14 "Corrected memory error (WHEA 47). $line" -Key "whea-47" -Time $time
        } elseif ($id -eq 19) {
            $sawWhea = $true
            Add-Finding "CPU or motherboard" 14 "Corrected machine-check error (WHEA 19). $line" -Key "whea-19" -Time $time
        } elseif ($id -eq 17) {
            Add-Finding "CPU or motherboard" 3 "Corrected PCIe bus error (WHEA 17). Often harmless link power management; matters if it names a GPU/NVMe that is misbehaving. $line" -Key "whea-17" -Time $time
        } else {
            $sawWhea = $true
            Add-Finding "CPU or motherboard" 8 $line -Key "whea-$id" -Time $time
        }
        continue
    }

    # ---- Storage stack ----
    if ($provider -match $storageProviderRegex) {
        if (-not $isProblem) { continue }
        $k = "stor-$($provider.ToLower())-$id"
        switch ($id) {
            7 { Add-Finding "Storage hardware" 25 "Bad block on disk. $line" -Key $k -Time $time; Add-Flag BackupNow "Disk bad blocks logged (event 7)." }
            11 { Add-Finding "Storage hardware" 14 "Disk controller error. $line" -Key $k -Time $time }
            51 { Add-Finding "Storage hardware" 12 "Paging I/O error. $line" -Key $k -Time $time }
            153 { Add-Finding "Storage hardware" 10 "Disk I/O retried. $line" -Key $k -Time $time }
            129 { Add-Finding "Storage hardware" 12 "Storage controller reset the device (check drive, cable/slot, firmware). $line" -Key $k -Time $time }
            157 { Add-Finding "Storage hardware" 3 "Disk surprise-removed (often a USB drive being unplugged). $line" -Key $k -Time $time }
            55 { Add-Finding "Storage hardware" 8 $line -Key $k -Time $time; Add-Finding "OS corruption" 8 "File system corruption (Ntfs 55). $line" -Key $k -Time $time }
            { $_ -in 50, 140 } { Add-Finding "Storage hardware" 8 "Write/flush to disk failed. $line" -Key $k -Time $time }
            98 { Add-Finding "OS corruption" 4 "Volume needs repair (Ntfs 98). $line" -Key $k -Time $time }
            { $_ -in 46, 49, 161 } { Add-Finding "Driver or software" 2 "Crash dump configuration problem (dumps may be missing). $line" -Key $k -Time $time }
            default { Add-Finding "Storage hardware" 5 $line -Key $k -Time $time }
        }
        continue
    }

    # ---- GPU / display ----
    if ($provider -match $gpuProviderRegex) {
        if (-not $isProblem) { continue }
        if ($id -eq 4101) {
            Add-Finding "GPU or display" 12 "Display driver stopped responding and recovered (TDR). $line" -Key "tdr" -Time $time
            Add-Finding "Driver or software" 5 "Display driver reset (TDR) - driver version can be the cause. $line" -Key "tdr" -Time $time
        } else {
            Add-Finding "GPU or display" 8 $line -Key "gpu-$provider-$id" -Time $time
            Add-Finding "Driver or software" 3 $line -Key "gpu-$provider-$id" -Time $time
        }
        continue
    }

    # ---- Unexpected shutdowns ----
    if ($provider -match "Kernel-Power" -and $id -eq 41) {
        $data = $event.EventData
        if ($data -and $data.BugcheckCode -and [string]$data.BugcheckCode -ne "0") {
            Add-Finding "Thermal or power" 2 "Unexpected restart caused by a blue screen (see bugcheck evidence). $line" -Key "kp41-bsod" -Time $time
        } elseif ($data -and $data.PowerButtonTimestamp -and [string]$data.PowerButtonTimestamp -ne "0") {
            Add-Finding "Driver or software" 6 "System hung and the power button was held to force it off. $line" -Key "kp41-hang" -Time $time
            Add-Finding "Thermal or power" 3 "Forced power-off after a hang. $line" -Key "kp41-hang" -Time $time
        } elseif (Test-ShutdownNeverCompleted $time) {
            $fs = if ($fastStartupOn) { " Fast Startup is ON - turning it off usually fixes this." } else { "" }
            Add-Finding "Driver or software" 6 "A requested shutdown/restart never completed (not a power loss): usually Fast Startup or a driver hanging shutdown.$fs $line" -Key "kp41-shutdown-hang" -Time $time
        } elseif ($data) {
            $sawPowerLoss = $true
            Add-Finding "Thermal or power" 14 "Lost power with no crash recorded: power supply/charger/battery, overheating, or an instant hardware reset. $line" -Key "kp41-power" -Time $time
        } else {
            $sawPowerLoss = $true
            Add-Finding "Thermal or power" 10 "Unexpected shutdown (Kernel-Power 41). $line" -Key "kp41" -Time $time
        }
        continue
    }
    if ($id -eq 6008 -and $provider -match "EventLog") {
        Add-Finding "Thermal or power" 2 "Previous shutdown was unexpected (EventLog 6008). $line" -Key "6008" -Time $time
        continue
    }
    if ($provider -match "Kernel-Processor-Power" -and $id -eq 37) {
        Add-Finding "Thermal or power" 2 "CPU speed limited by firmware (thermal or power limit). $line" -Key "throttle" -Time $time
        continue
    }

    # ---- Blue screens ----
    if ($provider -match "BugCheck|WER-SystemErrorReporting") {
        $bugName = Get-BugCheckName $fullMessage
        $bugcheckNamesSeen[$bugName] = 1 + [int]$bugcheckNamesSeen[$bugName]
        $bl = "$(Format-Date $time) blue screen $bugName"
        $k = "bsod-$bugName"
        if ($bugName -match "WHEA_UNCORRECTABLE|CLOCK_WATCHDOG") {
            Add-Finding "CPU or motherboard" 22 $bl -Key $k -Time $time
            Add-Finding "RAM" 6 $bl -Key $k -Time $time
            Add-Flag Bench "Blue screen $bugName points at hardware."
        } elseif ($bugName -match "MEMORY_MANAGEMENT|PFN_LIST_CORRUPT|BAD_POOL_HEADER|^IRQL_NOT_LESS_OR_EQUAL|PAGE_FAULT_IN_NONPAGED_AREA") {
            Add-Finding "RAM" 20 $bl -Key $k -Time $time
            Add-Finding "Driver or software" 10 $bl -Key $k -Time $time
        } elseif ($bugName -match "VIDEO_") {
            Add-Finding "GPU or display" 22 $bl -Key $k -Time $time
            Add-Finding "Driver or software" 10 $bl -Key $k -Time $time
        } elseif ($bugName -match "INACCESSIBLE_BOOT_DEVICE|UNEXPECTED_STORE_EXCEPTION|KERNEL_DATA_INPAGE") {
            Add-Finding "Storage hardware" 22 $bl -Key $k -Time $time
            Add-Finding "OS corruption" 6 $bl -Key $k -Time $time
        } elseif ($bugName -match "DRIVER_|SYSTEM_THREAD_EXCEPTION|KMODE_EXCEPTION|KERNEL_MODE_EXCEPTION|BAD_POOL_CALLER|INTERNAL_POWER") {
            Add-Finding "Driver or software" 18 $bl -Key $k -Time $time
        } elseif ($bugName -match "CRITICAL_PROCESS_DIED|CRITICAL_OBJECT_TERMINATION|SYSTEM_SERVICE_EXCEPTION|DPC_WATCHDOG|KERNEL_SECURITY_CHECK|HEAP_CORRUPTION") {
            Add-Finding "Driver or software" 14 $bl -Key $k -Time $time
            Add-Finding "OS corruption" 6 $bl -Key $k -Time $time
        } else {
            Add-Finding "Driver or software" 8 $bl -Key $k -Time $time
        }
        continue
    }

    # ---- Windows Memory Diagnostic ----
    if ($provider -match "MemoryDiagnostics-Results") {
        if ($fullMessage -match "(?i)detected hardware errors|errors were detected") {
            Add-Finding "RAM" 45 "Windows Memory Diagnostic FOUND memory errors. $line" -Key "memdiag-fail" -Time $time
            Add-Flag Bench "Windows Memory Diagnostic found RAM errors."
        } elseif ($fullMessage -match "(?i)no errors") {
            $memDiagPassed = $time
        }
        continue
    }

    # ---- Application crashes ----
    if ($provider -eq "Application Error" -or $provider -eq "Application Hang") {
        $app = "unknown"
        $module = ""
        if ($fullMessage -match "Faulting application name: ([^,\r\n]+)") { $app = $Matches[1].Trim() }
        elseif ($fullMessage -match "The program (\S+)") { $app = $Matches[1].Trim() }
        if ($fullMessage -match "Faulting module name: ([^,\r\n]+)") { $module = $Matches[1].Trim() }
        $crashApps[$app] = 1 + [int]$crashApps[$app]
        if ($module) { $crashModules[$module] = 1 + [int]$crashModules[$module] }
        $what = if ($provider -eq "Application Hang") { "hung" } else { "crashed" }
        $modText = if ($module) { " in $module" } else { "" }
        Add-Finding "Driver or software" 3 "$app $what$modText." -Key "app-$app-$module" -Time $time
        continue
    }

    # ---- Windows Error Reporting (LiveKernelEvent = GPU/USB/driver hangs that did not blue-screen) ----
    if ($provider -eq "Windows Error Reporting") {
        if ($fullMessage -match "LiveKernelEvent[\s\S]*?P1:\s*([0-9a-fA-F]+)") {
            $code = $Matches[1].ToLower()
            if ($code -in "141", "117", "1a8", "1a1") {
                Add-Finding "GPU or display" 10 "GPU hang recorded (LiveKernelEvent $code). $line" -Key "lke-gpu" -Time $time
                Add-Finding "Driver or software" 4 "GPU driver hang (LiveKernelEvent $code)." -Key "lke-gpu" -Time $time
            } elseif ($code -eq "193") {
                Add-Finding "Driver or software" 3 "Network/Wi-Fi driver hang (LiveKernelEvent 193)." -Key "lke-193" -Time $time
            } else {
                Add-Finding "Driver or software" 3 "Kernel hang recorded (LiveKernelEvent $code). $line" -Key "lke-$code" -Time $time
            }
        }
        # Other WER reports duplicate Application Error events; not scored.
        continue
    }

    # ---- Services ----
    if ($provider -eq "Service Control Manager") {
        if (-not $isProblem) { continue }
        # Errors logged while Windows is shutting down are normal noise.
        if ($fullMessage -match "(?i)shutdown is in progress|did not shut down properly|preshutdown") { continue }
        if ($id -in 7000, 7001, 7009, 7011, 7022, 7023, 7024, 7031, 7034) {
            $norm = (($fullMessage -replace "\d+", "#") -replace "\s+", " ").Trim()
            $svcKey = "scm-" + $norm.Substring(0, [math]::Min(90, $norm.Length))
            Add-Finding "Driver or software" 3 "Service failure. $line" -Key $svcKey -Time $time
        } elseif ($id -eq 7026) {
            Add-Finding "Driver or software" 4 "Boot/system driver failed to load. $line" -Key "scm-7026" -Time $time
        }
        continue
    }

    # ---- Windows Update ----
    if ($provider -match "WindowsUpdateClient") {
        # Only Windows (KB) updates; Microsoft Store app update failures are not OS corruption.
        if ($id -eq 20 -and $fullMessage -match "(KB\d+)") {
            $kb = $Matches[1]
            $script:sawWuFailure = $true
            Add-Finding "OS corruption" 6 "Windows Update install failure ($kb). $line" -Key "wu-$kb" -Time $time
        }
        continue
    }

    # ---- Microsoft Defender detections ----
    if ($provider -match "Windows Defender") {
        $threat = if ($fullMessage -match "Name:\s*([^\r\n]+)") { $Matches[1].Trim() } else { "threat" }
        if ($id -eq 1116) {
            Add-Finding "Malware or unwanted software" 15 "Defender detected $threat. $line" -Key "threat-$threat" -Time $time
        } elseif ($id -in 1118, 1119) {
            Add-Finding "Malware or unwanted software" 25 "Defender FAILED to remove $threat. $line" -Key "threat-$threat" -Time $time
        } elseif ($id -eq 1117) {
            Add-Finding "Malware or unwanted software" 8 "Defender removed/quarantined $threat. $line" -Key "threat-$threat" -Time $time
        }
        continue
    }
}

# ---- Patterns across events ----
$realApps = @($crashApps.Keys | Where-Object { $_ -ne "unknown" })
$totalCrashes = 0; foreach ($v in $crashApps.Values) { $totalCrashes += $v }
if ($totalCrashes -ge 3) {
    $topModule = $crashModules.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1
    if ($topModule -and $topModule.Name -notmatch $systemModules -and $topModule.Value -ge 3 -and ($topModule.Value / $totalCrashes) -ge 0.6) {
        Add-Finding "Driver or software" 14 "Most application crashes ($($topModule.Value) of $totalCrashes) are in the same module: $($topModule.Name). Update/remove the software that owns it." -Key "pattern-module"
    } elseif ($realApps.Count -ge 5 -and $crashModules.Count -ge 4) {
        Add-Finding "RAM" 14 "Crashes are spread across $($realApps.Count) unrelated programs and $($crashModules.Count) different modules - a pattern typical of unstable RAM/CPU (or an overclock/XMP profile)." -Key "pattern-random-crashes"
        Add-Finding "CPU or motherboard" 6 "Random crashes across many unrelated programs." -Key "pattern-random-crashes"
    }
}
$distinctBugchecks = @($bugcheckNamesSeen.Keys | Sort-Object)
if ($distinctBugchecks.Count -ge 3) {
    Add-Finding "RAM" 16 "Blue screens with $($distinctBugchecks.Count) different stop codes ($($distinctBugchecks -join ', ')). Varied codes usually mean unstable hardware (RAM first), not one bad driver." -Key "pattern-varied-bsod"
    Add-Finding "CPU or motherboard" 8 "Varied blue-screen stop codes." -Key "pattern-varied-bsod"
} elseif ($distinctBugchecks.Count -ge 1) {
    $repeat = $bugcheckNamesSeen.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1
    if ($repeat.Value -ge 3 -and $distinctBugchecks.Count -eq 1) {
        Add-Note "Every blue screen has the same stop code ($($repeat.Name), $($repeat.Value) times). A repeating single code usually points at one driver: open the minidump in WinDbg (!analyze -v) to name it."
    }
}

# ---- Reliability Monitor (only what the event logs do not already cover) ----
$wuReliabilityFails = @($reliability | Where-Object { [string]$_.SourceName -match "WindowsUpdateClient" -and [string]$_.Message -match "(?i)fail" })
if ($wuReliabilityFails.Count -ge 2 -and -not $script:sawWuFailure) {
    Add-Finding "OS corruption" 6 "Reliability Monitor shows $($wuReliabilityFails.Count) failed Windows Update installs." -Key "rel-wu"
}

# ---------------------------------------------------------------------------------------------
# Hardware inventory, battery, security
# ---------------------------------------------------------------------------------------------

if ($hardware) {
    foreach ($device in @($hardware.problemDevices | Where-Object { $_ })) {
        $code = [int]$device.ConfigManagerErrorCode
        $name = [string]$device.Name
        if ($code -in 0, 22, 45) { continue }   # 22 disabled, 45 not connected
        if ($code -eq 28) {
            Add-Finding "Driver or software" 3 "No driver installed for device: $name (code 28)." -Key "pnp-$name"
        } elseif ($code -in 10, 43, 31, 39, 52) {
            Add-Finding "Driver or software" 6 "Device failing in Device Manager (code $code): $name." -Key "pnp-$name"
            if ([string]$device.PNPClass -eq "Display" -or $name -match "(?i)graphics|radeon|geforce|nvidia|display") {
                Add-Finding "GPU or display" 8 "Graphics device error code ${code}: $name." -Key "pnp-$name"
            }
        } else {
            Add-Finding "Driver or software" 3 "Device Manager problem code ${code}: $name." -Key "pnp-$name"
        }
    }
}

if ($batteryInfo -and $batteryInfo.batteries) {
    foreach ($b in @($batteryInfo.batteries | Where-Object { $_ })) {
        if ($null -eq $b.healthPercent) { continue }
        $bh = [double]$b.healthPercent
        if ($bh -lt 40) {
            Add-Finding "Thermal or power" 18 "Battery holds only $bh% of its design capacity - can cause sudden shutdowns on battery."
        } elseif ($bh -lt 60) {
            Add-Finding "Thermal or power" 8 "Battery holds $bh% of its design capacity (worn)."
        } else {
            Add-Clean "Battery holds $bh% of its design capacity."
        }
    }
}

$malwareSeen = $false
if ($security) {
    $otherAvActive = $false
    foreach ($av in @($security.antivirusProducts | Where-Object { $_ })) {
        if ([string]$av.displayName -match "Defender") { continue }
        $state = [int]$av.productState
        if ((($state -shr 8) -band 0xFF) -band 0x10) { $otherAvActive = $true }
    }
    $def = $security.defender
    if ($def -and $def.RealTimeProtectionEnabled -eq $false -and -not $otherAvActive) {
        Add-Finding "Malware or unwanted software" 10 "No active real-time antivirus (Defender real-time protection is off and no other AV reports enabled)."
    }
    if ($def -and $def.AntivirusSignatureAge -and [int]$def.AntivirusSignatureAge -gt 14 -and -not $otherAvActive) {
        Add-Finding "Malware or unwanted software" 4 "Defender signatures are $($def.AntivirusSignatureAge) days old."
    }
    foreach ($t in @($security.recentThreats | Where-Object { $_ })) {
        $tn = if ($t.ThreatName) { [string]$t.ThreatName } else { "threat $($t.ThreatID)" }
        $pts = if ($t.ActionSuccess -eq $false) { 25 } else { 8 }
        Add-Finding "Malware or unwanted software" $pts "Defender detection history: $tn (removed: $($t.ActionSuccess))." -Key "threat-$tn" -Time $t.InitialDetectionTime
    }
    if ($security.proxy -and $security.proxy.ProxyEnable -eq 1 -and $security.proxy.ProxyServer) {
        Add-Finding "Malware or unwanted software" 5 "A manual proxy is set ($($security.proxy.ProxyServer)). Confirm it is expected; adware/hijackers set proxies."
    }
    $suspicious = "(?i)\\AppData\\Local\\Temp\\|\\Users\\Public\\|\\ProgramData\\[^\\]+\.exe|-enc(odedcommand)?\s|-w(indowstyle)?\s+hidden|mshta(\.exe)?\s|regsvr32.+/i:http|rundll32.+javascript:"
    foreach ($s in @($security.startupItems | Where-Object { $_ })) {
        if ([string]$s.Command -match $suspicious) {
            Add-Finding "Malware or unwanted software" 8 "Suspicious startup entry '$($s.Name)': $(Get-ShortText ([string]$s.Command) 160)" -Key "startup-$($s.Name)"
        }
    }
    # Built-in tasks under \Microsoft\ legitimately run hidden PowerShell.
    foreach ($task in @($security.scheduledTasks | Where-Object { $_ -and $_.Execute -and [string]$_.TaskPath -notlike "\Microsoft\*" })) {
        if ([string]$task.Execute -match $suspicious) {
            Add-Finding "Malware or unwanted software" 6 "Suspicious scheduled task '$($task.TaskPath)$($task.TaskName)': $(Get-ShortText ([string]$task.Execute) 160)" -Key "task-$($task.TaskName)"
        }
    }
}

# ---------------------------------------------------------------------------------------------
# Aggregate
# ---------------------------------------------------------------------------------------------

$groups = foreach ($g in ($script:Findings | Group-Object { "$($_.Cause)|$($_.Key)" })) {
    $items = @($g.Group)
    $count = $items.Count
    $base = ($items | Measure-Object Points -Maximum).Maximum
    $times = @($items | Where-Object { $_.Time } | ForEach-Object { $_.Time } | Sort-Object)
    $first = if ($times.Count) { $times[0] } else { $null }
    $last = if ($times.Count) { $times[-1] } else { $null }
    # Repeats matter, with diminishing returns: 1x, 2 -> 1.5x, 4 -> 2x, 16+ -> 3x.
    $mult = 1 + 0.5 * [math]::Min([math]::Log($count, 2), 4)
    $recency = 1.0
    $ageDays = $null
    if ($last) {
        $ageDays = [int]($collectedAt - $last).TotalDays
        if ($ageDays -gt 14) { $recency = 0.6 }
    }
    $sample = ($items | Sort-Object @{ e = "Points"; Descending = $true }, @{ e = "Time"; Descending = $false } | Select-Object -First 1).Text
    [pscustomobject]@{
        Key = $items[0].Key
        Cause = $items[0].Cause
        Score = [int][math]::Round($base * $mult * $recency)
        Count = $count
        First = $first
        Last = $last
        AgeDays = $ageDays
        Text = $sample
    }
}
$groups = @($groups)

$Scores = [ordered]@{}
foreach ($c in $Causes) { $Scores[$c] = 0 }
foreach ($g in $groups) { $Scores[$g.Cause] += $g.Score }

# Evidence against.
if ($memDiagPassed) {
    Add-Clean "Windows Memory Diagnostic passed on $(Format-Date $memDiagPassed)."
    if ($Scores["RAM"] -gt 0) { $Scores["RAM"] = [int][math]::Round($Scores["RAM"] * 0.6) }
}
if (-not $sawWhea) { Add-Clean "No WHEA hardware errors (CPU/RAM/bus machine checks) in the last $daysBack days." }
if ($bugcheckNamesSeen.Count -eq 0) { Add-Clean "No blue screens logged in the last $daysBack days." }
if (-not $sawPowerLoss) { Add-Clean "No unexplained power-loss shutdowns in the last $daysBack days." }
if ($security -and -not ($groups | Where-Object { $_.Cause -eq "Malware or unwanted software" })) {
    Add-Clean "No malware detections, suspicious startup entries or disabled antivirus."
}
if ($Scores["GPU or display"] -eq 0) { Add-Clean "No display driver resets or GPU errors." }

$total = 0
foreach ($v in $Scores.Values) { $total += [int]$v }

$order = 0
$probabilities = foreach ($key in $Scores.Keys) {
    $order++
    [pscustomobject]@{
        Cause = $key
        Score = $Scores[$key]
        Probability = if ($total -gt 0) { [math]::Round(($Scores[$key] / $total) * 100, 1) } else { 0 }
        Order = $order
    }
}
$ranked = @($probabilities | Sort-Object @{ e = "Score"; Descending = $true }, @{ e = "Order"; Descending = $false })
$top = $ranked[0]
$second = $ranked[1]

$hardwareTotal = 0; foreach ($c in $HardwareCauses) { $hardwareTotal += $Scores[$c] }
$hardwarePct = if ($total -gt 0) { [math]::Round(($hardwareTotal / $total) * 100, 1) } else { 0 }
$softwarePct = if ($total -gt 0) { [math]::Round(100 - $hardwarePct, 1) } else { 0 }

$noClearFault = $total -lt 10
if ($noClearFault) {
    $confidence = "Low"
} elseif ($top.Score -ge 40 -and $top.Score -ge 1.5 * [math]::Max($second.Score, 1)) {
    $confidence = "High"
} elseif ($top.Score -ge 20 -and $top.Score -gt $second.Score) {
    $confidence = "Medium"
} else {
    $confidence = "Low"
}
if ($metadata -and $metadata.isAdministrator -eq $false -and $confidence -eq "High") { $confidence = "Medium" }
# Many small, common errors (seen on most healthy PCs) must not add up to a confident verdict.
$strongestTop = ($groups | Where-Object { $_.Cause -eq $top.Cause } | Measure-Object Score -Maximum).Maximum
if (-not $noClearFault -and $strongestTop -lt 10) {
    $confidence = "Low"
    Add-Note "The top cause rests only on minor, common errors that also appear on healthy PCs. Reproduce the problem and collect again right after it happens."
}

# ---------------------------------------------------------------------------------------------
# Intake-based guidance
# ---------------------------------------------------------------------------------------------

$intakeText = ""
if ($intake) {
    $intakeText = (@($intake.PSObject.Properties | ForEach-Object { [string]$_.Value }) -join " ")
    if ($intakeText -match "(?i)\b(spill|spilled|liquid|water|coffee|drop|dropped|fell|cracked|bent|burn(t|ed)? smell|smoke)\b") {
        Add-Flag Bench "Intake reports physical damage or liquid - inspect on the bench regardless of the log findings."
    }
    if ($intakeText -match "(?i)\b(won'?t boot|no boot|no power|dead|black screen|no display|beeps?)\b") {
        Add-Note "Intake describes a boot/power/display failure. Logs from a machine that still boots may not capture it; trust bench tests over this score."
    }
}

# ---------------------------------------------------------------------------------------------
# Recommendations
# ---------------------------------------------------------------------------------------------

$Steps = @{
    "Storage hardware" = @(
        "Back up customer data first. Avoid chkdsk /f, DISM repairs and large writes until the backup is done.",
        "Check SMART in CrystalDiskInfo or the vendor tool (Samsung Magician, WD Dashboard, Crucial Storage Executive) and run its extended test.",
        "For controller resets/retries (events 129/153): reseat the drive, try another SATA cable/port or M.2 slot, update SSD firmware and storage driver.",
        "Replace the drive if SMART shows reallocated/pending sectors, media errors or the extended test fails."
    )
    "RAM" = @(
        "Set BIOS to defaults (turn off XMP/EXPO/overclock) and re-test - many 'bad RAM' cases are an unstable memory profile.",
        "Run MemTest86 from USB for at least 4 passes; if errors appear, test one module at a time in a known-good slot.",
        "Replace the failing module; update BIOS if errors follow the slot instead of the module."
    )
    "CPU or motherboard" = @(
        "Load BIOS defaults (no overclock/undervolt), update BIOS/chipset firmware, check CPU temperatures under load.",
        "Run OEM hardware diagnostics, then a CPU stress test (OCCT or Prime95) while watching temperatures and WHEA events.",
        "On Intel 13th/14th-gen desktop CPUs, confirm the BIOS has Intel's 0x12B or newer microcode (instability fix)."
    )
    "GPU or display" = @(
        "Clean-install the GPU driver (DDU in Safe Mode, then the vendor's current driver).",
        "Check GPU temperatures under load (3DMark/FurMark briefly), clean the heatsink, check PCIe power cables.",
        "Test with a different monitor/cable and, if possible, a known-good GPU."
    )
    "Thermal or power" = @(
        "Try a known-good charger/PSU and a different outlet or UPS; check the battery report for wear.",
        "Clean dust from fans and heatsinks, confirm all fans spin, check temperatures under load (HWiNFO).",
        "On desktops, test or swap the power supply; on laptops consider battery replacement if health is low."
    )
    "Driver or software" = @(
        "Create a restore point, then update or roll back the drivers/programs named in the evidence.",
        "Remove recently installed software (compare install dates with when the problem started).",
        "Do a clean boot (msconfig / Task Manager startup) to isolate third-party services and startup items."
    )
    "OS corruption" = @(
        "Run: DISM /Online /Cleanup-Image /RestoreHealth, then sfc /scannow, then reboot.",
        "Reset Windows Update components if updates keep failing.",
        "If problems remain, do an in-place repair install from a Windows ISO (keeps files and apps)."
    )
    "Malware or unwanted software" = @(
        "Run a Microsoft Defender Offline scan, then a second-opinion scanner (Malwarebytes or ESET Online Scanner).",
        "Remove unknown startup entries, scheduled tasks, browser extensions and proxy settings.",
        "If credentials may be exposed, have the customer change passwords from a clean device."
    )
}

$recommended = New-Object System.Collections.Generic.List[object]
if ($noClearFault) {
    $recommended.Add([pscustomobject]@{ Cause = "No clear fault"; Steps = @(
        "The logs show no strong fault. Reproduce the symptom, then collect a new package right after it happens.",
        "If not already done, run the Full scan (health checks) and Windows Memory Diagnostic or MemTest86.",
        "Run the manufacturer's built-in hardware diagnostics (F12/F2 at boot on most brands)."
    ) })
} else {
    foreach ($p in $ranked) {
        if ($p.Score -le 0) { continue }
        if ($p.Cause -eq $top.Cause -or $p.Probability -ge 20) {
            $recommended.Add([pscustomobject]@{ Cause = $p.Cause; Steps = $Steps[$p.Cause] })
        }
        if ($recommended.Count -ge 3) { break }
    }
}

$remoteSafe = ($script:Flags.BackupNow.Count -eq 0 -and $script:Flags.Bench.Count -eq 0 -and $hardwarePct -lt 50)
$remoteText = if ($script:Flags.BackupNow.Count -gt 0) {
    "No - back up data first; the drive may be failing."
} elseif ($script:Flags.Bench.Count -gt 0) {
    "No - hardware fault indicators; bench test first."
} elseif ($noClearFault) {
    "Possible, but nothing specific to fix remotely yet."
} elseif ($remoteSafe) {
    "Yes - software repair is reasonable after a restore point/backup."
} else {
    "Bench test first; hardware is more likely than software."
}

$topLabel = if ($noClearFault) { "No clear fault found in logs" } else { $top.Cause }

# ---------------------------------------------------------------------------------------------
# System summary
# ---------------------------------------------------------------------------------------------

function Get-First { param($Value) @($Value | Where-Object { $_ })[0] }
$sys = [ordered]@{}
if ($hardware) {
    $cs = Get-First $hardware.computerSystem
    $os = Get-First $hardware.operatingSystem
    $cpu = Get-First $hardware.processor
    $bios = Get-First $hardware.bios
    if ($cs) {
        $sys["Computer"] = "$($cs.Manufacturer) $($cs.Model)".Trim()
        if ($cs.TotalPhysicalMemory) { $sys["RAM"] = "$([math]::Round([double]$cs.TotalPhysicalMemory / 1GB)) GB" }
    }
    if ($os) { $sys["Windows"] = "$($os.Caption) build $($os.BuildNumber)".Trim() }
    if ($cpu) { $sys["CPU"] = ([string]$cpu.Name).Trim() }
    if ($bios) { $sys["BIOS"] = "$($bios.SMBIOSBIOSVersion)".Trim() }
}
if ($storage -and $storage.physicalDisk) {
    $sys["Disks"] = (@($storage.physicalDisk | Where-Object { $_ } | ForEach-Object {
        "$($_.FriendlyName) ($([math]::Round([double]$_.Size / 1GB)) GB, $($_.HealthStatus))"
    }) -join "; ")
}
if ($metadata) {
    $sys["Collected"] = "$(Format-Date $collectedAt) - admin: $($metadata.isAdministrator), health checks: $($metadata.runHealthChecks), last $daysBack days"
}

$topEvidence = @($groups | Sort-Object @{ e = "Score"; Descending = $true }, @{ e = "Cause"; Descending = $false }, @{ e = "Text"; Descending = $false } | Select-Object -First 40)

$findingsDoc = [ordered]@{
    topCause = $topLabel
    confidence = $confidence
    flags = [ordered]@{ BackupNow = @($script:Flags.BackupNow); Bench = @($script:Flags.Bench) }
    findings = @($groups | Where-Object { $_ } | Sort-Object Score -Descending | ForEach-Object {
        [ordered]@{ Key = [string]$_.Key; Cause = $_.Cause; Score = $_.Score; Text = [string]$_.Text }
    })
}
ConvertTo-Json -InputObject $findingsDoc -Depth 5 | Set-Content -LiteralPath $FindingsPath -Encoding UTF8

# ---------------------------------------------------------------------------------------------
# Markdown report
# ---------------------------------------------------------------------------------------------

function Get-RepeatText {
    param($G)
    if ($G.First -and $G.Last -and $G.First -ne $G.Last) { return "x$($G.Count), $(Format-Date $G.First) to $(Format-Date $G.Last)" }
    return "x$($G.Count)"
}

function Format-EvidenceLine {
    param($G)
    $t = ([string]$G.Text).Replace("|", "\|")
    $extra = @()
    if ($G.Count -gt 1) { $extra += (Get-RepeatText $G) }
    if ($G.AgeDays -gt 14) { $extra += "last seen $($G.AgeDays) days before collection" }
    if ($extra.Count) { $t += " (" + ($extra -join "; ") + ")" }
    $t
}

$md = New-Object System.Collections.Generic.List[string]
$md.Add("# Diagnostic Analysis Report - $packageName")
$md.Add("")
foreach ($f in $script:Flags.BackupNow) { $md.Add("> **BACK UP DATA NOW:** $f") }
foreach ($f in $script:Flags.Bench) { $md.Add("> **BENCH TEST:** $f") }
if ($script:Flags.BackupNow.Count -or $script:Flags.Bench.Count) { $md.Add("") }
$md.Add("## Bottom Line")
$md.Add("")
$md.Add("- Most likely cause: **$topLabel**")
if (-not $noClearFault) {
    $md.Add("- Share of evidence for top cause: $($top.Probability)%")
    $md.Add("- Hardware: $hardwarePct% / Software: $softwarePct%")
}
$md.Add("- Confidence: $confidence")
$md.Add("- Remote repair: $remoteText")
$md.Add("")
if ($intake) {
    $md.Add("## Intake")
    $md.Add("")
    foreach ($prop in $intake.PSObject.Properties) {
        if ([string]$prop.Value) { $md.Add("- $($prop.Name): $($prop.Value)") }
    }
    $md.Add("")
}
if ($sys.Count) {
    $md.Add("## System")
    $md.Add("")
    foreach ($k in $sys.Keys) { $md.Add("- ${k}: $($sys[$k])") }
    $md.Add("")
}
$md.Add("## Recommended Next Steps")
$md.Add("")
foreach ($r in $recommended) {
    $md.Add("### $($r.Cause)")
    $md.Add("")
    $n = 0
    foreach ($s in $r.Steps) { $n++; $md.Add("$n. $s") }
    $md.Add("")
}
$md.Add("## Probability Breakdown")
$md.Add("")
$md.Add("| Cause | Score | Share |")
$md.Add("| --- | ---: | ---: |")
foreach ($p in $ranked) { $md.Add("| $($p.Cause) | $($p.Score) | $($p.Probability)% |") }
$md.Add("")
$md.Add("Shares are relative weight of the evidence found, not absolute certainty. Repeated events are grouped (repeats count up to 3x); events older than 14 days count less.")
$md.Add("")
$md.Add("## Evidence For")
$md.Add("")
if ($topEvidence.Count -eq 0) { $md.Add("- None.") }
foreach ($g in $topEvidence) { $md.Add("- [$($g.Cause), +$($g.Score)] $(Format-EvidenceLine $g)") }
$md.Add("")
$md.Add("## Checked and Clean (evidence against)")
$md.Add("")
if ($script:Clean.Count -eq 0) { $md.Add("- None recorded.") }
foreach ($c in $script:Clean) { $md.Add("- $c") }
$md.Add("")
if ($script:Notes.Count) {
    $md.Add("## Notes")
    $md.Add("")
    foreach ($n in $script:Notes) { $md.Add("- $n") }
    $md.Add("")
}
$md | Out-File -LiteralPath $OutputPath -Encoding UTF8

# ---------------------------------------------------------------------------------------------
# HTML report
# ---------------------------------------------------------------------------------------------

function ConvertTo-Html-Text { param($Text) [System.Net.WebUtility]::HtmlEncode([string]$Text) }
$E = ${function:ConvertTo-Html-Text}

$confColor = switch ($confidence) { "High" { "#1a7f37" } "Medium" { "#9a6700" } default { "#6e7781" } }
$h = New-Object System.Text.StringBuilder
[void]$h.Append(@"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Diagnostic Report - $(& $E $packageName)</title>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
body{font-family:Segoe UI,system-ui,sans-serif;margin:0;background:#f6f8fa;color:#1f2328;line-height:1.45}
main{max-width:980px;margin:0 auto;padding:24px}
h1{font-size:22px;margin:0 0 4px} h2{font-size:17px;margin:28px 0 10px;border-bottom:1px solid #d0d7de;padding-bottom:4px}
h3{font-size:15px;margin:14px 0 6px}
.sub{color:#59636e;font-size:13px}
.card{background:#fff;border:1px solid #d0d7de;border-radius:8px;padding:16px 18px;margin:12px 0}
.banner{border-radius:8px;padding:12px 16px;margin:10px 0;font-weight:600}
.backup{background:#ffebe9;border:1px solid #ff8182;color:#82071e}
.bench{background:#fff8c5;border:1px solid #d4a72c;color:#4d2d00}
.note{background:#ddf4ff;border:1px solid #54aeff;color:#0a3069;font-weight:400}
.headline{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:12px}
.kpi .label{font-size:12px;color:#59636e;text-transform:uppercase;letter-spacing:.04em}
.kpi .value{font-size:19px;font-weight:600}
table{border-collapse:collapse;width:100%;font-size:14px}
td,th{padding:6px 8px;border-bottom:1px solid #eaeef2;text-align:left;vertical-align:top}
.bar{background:#eaeef2;border-radius:4px;height:10px;min-width:160px}
.bar span{display:block;height:10px;border-radius:4px;background:#0969da}
.hw span{background:#bc4c00}
.tag{display:inline-block;font-size:11px;padding:1px 6px;border-radius:10px;background:#eaeef2;color:#424a53;margin-right:6px;white-space:nowrap}
.pts{font-weight:600;color:#0969da;white-space:nowrap}
ul.clean li{list-style:none;margin-left:-20px} ul.clean li:before{content:"\2713  ";color:#1a7f37;font-weight:700}
ol li{margin:3px 0}
.small{font-size:12px;color:#59636e}
@media print{body{background:#fff}.card{border-color:#999}}
</style></head><body><main>
<h1>Diagnostic Report</h1>
<div class="sub">$(& $E $packageName)</div>
"@)
foreach ($f in $script:Flags.BackupNow) { [void]$h.Append("<div class='banner backup'>BACK UP DATA NOW: $(& $E $f)</div>") }
foreach ($f in $script:Flags.Bench) { [void]$h.Append("<div class='banner bench'>BENCH TEST: $(& $E $f)</div>") }

[void]$h.Append("<div class='card headline'>")
[void]$h.Append("<div class='kpi'><div class='label'>Most likely cause</div><div class='value'>$(& $E $topLabel)</div></div>")
if (-not $noClearFault) {
    [void]$h.Append("<div class='kpi'><div class='label'>Share of evidence</div><div class='value'>$($top.Probability)%</div></div>")
    [void]$h.Append("<div class='kpi'><div class='label'>Hardware / Software</div><div class='value'>$hardwarePct% / $softwarePct%</div></div>")
}
[void]$h.Append("<div class='kpi'><div class='label'>Confidence</div><div class='value' style='color:$confColor'>$confidence</div></div>")
[void]$h.Append("</div>")
[void]$h.Append("<div class='card'><b>Remote repair:</b> $(& $E $remoteText)</div>")

foreach ($n in $script:Notes) { [void]$h.Append("<div class='banner note'>$(& $E $n)</div>") }

[void]$h.Append("<h2>Recommended next steps</h2>")
foreach ($r in $recommended) {
    [void]$h.Append("<div class='card'><h3>$(& $E $r.Cause)</h3><ol>")
    foreach ($s in $r.Steps) { [void]$h.Append("<li>$(& $E $s)</li>") }
    [void]$h.Append("</ol></div>")
}

[void]$h.Append("<h2>Probability breakdown</h2><div class='card'><table><tr><th>Cause</th><th>Share</th><th></th><th>Score</th></tr>")
foreach ($p in $ranked) {
    $cls = if ($HardwareCauses -contains $p.Cause) { "bar hw" } else { "bar" }
    $kind = if ($HardwareCauses -contains $p.Cause) { "hardware" } else { "software" }
    [void]$h.Append("<tr><td>$(& $E $p.Cause) <span class='tag'>$kind</span></td><td>$($p.Probability)%</td><td><div class='$cls'><span style='width:$([math]::Min(100, $p.Probability))%'></span></div></td><td>$($p.Score)</td></tr>")
}
[void]$h.Append("</table><p class='small'>Shares are the relative weight of the evidence found, not absolute certainty. Repeated events are grouped (repeats count up to 3x); events older than 14 days count less.</p></div>")

[void]$h.Append("<h2>Evidence for</h2><div class='card'><table><tr><th>Points</th><th>Cause</th><th>Finding</th></tr>")
if ($topEvidence.Count -eq 0) { [void]$h.Append("<tr><td colspan='3'>None.</td></tr>") }
foreach ($g in $topEvidence) {
    $meta = @()
    if ($g.Count -gt 1) { $meta += (Get-RepeatText $g) }
    if ($g.AgeDays -gt 14) { $meta += "last seen $($g.AgeDays) days before collection" }
    $metaHtml = if ($meta.Count) { "<div class='small'>$(& $E ($meta -join '; '))</div>" } else { "" }
    [void]$h.Append("<tr><td class='pts'>+$($g.Score)</td><td><span class='tag'>$(& $E $g.Cause)</span></td><td>$(& $E $g.Text)$metaHtml</td></tr>")
}
[void]$h.Append("</table></div>")

[void]$h.Append("<h2>Checked and clean (evidence against)</h2><div class='card'><ul class='clean'>")
if ($script:Clean.Count -eq 0) { [void]$h.Append("<li>None recorded.</li>") }
foreach ($c in $script:Clean) { [void]$h.Append("<li>$(& $E $c)</li>") }
[void]$h.Append("</ul></div>")

if ($intake) {
    [void]$h.Append("<h2>Intake</h2><div class='card'><table>")
    foreach ($prop in $intake.PSObject.Properties) {
        if ([string]$prop.Value) { [void]$h.Append("<tr><th>$(& $E $prop.Name)</th><td>$(& $E $prop.Value)</td></tr>") }
    }
    [void]$h.Append("</table></div>")
}
if ($sys.Count) {
    [void]$h.Append("<h2>System</h2><div class='card'><table>")
    foreach ($k in $sys.Keys) { [void]$h.Append("<tr><th>$(& $E $k)</th><td>$(& $E $sys[$k])</td></tr>") }
    [void]$h.Append("</table></div>")
}
[void]$h.Append("<p class='small'>Generated $(Format-Date (Get-Date)) by Analyze-RepairDiagnostics.ps1</p></main></body></html>")
[System.IO.File]::WriteAllText($HtmlPath, $h.ToString(), (New-Object System.Text.UTF8Encoding($true)))

Write-Host ""
Write-Host "Most likely cause: $topLabel  (confidence: $confidence)" -ForegroundColor Yellow
foreach ($f in $script:Flags.BackupNow) { Write-Host "BACK UP DATA NOW: $f" -ForegroundColor Red }
foreach ($f in $script:Flags.Bench) { Write-Host "BENCH TEST: $f" -ForegroundColor Yellow }
Write-Host "Report: $HtmlPath" -ForegroundColor Green
Write-Host "        $OutputPath"

if ($expanded.IsTemp) {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

if ($Open) { Invoke-Item -LiteralPath $HtmlPath }

if ($PassThru) {
    [pscustomobject]@{
        MarkdownPath = $OutputPath
        HtmlPath = $HtmlPath
        FindingsPath = $FindingsPath
        TopCause = $topLabel
        Confidence = $confidence
        HardwarePercent = $hardwarePct
        BackupNow = @($script:Flags.BackupNow)
        Bench = @($script:Flags.Bench)
    }
}
