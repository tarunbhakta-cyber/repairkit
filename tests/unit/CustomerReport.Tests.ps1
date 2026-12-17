BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    function New-Labor([bool]$ChargeFailed = $false) {
        [pscustomobject]@{
            chargeFailedAttempts = $ChargeFailed
            scan = [pscustomobject]@{ Quick = 30; Full = 60; None = 0 }
            fixes = [pscustomobject]@{
                'WU.Repair' = [pscustomobject]@{ 'Reset update cache' = 15; 'DISM RestoreHealth (online)' = 30 }
                'Net.Reset' = [pscustomobject]@{ default = 20 }
            }
        }
    }
    function New-ReportSession {
        [pscustomobject]@{
            Ticket = 'T-42'; Computer = 'DESK1'; ComputerModel = 'Dell OptiPlex 3060'
            StartedAt = '2026-12-16T10:00:00'; State = 'Completed'; ScanType = 'Full'
            Attention = @('Hard drive shows early signs of failure; replacement recommended.')
            CustomerReportPath = $null
            Results = @(
                [pscustomobject]@{ Id = 'WU.Repair'; Title = 'Repair Windows Update'; Summary = 'Repaired <Windows> update components.'; Status = 'Fixed'; Message = ''
                    Steps = @([pscustomobject]@{ Name = 'Reset update cache'; Status = 'Completed' }, [pscustomobject]@{ Name = 'DISM RestoreHealth (online)'; Status = 'Completed' }) },
                [pscustomobject]@{ Id = 'Net.Reset'; Title = 'Reset network'; Summary = 'Reset network settings.'; Status = 'Failed'; Message = 'still offline'
                    Steps = @([pscustomobject]@{ Name = 'Flush DNS'; Status = 'Failed' }) },
                [pscustomobject]@{ Id = 'Print.Spooler'; Title = 'Printing'; Summary = 'Restarted printing.'; Status = 'NotNeeded'; Message = 'fine'; Steps = @() }
            )
        }
    }
}

Describe 'Labor calculation' {
    It 'sums completed steps only by default' {
        $s = New-ReportSession
        Get-FixLaborMinutes -Result $s.Results[0] -LaborTable (New-Labor) | Should -Be 45
        Get-FixLaborMinutes -Result $s.Results[1] -LaborTable (New-Labor) | Should -Be 0
    }
    It 'charges failed attempts when the shop setting is on, using the fix default' {
        Get-FixLaborMinutes -Result (New-ReportSession).Results[1] -LaborTable (New-Labor $true) | Should -Be 20
    }
    It 'formats minutes' {
        Format-Labor 45 | Should -Be '45 min'
        Format-Labor 60 | Should -Be '1 h'
        Format-Labor 65 | Should -Be '1 h 5 min'
        Format-Labor 0 | Should -Be '0 min'
    }
}

Describe 'Write-CustomerReport' {
    It 'writes html and txt with labor per service and total labor' {
        $s = New-ReportSession
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $html | Should -Match 'PC Service Report - \d{4}-\d{2}-\d{2} \d{4}\.html$'
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match 'Labor'
        $content | Should -Match 'Total labor: 1 h 45 min'
        $content | Should -Match 'Full diagnostic scan'
        $content | Should -Match 'Hard drive shows early signs'
        $content | Should -Match '&lt;Windows&gt;'
        Test-Path ([System.IO.Path]::ChangeExtension($html, '.txt')) | Should -BeTrue
    }
    It 'never mentions how the work was performed or actual run time' {
        $s = New-ReportSession
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $all = (Get-Content -LiteralPath $html -Raw) + (Get-Content -LiteralPath ([System.IO.Path]::ChangeExtension($html, '.txt')) -Raw)
        $all | Should -Not -Match '(?i)automat|repairkit|claude|\bAI\b|script|robot|software tool|elapsed|seconds'
    }
    It 'keeps the same file name across rewrites' {
        $s = New-ReportSession
        $first = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        Start-Sleep -Seconds 1
        $second = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $second | Should -Be $first
    }
    It 'shows in-progress wording before the final write' {
        $s = New-ReportSession; $s.State = 'Running'
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        Get-Content -LiteralPath $html -Raw | Should -Match 'Service in progress'
    }
}

