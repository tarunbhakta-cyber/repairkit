<#
.SYNOPSIS
    Collects a repair-diagnostics evidence package from a Windows PC.

.DESCRIPTION
    Read-only collection of hardware inventory, storage health, event logs, crash dump
    metadata, battery health, driver inventory and security status. Produces a timestamped
    folder and ZIP. Techs normally start it through Run-RepairDiagnostics.cmd, which also
    elevates, records intake notes and runs the analyzer.

    Nothing on the PC is repaired or changed. -RunHealthChecks runs SFC /verifyonly,
    DISM CheckHealth/ScanHealth and chkdsk /scan, all of which only report.
#>
[CmdletBinding()]
param(
    [string]$OutputRoot = ".\diagnostic-output",
    [switch]$RunHealthChecks,
    [bool]$IncludeDumps = $true,
    [int]$MaxDumpCopyMB = 512,
    [int]$DaysBack = 30,
    # Intake answers from the launcher (symptom, ticket, recent changes...). Saved as intake.json.
    [System.Collections.IDictionary]$Intake,
    # Return an object with ZipPath/FolderPath (used by the launcher).
    [switch]$PassThru
)

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"

$script:StepNumber = 0
$script:StepTotal = if ($RunHealthChecks) { 13 } else { 12 }
$script:CollectionStart = Get-Date

function Write-Step {
    param([Parameter(Mandatory)][string]$Text)
    $script:StepNumber++
    $elapsed = [int]((Get-Date) - $script:CollectionStart).TotalSeconds
    Write-Host ("[{0,2}/{1}] {2}  ({3}s)" -f $script:StepNumber, $script:StepTotal, $Text, $elapsed) -ForegroundColor Cyan
}

function New-SafeDirectory {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Save-Json {
    param(
        [Parameter(Mandatory)][AllowNull()]$InputObject,
        [Parameter(Mandatory)][string]$Path,
        [int]$Depth = 6
    )
    try {
        if ($null -eq $InputObject) { "[]" | Out-File -LiteralPath $Path -Encoding UTF8; return }
        $InputObject | ConvertTo-Json -Depth $Depth | Out-File -LiteralPath $Path -Encoding UTF8
    } catch {
        "Failed to write JSON: $($_.Exception.Message)" | Out-File -LiteralPath $Path -Encoding UTF8
    }
}

function Invoke-CommandToFile {
    param(
        [Parameter(Mandatory)][string]$FileName,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock
    )
    $target = Join-Path $script:CommandDir $FileName
    try {
        & $ScriptBlock *>&1 | Out-File -LiteralPath $target -Encoding UTF8 -Width 240
    } catch {
        "Command failed: $($_.Exception.Message)" | Out-File -LiteralPath $target -Encoding UTF8
    }
}

function Get-CimSafe {
    param(
        [Parameter(Mandatory)][string]$ClassName,
        [string]$Namespace = "root\cimv2"
    )
    try {
        Get-CimInstance -Namespace $Namespace -ClassName $ClassName -ErrorAction Stop
    } catch {
        [pscustomobject]@{ error = $_.Exception.Message; class = $ClassName; namespace = $Namespace }
    }
}

function Copy-IfSmallEnough {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$DestinationDirectory,
        [int64]$MaxBytes
    )
    try {
        $item = Get-Item -LiteralPath $Source -ErrorAction Stop
        $copied = $false
        $reason = ""
        if ($item.Length -le $MaxBytes) {
            Copy-Item -LiteralPath $item.FullName -Destination $DestinationDirectory -Force -ErrorAction Stop
            $copied = $true
        } else {
            $reason = "larger than MaxDumpCopyMB"
        }
        [pscustomobject]@{
            path = $item.FullName
            copied = $copied
            sizeBytes = $item.Length
            lastWriteTime = $item.LastWriteTime.ToString("o")
            reason = $reason
        }
    } catch {
        [pscustomobject]@{ path = $Source; copied = $false; sizeBytes = $null; lastWriteTime = $null; reason = $_.Exception.Message }
    }
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    # Event log names such as "Microsoft-Windows-WindowsUpdateClient/Operational" contain path separators.
    ($Name -replace '[\\/:*?"<>|]', '_')
}

