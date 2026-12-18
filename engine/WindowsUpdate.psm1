Set-StrictMode -Version 2.0

function ConvertTo-WuUpdateRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Update)
    $kbs = @(); foreach ($k in @($Update.KBArticleIDs)) { if ($null -ne $k) { $kbs += [string]$k } }
    $cats = @(); foreach ($c in @($Update.Categories)) { if ($null -ne $c) { $cats += [string]$c.Name } }
    $driverClass = ''
    try { $driverClass = [string]$Update.DriverClass } catch { $driverClass = '' }
    $reboot = 0
    try { $reboot = [int]$Update.InstallationBehavior.RebootBehavior } catch { $reboot = 0 }
    [pscustomobject]@{
        Id = [string]$Update.Identity.UpdateID; Title = [string]$Update.Title; KBs = $kbs; Categories = $cats
        BrowseOnly = [bool]$Update.BrowseOnly; IsDownloaded = [bool]$Update.IsDownloaded; RebootBehavior = $reboot; DriverClass = $driverClass
    }
}

function Find-WuUpdates {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$WuSession, [ValidateSet('Software', 'Driver')][string]$Type = 'Software')
    $searcher = $WuSession.CreateUpdateSearcher()
    $result = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='$Type'")
    foreach ($u in @($result.Updates)) { if ($null -ne $u) { ConvertTo-WuUpdateRecord -Update $u } }
}

function Install-WuUpdates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$WuSession,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ids,
        [scriptblock]$NewCollection = { New-Object -ComObject Microsoft.Update.UpdateColl }
    )
    $want = @{}
    foreach ($i in $Ids) { if ($i) { $want[$i] = $true } }
    $searcher = $WuSession.CreateUpdateSearcher()
    $found = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='$Type'")
    $coll = & $NewCollection
    $picked = New-Object System.Collections.Generic.List[object]
    foreach ($u in @($found.Updates)) {
        if ($null -eq $u) { continue }
        if ($want.ContainsKey([string]$u.Identity.UpdateID)) {
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
            [void]$coll.Add($u)
            $picked.Add($u)
        }
    }
    if ($picked.Count -eq 0) { return [pscustomobject]@{ RebootRequired = $false; Results = @() } }

    # Result slots are keyed by index into $picked, so every outcome maps to the right update.
    $slots = @{}
    $ok = New-Object System.Collections.Generic.List[int]
    $dr = $null
    if (@($picked | Where-Object { -not $_.IsDownloaded }).Count -gt 0) {
        $d = $WuSession.CreateUpdateDownloader()
        $d.Updates = $coll
        $dr = $d.Download()
    }
    for ($i = 0; $i -lt $picked.Count; $i++) {
        $u = $picked[$i]
        if ($u.IsDownloaded) { $ok.Add($i); continue }
        $dres = $dr.GetUpdateResult($i)
        $code = 4; $hr = -2145124318
        if ($null -ne $dres) { $code = [int]$dres.ResultCode; $hr = [int]$dres.HResult }
        if ($code -eq 2 -or $code -eq 3) { $ok.Add($i) }
        else { $slots[$i] = [pscustomobject]@{ Id = [string]$u.Identity.UpdateID; Title = [string]$u.Title; ResultCode = $code; HResult = $hr } }
    }

    $reboot = $false
    if ($ok.Count -gt 0) {
        $icoll = & $NewCollection
        foreach ($i in $ok) { [void]$icoll.Add($picked[$i]) }
        $inst = $WuSession.CreateUpdateInstaller()
        $inst.Updates = $icoll
        $r = $inst.Install()
        $reboot = [bool]$r.RebootRequired
        for ($j = 0; $j -lt $ok.Count; $j++) {
            $idx = $ok[$j]
            $ur = $r.GetUpdateResult($j)
            $slots[$idx] = [pscustomobject]@{ Id = [string]$picked[$idx].Identity.UpdateID; Title = [string]$picked[$idx].Title; ResultCode = [int]$ur.ResultCode; HResult = [int]$ur.HResult }
        }
    }
    $results = @(for ($i = 0; $i -lt $picked.Count; $i++) { if ($slots.ContainsKey($i)) { $slots[$i] } })
    [pscustomobject]@{ RebootRequired = $reboot; Results = $results }
}