Describe 'Customer report hardening' {
    It 'never shows raw engine messages for skipped or failed results' {
        $s = New-ReportSession
        $s.Results += [pscustomobject]@{ Id = 'Chk.Wmi'; Title = 'WMI check'; Summary = 'Checked WMI.'; Status = 'Skipped'; Message = 'Check failed: wmi broken'; Steps = @() }
        $s.Results += [pscustomobject]@{ Id = 'Rb.Test'; Title = 'Rollback test'; Summary = 'Tested rollback.'; Status = 'Failed'; Message = 'Rollback failed after x'; Steps = @() }
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $txt = [System.IO.Path]::ChangeExtension($html, '.txt')
        $all = (Get-Content -LiteralPath $html -Raw) + (Get-Content -LiteralPath $txt -Raw)
        $all | Should -Not -Match 'Check failed'
        $all | Should -Not -Match 'Rollback failed'
        $all | Should -Not -Match 'wmi broken'
        $all | Should -Match 'Not performed - not needed at this time'
    }
    It 'shows a running fix as In progress and charges its completed steps' {
        $s = New-ReportSession
        $s.Results = @([pscustomobject]@{ Id = 'WU.Repair'; Title = 'Repair Windows Update'; Summary = 'Repairing.'; Status = 'Running'; Message = ''
            Steps = @([pscustomobject]@{ Name = 'Reset update cache'; Status = 'Completed' }) })
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match '<td>In progress</td>'
        $content | Should -Not -Match 'Could not be completed'
        $content | Should -Match "<td>In progress</td><td class='labor'>15 min</td>"
        $content | Should -Match 'Total labor: 1 h 15 min'
    }
    It 'maps the no internet and locked messages to fixed phrases' {
        $s = New-ReportSession
        $s.Results += [pscustomobject]@{ Id = 'Net.A'; Title = 'Net A'; Summary = 'A.'; Status = 'Skipped'; Message = 'No internet connection.'; Steps = @() }
        $s.Results += [pscustomobject]@{ Id = 'Disk.B'; Title = 'Disk B'; Summary = 'B.'; Status = 'Skipped'; Message = 'Locked: hardware problem detected.'; Steps = @() }
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match 'Not performed - no internet connection was available'
        $content | Should -Match 'Not performed - postponed until the hardware issue below is resolved'
        $content | Should -Not -Match 'Locked: hardware problem detected'
    }
    It 'maps a fix the technician declined to a fixed phrase' {
        $s = New-ReportSession
        $s.Results += [pscustomobject]@{ Id = 'Drv.A'; Title = 'Drivers A'; Summary = 'A.'; Status = 'Skipped'; Message = 'Not approved by technician.'; Steps = @() }
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match 'Not performed - declined by technician'
        $content | Should -Not -Match 'Not approved by technician'
    }
    It 'shows a Precheck skip as could not be started, with the reason under Recommendations' {
        $s = New-ReportSession
        $s.Results += [pscustomobject]@{ Id = 'AV.Scan'; Title = 'Scan for malware'; Summary = 'A.'; Status = 'Skipped'; Message = 'tech detail'; Steps = @()
            SkipReason = 'Precheck'; ReportNote = 'Microsoft Defender is not the active antivirus on this PC.' }
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match 'Not performed - could not be started \(see recommendations below\)'
        $content | Should -Match 'Scan for malware: Microsoft Defender is not the active antivirus on this PC\.'
        $content | Should -Not -Match 'not needed at this time'
        $content | Should -Not -Match 'tech detail'
    }
    It 'lists each fix ReportNote under Recommendations, prefixed by the fix title' {
        $s = New-ReportSession
        $s.Attention = @()
        $s.Results += [pscustomobject]@{ Id = 'Update.Windows'; Title = 'Install Windows updates'; Summary = 'U.'; Status = 'Failed'; Message = 'm'; Steps = @()
            ReportNote = 'Windows updates that could not be installed: KB1 <x>.' }
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match '<h2>Recommendations</h2>'
        $content | Should -Match 'Install Windows updates: Windows updates that could not be installed: KB1 &lt;x&gt;\.'
        $txt = Get-Content -LiteralPath ([System.IO.Path]::ChangeExtension($html, '.txt')) -Raw
        $txt | Should -Match ' - Install Windows updates: Windows updates that could not be installed: KB1 <x>\.'
    }
    It 'uses case-sensitive labels for Labor and Total labor' {
        $html = Write-CustomerReport -Session (New-ReportSession) -LaborTable (New-Labor) -Folder $TestDrive -Final
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -MatchExactly '>Labor<'
        $content | Should -MatchExactly 'Total labor: '
    }
    It 'tolerates a labor table with no fixes, scan or chargeFailedAttempts' {
        $s = New-ReportSession
        $html = Write-CustomerReport -Session $s -LaborTable ([pscustomobject]@{}) -Folder $TestDrive -Final
        Get-Content -LiteralPath $html -Raw | Should -Match 'Total labor: 0 min'
    }
    It 'does not charge failed steps when chargeFailedAttempts is the string false' {
        $lt = New-Labor
        $lt.chargeFailedAttempts = 'false'
        Get-FixLaborMinutes -Result (New-ReportSession).Results[1] -LaborTable $lt | Should -Be 0
    }
    It 'reuses the same file for a differently cased folder with a trailing backslash' {
        $s = New-ReportSession
        $first = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        $second = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (($TestDrive.ToUpperInvariant()) + '\') -Final
        $second | Should -Be $first
    }
    It 'leaves no tmp or bak files after repeated writes' {
        $dir = Join-Path $TestDrive 'atomic'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $s = New-ReportSession
        [void](Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $dir)
        [void](Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $dir -Final)
        $leftovers = @(Get-ChildItem -LiteralPath $dir -Force | Where-Object { $_.Name -match '\.(tmp|bak)$' })
        $leftovers.Count | Should -Be 0
    }
}

Describe 'Read-LaborTable validation' {
    It 'accepts the shipped labor-times.json' {
        $t = Read-LaborTable -Path (Join-Path $PSScriptRoot '..\..\labor-times.json')
        $t.scan.Quick | Should -BeOfType [int]
    }
    It 'accepts zero and a fix default' {
        $p = Join-Path $TestDrive 'ok.json'
        Set-Content -LiteralPath $p -Value '{ "scan": { "None": 0 }, "fixes": { "A.B": { "default": 5, "Step": 0 } } }' -Encoding ASCII
        (Read-LaborTable -Path $p).fixes.'A.B'.default | Should -Be 5
    }
    It 'throws naming the bad key for <Name>' -ForEach @(
        @{ Name = 'a negative scan value'; Json = '{ "scan": { "Quick": -5 }, "fixes": {} }'; Key = 'scan.Quick' }
        @{ Name = 'a string scan value'; Json = '{ "scan": { "Full": "60" }, "fixes": {} }'; Key = 'scan.Full' }
        @{ Name = 'a fractional step value'; Json = '{ "scan": {}, "fixes": { "A.B": { "Step one": 2.5 } } }'; Key = 'fixes.A.B.Step one' }
        @{ Name = 'a null step value'; Json = '{ "fixes": { "A.B": { "default": null } } }'; Key = 'fixes.A.B.default' }
        @{ Name = 'a boolean step value'; Json = '{ "fixes": { "A.B": { "x": true } } }'; Key = 'fixes.A.B.x' }
        @{ Name = 'a fix that is not an object'; Json = '{ "fixes": { "A.B": 10 } }'; Key = 'fixes.A.B' }
    ) {
        $p = Join-Path $TestDrive 'bad.json'
        Set-Content -LiteralPath $p -Value $Json -Encoding ASCII
        $err = $null
        try { Read-LaborTable -Path $p | Out-Null } catch { $err = $_.Exception.Message }
        $err | Should -Not -BeNullOrEmpty
        $err | Should -BeLike "*'$Key'*"
    }
}

Describe 'Merge-LaborTable' {
    It 'adds kit fix entries the shop table lacks and never overwrites a shop value' {
        $shop = [pscustomobject]@{ chargeFailedAttempts = $true; scan = [pscustomobject]@{ Quick = 45 }
            fixes = [pscustomobject]@{ 'WU.Repair' = [pscustomobject]@{ default = 99 } } }
        $kit = [pscustomobject]@{ chargeFailedAttempts = $false; scan = [pscustomobject]@{ Quick = 30; Full = 60 }
            fixes = [pscustomobject]@{ 'WU.Repair' = [pscustomobject]@{ default = 10; 'Reset update cache' = 15 }; 'Update.Windows' = [pscustomobject]@{ default = 20 } } }
        $m = Merge-LaborTable -Shop $shop -Kit $kit
        $m.chargeFailedAttempts | Should -BeTrue
        $m.scan.Quick | Should -Be 45
        $m.scan.PSObject.Properties['Full'] | Should -BeNullOrEmpty
        $m.fixes.'WU.Repair'.default | Should -Be 99
        $m.fixes.'WU.Repair'.PSObject.Properties['Reset update cache'] | Should -BeNullOrEmpty
        $m.fixes.'Update.Windows'.default | Should -Be 20
        $shop.fixes.PSObject.Properties['Update.Windows'] | Should -BeNullOrEmpty
    }
    It 'bills a new fix from the kit table when the shop table has no fixes at all' {
        $m = Merge-LaborTable -Shop ([pscustomobject]@{ scan = [pscustomobject]@{ Quick = 30 } }) -Kit ([pscustomobject]@{ fixes = [pscustomobject]@{ 'Update.Drivers' = [pscustomobject]@{ default = 25 } } })
        $r = [pscustomobject]@{ Id = 'Update.Drivers'; Steps = @([pscustomobject]@{ Name = 'Install driver updates'; Status = 'Completed' }) }
        Get-FixLaborMinutes -Result $r -LaborTable $m | Should -Be 25
    }
    It 'returns the shop table unchanged when there is no kit table' {
        $m = Merge-LaborTable -Shop (New-Labor) -Kit $null
        $m.fixes.'Net.Reset'.default | Should -Be 20
        $m.scan.Full | Should -Be 60
    }
}