function Invoke-GuiToolAndWait {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][string]$ErrorFile,
        [int]$TimeoutSeconds = 300
    )
    # dxdiag and msinfo32 are GUI programs: PowerShell does not wait for them unless told to,
    # so without this the ZIP can be created before their reports are written.
    try {
        $proc = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -PassThru -WindowStyle Hidden -ErrorAction Stop
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            try { $proc.Kill() } catch { }
            "$FilePath did not finish within $TimeoutSeconds seconds; report may be missing or incomplete." |
                Out-File -LiteralPath $ErrorFile -Encoding UTF8
        }
    } catch {
        "$FilePath failed: $($_.Exception.Message)" | Out-File -LiteralPath $ErrorFile -Encoding UTF8
    }
}

function ConvertTo-EventRecord {
    # Flattens an EventLogRecord into the fields the analyzer uses. For a few event IDs the
    # named event data is kept as well, because the message text does not carry it
    # (e.g. Kernel-Power 41 BugcheckCode / PowerButtonTimestamp).
    param([Parameter(ValueFromPipeline)]$Record)
    process {
        if ($null -eq $Record) { return }
        $data = $null
        if (($Record.ProviderName -eq "Microsoft-Windows-Kernel-Power" -and $Record.Id -eq 41) -or
            ($Record.ProviderName -eq "Microsoft-Windows-WHEA-Logger")) {
            try {
                $data = [ordered]@{}
                foreach ($d in ([xml]$Record.ToXml()).Event.EventData.Data) {
                    if ($d.Name) { $data[$d.Name] = [string]$d.'#text' }
                }
            } catch { $data = $null }
        }
        $message = $null
        try { $message = $Record.FormatDescription() } catch { }
        if (-not $message) { $message = [string]$Record.Message }
        [pscustomobject]@{
            TimeCreated = if ($Record.TimeCreated) { $Record.TimeCreated.ToString("o") } else { $null }
            Id = $Record.Id
            Level = $Record.Level
            LevelDisplayName = $Record.LevelDisplayName
            ProviderName = $Record.ProviderName
            LogName = $Record.LogName
            Message = $message
            EventData = $data
        }
    }
}

# ---------------------------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------------------------

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    Write-Warning "Not running as Administrator. Event logs, SMART data, crash dumps, powercfg and health checks will be incomplete."
    Write-Warning "Use Run-RepairDiagnostics.cmd, or right-click PowerShell > Run as administrator."
}

# External tools (dxdiag, msinfo32, wevtutil, powercfg) need absolute paths.
$OutputRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot)
$computer = $env:COMPUTERNAME
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$caseRoot = Join-Path $OutputRoot "RepairDiag-$computer-$stamp"
$script:CommandDir = Join-Path $caseRoot "command-output"
$eventDir = Join-Path $caseRoot "events"
$dumpDir = Join-Path $caseRoot "dumps"
$reportDir = Join-Path $caseRoot "reports"
$registryDir = Join-Path $caseRoot "registry"

foreach ($dir in $caseRoot, $script:CommandDir, $eventDir, $dumpDir, $reportDir, $registryDir) {
    New-SafeDirectory $dir
}

$startTime = (Get-Date).AddDays(-1 * [math]::Abs($DaysBack))

Write-Host ""
Write-Host "Collecting diagnostics for $computer into:" -ForegroundColor White
Write-Host "  $caseRoot" -ForegroundColor White
Write-Host ""

$lastBoot = $null
try { $lastBoot = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToString("o") } catch { }

