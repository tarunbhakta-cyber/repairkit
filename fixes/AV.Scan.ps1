@{
    Id = 'AV.Scan'
    Title = 'Scan for malware with Microsoft Defender'
    Summary = 'Updated Microsoft Defender and scanned the PC for malware.'
    Area = 'Malware / drivers / printing'
    Risk = 'Low'
    MaxMinutes = 480
    Detect = { param($Ctx)
        $s = Get-DefenderState
        # Not 'no problem found': the PC was not scanned. The Precheck skips the fix with the reason.
        if (-not $s.Available) { return @{ Applies = $true; Why = $s.Reason } }
        $threats = @(Get-DefenderActiveThreats)
        $age = 'unknown'
        if ($null -ne $s.SignatureAgeHours) { $age = "$([int]$s.SignatureAgeHours) hour(s)" }
        @{ Applies = $true; Why = "Defender definitions are $age old; $($threats.Count) active threat(s)." }
    }
    Precheck = { param($Ctx)
        $s = Get-DefenderState
        # Reason is for the technician; Report is the customer-safe sentence for the report.
        if (-not $s.Available) {
            $customer = 'Microsoft Defender is not the active antivirus on this PC.'
            if ([string]$s.Reason -like 'Microsoft Defender status is not available*') { $customer = 'Microsoft Defender status could not be read on this PC.' }
            return @{ Ok = $false; Reason = [string]$s.Reason; Report = $customer }
        }
        @{ Ok = $true; Reason = '' }
    }
    Steps = @(
        @{ Name = 'Update Defender definitions'; Run = { param($Ctx)
            $online = [bool](& $Ctx.TestInternet)
            $get = {
                $t = & $Ctx.GetTool 'ms.defender-defs'
                if (-not $t.Available) { throw "Offline Defender definitions are not available: $($t.Reason)" }
                Copy-KitToolForUse -Tool $t -Destination (Join-Path $Ctx.SessionDirectory 'tools') -CatalogPath $Ctx.ToolCatalogPath
            }
            Update-DefenderSignatures -Online $online -GetPackage $get | Out-Null
        } },
        @{ Name = 'Quick scan'; Run = { param($Ctx) Start-DefenderScan -Type Quick -TimeoutSec 3600 | Out-Null } },
        @{ Name = 'Full scan'; When = { param($Ctx) [string]$Ctx['Mode'] -ne 'NewPC' }; Run = { param($Ctx) Start-DefenderScan -Type Full -TimeoutSec 21600 | Out-Null } }
    )
    Verify = { param($Ctx)
        $s = Get-DefenderState
        if (-not $s.Available) { return @{ Passed = $false; Detail = $s.Reason } }
        $threats = @(Get-DefenderActiveThreats)
        $start = [datetime]::MaxValue
        if ($Ctx['SessionStartedAt']) { $start = [datetime]$Ctx['SessionStartedAt'] }
        $quick = ($null -ne $s.QuickScanEnd) -and ([datetime]$s.QuickScanEnd -ge $start)
        $full = ($null -ne $s.FullScanEnd) -and ([datetime]$s.FullScanEnd -ge $start)
        $scanned = $full -or (([string]$Ctx['Mode'] -eq 'NewPC') -and $quick)
        $fresh = ($null -ne $s.SignatureAgeHours) -and ($s.SignatureAgeHours -lt 24)
        $parts = @("Definitions $($s.SignatureVersion).")
        if (-not $fresh) { $parts += 'Definitions are older than 24 hours.' }
        if (-not $scanned) { $parts += 'The required scan has not completed in this session.' }
        if ($threats.Count -gt 0) { $parts += "$($threats.Count) active threat(s): $(@($threats | ForEach-Object { $_.ThreatName }) -join '; ')." } else { $parts += 'No active threats.' }
        @{ Passed = ($fresh -and $scanned -and $threats.Count -eq 0); Detail = ($parts -join ' ') }
    }
}
