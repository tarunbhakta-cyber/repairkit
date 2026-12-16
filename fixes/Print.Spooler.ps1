@{
    Id = 'Print.Spooler'
    Title = 'Repair printing'
    Summary = 'Restarted the print service and cleared stuck print jobs.'
    Area = 'Malware / drivers / printing'
    Risk = 'Low'
    MaxMinutes = 5
    Triggers = @('^scm-.*Print Spooler', '^print-')
    Detect = { param($Ctx)
        $svc = Get-Service -Name 'Spooler' -ErrorAction SilentlyContinue
        if (-not $svc) { return @{ Applies = $false; Why = 'The Print Spooler service is not present.' } }
        $dir = $null
        $pp = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue
        if ($pp -and $pp.PSObject.Properties['DefaultSpoolDirectory']) { $dir = $pp.DefaultSpoolDirectory }
        if (-not $dir) { $dir = Join-Path $env:SystemRoot 'System32\spool\PRINTERS' }
        $stuck = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.SPL', '.SHD' -and $_.LastWriteTime -lt (Get-Date).AddMinutes(-10) })
        $reasons = @()
        if ([string]$svc.Status -ne 'Running') { $reasons += "Print Spooler is $($svc.Status)." }
        if ([string]$svc.StartType -eq 'Disabled') { $reasons += 'Print Spooler is disabled.' }
        if ($stuck.Count -gt 0) { $reasons += "$($stuck.Count) stuck print job file(s)." }
        if ($reasons.Count -gt 0) { @{ Applies = $true; Why = ($reasons -join ' ') } }
        else { @{ Applies = $false; Why = 'Printing service is healthy.' } }
    }
    Snapshot = { param($Ctx) @(@{ Type = 'Service'; Name = 'Spooler' }) }
    Steps = @(
        @{ Name = 'Restart print spooler and clear stuck jobs'; Run = { param($Ctx)
            # Every service action is bounded: sc.exe returns at once and Get-Service is polled to a deadline.
            $waitMs = 30000; $pollMs = 500
            if ($Ctx -is [hashtable]) {
                if ($Ctx['ServiceWaitMs'] -is [int]) { $waitMs = $Ctx['ServiceWaitMs'] }
                if ($Ctx['ServicePollMs'] -is [int]) { $pollMs = $Ctx['ServicePollMs'] }
            }
            $waitFor = { param([string]$Want)
                $deadline = (Get-Date).AddMilliseconds($waitMs)
                while ($true) {
                    $s = Get-Service -Name 'Spooler' -ErrorAction SilentlyContinue
                    if ($s -and [string]$s.Status -eq $Want) { return $true }
                    if ((Get-Date) -ge $deadline) { return $false }
                    Start-Sleep -Milliseconds $pollMs
                }
            }
            $secs = [math]::Round($waitMs / 1000, 1)
            $null = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'stop', 'Spooler' -TimeoutSec 60
            if (-not (& $waitFor 'Stopped')) {
                # A wedged spooler never finishes stopping: end its process, then check again.
                $k = Invoke-Tool -FilePath 'taskkill.exe' -ArgumentList '/F', '/IM', 'spoolsv.exe' -TimeoutSec 30
                if (-not (& $waitFor 'Stopped')) {
                    throw "Print Spooler did not stop within $secs s, even after ending spoolsv.exe (taskkill exit $($k.ExitCode): $(([string]$k.Output).Trim()))"
                }
            }
            $dir = $null
            $pp = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue
            if ($pp -and $pp.PSObject.Properties['DefaultSpoolDirectory']) { $dir = $pp.DefaultSpoolDirectory }
            if (-not $dir) { $dir = Join-Path $env:SystemRoot 'System32\spool\PRINTERS' }
            Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -in '.SPL', '.SHD' } |
                Remove-Item -Force -ErrorAction Stop
            $r = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'config', 'Spooler', 'start=', 'auto' -TimeoutSec 60
            if ($r.ExitCode -ne 0) { throw "sc config Spooler failed ($($r.ExitCode)): $($r.Output)" }
            $st = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'start', 'Spooler' -TimeoutSec 60
            if (-not (& $waitFor 'Running')) {
                throw "Print Spooler did not start within $secs s (sc start exit $($st.ExitCode): $(([string]$st.Output).Trim()))"
            }
        } }
    )
    Verify = { param($Ctx)
        $svc = Get-Service -Name 'Spooler' -ErrorAction SilentlyContinue
        $dir = $null
        $pp = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue
        if ($pp -and $pp.PSObject.Properties['DefaultSpoolDirectory']) { $dir = $pp.DefaultSpoolDirectory }
        if (-not $dir) { $dir = Join-Path $env:SystemRoot 'System32\spool\PRINTERS' }
        $stuck = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.SPL', '.SHD' -and $_.LastWriteTime -lt (Get-Date).AddMinutes(-10) })
        $ok = $svc -and [string]$svc.Status -eq 'Running' -and [string]$svc.StartType -eq 'Automatic' -and $stuck.Count -eq 0
        if (-not $svc) { return @{ Passed = $false; Detail = "Spooler service not found, stuck files: $($stuck.Count)." } }
        @{ Passed = [bool]$ok; Detail = "Spooler $($svc.Status) / $($svc.StartType), stuck files: $($stuck.Count)." }
    }
}
