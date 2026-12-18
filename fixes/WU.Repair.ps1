@{
    Id = 'WU.Repair'
    Title = 'Repair Windows Update'
    Summary = 'Repaired Windows Update and the Windows component store.'
    Area = 'Windows Update / corruption'
    Risk = 'Medium'
    NeedsNet = $true
    MayReboot = $true
    DiskHeavy = $true
    MaxMinutes = 240
    Triggers = @('^wu-KB\d+$', '^rel-wu$', '^dism-corrupt$')
    Detect = { param($Ctx)
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check Windows Update without internet.' } }
        $why = @()
        $h = Get-DismHealth
        if ([string]$h.State -ne 'Healthy') { $why += [string]$h.Detail }
        try { $null = @(Invoke-WuaWorker -Action Search -Type Software -TimeoutSec 900) } catch { $why += "Windows Update search failed: $($_.Exception.Message)" }
        $keys = @()
        if ($Ctx -is [hashtable] -and $Ctx.ContainsKey('Findings')) {
            $keys = @(@($Ctx['Findings']) | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Key'] } | ForEach-Object { [string]$_.Key })
        }
        $failed = @($keys | Where-Object { $_ -match '^wu-KB\d+$' -or $_ -eq 'rel-wu' })
        if ($failed.Count -gt 0) { $why += "The diagnosis recorded failed Windows Update installs ($($failed.Count))." }
        $note = Get-WuPolicyNote
        if ($why.Count -eq 0) { return @{ Applies = $false; Why = (@('Windows Update and the component store are healthy.', $note) | Where-Object { $_ }) -join ' ' } }
        @{ Applies = $true; Why = ((@($why) + @($note)) | Where-Object { $_ }) -join ' ' }
    }
    Precheck = { param($Ctx)
        $p = Test-WuPrecondition
        if (-not $p.Ok) { return $p }
        $pending = @(Get-PendingRebootReason)
        if ($pending.Count -gt 0) {
            return @{ Ok = $false; Reason = "Restart the PC first, then run this repair again. $($pending -join ' ')"; Report = 'Windows needs to restart before Windows Update can be repaired.' }
        }
        # A disabled update service was switched off on purpose: report it, never re-enable it.
        $disabled = @(foreach ($n in 'wuauserv', 'bits', 'cryptsvc') {
            $s = Get-Service -Name $n -ErrorAction SilentlyContinue
            if ($s -and [string]$s.StartType -eq 'Disabled') { $n }
        })
        if ($disabled.Count -gt 0) {
            return @{ Ok = $false; Reason = "Disabled service(s): $($disabled -join ', '). They are not re-enabled automatically; check with the customer why they were turned off."; Report = 'Windows Update is turned off on this PC and was left as it is.' }
        }
        @{ Ok = $true; Reason = '' }
    }
    Snapshot = { param($Ctx) @(@{ Type = 'Service'; Name = 'wuauserv' }, @{ Type = 'Service'; Name = 'bits' }, @{ Type = 'Service'; Name = 'cryptsvc' }) }
    Steps = @(
        @{ Name = 'Reset Windows Update components'; Run = { param($Ctx)
            # Look for repair media first (read-only; cached in the session) so every Verify can name the ISO needed
            # and recommend a reinstall, even when DISM fails later and the media rungs are skipped.
            try { $null = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir']) } catch { }
            # Every service action is bounded: sc.exe returns at once and Get-Service is polled to a deadline.
            $waitMs = 60000; $pollMs = 500
            if ($Ctx -is [hashtable]) {
                if ($Ctx['ServiceWaitMs'] -is [int]) { $waitMs = $Ctx['ServiceWaitMs'] }
                if ($Ctx['ServicePollMs'] -is [int]) { $pollMs = $Ctx['ServicePollMs'] }
            }
            $secs = [math]::Round($waitMs / 1000, 1)
            $waitFor = { param([string]$Name, [string]$Want)
                $deadline = (Get-Date).AddMilliseconds($waitMs)
                while ($true) {
                    $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
                    if ($s -and [string]$s.Status -eq $Want) { return $true }
                    if ((Get-Date) -ge $deadline) { return $false }
                    Start-Sleep -Milliseconds $pollMs
                }
            }
            $stop = { param([string]$Name)
                $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
                if (-not $s) { throw "The $Name service is missing." }
                if ([string]$s.Status -eq 'Stopped') { return $true }
                $null = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'stop', $Name -TimeoutSec 60
                & $waitFor $Name 'Stopped'
            }
            foreach ($n in 'wuauserv', 'bits') {
                if (-not (& $stop $n)) { throw "The $n service did not stop within $secs s." }
            }
            # catroot2 is renamed only when Cryptographic Services stops; services that depend on it can keep it running.
            $cryptStopped = [bool](& $stop 'cryptsvc')
            $stamp = Get-Date -Format 'yyyyMMddHHmmss'
            $dirs = @(Join-Path $env:SystemRoot 'SoftwareDistribution')
            if ($cryptStopped) { $dirs += (Join-Path $env:SystemRoot 'System32\catroot2') }
            $done = @()
            try {
                foreach ($d in $dirs) {
                    if (-not (Test-Path -LiteralPath $d -PathType Container)) { continue }
                    $leaf = (Split-Path -Leaf $d) + '.bak-' + $stamp
                    Rename-Item -LiteralPath $d -NewName $leaf -ErrorAction Stop
                    $done += , @($d, (Join-Path (Split-Path -Parent $d) $leaf))
                }
            } catch {
                $err = $_.Exception.Message
                # Never leave half a reset: put back what was renamed. Nothing is ever deleted.
                $stuck = @()
                foreach ($pair in $done) { try { Rename-Item -LiteralPath $pair[1] -NewName (Split-Path -Leaf $pair[0]) -ErrorAction Stop } catch { $stuck += "$($pair[1]): $($_.Exception.Message)" } }
                if ($stuck.Count -gt 0) { $err = "$err Could not put back: $($stuck -join '; ')" }
                throw "Could not rename the update cache folders: $err"
            }
            foreach ($n in 'cryptsvc', 'bits', 'wuauserv') {
                $st = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'start', $n -TimeoutSec 60
                if (-not (& $waitFor $n 'Running')) { throw "The $n service did not start within $secs s (sc start exit $($st.ExitCode): $(([string]$st.Output).Trim()))." }
            }
        } },
        @{ Name = 'Repair the component store online'; Run = { param($Ctx)
            # Normally cached by the reset rung; looked up here too in case that rung did not run.
            try { $null = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir']) } catch { }
            Invoke-DismRestoreHealth -TimeoutSec 7200
        } },
        @{
            Name = 'Repair the component store from installation media'
            When = { param($Ctx)
                $m = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])
                if (-not [bool]$m.Found) { return $false }
                # Base-spec rule: an ISO source only helps when the damaged payload is not newer than the ISO.
                $newer = [bool](Test-CbsPayloadNewer -ImageVersion ([version][string]$m.ImageVersion))
                $s = Read-WuRepairState -SessionDirectory $Ctx.SessionDirectory
                $s.cbsNewer = $newer
                Save-WuRepairState -SessionDirectory $Ctx.SessionDirectory -State $s
                -not $newer
            }
            Run = { param($Ctx)
                $m = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])
                $iso = Mount-RepairIso -Path ([string]$m.Path)
                try {
                    $kind = 'WIM'
                    if ([string]$m.ImageRelative -like '*.esd') { $kind = 'ESD' }
                    Invoke-DismRestoreHealth -Source ('{0}:{1}{2}:{3}' -f $kind, $iso.Root, $m.ImageRelative, [int]$m.Index) -TimeoutSec 7200
                } finally {
                    if ($iso.MountedByKit) { Dismount-RepairIso -Path ([string]$m.Path) }
                }
            }
        },
        @{
            Name = 'Reinstall Windows through Windows Update'
            Confirm = $true
            When = { param($Ctx) Test-ReinstallViaWuSupported -Os (Get-OsImageInfo) }
            Run = { param($Ctx)
                # There is no command line for this option: open Settings and let the technician start it.
                Start-Process -FilePath 'ms-settings:recovery'
                $q = 'In Settings > System > Recovery, next to "Fix problems using Windows Update", click "Reinstall now" and confirm. Leave the PC on and restart only when Settings asks. If the option is not shown, answer no. Did the reinstall start?'
                $ok = $false
                try { $ok = [bool](& $Ctx.Confirm $q) } catch { $ok = $false }
                if (-not $ok) { return @{ Declined = $true; Detail = 'The reinstall through Windows Update was not started.' } }
                @{ NeedsReboot = $true }
            }
        },
        @{
            Name = 'In-place repair upgrade from installation media'
            Confirm = $true
            When = { param($Ctx) [bool](Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])).Found }
            Run = { param($Ctx)
                # Base spec: AC power and 20 GB free before an in-place upgrade. Any battery not on AC is at or below 100%.
                $p = Test-WuPrecondition -MinBatteryPercent 100 -MinFreeGB 20
                if (-not $p.Ok) { throw ([string]$p.Reason) }
                # The key itself is never read: the technician confirms the customer has it backed up.
                if ((Test-BitLockerOn) -ne $false) {
                    $q = 'BitLocker or device encryption may be on, and the repair upgrade can ask for the recovery key. Has the customer confirmed that their BitLocker recovery key is backed up (for example in their Microsoft account)?'
                    $ok = $false
                    try { $ok = [bool](& $Ctx.Confirm $q) } catch { $ok = $false }
                    if (-not $ok) { return @{ Declined = $true; Detail = 'The BitLocker recovery key backup was not confirmed, so the repair upgrade was not started.' } }
                }
                $m = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])
                if (-not [bool]$m.Found) { throw 'No matching Windows ISO is available.' }
                $iso = Mount-RepairIso -Path ([string]$m.Path)
                try {
                    $null = Invoke-RepairUpgrade -SetupPath (Join-Path $iso.Root 'setup.exe') -LogDir (Join-Path $Ctx.SessionDirectory 'setup-logs')
                } catch {
                    if ($iso.MountedByKit) { Dismount-RepairIso -Path ([string]$m.Path) }
                    throw
                }
                # Setup has staged the upgrade; the ISO is released by the restart.
                @{ NeedsReboot = $true }
            }
        }
    )
    Verify = { param($Ctx)
        $ok = $true
        $parts = @()
        $h = Get-DismHealth
        $parts += [string]$h.Detail
        if ([string]$h.State -ne 'Healthy') { $ok = $false }
        if (-not (& $Ctx.TestInternet)) {
            $ok = $false
            $parts += 'No internet connection; the Windows Update search could not run.'
        } else {
            try {
                $null = @(Invoke-WuaWorker -Action Search -Type Software -TimeoutSec 900)
                $parts += 'Windows Update search succeeded.'
            } catch {
                $ok = $false
                $parts += "Windows Update search failed: $($_.Exception.Message)"
            }
        }
        $report = ''
        if (-not $ok) {
            $note = Get-WuPolicyNote
            if ($note) { $parts += $note }
            $s = Read-WuRepairState -SessionDirectory $Ctx.SessionDirectory
            if ($s.cbsNewer) { $parts += 'The damaged files are newer than the Windows ISO, so it was not used as a repair source.' }
            if ($null -ne $s.media -and -not [bool]$s.media.Found) {
                $parts += "Windows ISO: $(@($s.media.Reasons) -join ' ') $($s.media.Needed)"
                $report = 'A Windows reinstall that keeps files and apps is recommended to finish this repair.'
            }
        }
        @{ Passed = $ok; Detail = (@($parts | Where-Object { $_ }) -join ' '); Report = $report }
    }
}