$metadata = [pscustomobject]@{
    collectorVersion = "2.0"
    collectedAt = (Get-Date).ToString("o")
    computerName = $computer
    userName = $env:USERNAME
    domain = $env:USERDOMAIN
    isAdministrator = $isAdmin
    powershellVersion = $PSVersionTable.PSVersion.ToString()
    daysBack = $DaysBack
    eventStartTime = $startTime.ToString("o")
    lastBootUpTime = $lastBoot
    runHealthChecks = [bool]$RunHealthChecks
    includeDumps = $IncludeDumps
}
Save-Json $metadata (Join-Path $caseRoot "collection-metadata.json")

if ($Intake) {
    Save-Json $Intake (Join-Path $caseRoot "intake.json")
}

# ---------------------------------------------------------------------------------------------
# Hardware and OS inventory
# ---------------------------------------------------------------------------------------------

Write-Step "Hardware and OS inventory"
$hardware = [ordered]@{
    computerInfo = $(try { Get-ComputerInfo -ErrorAction Stop } catch { [pscustomobject]@{ error = $_.Exception.Message } })
    computerSystem = Get-CimSafe Win32_ComputerSystem
    operatingSystem = Get-CimSafe Win32_OperatingSystem
    bios = Get-CimSafe Win32_BIOS
    baseBoard = Get-CimSafe Win32_BaseBoard
    processor = Get-CimSafe Win32_Processor
    physicalMemory = Get-CimSafe Win32_PhysicalMemory
    memoryArray = Get-CimSafe Win32_PhysicalMemoryArray
    diskDrive = Get-CimSafe Win32_DiskDrive
    logicalDisk = Get-CimSafe Win32_LogicalDisk
    videoController = Get-CimSafe Win32_VideoController
    battery = Get-CimSafe Win32_Battery
    networkAdapter = Get-CimSafe Win32_NetworkAdapter
    pnpSignedDriver = Get-CimSafe Win32_PnPSignedDriver
    problemDevices = @(Get-CimSafe Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -ne 0 } |
        Select-Object Name, DeviceID, PNPClass, Manufacturer, ConfigManagerErrorCode, Status)
    quickFixEngineering = Get-CimSafe Win32_QuickFixEngineering
}
Save-Json $hardware (Join-Path $caseRoot "hardware-and-os.json") 8

# Battery wear: design capacity vs. current full-charge capacity (laptops only).
$battery = [ordered]@{}
try {
    $design = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction Stop)
    $full = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop)
    $battery.batteries = for ($i = 0; $i -lt $design.Count; $i++) {
        $designCap = [double]$design[$i].DesignedCapacity
        $fullCap = if ($i -lt $full.Count) { [double]$full[$i].FullChargedCapacity } else { $null }
        [pscustomobject]@{
            instance = $design[$i].InstanceName
            designCapacity_mWh = $designCap
            fullChargeCapacity_mWh = $fullCap
            healthPercent = if ($designCap -gt 0 -and $fullCap) { [math]::Round(($fullCap / $designCap) * 100, 1) } else { $null }
        }
    }
} catch { $battery.error = $_.Exception.Message }
try {
    $cycle = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount -ErrorAction Stop)
    $battery.cycleCounts = @($cycle | ForEach-Object { $_.CycleCount })
} catch { }
Save-Json $battery (Join-Path $caseRoot "battery-health.json") 4

# ---------------------------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------------------------

