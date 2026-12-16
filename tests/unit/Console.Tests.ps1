Describe 'RepairKit-Console end to end' {
    BeforeAll {
        Remove-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Recurse -Force -ErrorAction SilentlyContinue
        $script:root = Join-Path $PSScriptRoot '..\..'
    }
    AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

    It 'runs an approved fix, writes the session and the customer report' {
        $out = Join-Path $TestDrive 'out'; $reports = Join-Path $TestDrive 'Downloads'
        New-Item -ItemType Directory $reports | Out-Null
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $fixtures = Join-Path $PSScriptRoot '..\fixtures\fixes'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -Ticket 'E2E' -Scan None -Fix 'Test.One' -Yes -SkipRestorePoint -NoAdminCheck -FixesPath $fixtures -OutputRoot $out -ReportFolder $reports | Out-Null
        $LASTEXITCODE | Should -Be 0
        $sessionDir = (Get-ChildItem $out -Directory | Select-Object -First 1).FullName
        $session = Get-Content (Join-Path $sessionDir 'session.json') -Raw | ConvertFrom-Json
        $session.State | Should -Be 'Completed'
        @($session.Results)[0].Status | Should -Be 'Fixed'
        $html = Get-ChildItem $reports -Filter 'PC Service Report - *.html' | Select-Object -First 1
        $html | Should -Not -BeNullOrEmpty
        $text = Get-Content $html.FullName -Raw
        $text | Should -Match 'Test fix one'
        $text | Should -Match 'Service completed'
        $text | Should -Match 'Total labor'
        $txt = Get-Content ([System.IO.Path]::ChangeExtension($html.FullName, '.txt')) -Raw
        foreach ($doc in @($text, $txt)) {
            $doc | Should -Not -Match '(?i)automat|script|RepairKit|\bAI\b'
            $doc | Should -MatchExactly 'Labor'
            $doc | Should -MatchExactly 'Total labor'
        }
        Test-Path (Join-Path $sessionDir 'actions.jsonl') | Should -BeTrue
    }

    It 'lists fixes without admin rights' {
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -ListFixes -FixesPath (Join-Path $PSScriptRoot '..\fixtures\fixes')
        ($output -join "`n") | Should -Match 'Test.One'
    }

    Context 'fix round 1 (resume gate, override record, -Yes, unknown fix)' {
        BeforeAll {
            Import-Module (Join-Path $script:root 'engine\Session.psm1') -Force
            $script:fixtures = Join-Path $PSScriptRoot '..\fixtures\fixes'
            $script:heavy = Join-Path $PSScriptRoot '..\fixtures\fixes-heavy'
            function script:New-Pending {
                param($Out, $State, $Plan, $Flagged)
                $sess = New-RepairSession -OutputRoot $Out -Ticket 'OLD'
                $sess.State = $State
                $sess.Plan = @($Plan)
                Save-RepairSession $sess
                if ($Flagged) {
                    $doc = @{ topCause = 'disk'; confidence = 'High'; flags = @{ BackupNow = @('SMART warning'); Bench = @() }; findings = @() }
                    ConvertTo-Json -InputObject $doc -Depth 5 | Set-Content -LiteralPath (Join-Path $sess.Directory 'analysis.findings.json') -Encoding ASCII
                }
                $sess
            }
            function script:Invoke-Console {
                param([string[]]$Arguments)
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:root 'RepairKit-Console.ps1') @Arguments | Out-Null
                $LASTEXITCODE
            }
        }

        It 'R19: -Yes does not auto-resume an unfinished session and starts a new one' {
            $out = Join-Path $TestDrive 'r19out'; $reports = Join-Path $TestDrive 'r19rep'
            New-Item -ItemType Directory $reports | Out-Null
            Remove-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Recurse -Force -ErrorAction SilentlyContinue
            $old = New-Pending -Out $out -State 'Running' -Plan @() -Flagged $false
            Start-Sleep -Seconds 1
            $code = Invoke-Console @('-Ticket', 'NEW', '-Scan', 'None', '-Fix', 'Test.One', '-Yes', '-SkipRestorePoint', '-NoAdminCheck', '-FixesPath', $script:fixtures, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 0
            $dirs = @(Get-ChildItem $out -Directory)
            $dirs.Count | Should -Be 2
            (Read-RepairSession -Directory $old.Directory).State | Should -Be 'Running'
            $new = $dirs | Where-Object { $_.FullName -ne $old.Directory } | Select-Object -First 1
            $ns = Read-RepairSession -Directory $new.FullName
            $ns.State | Should -Be 'Completed'
            $ns.Ticket | Should -Be 'NEW'
            @($ns.Results)[0].Status | Should -Be 'Fixed'
        }

        It 'R17: resume under -Yes with a hardware flag and no override exits 2' {
            $out = Join-Path $TestDrive 'r17out'; $reports = Join-Path $TestDrive 'r17rep'
            New-Item -ItemType Directory $reports | Out-Null
            $s = New-Pending -Out $out -State 'PendingReboot' -Plan @('Test.Heavy') -Flagged $true
            $code = Invoke-Console @('-Resume', $s.Directory, '-Yes', '-NoAdminCheck', '-FixesPath', $script:heavy, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 2
            # R23: a refused gate ends the run as Cancelled with a final report.
            $r = Read-RepairSession -Directory $s.Directory
            $r.State | Should -Be 'Cancelled'
            $r.FinishedAt | Should -Not -BeNullOrEmpty
            $html = Get-ChildItem $reports -Filter 'PC Service Report - *.html' | Select-Object -First 1
            (Get-Content $html.FullName -Raw) | Should -Match 'Service completed'
        }

        It 'R17/R18: resume with an override locks the DiskHeavy fix and records the override' {
            $out = Join-Path $TestDrive 'r18out'; $reports = Join-Path $TestDrive 'r18rep'
            New-Item -ItemType Directory $reports | Out-Null
            $s = New-Pending -Out $out -State 'PendingReboot' -Plan @('Test.Heavy') -Flagged $true
            $code = Invoke-Console @('-Resume', $s.Directory, '-Yes', '-OverrideReason', 'Customer backed up', '-NoAdminCheck', '-FixesPath', $script:heavy, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 0
            $r = Read-RepairSession -Directory $s.Directory
            @($r.Results)[0].Status | Should -Be 'Skipped'
            @($r.Results)[0].Message | Should -Match 'Locked'
            $r.Override | Should -Be 'Customer backed up'
            $log = Get-Content (Join-Path $s.Directory 'actions.jsonl') | ForEach-Object { $_ | ConvertFrom-Json }
            $rec = @($log | Where-Object { $_.type -eq 'override' })
            $rec.Count | Should -Be 1
            $rec[0].reason | Should -Be 'Customer backed up'
            @($rec[0].locked) | Should -Contain 'Test.Heavy'
            Test-Path 'HKCU:\Software\RepairKitTest\Heavy' | Should -BeFalse
        }

        It 'R17: a stored override is honored on a later resume without -OverrideReason' {
            $out = Join-Path $TestDrive 'r17bout'; $reports = Join-Path $TestDrive 'r17brep'
            New-Item -ItemType Directory $reports | Out-Null
            $s = New-Pending -Out $out -State 'PendingReboot' -Plan @('Test.Heavy') -Flagged $true
            $s.Override = 'Stored reason'; Save-RepairSession $s
            $code = Invoke-Console @('-Resume', $s.Directory, '-Yes', '-NoAdminCheck', '-FixesPath', $script:heavy, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 0
            @((Read-RepairSession -Directory $s.Directory).Results)[0].Message | Should -Match 'Locked'
        }

        It 'R20a: -Yes with only unknown fix ids exits 1' {
            $out = Join-Path $TestDrive 'r20out'; $reports = Join-Path $TestDrive 'r20rep'
            New-Item -ItemType Directory $reports | Out-Null
            $code = Invoke-Console @('-Scan', 'None', '-Fix', 'No.Such', '-Yes', '-SkipRestorePoint', '-NoAdminCheck', '-FixesPath', $script:fixtures, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 1
        }
    }

    Context 'fix round 2 (R23 Stop-Run, R24 resume note, R25 Confirm under -Yes)' {
        BeforeAll {
            Import-Module (Join-Path $script:root 'engine\Session.psm1') -Force
            $script:heavy = Join-Path $PSScriptRoot '..\fixtures\fixes-heavy'
            $script:fixtures = Join-Path $PSScriptRoot '..\fixtures\fixes'
            $script:confirmFixes = Join-Path $PSScriptRoot '..\fixtures\fixes-confirm'
            function script:Invoke-Console2 {
                param([string[]]$Arguments)
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:root 'RepairKit-Console.ps1') @Arguments | Out-Null
                $LASTEXITCODE
            }
        }

        It 'R23: exit 2 before any change leaves State Cancelled, the stop line and a final report' {
            $out = Join-Path $TestDrive 'r23out'; $reports = Join-Path $TestDrive 'r23rep'
            New-Item -ItemType Directory $reports | Out-Null
            $s = New-RepairSession -OutputRoot $out -Ticket 'R23'
            $s.State = 'PendingReboot'; $s.Plan = @('Test.Heavy'); Save-RepairSession $s
            $doc = @{ topCause = 'disk'; confidence = 'High'; flags = @{ BackupNow = @('SMART warning'); Bench = @() }; findings = @() }
            ConvertTo-Json -InputObject $doc -Depth 5 | Set-Content -LiteralPath (Join-Path $s.Directory 'analysis.findings.json') -Encoding ASCII
            $code = Invoke-Console2 @('-Resume', $s.Directory, '-Yes', '-NoAdminCheck', '-FixesPath', $script:heavy, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 2
            $r = Read-RepairSession -Directory $s.Directory
            $r.State | Should -Be 'Cancelled'
            $r.FinishedAt | Should -Not -BeNullOrEmpty
            @($r.Attention) | Should -Contain 'Service was stopped before any changes were made.'
            $html = Get-ChildItem $reports -Filter 'PC Service Report - *.html' | Select-Object -First 1
            $text = Get-Content $html.FullName -Raw
            $text | Should -Match 'Service completed'
            $text | Should -Match 'Service was stopped before any changes were made.'
            Test-Path ([System.IO.Path]::ChangeExtension($html.FullName, '.txt')) | Should -BeTrue
        }

        It 'R23: unknown fix ids exit 1 with a Cancelled session and a final report' {
            $out = Join-Path $TestDrive 'r23bout'; $reports = Join-Path $TestDrive 'r23brep'
            New-Item -ItemType Directory $reports | Out-Null
            $code = Invoke-Console2 @('-Scan', 'None', '-Fix', 'No.Such', '-Yes', '-SkipRestorePoint', '-NoAdminCheck', '-FixesPath', $script:fixtures, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 1
            $dir = (Get-ChildItem $out -Directory | Select-Object -First 1).FullName
            $r = Read-RepairSession -Directory $dir
            $r.State | Should -Be 'Cancelled'
            @($r.Attention) | Should -Contain 'Service was stopped before any changes were made.'
            (Get-ChildItem $reports -Filter 'PC Service Report - *.html' | Select-Object -First 1) | Should -Not -BeNullOrEmpty
        }

        It 'R23: does not claim no changes when a fix already ran earlier in the session' {
            $out = Join-Path $TestDrive 'r23cout'; $reports = Join-Path $TestDrive 'r23crep'
            New-Item -ItemType Directory $reports | Out-Null
            $s = New-RepairSession -OutputRoot $out -Ticket 'R23c'
            $s.State = 'PendingReboot'; $s.Plan = @('Test.Heavy')
            $s.Results = @([pscustomobject]@{ Id = 'Test.Heavy'; Title = 'Heavy'; Summary = 's'; Status = 'PendingReboot'; Message = ''; NextStep = 1
                Steps = @([pscustomobject]@{ Name = 'step'; Status = 'Completed'; Detail = ''; RolledBack = $false; Seconds = 1 }); StartedAt = ''; FinishedAt = $null })
            Save-RepairSession $s
            $doc = @{ topCause = 'disk'; confidence = 'High'; flags = @{ BackupNow = @('SMART warning'); Bench = @() }; findings = @() }
            ConvertTo-Json -InputObject $doc -Depth 5 | Set-Content -LiteralPath (Join-Path $s.Directory 'analysis.findings.json') -Encoding ASCII
            $code = Invoke-Console2 @('-Resume', $s.Directory, '-Yes', '-NoAdminCheck', '-FixesPath', $script:heavy, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 2
            $r = Read-RepairSession -Directory $s.Directory
            $r.State | Should -Be 'Cancelled'
            @($r.Attention) | Should -Not -Contain 'Service was stopped before any changes were made.'
        }

        It 'R24: resume removes the interrupted note before running' {
            $out = Join-Path $TestDrive 'r24out'; $reports = Join-Path $TestDrive 'r24rep'
            New-Item -ItemType Directory $reports | Out-Null
            Remove-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Recurse -Force -ErrorAction SilentlyContinue
            $s = New-RepairSession -OutputRoot $out -Ticket 'R24'
            $s.State = 'Running'; $s.Plan = @('Test.One')
            $s.Attention = @('Hardware check: keep me', 'Service was interrupted before completion.')
            Save-RepairSession $s
            $code = Invoke-Console2 @('-Resume', $s.Directory, '-Yes', '-NoAdminCheck', '-FixesPath', $script:fixtures, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 0
            $r = Read-RepairSession -Directory $s.Directory
            $r.State | Should -Be 'Completed'
            @($r.Attention) | Should -Not -Contain 'Service was interrupted before completion.'
            @($r.Attention) | Should -Contain 'Hardware check: keep me'
            $html = Get-ChildItem $reports -Filter 'PC Service Report - *.html' | Select-Object -First 1
            (Get-Content $html.FullName -Raw) | Should -Not -Match 'interrupted'
        }

        It 'R25: under -Yes a step that needs confirmation is Declined, the fix itself still runs' {
            $out = Join-Path $TestDrive 'r25out'; $reports = Join-Path $TestDrive 'r25rep'
            New-Item -ItemType Directory $reports | Out-Null
            Remove-Item -Path 'HKCU:\Software\RepairKitTest\Confirm' -Recurse -Force -ErrorAction SilentlyContinue
            $code = Invoke-Console2 @('-Scan', 'None', '-Fix', 'Test.Confirm', '-Yes', '-SkipRestorePoint', '-NoAdminCheck', '-FixesPath', $script:confirmFixes, '-OutputRoot', $out, '-ReportFolder', $reports)
            $code | Should -Be 0
            $dir = (Get-ChildItem $out -Directory | Select-Object -First 1).FullName
            $res = @((Read-RepairSession -Directory $dir).Results)[0]
            $res.Status | Should -Be 'Fixed'
            $steps = @($res.Steps)
            ($steps | Where-Object Name -eq 'Confirmed step').Status | Should -Be 'Declined'
            ($steps | Where-Object Name -eq 'Plain step').Status | Should -Be 'Completed'
            $p = Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Confirm'
            $p.PSObject.Properties['Strong'] | Should -BeNullOrEmpty
            $p.Gentle | Should -Be 1
        }
    }
}