function Get-WuHistory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$WuSession, [int]$Count = 300)
    $searcher = $WuSession.CreateUpdateSearcher()
    $n = [Math]::Min($Count, [int]$searcher.GetTotalHistoryCount())
    if ($n -le 0) { return }
    foreach ($h in @($searcher.QueryHistory(0, $n))) {
        if ($null -eq $h) { continue }
        # One malformed entry must not lose the rest of the history.
        try {
            $date = ''
            try { $date = [datetime]::SpecifyKind([datetime]$h.Date, [DateTimeKind]::Utc).ToString('o') } catch { $date = '' }
            $rec = [pscustomobject]@{ Id = [string]$h.UpdateIdentity.UpdateID; Title = [string]$h.Title; ResultCode = [int]$h.ResultCode; HResult = [int]$h.HResult; Operation = [int]$h.Operation; Date = $date }
        } catch { continue }
        $rec
    }
}

function Get-WuErrorText {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$ErrorRecord)
    $ex = $ErrorRecord.Exception
    # COM failures arrive wrapped (MethodInvocationException over COMException); the real code is innermost.
    $hr = [int]$ex.HResult
    $inner = $ex.InnerException
    while ($null -ne $inner) { $hr = [int]$inner.HResult; $inner = $inner.InnerException }
    '{0} (0x{1:X8})' -f $ex.Message, $hr
}

# Callers must wrap the result in @(): a single record or empty data is unrolled by the pipeline.
function Invoke-WuaWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Search', 'Install', 'History')][string]$Action,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [string[]]$Ids = @(),
        [int]$TimeoutSec = 1200,
        [string]$WorkerPath = (Join-Path $PSScriptRoot 'WuaWorker.ps1')
    )
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('rk-wua-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $in = Join-Path $dir 'in.json'
        $out = Join-Path $dir 'out.json'
        [IO.File]::WriteAllText($in, (ConvertTo-Json -InputObject @{ ids = @($Ids) } -Compress), [Text.Encoding]::ASCII)
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $WorkerPath, '-Action', $Action, '-Type', $Type, '-InFile', $in, '-OutFile', $out)
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $r = Invoke-Tool -FilePath $ps -ArgumentList $argList -TimeoutSec $TimeoutSec
        if ($r.TimedOut) { throw "Windows Update did not answer within $([int][Math]::Ceiling($TimeoutSec / 60)) minute(s) ($Action)." }
        if (-not (Test-Path -LiteralPath $out -PathType Leaf)) { throw "The Windows Update worker failed ($Action, exit $($r.ExitCode)): $(([string]$r.Output).Trim())" }
        $doc = [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if (-not $doc.ok) { throw "Windows Update error ($Action): $($doc.error)" }
        $doc.data
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Select-WuUpdates {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Updates = @(),
        [switch]$IncludeFeature,
        [AllowEmptyCollection()][string[]]$Exclude = @(),
        [ValidateSet('All', 'NonDisplay', 'Display')][string]$DriverFilter = 'All'
    )
    foreach ($u in @($Updates | Where-Object { $null -ne $_ })) {
        $title = [string]$u.Title
        if ($title -match '\bPreview\b') { continue }
        if ([bool]$u.BrowseOnly) { continue }
        $isFeature = ($title -match 'Feature update') -or (@($u.Categories) -contains 'Upgrades')
        if ($isFeature -and -not $IncludeFeature) { continue }
        if (@($Exclude) -contains [string]$u.Id) { continue }
        if (([string]$u.DriverClass) -ieq 'Firmware') { continue }
        # Firmware can also arrive under another class (or none): never install anything named like it.
        if ($title -match '(?i)\b(firmware|BIOS|UEFI)\b') { continue }
        $isDisplay = ([string]$u.DriverClass) -eq 'Display'
        if ($DriverFilter -eq 'NonDisplay' -and $isDisplay) { continue }
        if ($DriverFilter -eq 'Display' -and -not $isDisplay) { continue }
        $u
    }
}

function Get-WuStatePath {
    param([string]$SessionDirectory, [string]$Name)
    Join-Path $SessionDirectory ('wu-{0}.json' -f $Name)
}

function Read-WuState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$Name)
    $st = @{ attempts = @{}; titles = @{}; installed = @(); givenUp = @(); allowDisplay = $false; allowNonDisplay = $false; displayAsked = $false; nonDisplayAsked = $false; done = $false; workerErrors = 0 }
    $p = Get-WuStatePath $SessionDirectory $Name
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    foreach ($k in 'attempts', 'titles') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { foreach ($q in $o.Value.PSObject.Properties) { $st[$k][$q.Name] = $q.Value } }
    }
    foreach ($k in 'installed', 'givenUp') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { $st[$k] = @($o.Value | ForEach-Object { [string]$_ }) }
    }
    foreach ($k in 'allowDisplay', 'allowNonDisplay', 'displayAsked', 'nonDisplayAsked', 'done') {
        $o = $doc.PSObject.Properties[$k]
        if ($o) { $st[$k] = [bool]$o.Value }
    }
    $o = $doc.PSObject.Properties['workerErrors']
    if ($o) { try { $st.workerErrors = [int]$o.Value } catch { $st.workerErrors = 0 } }
    $st
}

