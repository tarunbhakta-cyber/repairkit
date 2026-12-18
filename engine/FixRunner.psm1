Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Snapshot.psm1')
Import-Module (Join-Path $PSScriptRoot 'Session.psm1')

function Invoke-ContextCallback {
    param([hashtable]$Context, [string]$Name, [object[]]$Arguments = @())
    if ($Context.ContainsKey($Name) -and $Context[$Name] -is [scriptblock]) {
        $callback = $Context[$Name]
        try { $null = & $callback @Arguments } catch { }
    }
}

function New-StepRecord {
    param([string]$Name, [string]$Status, [string]$Detail = '', [bool]$RolledBack = $false, [double]$Seconds = 0)
    [pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail; RolledBack = $RolledBack; Seconds = [math]::Round($Seconds, 1) }
}

# A check scriptblock may emit stray output; its verdict is the last hashtable it emits.
function Get-CheckHashtable {
    param([object[]]$Output)
    $hit = $null
    foreach ($o in @($Output)) { if ($o -is [hashtable]) { $hit = $o } }
    $hit
}

function Invoke-Fix {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Fix,
        [Parameter(Mandatory)][hashtable]$Context,
        [ValidateRange(0, [int]::MaxValue)][int]$StartStep = 0,
        # When given, in-flight progress is written to the session (Status 'Running') after every step,
        # before OnReport, and the final OnReport is left to Invoke-RepairPlan.
        $Session = $null,
        [object[]]$PriorSteps = @()
    )
    $result = [pscustomobject]@{
        Id = $Fix.Id; Title = $Fix.Title; Summary = $Fix.Summary
        Status = 'Failed'; Message = ''; NextStep = 0
        Steps = @(); StartedAt = (Get-Date).ToString('o'); FinishedAt = $null
    }
    $steps = New-Object System.Collections.Generic.List[object]
    $steps_ = @($Fix.Steps)
    $lastDetail = 'No step resolved the problem.'
    # Customer-safe note from the last Verify (its optional 'Report' key); copied to the result as ReportNote.
    $lastReport = ''
    $readReport = {
        param($Check)
        $note = ''
        if ($Check -is [hashtable] -and $Check.ContainsKey('Report') -and $null -ne $Check['Report']) { $note = ([string]$Check['Report']).Trim() }
        $note
    }

    # Ends the run: records the outcome, logs it and refreshes the customer report.
    $finish = {
        param([string]$Status, [string]$Message)
        $result.Status = $Status
        $result.Message = $Message
        $result.Steps = $steps.ToArray()
        $result.FinishedAt = (Get-Date).ToString('o')
        if ($lastReport) { $result | Add-Member -NotePropertyName ReportNote -NotePropertyValue $lastReport -Force }
        Invoke-ContextCallback $Context 'Log' @(@{ fix = $Fix.Id; event = 'finish'; status = $Status; message = $Message })
        if ($null -eq $Session) { Invoke-ContextCallback $Context 'OnReport' }
        $result
    }
    # Records one step outcome, logs it, saves the in-flight result to the session and refreshes the customer report.
    $record = {
        param($StepRecord, [hashtable]$LogRecord)
        $steps.Add($StepRecord)
        Invoke-ContextCallback $Context 'Log' @($LogRecord)
        if ($null -ne $Session) {
            $running = [pscustomobject]@{
                Id = $result.Id; Title = $result.Title; Summary = $result.Summary
                Status = 'Running'; Message = ''; NextStep = 0
                Steps = @(@($PriorSteps | Where-Object { $_ }) + $steps.ToArray()); StartedAt = $result.StartedAt; FinishedAt = $null
            }
            Set-SessionResult $Session $running
            Save-RepairSession -Session $Session
        }
        Invoke-ContextCallback $Context 'OnReport'
    }

    $isOnline = {
        $online = $false
        try { $online = [bool](& $Context['TestInternet']) } catch { $online = $false }
        $online
    }
    try {
        if ($StartStep -gt 0) {
            # Right after a restart the network can take a while to come back: wait (bounded) before checking.
            if ($Fix.ContainsKey('NeedsNet') -and $Fix.NeedsNet) {
                $waitMax = 120
                if ($Context.ContainsKey('ResumeNetWaitSec') -and $Context['ResumeNetWaitSec'] -is [int]) { $waitMax = [int]$Context['ResumeNetWaitSec'] }
                $waited = 0
                while ($waited -lt $waitMax -and -not (& $isOnline)) {
                    Start-Sleep -Seconds 5
                    $waited += 5
                }
            }
            # Resume: if the fix is already in place, nothing needs to run. A throwing Verify fails the fix.
            $v = Get-CheckHashtable @(& $Fix.Verify $Context)
            if ($null -ne $v) { $lastReport = & $readReport $v }
            if ($null -ne $v -and ($v.Passed -is [bool]) -and $v.Passed) {
                return (& $finish 'Fixed' ([string]$v.Detail))
            }
            # Keep the resume check's detail: after a reboot on the last step it is the only explanation.
            if ($null -ne $v -and [string]$v.Detail) { $lastDetail = [string]$v.Detail }
        } else {
            $d = Get-CheckHashtable @(& $Fix.Detect $Context)
            if ($null -eq $d -or -not ($d.Applies -is [bool])) {
                return (& $finish 'Failed' 'Check failed: Detect returned an invalid result')
            }
            if (-not $d.Applies) { return (& $finish 'NotNeeded' ([string]$d.Why)) }
        }
        # Preconditions guard the start of a fix only: a run resumed after a restart has already begun.
        if ($StartStep -eq 0 -and $Fix.ContainsKey('Precheck') -and $Fix.Precheck) {
            $p = Get-CheckHashtable @(& $Fix.Precheck $Context)
            if ($null -eq $p -or -not ($p['Ok'] -is [bool])) {
                return (& $finish 'Failed' 'Check failed: Precheck returned an invalid result')
            }
            if (-not $p['Ok']) {
                # The customer sees 'could not be started' and this note under Recommendations: the Precheck's
                # optional customer-safe 'Report', else its Reason.
                $lastReport = ([string]$p['Reason']).Trim()
                if ($p.ContainsKey('Report') -and $null -ne $p['Report'] -and ([string]$p['Report']).Trim()) { $lastReport = ([string]$p['Report']).Trim() }
                $result | Add-Member -NotePropertyName SkipReason -NotePropertyValue 'Precheck' -Force
                return (& $finish 'Skipped' ([string]$p['Reason']))
            }
        }
        if ($Fix.NeedsNet) {
            $testNet = $Context['TestInternet']
            if (-not (& $testNet)) {
                # Work already ran before the restart: never report it as not performed.
                $ran = @(@($PriorSteps | Where-Object { $_ }) | Where-Object { $_.PSObject.Properties['Status'] -and $_.Status -eq 'Completed' }).Count
                if ($StartStep -gt 0 -and $ran -gt 0) {
                    if (-not $lastReport) { $lastReport = 'The result could not be checked because the internet connection was not available after the restart.' }
                    return (& $finish 'Failed' 'No internet connection after restart; the result could not be checked.')
                }
                return (& $finish 'Skipped' 'No internet connection.')
            }
        }
    } catch {
        return (& $finish 'Failed' "Check failed: $($_.Exception.Message)")
    }

    for ($i = $StartStep; $i -lt $steps_.Count; $i++) {
        $step = $steps_[$i]
        $name = [string]$step.Name
        if ($step.ContainsKey('When') -and $step.When) {
            $applies = $false
            try {
                $whenOut = @(& $step.When $Context)
                $applies = ($whenOut.Count -gt 0) -and ($whenOut[-1] -is [bool]) -and [bool]$whenOut[-1]
            } catch { $applies = $false }
            if (-not $applies) {
                & $record (New-StepRecord $name 'Skipped' 'Not applicable on this PC.') @{ fix = $Fix.Id; step = $name; status = 'Skipped' }
                continue
            }
        }
        if ($step.ContainsKey('Confirm') -and $step.Confirm) {
            $confirm = $Context['Confirm']
            $ok = $false
            try { $ok = [bool](& $confirm "$($Fix.Title): $name") } catch { $ok = $false }
            if (-not $ok) {
                & $record (New-StepRecord $name 'Declined' 'Not approved by technician.') @{ fix = $Fix.Id; step = $name; status = 'Declined' }
                continue
            }
        }

        $manifest = $null
        if ($Fix.ContainsKey('Snapshot') -and $Fix.Snapshot) {
            try {
                $items = @(& $Fix.Snapshot $Context)
                $manifest = New-Snapshot -Directory $Context.SessionDirectory -Name "$($Fix.Id)-$i" -Items $items
            } catch {
                $detail = "Could not save current state, step not run: $($_.Exception.Message)"
                & $record (New-StepRecord $name 'Failed' $detail) @{ fix = $Fix.Id; step = $name; status = 'Failed'; detail = $detail }
                continue
            }
        }

        $sw = [Diagnostics.Stopwatch]::StartNew()
        $out = $null
        try {
            $out = @(& $step.Run $Context)
        } catch {
            $err = $_.Exception.Message
            $sec = $sw.Elapsed.TotalSeconds
            if ($manifest) {
                $rbErrors = @()
                try {
                    $rb = Restore-Snapshot -ManifestPath $manifest
                    if ($rb.Success) {
                        & $record (New-StepRecord $name 'Failed' $err $true $sec) @{ fix = $Fix.Id; step = $name; status = 'Failed'; detail = $err; rolledBack = $true; seconds = $sec }
                        continue
                    }
                    $rbErrors = @($rb.Errors)
                } catch {
                    $rbErrors = @($_.Exception.Message)
                }
                # The rollback did not complete, so the machine state is unknown: stop the ladder here.
                $rbText = $rbErrors -join '; '
                $detail = "$err | Rollback errors: $rbText"
                & $record (New-StepRecord $name 'Failed' $detail $false $sec) @{ fix = $Fix.Id; step = $name; status = 'Failed'; detail = $detail; rolledBack = $false; seconds = $sec }
                return (& $finish 'Failed' "Rollback failed after '$name': $rbText. Further steps were not run.")
            }
            & $record (New-StepRecord $name 'Failed' $err $false $sec) @{ fix = $Fix.Id; step = $name; status = 'Failed'; detail = $err; rolledBack = $false; seconds = $sec }
            continue
        }
        # A step that asked the technician inside its Run and got no approval made no change: record it like a declined Confirm.
        $declinedOut = $null
        foreach ($o in $out) { if ($o -is [hashtable] -and $o['Declined'] -is [bool] -and $o['Declined']) { $declinedOut = $o } }
        if ($null -ne $declinedOut) {
            $detail = 'Not approved by technician.'
            if ($declinedOut.ContainsKey('Detail') -and $null -ne $declinedOut['Detail'] -and ([string]$declinedOut['Detail']).Trim()) { $detail = ([string]$declinedOut['Detail']).Trim() }
            & $record (New-StepRecord $name 'Declined' $detail $false $sw.Elapsed.TotalSeconds) @{ fix = $Fix.Id; step = $name; status = 'Declined'; detail = $detail }
            continue
        }
        & $record (New-StepRecord $name 'Completed' '' $false $sw.Elapsed.TotalSeconds) @{ fix = $Fix.Id; step = $name; status = 'Completed'; seconds = $sw.Elapsed.TotalSeconds }

        $needsReboot = $false
        foreach ($o in $out) { if ($o -is [hashtable] -and $o['NeedsReboot'] -is [bool] -and $o['NeedsReboot']) { $needsReboot = $true } }
        if ($needsReboot) {
            $result.NextStep = $i + 1
            return (& $finish 'PendingReboot' "Restart required after: $name")
        }

        try {
            $v = Get-CheckHashtable @(& $Fix.Verify $Context)
            if ($null -eq $v) {
                $lastReport = ''
                $lastDetail = 'Check failed: Verify returned an invalid result'
            } else {
                $lastReport = & $readReport $v
                $lastDetail = [string]$v.Detail
                if (($v.Passed -is [bool]) -and $v.Passed) { return (& $finish 'Fixed' $lastDetail) }
            }
        } catch {
            $lastReport = ''
            $lastDetail = "Verification error: $($_.Exception.Message)"
        }
    }
    # Nothing ran because the technician declined every step that would have: that is not a failure.
    # A completed preparatory step (Preparatory = $true, for example repairing a tool the real work needs)
    # does not count as acting on the problem.
    $prep = @($steps_ | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('Preparatory') -and $_['Preparatory'] -is [bool] -and $_['Preparatory'] } | ForEach-Object { [string]$_.Name })
    $all = @(@($PriorSteps | Where-Object { $_ }) + $steps.ToArray())
    $acted = @($all | Where-Object { $_.Status -in 'Failed', 'PendingReboot' -or ($_.Status -eq 'Completed' -and $prep -notcontains [string]$_.Name) }).Count
    $declined = @($all | Where-Object { $_.Status -eq 'Declined' }).Count
    if ($acted -eq 0 -and $declined -gt 0) { return (& $finish 'Skipped' 'Not approved by technician.') }
    & $finish 'Failed' $lastDetail
}

