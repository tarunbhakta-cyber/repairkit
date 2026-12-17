Set-StrictMode -Version 2.0

function New-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputRoot, [string]$Ticket, [string]$KitVersion, [string]$LaborTimesPath, [string]$CacheRoot)
    $safeTicket = 'NoTicket'
    if ($Ticket) { $safeTicket = ($Ticket -replace '[^\w\-]', '_') }
    $dir = Join-Path $OutputRoot ("{0}-{1}" -f $safeTicket, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $model = $null
    try { $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop; $model = ("{0} {1}" -f $cs.Manufacturer, $cs.Model).Trim() } catch { }
    $session = [pscustomobject]@{
        SchemaVersion = 1
        Id = [guid]::NewGuid().ToString()
        Ticket = $Ticket
        KitVersion = $KitVersion
        Directory = $dir
        OutputRoot = $OutputRoot
        LaborTimesPath = $LaborTimesPath
        CacheRoot = $CacheRoot
        Computer = $env:COMPUTERNAME
        ComputerModel = $model
        StartedAt = (Get-Date).ToString('o')
        FinishedAt = $null
        State = 'Created'
        ScanType = $null
        Intake = $null
        Plan = @()
        Results = @()
        Attention = @()
        RestorePoint = $null
        Override = $null
        CustomerReportPath = $null
    }
    Save-RepairSession -Session $session
    $session
}

function Save-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)]$Session)
    # .NET paths must be absolute; resolve the PowerShell path against the PowerShell location.
    $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath((Join-Path $Session.Directory 'session.json'))
    $tmp = "$path.tmp"
    ConvertTo-Json -InputObject $Session -Depth 10 | Set-Content -LiteralPath $tmp -Encoding UTF8
    if (Test-Path -LiteralPath $path) {
        # A null backup name fails on Windows PowerShell 5.1, so Replace gets an explicit backup that is removed afterwards.
        $bak = "$path.bak"
        [System.IO.File]::Replace($tmp, $path, $bak)
        Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
    } else {
        [System.IO.File]::Move($tmp, $path)
    }
}

function Read-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)
    $path = Join-Path $Directory 'session.json'
    # A crash between writing the tmp file and the swap leaves only session.json.tmp; it holds the newest state.
    if (-not (Test-Path -LiteralPath $path) -and (Test-Path -LiteralPath "$path.tmp")) { $path = "$path.tmp" }
    $data = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    foreach ($name in 'Plan', 'Results', 'Attention') {
        $data.$name = @($data.$name | Where-Object { $null -ne $_ })
    }
    $data
}

function Get-UnfinishedSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputRoot)
    if (-not (Test-Path -LiteralPath $OutputRoot)) { return $null }
    $candidates = foreach ($d in Get-ChildItem -LiteralPath $OutputRoot -Directory -ErrorAction SilentlyContinue) {
        if ((Test-Path -LiteralPath (Join-Path $d.FullName 'session.json')) -or (Test-Path -LiteralPath (Join-Path $d.FullName 'session.json.tmp'))) {
            try { Read-RepairSession -Directory $d.FullName } catch { }
        }
    }
    @($candidates | Where-Object { $_.State -in 'Running', 'PendingReboot' } | Sort-Object StartedAt -Descending) | Select-Object -First 1
}

function Write-ActionLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][hashtable]$Record)
    $rec = $Record.Clone()
    $rec['time'] = (Get-Date).ToString('o')
    $line = ConvertTo-Json -InputObject $rec -Compress -Depth 5
    Add-Content -LiteralPath (Join-Path $Session.Directory 'actions.jsonl') -Value $line -Encoding UTF8
}

function Register-ResumeTask {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$LauncherPath)
    $argument = "-NoProfile -ExecutionPolicy Bypass -File `"$LauncherPath`" -Resume `"$($Session.Directory)`""
    # The launcher chooses these paths, so the resumed console must get the same ones.
    foreach ($pair in @(@('OutputRoot', '-OutputRoot'), @('LaborTimesPath', '-LaborTimesPath'), @('CacheRoot', '-CacheRoot'))) {
        $prop = $Session.PSObject.Properties[$pair[0]]
        if ($prop -and $prop.Value) {
            $v = [string]$prop.Value
            # A trailing backslash would escape the closing quote.
            if ($v.EndsWith('\')) { $v += '.' }
            $argument += " $($pair[1]) `"$v`""
        }
    }
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argument
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -GroupId 'BUILTIN\Administrators' -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName 'RepairKit-Resume' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
}

function Unregister-ResumeTask {
    Unregister-ScheduledTask -TaskName 'RepairKit-Resume' -Confirm:$false -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function New-RepairSession, Save-RepairSession, Read-RepairSession, Get-UnfinishedSession, Write-ActionLog, Register-ResumeTask, Unregister-ResumeTask