Write-Step "Storage health and SMART"
$storage = [ordered]@{}
# Health/operational status are flattened to strings so the analyzer does not depend on how
# a given PowerShell version serializes CIM enum values.
try {
    $storage.disk = @(Get-Disk -ErrorAction Stop | Select-Object Number, FriendlyName, SerialNumber, BusType, PartitionStyle, Size,
        IsBoot, IsSystem, IsOffline,
        @{ n = "HealthStatus"; e = { [string]$_.HealthStatus } },
        @{ n = "OperationalStatus"; e = { @($_.OperationalStatus | ForEach-Object { [string]$_ }) } })
} catch { $storage.diskError = $_.Exception.Message }
try {
    $storage.physicalDisk = @(Get-PhysicalDisk -ErrorAction Stop | Select-Object DeviceId, FriendlyName, SerialNumber, MediaType,
        @{ n = "BusType"; e = { [string]$_.BusType } }, Size, FirmwareVersion,
        @{ n = "HealthStatus"; e = { [string]$_.HealthStatus } },
        @{ n = "OperationalStatus"; e = { @($_.OperationalStatus | ForEach-Object { [string]$_ }) } })
} catch { $storage.physicalDiskError = $_.Exception.Message }
try {
    $storage.volume = @(Get-Volume -ErrorAction Stop | Select-Object DriveLetter, FileSystemLabel, FileSystem, DriveType,
        @{ n = "HealthStatus"; e = { [string]$_.HealthStatus } }, Size, SizeRemaining)
} catch { $storage.volumeError = $_.Exception.Message }
try {
    $storage.reliability = @(Get-PhysicalDisk -ErrorAction Stop | ForEach-Object {
        $pd = $_
        $_ | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue | Select-Object @{ n = "FriendlyName"; e = { $pd.FriendlyName } },
            @{ n = "BusType"; e = { [string]$pd.BusType } },
            DeviceId, ReadErrorsTotal, ReadErrorsUncorrected, ReadErrorsCorrected, WriteErrorsTotal,
            WriteErrorsUncorrected, WriteErrorsCorrected, Temperature, TemperatureMax, Wear, PowerOnHours, StartStopCycleCount
    })
} catch { $storage.reliabilityError = $_.Exception.Message }
try {
    $storage.smartFailurePredictStatus = @(Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop |
        Select-Object InstanceName, PredictFailure, Reason, Active)
} catch { $storage.smartFailurePredictStatusError = $_.Exception.Message }
try { $storage.partitions = @(Get-Partition -ErrorAction Stop | Select-Object DiskNumber, PartitionNumber, DriveLetter, Size, Type, IsBoot, IsSystem) } catch { $storage.partitionsError = $_.Exception.Message }
Save-Json $storage (Join-Path $caseRoot "storage-health.json") 8

# ---------------------------------------------------------------------------------------------
# Software and security
# ---------------------------------------------------------------------------------------------

