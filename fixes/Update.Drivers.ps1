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
        $todo = @(Select-WuUpdates -Updates @(Invoke-WuaWorker -Action Search -Type Driver))
        if ($todo.Count -eq 0) { return @{ Applies = $false; Why = 'No driver updates are offered by Windows Update.' } }
        $display = @($todo | Where-Object { [string]$_.DriverClass -eq 'Display' }).Count
        $names = @($todo | Select-Object -First 5 | ForEach-Object { $_.Title }) -join '; '
        @{ Applies = $true; Why = "$($todo.Count) driver update(s) ($display display): $names" }
    }
    Steps = @(
        @{
            Name = 'Install display driver updates'
            Confirm = $true
            When = { param($Ctx)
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
            Run = { param($Ctx) Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter NonDisplay }
        },
        @{
            Name = 'Install driver updates (second pass)'
            Run = { param($Ctx)
                $f = 'NonDisplay'
                if ((Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers').allowDisplay) { $f = 'All' }
                Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter $f
            }
        }
    )
    Verify = { param($Ctx)
        $f = 'NonDisplay'
        if ((Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers').allowDisplay) { $f = 'All' }
        Test-WuComplete -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter $f
    }
}
