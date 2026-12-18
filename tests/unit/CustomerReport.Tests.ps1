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

Describe 'Remote access check section' {
    BeforeAll {
        $script:warning = 'If you did not install this program yourself, someone may have been able to access this computer. Microsoft and other companies never call you uninvited to fix your computer. Change your passwords (email and banking first) from a safe device, and contact your bank if you shared payment details or allowed a payment.'
        function New-ScamSession {
            param([object[]]$Tools = @(), $Remote = $null, $Check = $null, [object[]]$Signs = @())
            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $dir | Out-Null
            $scan = [ordered]@{ at = '2026-12-18T10:00:00'; tools = @($Tools); signs = @($Signs) }
            Set-Content -LiteralPath (Join-Path $dir 'scam-scan.json') -Value (ConvertTo-Json -InputObject $scan -Depth 6) -Encoding UTF8
            if ($Remote) { Set-Content -LiteralPath (Join-Path $dir 'remote-access.json') -Value (ConvertTo-Json -InputObject $Remote -Depth 6) -Encoding UTF8 }
            if ($Check) { Set-Content -LiteralPath (Join-Path $dir 'scam-check.json') -Value (ConvertTo-Json -InputObject $Check -Depth 6) -Encoding UTF8 }
            $s = New-ReportSession
            $s | Add-Member -NotePropertyName Directory -NotePropertyValue $dir
            $s.CustomerReportPath = $null
            $s
        }
        function Get-Section { param($Session) & (Get-Module CustomerReport) { param($x) Get-RemoteAccessReportSection -Session $x } $Session }
        $script:anyTool = @{ id = 'anydesk'; name = 'AnyDesk'; trusted = $false; kinds = @('Installed'); installDate = '2026-12-10'; running = $true; signer = ''; evidence = @() }
        $script:shopTool = @{ id = 'kaseya'; name = 'Kaseya agent'; trusted = $true; kinds = @('Service'); installDate = ''; running = $true; signer = ''; evidence = @() }
    }

    It 'shows each tool with its status and the warning, in html and txt' {
        $tv = @{ id = 'teamviewer'; name = 'TeamViewer'; trusted = $false; kinds = @('Portable'); installDate = ''; running = $false; signer = ''; evidence = @() }
        $sc = @{ id = 'screenconnect'; name = 'ScreenConnect'; trusted = $false; kinds = @('Service'); installDate = ''; running = $false; signer = ''; evidence = @() }
        $remote = @{ asked = $true; unattended = $false; tools = @{
            anydesk = @{ name = 'AnyDesk'; decision = 'approved'; outcome = 'Removed'; text = '' }
            teamviewer = @{ name = 'TeamViewer'; decision = 'declined'; outcome = 'Kept'; text = '' }
            screenconnect = @{ name = 'ScreenConnect'; decision = 'approved'; outcome = 'Failed'; text = 'exit code 1603' } } }
        $s = New-ScamSession -Tools @($script:anyTool, $tv, $sc, $script:shopTool) -Remote $remote
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $s.Directory) -Final
        $c = Get-Content -LiteralPath $html -Raw
        $c | Should -Match 'Remote access check'
        $c | Should -Match 'AnyDesk</td><td>Removed'
        $c | Should -Match 'TeamViewer</td><td>Kept at your request'
        $c | Should -Match 'ScreenConnect</td><td>Could not be removed - see recommendations below'
        $c | Should -Not -Match 'Kaseya'
        $c | Should -Not -Match '1603'
        $t = Get-Content -LiteralPath ([IO.Path]::ChangeExtension($html, '.txt')) -Raw
        $t | Should -Match ([regex]::Escape($script:warning))
        $t | Should -Match 'AnyDesk: Removed'
    }
    It 'shows Not removed when the tool was never reviewed or the run was unattended' {
        (Get-Section (New-ScamSession -Tools @($script:anyTool))).Tools[0].Status | Should -Be 'Not removed'
        $remote = @{ asked = $true; unattended = $true; tools = @{ anydesk = @{ name = 'AnyDesk'; decision = 'not-asked'; outcome = 'NotRemoved'; text = '' } } }
        (Get-Section (New-ScamSession -Tools @($script:anyTool) -Remote $remote)).Tools[0].Status | Should -Be 'Not removed'
    }
    It 'lists the changes undone in plain words and report-only items under Recommendations' {
        $check = @{ asked = $true; unattended = $false; items = @{
            'rdp|rdp' = @{ rule = 'rdp'; title = 'Remote Desktop is turned on'; action = 'DisableRdp'; decision = 'approved'; outcome = 'Done'; text = ''; doneText = 'Turned off Remote Desktop.'; reportText = '' }
            'proxy|k' = @{ rule = 'proxy'; title = 'Web proxy is set'; action = 'RemoveProxy'; decision = 'declined'; outcome = 'Kept'; text = ''; doneText = 'Removed a proxy setting that could redirect web traffic.'; reportText = '' } } }
        $signs = @(@{ key = 'bitlocker-recent|bitlocker'; rule = 'bitlocker-recent'; category = 'LockOut'; severity = 'Warn'; title = 'x'; evidence = 'y'; action = ''; reportText = 'Drive encryption (BitLocker) was turned on recently.'; doneText = '' })
        $sec = Get-Section (New-ScamSession -Check $check -Signs $signs)
        $sec.Done | Should -Be @('Turned off Remote Desktop.')
        $sec.Warning | Should -Be ''
        @($sec.Tools).Count | Should -Be 0
        $sec.Recommendations | Should -Be @('Drive encryption (BitLocker) was turned on recently.')
        $s = New-ScamSession -Check $check -Signs $signs
        $c = Get-Content -LiteralPath (Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $s.Directory)) -Raw
        $c | Should -Match 'Turned off Remote Desktop\.'
        $c | Should -Not -Match 'proxy setting'
        $c | Should -Match '(?s)Recommendations.*Drive encryption \(BitLocker\) was turned on recently\.'
    }
    It 'adds nothing when only the shop tool was found, or there is no session folder' {
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'plain') -Force | Out-Null
        Get-Section (New-ScamSession -Tools @($script:shopTool)) | Should -BeNullOrEmpty
        Get-Section (New-ReportSession) | Should -BeNullOrEmpty
        $c = Get-Content -LiteralPath (Write-CustomerReport -Session (New-ReportSession) -LaborTable (New-Labor) -Folder (Join-Path $TestDrive 'plain')) -Raw
        $c | Should -Not -Match 'Remote access check'
    }
    It 'tolerates a damaged state file' {
        $s = New-ScamSession -Tools @($script:anyTool)
        Set-Content -LiteralPath (Join-Path $s.Directory 'remote-access.json') -Value '{ not json'
        (Get-Section $s).Tools[0].Status | Should -Be 'Not removed'
    }
    It 'never names files, scripts or the kit in the section' {
        $s = New-ScamSession -Tools @($script:anyTool)
        $c = Get-Content -LiteralPath (Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $s.Directory) -Final) -Raw
        $c | Should -Not -Match '(?i)RepairKit|\bscripts?\b|automat|\.json|[A-Z]:\\'
    }
    It 'does not list a failed or unchecked change as done, and recommends service instead' {
        $check = @{ asked = $true; unattended = $false; items = @{
            'rdp|rdp' = @{ rule = 'rdp'; title = 'Remote Desktop is turned on'; action = 'DisableRdp'; decision = 'approved'; outcome = 'Failed'; runOutcome = 'Done'; text = 'still present after the change'; doneText = 'Turned off Remote Desktop.'; reportText = '' } } }
        $sec = Get-Section (New-ScamSession -Check $check)
        @($sec.Done).Count | Should -Be 0
        $sec.Recommendations | Should -Be @('A remote access setting could not be turned off. Further service is recommended.')
    }
    It 'uses fixed wording for each failed change, never the sign title' {
        $mk = { param($Action, $Title) @{ rule = 'x'; title = $Title; action = $Action; decision = 'approved'; outcome = 'Failed'; runOutcome = 'Failed'; text = 'boom'; doneText = 'done'; reportText = '' } }
        $check = @{ asked = $true; unattended = $false; items = [ordered]@{
            'a' = & $mk 'DisableAccount' "Recently added administrator 'Jane Doe'"
            'b' = & $mk 'RemoveProxy' 'Web proxy is set'
            'c' = & $mk 'RemoveHostsEntry' 'Hosts file redirects mybank.example.com'
            'd' = & $mk 'QuarantineFile' "Possible fake support file 'Call Jane.txt'"
            'e' = & $mk 'RemoveFirewallRule' 'Firewall opening for AnyDesk'
            'f' = & $mk 'DisableRdp' 'Remote Desktop is turned on' } }
        $sec = Get-Section (New-ScamSession -Check $check)
        @($sec.Recommendations) | Should -Be @(
            'An account change could not be completed. Further service is recommended.',
            'A network setting could not be restored. Further service is recommended.',
            'A redirect in the hosts file could not be removed. Further service is recommended.',
            'A suspicious file could not be moved. Further service is recommended.',
            'A firewall rule could not be removed. Further service is recommended.',
            'A remote access setting could not be turned off. Further service is recommended.')
        (@($sec.Recommendations) -join ' ') | Should -Not -Match 'Jane|example\.com|AnyDesk'
    }
    It 'lists a tool removed by the removal round when the start scan did not run (no scan file)' {
        $remote = @{ asked = $true; unattended = $false; tools = @{
            anydesk = @{ name = 'AnyDesk'; decision = 'approved'; outcome = 'Removed'; text = '' }
            teamviewer = @{ name = 'TeamViewer'; decision = 'declined'; outcome = 'Kept'; text = '' } } }
        $s = New-ScamSession -Remote $remote
        Remove-Item -LiteralPath (Join-Path $s.Directory 'scam-scan.json')
        $sec = Get-Section $s
        @($sec.Tools | ForEach-Object { "$($_.Name)=$($_.Status)" } | Sort-Object) | Should -Be @('AnyDesk=Removed', 'TeamViewer=Kept at your request')
        $sec.Warning | Should -Be $script:warning
    }
    It 'joins scan tools and removal-round tools by id, taking the name and result from the round' {
        $tv = @{ id = 'teamviewer'; name = 'TeamViewer'; trusted = $false; kinds = @('Portable'); installDate = ''; running = $false; signer = ''; evidence = @() }
        $remote = @{ asked = $true; unattended = $false; tools = @{
            anydesk = @{ name = 'AnyDesk'; decision = 'approved'; outcome = 'Removed'; text = '' }
            rustdesk = @{ name = 'RustDesk'; decision = 'approved'; outcome = 'Failed'; text = 'x' } } }
        $sec = Get-Section (New-ScamSession -Tools @($script:anyTool, $tv, $script:shopTool) -Remote $remote)
        @($sec.Tools | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Should -Be @('AnyDesk=Removed', 'TeamViewer=Not removed', 'RustDesk=Could not be removed - see recommendations below')
    }
    It 'says a removal finishes after a restart, never Removed, while the restart is pending' {
        $remote = @{ asked = $true; unattended = $false; tools = @{ anydesk = @{ name = 'AnyDesk'; decision = 'approved'; outcome = 'PendingRestart'; text = 'A restart finishes the removal.' } } }
        $s = New-ScamSession -Tools @($script:anyTool) -Remote $remote
        (Get-Section $s).Tools[0].Status | Should -Be 'Removal finishes after a restart'
        $c = Get-Content -LiteralPath (Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $s.Directory)) -Raw
        $c | Should -Match 'AnyDesk</td><td>Removal finishes after a restart'
    }
    It 'never claims a tool was removed when the file does not say so' {
        $remote = @{ asked = $true; unattended = $false; tools = @{ anydesk = @{ name = 'AnyDesk'; decision = 'approved'; outcome = 'NotRemoved'; text = '' } } }
        (Get-Section (New-ScamSession -Tools @($script:anyTool) -Remote $remote)).Tools[0].Status | Should -Be 'Not removed'
    }
}

Describe 'Remote access check section with odd files' {
    It 'never breaks the report when scam-check.json holds an array for items' {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'scam-check.json') -Value '{ "asked": true, "items": [1, 2, "x"] }' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $dir 'scam-scan.json') -Value '[1, 2]' -Encoding UTF8
        $s = New-ReportSession
        $s | Add-Member -NotePropertyName Directory -NotePropertyValue $dir
        $s.CustomerReportPath = $null
        { Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $dir) } | Should -Not -Throw
    }
}