function Save-WuState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][hashtable]$State)
    $p = Get-WuStatePath $SessionDirectory $Name
    $doc = [ordered]@{
        attempts = $State.attempts; titles = $State.titles; installed = @($State.installed); givenUp = @($State.givenUp)
        allowDisplay = [bool]$State.allowDisplay; allowNonDisplay = [bool]$State.allowNonDisplay; displayAsked = [bool]$State.displayAsked; nonDisplayAsked = [bool]$State.nonDisplayAsked; done = [bool]$State.done
        workerErrors = [int]$State.workerErrors
    }
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 5), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath "$p.tmp" -Destination $p -Force
}

function Invoke-WuRound {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionDirectory,
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [switch]$IncludeFeature,
        [ValidateSet('All', 'NonDisplay', 'Display')][string]$DriverFilter = 'All',
        [int]$InstallTimeoutSec = 7200
    )
    $state = Read-WuState -SessionDirectory $SessionDirectory -Name $Name
    # A hung or broken worker must not burn every remaining round at full timeout:
    # after two worker failures in a row the run is marked done, so later rounds are skipped.
    $workerFailed = {
        $state.workerErrors = [int]$state.workerErrors + 1
        if ($state.workerErrors -ge 2) { $state.done = $true }
        Save-WuState -SessionDirectory $SessionDirectory -Name $Name -State $state
    }
    try {
        $found = @(Invoke-WuaWorker -Action Search -Type $Type)
    } catch {
        & $workerFailed
        throw
    }
    $state.workerErrors = 0
    $todo = @(Select-WuUpdates -Updates $found -IncludeFeature:$IncludeFeature -Exclude @($state.givenUp) -DriverFilter $DriverFilter)
    if ($todo.Count -eq 0) {
        $state.done = $true
        Save-WuState -SessionDirectory $SessionDirectory -Name $Name -State $state
        return @{ NeedsReboot = $false; Installed = 0 }
    }
    foreach ($u in $todo) { $state.titles[[string]$u.Id] = [string]$u.Title }
    try {
        $r = Invoke-WuaWorker -Action Install -Type $Type -Ids @($todo | ForEach-Object { [string]$_.Id }) -TimeoutSec $InstallTimeoutSec
    } catch {
        # Every update in the batch counts as one failed attempt, so a batch that keeps breaking the worker is given up.
        foreach ($u in $todo) {
            $id = [string]$u.Id
            $n = 1
            if ($state.attempts.ContainsKey($id)) { $n = [int]$state.attempts[$id] + 1 }
            $state.attempts[$id] = $n
            if ($n -ge 2 -and @($state.givenUp) -notcontains $id) { $state.givenUp = @($state.givenUp) + $id }
        }
        & $workerFailed
        throw
    }
    $ok = 0
    $failed = @()
    foreach ($x in @($r.Results)) {
        if ($null -eq $x) { continue }
        $id = [string]$x.Id
        if (@(2, 3) -contains [int]$x.ResultCode) {
            $ok++
            if (@($state.installed) -notcontains $id) { $state.installed = @($state.installed) + $id }
        } else {
            $n = 1
            if ($state.attempts.ContainsKey($id)) { $n = [int]$state.attempts[$id] + 1 }
            $state.attempts[$id] = $n
            if ($n -ge 2 -and @($state.givenUp) -notcontains $id) { $state.givenUp = @($state.givenUp) + $id }
            $failed += ('{0} (0x{1:X8})' -f [string]$x.Title, [int]$x.HResult)
        }
    }
    Save-WuState -SessionDirectory $SessionDirectory -Name $Name -State $state
    if ($ok -eq 0) {
        if ($failed.Count -eq 0) { throw 'No update installed in this round: Windows Update returned no result.' }
        throw "No update installed in this round: $($failed -join '; ')"
    }
    @{ NeedsReboot = [bool]$r.RebootRequired; Installed = $ok }
}

