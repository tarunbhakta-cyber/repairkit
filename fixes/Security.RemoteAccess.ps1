@{
    Id = 'Security.RemoteAccess'
    Title = 'Remove remote-control programs'
    Summary = 'Checked for remote-control programs and removed the ones that were not wanted.'
    Area = 'Security / scam recovery'
    Risk = 'Medium'
    MayReboot = $true
    MaxMinutes = 60
    Triggers = @('^scam-remote-')
    Detect = { param($Ctx)
        $all = @(Get-RemoteAccessTool -Catalog (Read-RemoteToolCatalog))
        $flagged = @($all | Where-Object { -not $_.Trusted })
        $shop = @($all | Where-Object { $_.Trusted } | ForEach-Object { [string]$_.Name })
        $note = ''
        if ($shop.Count -gt 0) { $note = " Shop tool left in place: $($shop -join ', ')." }
        if ($flagged.Count -eq 0) { return @{ Applies = $false; Why = "No remote-control program found.$note" } }
        # Why reaches the action log: catalog tool names only. TechNote (dates, signers) is shown on screen at selection and never logged.
        @{ Applies = $true; Why = "Remote-control program(s) found: $(@($flagged | ForEach-Object { [string]$_.Name }) -join ', ').$note"
            TechNote = "Details: $(@($flagged | ForEach-Object { Format-RemoteAccessTool -Tool $_ }) -join ' | ')." }
    }
    # Spec D: snapshots cover the flagged tools' services (never the shop tool's).
    Snapshot = { param($Ctx)
        $names = @(Get-RemoteAccessTool -Catalog (Read-RemoteToolCatalog) | Where-Object { -not $_.Trusted } | ForEach-Object { @($_.Services) } | Where-Object { $_ } | Select-Object -Unique)
        @($names | ForEach-Object { @{ Type = 'Service'; Name = [string]$_ } })
    }
    Steps = @(
        @{
            Name = 'Choose and remove remote-control programs'
            Run = { param($Ctx)
                $waitMs = 30000; $pollMs = 500; $unattended = $false
                if ($Ctx -is [hashtable]) {
                    if ($Ctx['ServiceWaitMs'] -is [int]) { $waitMs = $Ctx['ServiceWaitMs'] }
                    if ($Ctx['ServicePollMs'] -is [int]) { $pollMs = $Ctx['ServicePollMs'] }
                    if ($Ctx['Unattended'] -is [bool]) { $unattended = $Ctx['Unattended'] }
                }
                # One question per tool; under -Yes nothing is asked and the step comes back Declined.
                Invoke-RemoteToolRemoval -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory -Confirm $Ctx.Confirm -Unattended:$unattended -WaitMs $waitMs -PollMs $pollMs
            }
        }
    )
    Verify = { param($Ctx)
        Test-RemoteToolsRemoved -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory
    }
}
