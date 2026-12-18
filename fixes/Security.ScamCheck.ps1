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
        if ($warn.Count -eq 0) {
            $why = 'No signs of a support scam found.'
            $notes = @($signs | ForEach-Object { [string]$_.Title })
            if ($notes.Count -gt 0) { $why = "$why Notes: $($notes -join '; ')." }
            return @{ Applies = $false; Why = $why }
        }
        @{ Applies = $true; Why = "$($warn.Count) sign(s) to check: $(@($warn | Select-Object -First 6 | ForEach-Object { [string]$_.Title }) -join '; ')." }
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