function Test-WuComplete {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionDirectory,
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [switch]$IncludeFeature,
        [ValidateSet('All', 'NonDisplay', 'Display')][string]$DriverFilter = 'All'
    )
    $state = Read-WuState -SessionDirectory $SessionDirectory -Name $Name
    $titleOf = { param($id) if ($state.titles.ContainsKey($id)) { [string]$state.titles[$id] } else { $id } }
    $found = @(Invoke-WuaWorker -Action Search -Type $Type)
    $left = @(Select-WuUpdates -Updates $found -IncludeFeature:$IncludeFeature -Exclude @($state.givenUp) -DriverFilter $DriverFilter)
    $missing = @()
    if (@($state.installed).Count -gt 0) {
        $hist = @(Invoke-WuaWorker -Action History -TimeoutSec 600)
        foreach ($id in @($state.installed)) {
            $ok = @($hist | Where-Object { $null -ne $_ -and [string]$_.Id -eq $id -and [int]$_.Operation -eq 1 -and @(2, 3) -contains [int]$_.ResultCode })
            if ($ok.Count -eq 0) { $missing += (& $titleOf $id) }
        }
    }
    $given = @(@($state.givenUp) | ForEach-Object { & $titleOf $_ })
    $parts = @("Installed $(@($state.installed).Count) update(s).")
    if ($left.Count -gt 0) { $parts += "$($left.Count) still pending: $(@($left | ForEach-Object { $_.Title }) -join '; ')." }
    if ($missing.Count -gt 0) { $parts += "Not confirmed by update history: $($missing -join '; ')." }
    if ($given.Count -gt 0) { $parts += "Failed twice and skipped for this session: $($given -join '; ')." }
    # Customer-safe note for the report: what could not be installed and how much is still waiting.
    $kind = 'Windows updates'
    if ($Type -eq 'Driver') { $kind = 'Driver updates' }
    $report = @()
    if ($given.Count -gt 0) { $report += "$kind that could not be installed: $($given -join '; ')." }
    if ($left.Count -gt 0) { $report += "$($left.Count) still pending." }
    @{ Passed = (($left.Count -eq 0) -and ($missing.Count -eq 0) -and ($given.Count -eq 0)); Detail = ($parts -join ' '); Report = ($report -join ' ') }
}

# Conditions that make installing updates unsafe right now. A failing read never blocks.
function Test-WuPrecondition {
    [CmdletBinding()]
    param([int]$MinBatteryPercent = 30, [int]$MinFreeGB = 10)
    try {
        foreach ($b in @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop)) {
            if ($null -eq $b) { continue }
            $status = $b.PSObject.Properties['BatteryStatus']
            $charge = $b.PSObject.Properties['EstimatedChargeRemaining']
            if (-not $status -or -not $charge -or $null -eq $status.Value -or $null -eq $charge.Value) { continue }
            # BatteryStatus 2 is on AC power, 3 is fully charged (a plugged-in laptop at 100%; on battery Windows reports 1),
            # and 6-9 are charging states, also on AC.
            if (@(2, 3, 6, 7, 8, 9) -notcontains [int]$status.Value -and [int]$charge.Value -le $MinBatteryPercent) {
                return @{ Ok = $false; Reason = "Battery is at $([int]$charge.Value)%. Connect the charger before installing updates." }
            }
        }
    } catch { }
    try {
        $drive = [string]$env:SystemDrive
        if (-not $drive) { $drive = 'C:' }
        $disk = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$drive'" -ErrorAction Stop) | Where-Object { $null -ne $_ } | Select-Object -First 1
        if ($disk) {
            $free = $disk.PSObject.Properties['FreeSpace']
            if ($free -and $null -ne $free.Value) {
                $gb = [double]$free.Value / 1GB
                if ($gb -lt $MinFreeGB) {
                    return @{ Ok = $false; Reason = ('Only {0} GB free on {1}. Updates need at least {2} GB.' -f [math]::Round($gb, 1), $drive, $MinFreeGB) }
                }
            }
        }
    } catch { }
    @{ Ok = $true; Reason = '' }
}

function Get-WuPolicyNote {
    [CmdletBinding()]
    param()
    $base = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $managed = $false
    $p = Get-ItemProperty -Path $base -ErrorAction SilentlyContinue
    if ($p) {
        if ($p.PSObject.Properties['WUServer'] -and $p.WUServer) { $managed = $true }
        if ($p.PSObject.Properties['DisableWindowsUpdateAccess'] -and [int]$p.DisableWindowsUpdateAccess -eq 1) { $managed = $true }
    }
    $au = Get-ItemProperty -Path "$base\AU" -ErrorAction SilentlyContinue
    if ($au -and $au.PSObject.Properties['NoAutoUpdate'] -and [int]$au.NoAutoUpdate -eq 1) { $managed = $true }
    if ($managed) { return 'Windows Update is managed by a policy (for example a management agent); updates may be blocked. RepairKit does not change these policies.' }
    ''
}

Export-ModuleMember -Function ConvertTo-WuUpdateRecord, Find-WuUpdates, Install-WuUpdates, Get-WuHistory, Get-WuErrorText, Invoke-WuaWorker, Select-WuUpdates, Read-WuState, Save-WuState, Invoke-WuRound, Test-WuComplete, Test-WuPrecondition, Get-WuPolicyNote
