@{
    Id = 'Update.Apps'
    Title = 'Update installed apps'
    Summary = 'Updated the chosen apps to their latest versions.'
    Area = 'Software updates'
    Risk = 'Low'
    NeedsNet = $true
    MayReboot = $true
    MaxMinutes = 120
    Detect = { param($Ctx)
        # Not 'no problem found' as SYSTEM: the Precheck skips the fix with the reason.
        if (Test-RunningAsSystem) { return @{ Applies = $true; Why = 'Running as SYSTEM; app updates need the signed-in user.' } }
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check app updates without internet.' } }
        $exe = Find-WinGetExe
        if (-not $exe) { return @{ Applies = $true; Why = 'winget is missing or does not run; it is repaired first.' } }
        if (-not ($Ctx -is [hashtable] -and $Ctx['GetTool'] -is [scriptblock] -and $Ctx['SessionDirectory'])) {
            return @{ Applies = $true; Why = 'App updates are listed when the fix runs.' }
        }
        $list = @()
        try {
            $psd1 = Get-WinGetClientModulePath -GetTool $Ctx['GetTool'] -Destination (Join-Path ([string]$Ctx['SessionDirectory']) 'modules')
            $list = @(Get-WinGetUpgradable -ModulePath $psd1)
        } catch {
            return @{ Applies = $true; Why = "App updates could not be listed yet: $($_.Exception.Message)" }
        }
        if ($list.Count -eq 0) { return @{ Applies = $false; Why = 'All apps are up to date.' } }
        # Pinned apps are never offered: reading the pins changes nothing. If they cannot be read, the round reads them again.
        $pinned = @()
        try { $pinned = @(Get-WinGetPinnedIds -Exe ([string]$exe.Path) -Ids @($list | ForEach-Object { [string]$_.Id })) } catch { $pinned = @() }
        $pinnedApps = @($list | Where-Object { $pinned -contains [string]$_.Id })
        $list = @($list | Where-Object { $pinned -notcontains [string]$_.Id })
        if ($list.Count -eq 0) { return @{ Applies = $false; Why = "Every app with an update is pinned to its current version: $(@($pinnedApps | ForEach-Object { $_.Name }) -join '; ')." } }
        $names = @($list | Select-Object -First 8 | ForEach-Object { $_.Name }) -join '; '
        @{ Applies = $true; Why = "$($list.Count) app update(s) available: $names" }
    }
    Precheck = { param($Ctx)
        if (Test-RunningAsSystem) {
            return @{ Ok = $false; Reason = 'Running as SYSTEM: winget needs the signed-in user. Run the kit from the customer''s signed-in session.'; Report = 'App updates need a signed-in user and were not installed.' }
        }
        @{ Ok = $true; Reason = '' }
    }
    Steps = @(
        @{
            Name = 'Repair winget'
            # Only prepares the app updates: if the technician then declines every app, the fix ends declined.
            Preparatory = $true
            When = { param($Ctx) $null -eq (Find-WinGetExe) }
            Run = { param($Ctx)
                $null = Repair-WinGet -GetTool $Ctx.GetTool -SessionDirectory $Ctx.SessionDirectory -CatalogPath $Ctx.ToolCatalogPath
            }
        },
        @{
            Name = 'Choose and update apps'
            When = { param($Ctx) $null -ne (Find-WinGetExe) }
            Run = { param($Ctx)
                $exe = Find-WinGetExe
                if (-not $exe) { throw 'winget does not run on this PC.' }
                $psd1 = Get-WinGetClientModulePath -GetTool $Ctx.GetTool -Destination (Join-Path $Ctx.SessionDirectory 'modules')
                # The technician ticks each app here; under -Yes Confirm returns false, so the round comes back Declined.
                Invoke-WinGetAppRound -Exe ([string]$exe.Path) -ModulePath $psd1 -SessionDirectory $Ctx.SessionDirectory -Confirm $Ctx.Confirm
            }
        }
    )
    Verify = { param($Ctx)
        $s = Read-AppsState -SessionDirectory $Ctx.SessionDirectory
        if (-not $s.asked) { return @{ Passed = $false; Detail = 'App updates have not been reviewed yet.' } }
        if (-not (& $Ctx.TestInternet)) { return @{ Passed = $false; Detail = 'No internet connection; app updates could not be checked.' } }
        $psd1 = Get-WinGetClientModulePath -GetTool $Ctx.GetTool -Destination (Join-Path $Ctx.SessionDirectory 'modules')
        Test-WinGetAppsDone -ModulePath $psd1 -SessionDirectory $Ctx.SessionDirectory
    }
}
