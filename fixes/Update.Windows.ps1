@{
    Id = 'Update.Windows'
    Title = 'Install Windows updates'
    Summary = 'Installed pending Windows security and quality updates.'
    Area = 'Software updates'
    Risk = 'Low'
    NeedsNet = $true
    MayReboot = $true
    MaxMinutes = 480
    Detect = { param($Ctx)
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check for Windows updates without internet.' } }
        $found = @(Invoke-WuaWorker -Action Search -Type Software)
        $todo = @(Select-WuUpdates -Updates $found -IncludeFeature:([bool]$Ctx['IncludeFeatureUpdates']))
        $note = Get-WuPolicyNote
        if ($todo.Count -eq 0) { return @{ Applies = $false; Why = (@('Windows is up to date.', $note) | Where-Object { $_ }) -join ' ' } }
        $names = @($todo | Select-Object -First 5 | ForEach-Object { $_.Title }) -join '; '
        @{ Applies = $true; Why = (@("$($todo.Count) Windows update(s) to install: $names", $note) | Where-Object { $_ }) -join ' ' }
    }
    Steps = @(foreach ($n in 1..8) {
        @{
            Name = "Install Windows updates (round $n)"
            When = { param($Ctx) -not (Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Windows').done }
            Run = { param($Ctx) Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Windows' -Type Software -IncludeFeature:([bool]$Ctx['IncludeFeatureUpdates']) }
        }
    })
    Verify = { param($Ctx)
        Test-WuComplete -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Windows' -Type Software -IncludeFeature:([bool]$Ctx['IncludeFeatureUpdates'])
    }
}
