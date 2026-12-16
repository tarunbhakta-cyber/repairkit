Set-StrictMode -Version 2.0

function New-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputRoot, [string]$Ticket)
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
        Directory = $dir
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
    $path = Join-Path $Session.Directory 'session.json'
    $tmp = "$path.tmp"
    ConvertTo-Json -InputObject $Session -Depth 10 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Read-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)
    $data = Get-Content -LiteralPath (Join-Path $Directory 'session.json') -Raw | ConvertFrom-Json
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
        if (Test-Path -LiteralPath (Join-Path $d.FullName 'session.json')) {
            try { Read-RepairSession -Directory $d.FullName } catch { }
        }
    }
    @($candidates | Where-Object { $_.State -in 'Running', 'PendingReboot' } | Sort-Object StartedAt -Descending) | Select-Object -First 1
}

function Write-ActionLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][hashtable]$Record)
    $Record['time'] = (Get-Date).ToString('o')
    $line = ConvertTo-Json -InputObject $Record -Compress -Depth 5
    Add-Content -LiteralPath (Join-Path $Session.Directory 'actions.jsonl') -Value $line -Encoding UTF8
}

function Register-ResumeTask {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$LauncherPath)
    $argument = "-NoProfile -ExecutionPolicy Bypass -File `"$LauncherPath`" -Resume `"$($Session.Directory)`""
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argument
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -GroupId 'BUILTIN\Administrators' -RunLevel Highest
    Register-ScheduledTask -TaskName 'RepairKit-Resume' -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
}

function Unregister-ResumeTask {
    Unregister-ScheduledTask -TaskName 'RepairKit-Resume' -Confirm:$false -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function New-RepairSession, Save-RepairSession, Read-RepairSession, Get-UnfinishedSession, Write-ActionLog, Register-ResumeTask, Unregister-ResumeTask