function Set-SessionResult {
    param($Session, $Result)
    $others = @(@($Session.Results) | Where-Object { $_ -and $_.Id -ne $Result.Id })
    $Session.Results = @($others) + @($Result)
}

function Invoke-RepairPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][hashtable[]]$Plan,
        [Parameter(Mandatory)][hashtable]$Context,
        [string]$LauncherPath,
        [string[]]$LockedIds = @()
    )
    $Session.Plan = @(@($Plan) | ForEach-Object { $_.Id })
    $Session.State = 'Running'
    Save-RepairSession -Session $Session
    $final = @('Fixed', 'NotNeeded', 'Skipped', 'Failed')
    foreach ($fix in @($Plan)) {
        $previous = @(@($Session.Results) | Where-Object { $_ -and $_.Id -eq $fix.Id }) | Select-Object -First 1
        if ($previous -and $previous.Status -in $final) { continue }
        if (@($LockedIds) -contains $fix.Id) {
            $locked = [pscustomobject]@{
                Id = $fix.Id; Title = $fix.Title; Summary = $fix.Summary; Status = 'Skipped'
                Message = 'Locked: hardware problem detected.'; NextStep = 0; Steps = @()
                StartedAt = (Get-Date).ToString('o'); FinishedAt = (Get-Date).ToString('o')
            }
            Set-SessionResult $Session $locked
            Save-RepairSession -Session $Session
            Invoke-ContextCallback $Context 'OnReport'
            continue
        }
        $start = 0
        $resuming = [bool]($previous -and $previous.Status -eq 'PendingReboot')
        if ($resuming) {
            # NextStep came from disk: never trust it blindly.
            $valid = $true
            try { $start = [int]$previous.NextStep } catch { $valid = $false }
            if ($valid -and ($start -lt 0 -or $start -gt @($fix.Steps).Count)) { $valid = $false }
            if (-not $valid) {
                $bad = [pscustomobject]@{
                    Id = $fix.Id; Title = $fix.Title; Summary = $fix.Summary; Status = 'Failed'
                    Message = 'Resume position invalid; fix not resumed.'; NextStep = 0; Steps = @($previous.Steps)
                    StartedAt = (Get-Date).ToString('o'); FinishedAt = (Get-Date).ToString('o')
                }
                Set-SessionResult $Session $bad
                Save-RepairSession -Session $Session
                Invoke-ContextCallback $Context 'OnReport'
                continue
            }
        }
        $prior = @()
        if ($resuming) { $prior = @(@($previous.Steps) | Where-Object { $_ }) }
        $result = Invoke-Fix -Fix $fix -Context $Context -StartStep $start -Session $Session -PriorSteps $prior
        if ($resuming) {
            $result.Steps = @(@($prior) + @($result.Steps))
        }
        Set-SessionResult $Session $result
        Save-RepairSession -Session $Session
        Invoke-ContextCallback $Context 'OnReport'
        if ($result.Status -eq 'PendingReboot') {
            $Session.State = 'PendingReboot'
            Save-RepairSession -Session $Session
            if ($LauncherPath) { Register-ResumeTask -Session $Session -LauncherPath $LauncherPath }
            return 'PendingReboot'
        }
    }
    $Session.State = 'Completed'
    $Session.FinishedAt = (Get-Date).ToString('o')
    Save-RepairSession -Session $Session
    Unregister-ResumeTask
    'Completed'
}

Export-ModuleMember -Function Invoke-Fix, Invoke-RepairPlan