Write-Step "Installed software, startup items, security status"
$software = [ordered]@{}
try {
    $uninstallRoots = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    $software.installedPrograms = @(foreach ($rootPath in $uninstallRoots) {
        Get-ItemProperty -Path $rootPath -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName } |
            Select-Object DisplayName, DisplayVersion, Publisher, InstallDate, InstallLocation, UninstallString
    })
} catch { $software.installedProgramsError = $_.Exception.Message }
try { $software.startupItems = @(Get-CimInstance Win32_StartupCommand -ErrorAction Stop | Select-Object Name, Command, Location, User) } catch { $software.startupItemsError = $_.Exception.Message }
try { $software.services = @(Get-CimInstance Win32_Service -ErrorAction Stop | Select-Object Name, DisplayName, State, StartMode, StartName, PathName) } catch { $software.servicesError = $_.Exception.Message }
try { $software.scheduledTasks = @(Get-ScheduledTask -ErrorAction Stop | Select-Object TaskName, TaskPath, @{ n = "State"; e = { [string]$_.State } }, Author, @{ n = "Execute"; e = { ($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join "; " } }) } catch { $software.scheduledTasksError = $_.Exception.Message }
try { $software.hotfixes = @(Get-HotFix -ErrorAction Stop | Select-Object HotFixID, Description, @{ n = "InstalledOn"; e = { if ($_.InstalledOn) { $_.InstalledOn.ToString("o") } } } | Sort-Object InstalledOn -Descending) } catch { $software.hotfixesError = $_.Exception.Message }
try {
    $software.defender = Get-MpComputerStatus -ErrorAction Stop | Select-Object AMServiceEnabled, AntivirusEnabled, RealTimeProtectionEnabled,
        AntivirusSignatureAge, AntivirusSignatureLastUpdated, QuickScanAge, FullScanAge, IsTamperProtected
} catch { $software.defenderError = $_.Exception.Message }
try {
    $software.antivirusProducts = @(Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop |
        Select-Object displayName, productState, pathToSignedProductExe)
} catch { $software.antivirusProductsError = $_.Exception.Message }
try {
    $software.recentThreats = @(Get-MpThreatDetection -ErrorAction Stop | Select-Object ThreatID, @{ n = "InitialDetectionTime"; e = { if ($_.InitialDetectionTime) { $_.InitialDetectionTime.ToString("o") } } }, ActionSuccess, Resources)
    $threatNames = @{}
    foreach ($t in @(Get-MpThreat -ErrorAction SilentlyContinue)) { $threatNames[[string]$t.ThreatID] = $t.ThreatName }
    foreach ($d in $software.recentThreats) { $d | Add-Member -NotePropertyName ThreatName -NotePropertyValue $threatNames[[string]$d.ThreatID] -Force }
} catch { $software.recentThreatsError = $_.Exception.Message }
try {
    $inet = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction Stop
    $software.proxy = [pscustomobject]@{ ProxyEnable = $inet.ProxyEnable; ProxyServer = $inet.ProxyServer; AutoConfigURL = $inet.AutoConfigURL }
} catch { $software.proxyError = $_.Exception.Message }
try { $software.bitLocker = @(Get-BitLockerVolume -ErrorAction Stop | Select-Object MountPoint, @{ n = "ProtectionStatus"; e = { [string]$_.ProtectionStatus } }, @{ n = "VolumeStatus"; e = { [string]$_.VolumeStatus } }, EncryptionPercentage) } catch { $software.bitLockerError = $_.Exception.Message }
Save-Json $software (Join-Path $caseRoot "software-security.json") 6

try {
    Get-Item -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run", "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run" -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ItemProperty -Path $_.PSPath } |
        Out-File -LiteralPath (Join-Path $registryDir "run-keys.txt") -Encoding UTF8 -Width 240
} catch {
    "Run key export failed: $($_.Exception.Message)" | Out-File -LiteralPath (Join-Path $registryDir "run-keys-error.txt") -Encoding UTF8
}

# ---------------------------------------------------------------------------------------------
# Event logs
# ---------------------------------------------------------------------------------------------

Write-Step "Event logs (errors and warnings, last $DaysBack days)"
$logs = "System", "Application", "Setup", "Microsoft-Windows-WindowsUpdateClient/Operational",
    "Microsoft-Windows-Diagnostics-Performance/Operational", "Microsoft-Windows-Windows Defender/Operational"
foreach ($log in $logs) {
    $logFile = Get-SafeFileName $log
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = $startTime; Level = 1, 2, 3 } -ErrorAction Stop |
            Select-Object @{ n = "TimeCreated"; e = { if ($_.TimeCreated) { $_.TimeCreated.ToString("o") } } }, Id, Level, LevelDisplayName, ProviderName, LogName, Message)
        $events | Export-Csv -LiteralPath (Join-Path $eventDir "$logFile-errors-warnings.csv") -NoTypeInformation -Encoding UTF8
        Save-Json $events (Join-Path $eventDir "$logFile-errors-warnings.json") 4
    } catch {
        # "No events were found" is not a failure.
        if ($_.Exception.Message -notmatch "No events were found") {
            "Failed reading $log`: $($_.Exception.Message)" | Out-File -LiteralPath (Join-Path $eventDir "$logFile-error.txt") -Encoding UTF8
        }
    }

    $evtxOutput = wevtutil epl $log (Join-Path $eventDir "$logFile.evtx") /ow:true 2>&1
    if ($LASTEXITCODE -ne 0) {
        "Failed exporting $log (exit $LASTEXITCODE): $evtxOutput" | Out-File -LiteralPath (Join-Path $eventDir "$logFile-evtx-export-error.txt") -Encoding UTF8
    }
}

