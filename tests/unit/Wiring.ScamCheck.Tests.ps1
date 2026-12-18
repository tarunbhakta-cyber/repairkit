BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    $script:root = Join-Path $PSScriptRoot '..\..'
    $script:lib = @(Get-FixLibrary -Path (Join-Path $script:root 'fixes'))
    $script:c = Get-Content -LiteralPath (Join-Path $script:root 'RepairKit-Console.ps1') -Raw
}

Describe 'Scam check fixes in the library' {
    It 'recommends each fix from its finding keys' {
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('scam-remote-anydesk')) | Should -Contain 'Security.RemoteAccess'
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('scam-sign-rdp')) | Should -Contain 'Security.ScamCheck'
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('wu-KB5034441')) | Should -Not -Contain 'Security.RemoteAccess'
    }
    It 'removes remote tools before undoing scam settings' {
        @((Resolve-FixPlan -Library $script:lib -SelectedIds 'Security.ScamCheck', 'Security.RemoteAccess') | ForEach-Object { $_.Id }) | Should -Be @('Security.RemoteAccess', 'Security.ScamCheck')
    }
    It 'has labor minutes for every step of both fixes' {
        $l = Get-Content -LiteralPath (Join-Path $script:root 'labor-times.json') -Raw | ConvertFrom-Json
        foreach ($id in 'Security.RemoteAccess', 'Security.ScamCheck') {
            $f = $script:lib | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            $f | Should -Not -BeNullOrEmpty
            foreach ($s in @($f.Steps)) { $l.fixes.$id.($s.Name) | Should -BeGreaterThan 0 }
        }
    }
}

Describe 'Console wiring for the scam check' {
    It 'imports the new modules' {
        $script:c | Should -Match "'RemoteAccess', 'ScamSigns'"
    }
    It 'scans after the analysis, inside the diagnostic block, and never stops the session on an error' {
        $m = [regex]::Match($script:c, '(?s)# ---- Scan ----(.*?)# ---- Choose fixes')
        $m.Success | Should -BeTrue
        $m.Groups[1].Value | Should -Match '(?s)Analyze-RepairDiagnostics.*Invoke-ScamScan -SessionDirectory \$session\.Directory'
        $m.Groups[1].Value | Should -Match '(?s)try \{\s*\$scam = Invoke-ScamScan.*\} catch \{'
        $m.Groups[1].Value | Should -Match "type = 'scam-scan'"
        $m.Groups[1].Value | Should -Match "bannerColor = 'Red'"
        $m.Groups[1].Value | Should -Match '\$findings \+= \[pscustomobject\]@\{ Key = \$k'
    }
    It 'shows a fix''s screen-only TechNote in the selection question, never in the log' {
        $m = [regex]::Match($script:c, '(?s)foreach \(\$id in \$candidates\) \{(.*?)Confirm-Tech')
        $m.Success | Should -BeTrue
        $m.Groups[1].Value | Should -Match "ContainsKey\('TechNote'\)"
        $m.Groups[1].Value | Should -Not -Match 'Write-ActionLog'
    }
    It 'puts Security fixes first' {
        $script:c | Should -Match "Where-Object \{ \`$_ -like 'Security\.\*' \}"
    }
    It 'tells Detect and the run whether a technician is at the keyboard' {
        $d = [regex]::Match($script:c, '(?s)\$detectContext = @\{(.*?)\n        \}')
        $d.Groups[1].Value | Should -Match 'Unattended = \[bool\]\$Yes'
        $r = [regex]::Match($script:c, '(?s)\n    \$context = @\{(.*?)\n    \}')
        $r.Groups[1].Value | Should -Match 'Unattended = \[bool\]\$Yes'
    }
}

Describe 'Scam scan log record' {
    It 'holds rule ids and counts only, never paths, SIDs, addresses or hosts values' {
        $scan = [pscustomobject]@{
            Alert = $true
            Tools = @([pscustomobject]@{ Id = 'anydesk'; Name = 'AnyDesk'; Evidence = @('C:\Users\Jane Doe\Downloads\AnyDesk.exe') })
            Signs = @(
                [pscustomobject]@{ Key = 'hosts|C:\Windows\System32\drivers\etc\hosts:12'; Rule = 'hosts'; Severity = 'Warn'; Evidence = '10.1.2.3 bank.example.com' },
                [pscustomobject]@{ Key = 'recent-admin|S-1-5-21-1-2-3-1001'; Rule = 'recent-admin'; Severity = 'Warn'; Evidence = 'S-1-5-21-1-2-3-1001' },
                [pscustomobject]@{ Key = 'recent-install|Jane'; Rule = 'recent-install'; Severity = 'Info'; Evidence = 'x' })
        }
        $rec = New-ScamScanLogRecord -Scan $scan
        $json = ConvertTo-Json -InputObject $rec -Depth 4
        $json | Should -Not -Match '(?i)[A-Z]:\\|Jane|S-1-5|10\.1\.2\.3|example\.com|\|'
        @($rec.signs) | Should -Be @('hosts', 'recent-admin', 'recent-install')
        @($rec.tools) | Should -Be @('anydesk')
        $rec.signCount | Should -Be 3
        $rec.warnCount | Should -Be 2
        $rec.alert | Should -BeTrue
    }
    It 'never logs the exception message when the scan fails' {
        $m = [regex]::Match($script:c, '(?s)\} catch \{\s*Write-Host "Remote access check could not run.*?\n        \}')
        $m.Success | Should -BeTrue
        $m.Value | Should -Not -Match 'Write-ActionLog[^\n]*Exception\.Message'
    }
    It 'shows recent-install-only lines in Yellow without the all-clear line' {
        $script:c | Should -Match 'if \(-not \$scam\.Alert\) \{ \$bannerColor = ''Yellow'' \}'
        $script:c | Should -Match 'if \(-not \$scam\.Alert -and @\(\$scam\.Banner\)\.Count -eq 0\)'
    }
}
