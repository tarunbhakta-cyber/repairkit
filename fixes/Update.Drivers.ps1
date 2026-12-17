@{
    Id = 'Update.Drivers'
    Title = 'Install driver updates from Windows Update'
    Summary = 'Installed driver updates offered by Windows Update.'
    Area = 'Software updates'
    Risk = 'Medium'
    NeedsNet = $true
    MayReboot = $true
    MaxMinutes = 240
    Detect = { param($Ctx)
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check for driver updates without internet.' } }
        $displayAllowed = -not ([string]$Ctx['Mode'] -eq 'NewPC' -and [bool]$Ctx['VendorSuppliedDisplay'])
        $filter = 'NonDisplay'
        if ($displayAllowed) { $filter = 'All' }
        $todo = @(Select-WuUpdates -Updates @(Invoke-WuaWorker -Action Search -Type Driver) -DriverFilter $filter)
        if ($todo.Count -eq 0) { return @{ Applies = $false; Why = 'No driver updates are offered by Windows Update.' } }
        $display = @($todo | Where-Object { [string]$_.DriverClass -eq 'Display' }).Count
        $names = @($todo | ForEach-Object { $_.Title }) -join '; '
        @{ Applies = $true; Why = "$($todo.Count) driver update(s) ($display display): $names" }
    }
    Steps = @(
        @{
            Name = 'Install display driver updates'
            Confirm = $true
            When = { param($Ctx)
                # Records that display drivers were considered (asked, or excluded by mode), so Verify
                # only keeps them in scope while they are still pending.
                $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
                $s.displayAsked = $true
                Save-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -State $s
                if ([string]$Ctx['Mode'] -eq 'NewPC' -and [bool]$Ctx['VendorSuppliedDisplay']) { return $false }
                @(Select-WuUpdates -Updates @(Invoke-WuaWorker -Action Search -Type Driver) -DriverFilter Display).Count -gt 0
            }
            Run = { param($Ctx)
                $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
                $s.allowDisplay = $true
                Save-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -State $s
                Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter Display
            }
        },
        @{
            Name = 'Install driver updates'
            Confirm = $true
            When = { param($Ctx)
                # Records that non-display drivers were asked about; always offered.
                $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
                $s.nonDisplayAsked = $true
                Save-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -State $s
                $true
            }
            Run = { param($Ctx)
                $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
                $s.allowNonDisplay = $true
                Save-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -State $s
                Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter NonDisplay
            }
        },
        @{
            Name = 'Install driver updates (second pass)'
            When = { param($Ctx)
                $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
                [bool]($s.allowDisplay -or $s.allowNonDisplay)
            }
            Run = { param($Ctx)
                $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
                $f = 'NonDisplay'
                if ($s.allowDisplay -and $s.allowNonDisplay) { $f = 'All' } elseif ($s.allowDisplay) { $f = 'Display' }
                Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter $f
            }
        }
    )
    Verify = { param($Ctx)
        $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
        # A kind is in scope while it is confirmed, or while it has not been asked yet.
        $displayInScope = [bool]($s.allowDisplay -or -not $s.displayAsked)
        $nonDisplayInScope = [bool]($s.allowNonDisplay -or -not $s.nonDisplayAsked)
        $f = 'NonDisplay'
        if ($displayInScope -and $nonDisplayInScope) { $f = 'All' } elseif ($displayInScope) { $f = 'Display' }
        $v = Test-WuComplete -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter $f
        $detail = [string]$v.Detail
        if (-not $displayInScope) { $detail = "$detail Display drivers were not included." }
        @{ Passed = [bool]$v.Passed; Detail = $detail }
    }
}