Write-Step "High-signal hardware/crash events"
# Providers whose errors/warnings carry diagnostic weight. Informational events are excluded
# at query time, except the memory-diagnostic result events (which are informational).
$interestingProviders = @(
    "Microsoft-Windows-WHEA-Logger",
    "Microsoft-Windows-Kernel-Power",
    "Microsoft-Windows-Kernel-Boot",
    "Microsoft-Windows-Kernel-Processor-Power",
    "Microsoft-Windows-BugCheck",
    "Microsoft-Windows-WER-SystemErrorReporting",
    "Microsoft-Windows-MemoryDiagnostics-Results",
    "EventLog",
    "disk",
    "Disk",
    "Ntfs",
    "Microsoft-Windows-Ntfs",
    "stornvme",
    "storahci",
    "iaStorAC",
    "iaStorAVC",
    "iaStorA",
    "nvme",
    "volmgr",
    "partmgr",
    "Display",
    "nvlddmkm",
    "amdkmdag",
    "amdwddmg",
    "igfx",
    "igfxn",
    "Service Control Manager",
    "Application Error",
    "Application Hang",
    "Windows Error Reporting",
    "Microsoft-Windows-WindowsUpdateClient",
    "Microsoft-Windows-Diagnostics-Performance",
    "Microsoft-Windows-Windows Defender"
)

$signalEvents = New-Object System.Collections.Generic.List[object]
$signalLogs = "System", "Application", "Microsoft-Windows-WindowsUpdateClient/Operational",
    "Microsoft-Windows-Diagnostics-Performance/Operational", "Microsoft-Windows-Windows Defender/Operational"
foreach ($signalLog in $signalLogs) {
    try {
        Get-WinEvent -FilterHashtable @{ LogName = $signalLog; StartTime = $startTime; Level = 1, 2, 3 } -ErrorAction Stop |
            Where-Object { $interestingProviders -contains $_.ProviderName -or $_.Id -in 41, 6008 } |
            ConvertTo-EventRecord | ForEach-Object { $signalEvents.Add($_) }
    } catch { }
}
# Shutdown requests (User32 1074) and boots (EventLog 6005) are informational, but the analyzer
# needs them to tell a real power loss from a shutdown that never completed (e.g. Fast Startup).
try {
    Get-WinEvent -FilterHashtable @{ LogName = "System"; Id = 1074, 6005; StartTime = $startTime.AddDays(-14) } -ErrorAction Stop |
        ConvertTo-EventRecord | ForEach-Object { $signalEvents.Add($_) }
} catch { }
$fastStartup = $null
try { $fastStartup = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -ErrorAction Stop).HiberbootEnabled } catch { }
Add-Member -InputObject $metadata -NotePropertyName fastStartupEnabled -NotePropertyValue ($fastStartup -eq 1) -Force
Save-Json $metadata (Join-Path $caseRoot "collection-metadata.json")
# Memory diagnostic results and Defender detections are logged at informational level.
try {
    Get-WinEvent -FilterHashtable @{ LogName = "System"; ProviderName = "Microsoft-Windows-MemoryDiagnostics-Results"; StartTime = $startTime.AddDays(-60) } -ErrorAction Stop |
        ConvertTo-EventRecord | ForEach-Object { $signalEvents.Add($_) }
} catch { }
try {
    Get-WinEvent -FilterHashtable @{ LogName = "Microsoft-Windows-Windows Defender/Operational"; Id = 1116, 1117, 1118, 1119; StartTime = $startTime } -ErrorAction Stop |
        Where-Object { $_.Level -gt 3 } |
        ConvertTo-EventRecord | ForEach-Object { $signalEvents.Add($_) }
} catch { }

