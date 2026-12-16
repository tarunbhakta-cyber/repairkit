BeforeAll {
    foreach ($m in 'Common', 'Snapshot', 'Session', 'FixLibrary', 'FixRunner') {
        Import-Module (Join-Path $PSScriptRoot "..\..\engine\$m.psm1") -Force
    }
    function New-PlanFix([string]$Id, [scriptblock]$Run, [scriptblock]$Verify, [bool]$DiskHeavy = $false) {
        Test-FixDefinition @{
            Id = $Id; Title = $Id; Summary = 's'; Area = 'A'; Risk = 'Low'; DiskHeavy = $DiskHeavy
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'only'; Run = $Run }); Verify = $Verify
        }
    }
    function New-PlanCtx($Session) {
        $script:reportCalls = 0
        @{
            SessionDirectory = $Session.Directory; TestInternet = { $true }; Confirm = { $true }
            Log = { param($r) }; OnReport = { $script:reportCalls++ }; ToolsDir = $TestDrive; Findings = @()
        }
    }
}

Describe 'Invoke-RepairPlan' {
    It 'runs all fixes, saves results and completes' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'plan'
        $plan = @((New-PlanFix 'A.One' { } { @{ Passed = $true; Detail = 'ok' } }), (New-PlanFix 'B.Two' { } { @{ Passed = $false; Detail = 'nope' } }))
        $state = Invoke-RepairPlan -Session $s -Plan $plan -Context (New-PlanCtx $s)
        $state | Should -Be 'Completed'
        $saved = Read-RepairSession -Directory $s.Directory
        $saved.State | Should -Be 'Completed'
        (@($saved.Results) | Where-Object Id -eq 'A.One').Status | Should -Be 'Fixed'
        (@($saved.Results) | Where-Object Id -eq 'B.Two').Status | Should -Be 'Failed'
        $script:reportCalls | Should -BeGreaterThan 1
    }
    It 'marks locked fixes as Skipped without running them' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'locked'
        $script:heavyRan = $false
        $plan = @(New-PlanFix 'WU.Repair' { $script:heavyRan = $true } { @{ Passed = $true; Detail = '' } } $true)
        Invoke-RepairPlan -Session $s -Plan $plan -Context (New-PlanCtx $s) -LockedIds @('WU.Repair') | Out-Null
        $script:heavyRan | Should -BeFalse
        @($s.Results)[0].Status | Should -Be 'Skipped'
        @($s.Results)[0].Message | Should -Match 'Locked'
    }
    It 'stops for reboot, registers resume, then resumes only the unfinished fix' {
        Mock Register-ResumeTask -ModuleName FixRunner { }
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'reboot'
        $script:count = 0
        $rebootFix = Test-FixDefinition @{
            Id = 'R.Boot'; Title = 'R'; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'first'; Run = { @{ NeedsReboot = $true } } }, @{ Name = 'second'; Run = { $script:count++ } })
            Verify = { @{ Passed = ($script:count -gt 0); Detail = '' } }
        }
        $first = New-PlanFix 'A.First' { } { @{ Passed = $true; Detail = '' } }
        $state = Invoke-RepairPlan -Session $s -Plan @($first, $rebootFix) -Context (New-PlanCtx $s) -LauncherPath 'X:\RepairKit-Console.ps1'
        $state | Should -Be 'PendingReboot'
        Should -Invoke Register-ResumeTask -ModuleName FixRunner -Times 1
        $resumed = Read-RepairSession -Directory $s.Directory
        $state2 = Invoke-RepairPlan -Session $resumed -Plan @($first, $rebootFix) -Context (New-PlanCtx $resumed)
        $state2 | Should -Be 'Completed'
        (@($resumed.Results) | Where-Object Id -eq 'R.Boot').Status | Should -Be 'Fixed'
        @($resumed.Results).Count | Should -Be 2
    }
    It 'fails a fix whose saved resume position is out of range, without running it' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'badresume'
        $script:badRan = $false
        $fixA = New-PlanFix 'A.Bad' { $script:badRan = $true } { @{ Passed = $true; Detail = '' } }
        $fixB = New-PlanFix 'B.Next' { } { @{ Passed = $true; Detail = '' } }
        $s.Results = @([pscustomobject]@{ Id = 'A.Bad'; Title = 'A.Bad'; Summary = 's'; Status = 'PendingReboot'; Message = ''; NextStep = 99; Steps = @(); StartedAt = ''; FinishedAt = '' })
        $state = Invoke-RepairPlan -Session $s -Plan @($fixA, $fixB) -Context (New-PlanCtx $s)
        $state | Should -Be 'Completed'
        $script:badRan | Should -BeFalse
        $a = @($s.Results) | Where-Object Id -eq 'A.Bad'
        $a.Status | Should -Be 'Failed'
        $a.Message | Should -Be 'Resume position invalid; fix not resumed.'
        (@($s.Results) | Where-Object Id -eq 'B.Next').Status | Should -Be 'Fixed'
    }
    It 'fails a fix whose saved resume position is negative' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'negresume'
        $fixA = New-PlanFix 'A.Neg' { } { @{ Passed = $true; Detail = '' } }
        $s.Results = @([pscustomobject]@{ Id = 'A.Neg'; Title = 'A.Neg'; Summary = 's'; Status = 'PendingReboot'; Message = ''; NextStep = -1; Steps = @(); StartedAt = ''; FinishedAt = '' })
        Invoke-RepairPlan -Session $s -Plan @($fixA) -Context (New-PlanCtx $s) | Out-Null
        (@($s.Results) | Where-Object Id -eq 'A.Neg').Status | Should -Be 'Failed'
    }
    It 'resumes a fix whose last step requested the reboot' {
        Mock Register-ResumeTask -ModuleName FixRunner { }
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'lastreboot'
        $script:rebooted = $false
        $fix = New-PlanFix 'L.Last' { @{ NeedsReboot = $true } } { @{ Passed = $script:rebooted; Detail = '' } }
        (Invoke-RepairPlan -Session $s -Plan @($fix) -Context (New-PlanCtx $s) -LauncherPath 'X:\RepairKit-Console.ps1') | Should -Be 'PendingReboot'
        $script:rebooted = $true
        $resumed = Read-RepairSession -Directory $s.Directory
        (Invoke-RepairPlan -Session $resumed -Plan @($fix) -Context (New-PlanCtx $resumed)) | Should -Be 'Completed'
        $r = @($resumed.Results) | Where-Object Id -eq 'L.Last'
        $r.Status | Should -Be 'Fixed'
        $r.Message | Should -Not -Match 'Resume position invalid'
    }
    It 'saves in-flight progress to the session before every OnReport' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'progress'
        $script:seen = New-Object System.Collections.Generic.List[object]
        $script:disk = New-Object System.Collections.Generic.List[object]
        $fix = Test-FixDefinition @{
            Id = 'P.Two'; Title = 'P'; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'one'; Run = { } }, @{ Name = 'two'; Run = { } })
            Verify = { @{ Passed = $false; Detail = 'no' } }
        }
        $ctx = New-PlanCtx $s
        $ctx.OnReport = {
            $r = @($s.Results) | Where-Object { $_.Id -eq 'P.Two' } | Select-Object -First 1
            if ($r) { $script:seen.Add(('{0}:{1}' -f $r.Status, @($r.Steps).Count)) } else { $script:seen.Add('none') }
            $d = @((Read-RepairSession -Directory $s.Directory).Results) | Where-Object { $_ -and $_.Id -eq 'P.Two' } | Select-Object -First 1
            if ($d) { $script:disk.Add(('{0}:{1}' -f $d.Status, @($d.Steps).Count)) } else { $script:disk.Add('none') }
        }
        Invoke-RepairPlan -Session $s -Plan @($fix) -Context $ctx | Out-Null
        ($script:seen.ToArray() -join '|') | Should -Be 'Running:1|Running:2|Failed:2'
        ($script:disk.ToArray() -join '|') | Should -Be 'Running:1|Running:2|Failed:2'
    }
    It 'leaves the completed steps of an interrupted fix in session.json' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'crash'
        $fix = Test-FixDefinition @{
            Id = 'C.Rash'; Title = 'C'; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'one'; Run = { } }, @{ Name = 'two'; Run = { } })
            Verify = { @{ Passed = $false; Detail = 'no' } }
        }
        $ctx = New-PlanCtx $s
        # Simulates the process dying while recording step two: the third save (plan start, step one, step two) throws.
        $script:saves = 0
        Mock Save-RepairSession -ModuleName FixRunner {
            $script:saves++
            if ($script:saves -ge 3) { throw 'process died' }
            Session\Save-RepairSession -Session $Session
        }
        { Invoke-RepairPlan -Session $s -Plan @($fix) -Context $ctx } | Should -Throw
        $d = @((Read-RepairSession -Directory $s.Directory).Results) | Where-Object { $_ -and $_.Id -eq 'C.Rash' }
        $d.Status | Should -Be 'Running'
        @($d.Steps).Count | Should -Be 1
        @($d.Steps)[0].Name | Should -Be 'one'
        @($d.Steps)[0].Status | Should -Be 'Completed'
    }
    It 'reports after a locked result is saved' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'lockrep'
        $script:lockSeen = @()
        $ctx = New-PlanCtx $s
        $ctx.OnReport = { $script:lockSeen += @(@($s.Results) | ForEach-Object { $_.Status }) -join ',' }
        $plan = @(New-PlanFix 'WU.Repair' { } { @{ Passed = $true; Detail = '' } } $true)
        Invoke-RepairPlan -Session $s -Plan $plan -Context $ctx -LockedIds @('WU.Repair') | Out-Null
        $script:lockSeen | Should -Contain 'Skipped'
    }
}
