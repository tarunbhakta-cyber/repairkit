@{
    Id = 'Security.ScamCheck'
    Title = 'Undo changes left by a support scam'
    Summary = 'Checked for settings and files that phone support scams leave behind, and undid the ones chosen.'
    Area = 'Security / scam recovery'
    Risk = 'Medium'
    MaxMinutes = 20
    # Ordering only: a firewall rule or proxy is reviewed after its remote tool is gone.
    DependsOn = @('Security.RemoteAccess')
    Triggers = @('^scam-sign-')
    Detect = { param($Ctx)
        $signs = @(Get-ScamSign -Catalog (Read-RemoteToolCatalog))
        $warn = @($signs | Where-Object { $_.Severity -eq 'Warn' })
        # Only a sign with an action can be undone; report-only signs stay on the scan banner and the reports.
        $act = @($warn | Where-Object { [string]$_.Action })
        # Why reaches the action log: counts and rule ids only. Titles (account names, file names, hosts names) go in
        # TechNote, shown on screen at selection and never logged, and in scam-check.md.
        $rules = { param($List) (@(@($List) | ForEach-Object { [string]$_.Rule } | Select-Object -Unique) -join ', ') }
        $titles = { param($List) (@(@($List) | Select-Object -First 6 | ForEach-Object { [string]$_.Title }) -join '; ') }
        if ($act.Count -eq 0) {
            $why = 'No scam change to undo.'
            $review = @($signs)
            if ($review.Count -gt 0) { $why = "$why $($review.Count) note(s) to review ($(& $rules $review))." }
            $r = @{ Applies = $false; Why = $why }
            if ($review.Count -gt 0) { $r.TechNote = "Notes: $(& $titles $review)." }
            return $r
        }
        @{ Applies = $true; Why = "$($act.Count) change(s) to check ($(& $rules $act))."; TechNote = "Changes: $(& $titles $act)." }
    }
    Snapshot = { param($Ctx) @(Get-ScamSnapshotItem) }
    Steps = @(
        @{
            Name = 'Review scam signs and undo the changes chosen'
            Run = { param($Ctx)
                $unattended = ($Ctx -is [hashtable]) -and ($Ctx['Unattended'] -is [bool]) -and [bool]$Ctx['Unattended']
                # One question per change; report-only items are recorded for the reports. Under -Yes nothing is asked.
                Invoke-ScamSignAction -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory -Confirm $Ctx.Confirm -Unattended:$unattended
            }
        }
    )
    Verify = { param($Ctx)
        Test-ScamSignsResolved -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory
    }
}