$signalArray = @($signalEvents.ToArray() | Sort-Object TimeCreated)
$signalArray | Select-Object TimeCreated, Id, Level, LevelDisplayName, ProviderName, LogName, Message |
    Export-Csv -LiteralPath (Join-Path $eventDir "high-signal-system-events.csv") -NoTypeInformation -Encoding UTF8
Save-Json $signalArray (Join-Path $eventDir "high-signal-system-events.json") 5

Write-Step "Reliability history"
try {
    $reliability = @(Get-CimInstance -Namespace root\cimv2 -ClassName Win32_ReliabilityRecords -ErrorAction Stop |
        Where-Object { $_.TimeGenerated -ge $startTime } |
        Select-Object @{ n = "TimeGenerated"; e = { if ($_.TimeGenerated) { $_.TimeGenerated.ToString("o") } } }, SourceName, EventIdentifier, ProductName, Message)
    Save-Json $reliability (Join-Path $caseRoot "reliability-history.json") 4
    $reliability | Export-Csv -LiteralPath (Join-Path $caseRoot "reliability-history.csv") -NoTypeInformation -Encoding UTF8
} catch {
    "Reliability collection failed: $($_.Exception.Message)" | Out-File -LiteralPath (Join-Path $caseRoot "reliability-error.txt") -Encoding UTF8
}

# ---------------------------------------------------------------------------------------------
# Command output
# ---------------------------------------------------------------------------------------------

Write-Step "System commands (systeminfo, drivers, network, boot config)"
Invoke-CommandToFile "systeminfo.txt" { systeminfo }
Invoke-CommandToFile "driverquery.csv" { driverquery /v /fo csv }
Invoke-CommandToFile "pnputil-enum-drivers.txt" { pnputil /enum-drivers }
Invoke-CommandToFile "ipconfig-all.txt" { ipconfig /all }
Invoke-CommandToFile "powercfg-a.txt" { powercfg /a }
Invoke-CommandToFile "bcdedit-enum.txt" { bcdedit /enum all }
Invoke-CommandToFile "tasklist-services.csv" { tasklist /svc /fo csv }
Invoke-CommandToFile "netstat-ano.txt" { netstat -ano }
Invoke-CommandToFile "fltmc-filters.txt" { fltmc filters }
Invoke-CommandToFile "vssadmin-list-writers.txt" { vssadmin list writers }
# WMIC is removed from current Windows 11 builds; use CIM instead.
Invoke-CommandToFile "diskdrive-status.txt" {
    Get-CimInstance Win32_DiskDrive | Select-Object Model, SerialNumber, Status, InterfaceType, Size | Format-Table -AutoSize
}

Write-Step "Power efficiency trace (about 15 seconds)"
Invoke-CommandToFile "powercfg-energy.txt" { powercfg /energy /duration 10 /output (Join-Path $script:CommandDir "powercfg-energy.html") }
try {
    powercfg /batteryreport /output (Join-Path $reportDir "battery-report.html") 2>&1 | Out-Null
} catch {
    "batteryreport failed: $($_.Exception.Message)" | Out-File -LiteralPath (Join-Path $reportDir "battery-report-error.txt") -Encoding UTF8
}

Write-Step "DirectX diagnostics (dxdiag, up to 3 minutes)"
Invoke-GuiToolAndWait -FilePath "dxdiag.exe" -ArgumentList @("/t", "`"$(Join-Path $reportDir 'dxdiag.txt')`"") `
    -ErrorFile (Join-Path $reportDir "dxdiag-error.txt") -TimeoutSeconds 180

Write-Step "System information report (msinfo32, can take several minutes)"
Invoke-GuiToolAndWait -FilePath "msinfo32.exe" -ArgumentList @("/nfo", "`"$(Join-Path $reportDir 'msinfo32.nfo')`"") `
    -ErrorFile (Join-Path $reportDir "msinfo32-error.txt") -TimeoutSeconds 600

if ($RunHealthChecks) {
    Write-Step "Windows health checks: DISM, SFC, chkdsk (read-only, 5-20 minutes)"
    if (-not $isAdmin) {
        "Health checks require Administrator; skipped." | Out-File -LiteralPath (Join-Path $script:CommandDir "health-checks-skipped.txt") -Encoding UTF8
    } else {
        Invoke-CommandToFile "dism-checkhealth.txt" { DISM /Online /Cleanup-Image /CheckHealth }
        Invoke-CommandToFile "dism-scanhealth.txt" { DISM /Online /Cleanup-Image /ScanHealth }
        Invoke-CommandToFile "sfc-verifyonly.txt" { sfc /verifyonly }
        Invoke-CommandToFile "chkdsk-scan.txt" { chkdsk "$env:SystemDrive" /scan }
    }
}

# ---------------------------------------------------------------------------------------------
# Crash dumps
# ---------------------------------------------------------------------------------------------

Write-Step "Crash dumps"
$dumpInventory = @()
$maxBytes = [int64]$MaxDumpCopyMB * 1MB
$dumpCandidates = @()
if (Test-Path -LiteralPath "$env:SystemRoot\Minidump") {
    $dumpCandidates += Get-ChildItem -LiteralPath "$env:SystemRoot\Minidump" -Filter "*.dmp" -ErrorAction SilentlyContinue
}
if (Test-Path -LiteralPath "$env:SystemRoot\MEMORY.DMP") {
    $dumpCandidates += Get-Item -LiteralPath "$env:SystemRoot\MEMORY.DMP" -ErrorAction SilentlyContinue
}
foreach ($dump in $dumpCandidates) {
    if ($IncludeDumps) {
        $dumpInventory += Copy-IfSmallEnough -Source $dump.FullName -DestinationDirectory $dumpDir -MaxBytes $maxBytes
    } else {
        $dumpInventory += [pscustomobject]@{ path = $dump.FullName; copied = $false; sizeBytes = $dump.Length; lastWriteTime = $dump.LastWriteTime.ToString("o"); reason = "IncludeDumps was false" }
    }
}
Save-Json $dumpInventory (Join-Path $dumpDir "dump-inventory.json") 4

# ---------------------------------------------------------------------------------------------
# Package
# ---------------------------------------------------------------------------------------------

$summary = [ordered]@{
    nextStep = "Run Analyze-RepairDiagnostics.ps1 on this package (the launcher does this automatically)."
    outputFolder = (Resolve-Path -LiteralPath $caseRoot).Path
    collectionSeconds = [int]((Get-Date) - $script:CollectionStart).TotalSeconds
    importantFiles = @(
        "collection-metadata.json",
        "intake.json",
        "hardware-and-os.json",
        "storage-health.json",
        "battery-health.json",
        "events\high-signal-system-events.csv",
        "events\System-errors-warnings.csv",
        "reliability-history.csv",
        "dumps\dump-inventory.json",
        "reports\dxdiag.txt",
        "reports\battery-report.html"
    )
    rdpGuidance = "Use RDP only after reviewing evidence. Avoid remote repair when storage, RAM, thermal, or power failure is likely."
}
Save-Json $summary (Join-Path $caseRoot "README-for-analysis.json") 4

Write-Step "Creating ZIP"
$zipPath = "$caseRoot.zip"
$zipCreated = $false
try {
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    Compress-Archive -Path (Join-Path $caseRoot "*") -DestinationPath $zipPath -Force -ErrorAction Stop
    $zipCreated = $true
    Write-Host "Created diagnostic package: $zipPath" -ForegroundColor Green
} catch {
    Write-Warning "Could not create ZIP: $($_.Exception.Message)"
    Write-Host "Diagnostic folder created: $caseRoot"
}

if ($PassThru) {
    [pscustomobject]@{
        ZipPath = if ($zipCreated) { $zipPath } else { $null }
        FolderPath = $caseRoot
    }
}
