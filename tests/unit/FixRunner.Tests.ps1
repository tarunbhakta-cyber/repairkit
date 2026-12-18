BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Snapshot.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    $script:key = 'HKCU:\Software\RepairKitTest\Runner'
    function New-Ctx {
        $script:logs = New-Object System.Collections.Generic.List[object]
        $script:reports = 0
        @{
            SessionDirectory = $TestDrive
            TestInternet = { $true }
            Confirm = { param($m) $true }
            Log = { param($r) $script:logs.Add($r) }
            OnReport = { $script:reports++ }
            ToolsDir = $TestDrive
            Findings = @()
        }
    }
    function New-Fix([object[]]$Steps, [scriptblock]$Verify, [scriptblock]$Detect = { @{ Applies = $true; Why = 'broken' } }) {
        Test-FixDefinition @{
            Id = 'Test.Fix'; Title = 'Test'; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = $Detect; Verify = $Verify; Steps = $Steps
            Snapshot = { param($Ctx) @(@{ Type = 'Registry'; Path = 'HKCU:\Software\RepairKitTest\Runner'; Value = 'V' }) }
        }
    }
}
AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Invoke-Fix' {
    BeforeEach {
        Remove-Item -Path $script:key -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $script:key -Force | Out-Null
        $script:ran = New-Object System.Collections.Generic.List[string]
    }
    It 'returns NotNeeded without running steps when Detect says no' {
        $fix = New-Fix -Detect { @{ Applies = $false; Why = 'already fine' } } -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Be 'already fine'
        $script:ran.Count | Should -Be 0
    }
    It 'returns Skipped when Precheck fails' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.Precheck = { @{ Ok = $false; Reason = 'On battery' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'On battery'
    }
    It 'uses the last hashtable from a Precheck that emits stray output' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.Precheck = { 'noise'; @{ Ok = $true }; @{ Ok = $false; Reason = 'Low disk' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Low disk'
        $script:ran.Count | Should -Be 0
    }
    It 'runs the steps when Precheck returns Ok true' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.Precheck = { @{ Ok = $true } }
        (Invoke-Fix -Fix $fix -Context (New-Ctx)).Status | Should -Be 'Fixed'
        $script:ran.Count | Should -Be 1
    }
    It 'fails with Check failed when Precheck returns no hashtable or a non-bool Ok' {
        foreach ($pc in @({ 'yes' }, { @{ Ok = 'true' } }, { @{ Reason = 'x' } }, { })) {
            $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
            $fix.Precheck = $pc
            $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
            $r.Status | Should -Be 'Failed'
            $r.Message | Should -Be 'Check failed: Precheck returned an invalid result'
        }
        $script:ran.Count | Should -Be 0
    }
    It 'does not run the Precheck on resume, so a fix begun before a restart continues' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { @{ NeedsReboot = $true } } }, @{ Name = 'b'; Run = { $script:ran.Add('b') } }) -Verify { @{ Passed = ($script:ran -contains 'b'); Detail = 'v' } }
        $fix.Precheck = { $script:ran.Add('precheck'); @{ Ok = $false; Reason = 'On battery' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep 1
        $r.Status | Should -Be 'Fixed'
        @($script:ran) | Should -Be @('b')
    }
    It 'marks a Precheck skip and puts its customer note on the result' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.Precheck = { @{ Ok = $false; Reason = 'Battery is at 20%. Connect the charger before installing updates.' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Skipped'
        $r.SkipReason | Should -Be 'Precheck'
        $r.ReportNote | Should -Be 'Battery is at 20%. Connect the charger before installing updates.'
        $fix.Precheck = { @{ Ok = $false; Reason = 'tech detail'; Report = 'Customer sentence.' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Message | Should -Be 'tech detail'
        $r.ReportNote | Should -Be 'Customer sentence.'
        $script:ran.Count | Should -Be 0
    }
    It 'does not mark other skips as Precheck skips' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.NeedsNet = $true
        $ctx = New-Ctx; $ctx.TestInternet = { $false }
        $r = Invoke-Fix -Fix $fix -Context $ctx
        $r.Status | Should -Be 'Skipped'
        $r.PSObject.Properties['SkipReason'] | Should -BeNullOrEmpty
        $r.PSObject.Properties['ReportNote'] | Should -BeNullOrEmpty
    }
    It 'returns Skipped when offline and the fix needs internet' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.NeedsNet = $true
        $ctx = New-Ctx; $ctx.TestInternet = { $false }
        (Invoke-Fix -Fix $fix -Context $ctx).Status | Should -Be 'Skipped'
    }
    It 'stops at the first step that makes Verify pass' {
        $fix = New-Fix -Steps @(
            @{ Name = 'gentle'; Run = { $script:ran.Add('gentle'); Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Runner' -Name 'V' -Value 1 } },
            @{ Name = 'strong'; Run = { $script:ran.Add('strong') } }
        ) -Verify { @{ Passed = ((Get-ItemProperty 'HKCU:\Software\RepairKitTest\Runner').V -eq 1); Detail = 'checked' } }
        $ctx = New-Ctx
        $r = Invoke-Fix -Fix $fix -Context $ctx
        $r.Status | Should -Be 'Fixed'
        @($script:ran) | Should -Be @('gentle')
        $script:reports | Should -BeGreaterThan 0
    }
    It 'rolls back a failed step and escalates to the next one' {
        $fix = New-Fix -Steps @(
            @{ Name = 'breaks'; Run = { Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Runner' -Name 'V' -Value 99; throw 'boom' } },
            @{ Name = 'works'; Run = { $script:ran.Add('works') } }
        ) -Verify { @{ Passed = ($script:ran -contains 'works'); Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Fixed'
        $r.Steps[0].Status | Should -Be 'Failed'
        $r.Steps[0].RolledBack | Should -BeTrue
        $r.Steps[0].Detail | Should -Match 'boom'
        (Get-Item -Path $script:key).GetValueNames() | Should -Not -Contain 'V'
    }
    It 'returns Failed when no step makes Verify pass' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }, @{ Name = 'b'; Run = { } }) -Verify { @{ Passed = $false; Detail = 'still broken' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Be 'still broken'
        @($r.Steps | Where-Object Status -eq 'Completed').Count | Should -Be 2
    }
    It 'pauses for a reboot and resumes at the next step' {
        $fix = New-Fix -Steps @(
            @{ Name = 'needs reboot'; Run = { @{ NeedsReboot = $true } } },
            @{ Name = 'after reboot'; Run = { $script:ran.Add('after') } }
        ) -Verify { @{ Passed = ($script:ran -contains 'after'); Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'PendingReboot'
        $r.NextStep | Should -Be 1
        $r2 = Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep 1
        $r2.Status | Should -Be 'Fixed'
    }
    It 'on resume, verifies first and skips steps if already fixed' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }, @{ Name = 'b'; Run = { $script:ran.Add('b') } }) -Verify { @{ Passed = $true; Detail = 'ok' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep 1
        $r.Status | Should -Be 'Fixed'
        $script:ran.Count | Should -Be 0
    }
    It 'marks a declined confirmation and skips a step whose When is false' {
        $fix = New-Fix -Steps @(
            @{ Name = 'conditional'; When = { $false }; Run = { $script:ran.Add('c') } },
            @{ Name = 'big one'; Confirm = $true; Run = { $script:ran.Add('big') } }
        ) -Verify { @{ Passed = $false; Detail = 'no' } }
        $ctx = New-Ctx; $ctx.Confirm = { param($m) $false }
        $r = Invoke-Fix -Fix $fix -Context $ctx
        $r.Steps[0].Status | Should -Be 'Skipped'
        $r.Steps[1].Status | Should -Be 'Declined'
        $script:ran.Count | Should -Be 0
    }
    It 'finishes Skipped, not Failed, when every step that could run was declined' {
        $fix = New-Fix -Steps @(
            @{ Name = 'conditional'; When = { $false }; Run = { $script:ran.Add('c') } },
            @{ Name = 'big one'; Confirm = $true; Run = { $script:ran.Add('big') } }
        ) -Verify { @{ Passed = $false; Detail = 'no' } }
        $ctx = New-Ctx; $ctx.Confirm = { param($m) $false }
        $r = Invoke-Fix -Fix $fix -Context $ctx
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Not approved by technician.'
    }
    It 'still fails when a step was declined but another ran without fixing it' {
        $fix = New-Fix -Steps @(
            @{ Name = 'big one'; Confirm = $true; Run = { $script:ran.Add('big') } },
            @{ Name = 'plain'; Run = { $script:ran.Add('plain') } }
        ) -Verify { @{ Passed = $false; Detail = 'still broken' } }
        $ctx = New-Ctx; $ctx.Confirm = { param($m) $false }
        $r = Invoke-Fix -Fix $fix -Context $ctx
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Be 'still broken'
    }
    It 'finishes Skipped when a preparatory step completed and every real step was declined' {
        $fix = New-Fix -Steps @(
            @{ Name = 'prepare tool'; Preparatory = $true; Run = { $script:ran.Add('prep') } },
            @{ Name = 'real work'; Run = { @{ Declined = $true; Detail = 'Nothing chosen.' } } }
        ) -Verify { @{ Passed = $false; Detail = 'not reviewed yet' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        @($script:ran) | Should -Be @('prep')
        $r.Steps[0].Status | Should -Be 'Completed'
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Not approved by technician.'
    }
    It 'still fails when a preparatory step completed and a real step ran without fixing it' {
        $fix = New-Fix -Steps @(
            @{ Name = 'prepare tool'; Preparatory = $true; Run = { } },
            @{ Name = 'real work'; Run = { } },
            @{ Name = 'big one'; Confirm = $true; Run = { } }
        ) -Verify { @{ Passed = $false; Detail = 'still broken' } }
        $ctx = New-Ctx; $ctx.Confirm = { param($m) $false }
        (Invoke-Fix -Fix $fix -Context $ctx).Status | Should -Be 'Failed'
    }
    It 'on resume of an online fix, waits for the network before verifying' {
        Mock Start-Sleep -ModuleName FixRunner { }
        $script:netCalls = 0
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { @{ NeedsReboot = $true } } }, @{ Name = 'b'; Run = { $script:ran.Add('b') } }) -Verify { }
        $fix.Verify = { param($Ctx) @{ Passed = [bool](& $Ctx.TestInternet); Detail = 'checked online' } }
        $fix.NeedsNet = $true
        $ctx = New-Ctx; $ctx.ResumeNetWaitSec = 120
        $ctx.TestInternet = { $script:netCalls++; $script:netCalls -ge 3 }
        $prior = @([pscustomobject]@{ Name = 'a'; Status = 'Completed'; Detail = ''; RolledBack = $false; Seconds = 1 })
        $r = Invoke-Fix -Fix $fix -Context $ctx -StartStep 1 -PriorSteps $prior
        $r.Status | Should -Be 'Fixed'
        $script:ran.Count | Should -Be 0
        Should -Invoke Start-Sleep -ModuleName FixRunner -Times 2 -Exactly -ParameterFilter { $Seconds -eq 5 }
    }
    It 'on resume, bounds the wait for the network' {
        Mock Start-Sleep -ModuleName FixRunner { }
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }, @{ Name = 'b'; Run = { $script:ran.Add('b') } }) -Verify { @{ Passed = $false; Detail = 'offline' } }
        $fix.NeedsNet = $true
        $ctx = New-Ctx; $ctx.ResumeNetWaitSec = 12; $ctx.TestInternet = { $false }
        $null = Invoke-Fix -Fix $fix -Context $ctx -StartStep 1
        Should -Invoke Start-Sleep -ModuleName FixRunner -Times 3 -Exactly
    }
    It 'does not wait for the network on a first run or for an offline fix' {
        Mock Start-Sleep -ModuleName FixRunner { }
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $true; Detail = '' } }
        $ctx = New-Ctx; $ctx.TestInternet = { $false }
        $null = Invoke-Fix -Fix $fix -Context $ctx -StartStep 1
        $fix.NeedsNet = $true
        $null = Invoke-Fix -Fix $fix -Context $ctx
        Should -Invoke Start-Sleep -ModuleName FixRunner -Times 0
    }
    It 'on resume still offline after the wait, fails (not Skipped) when work already ran' {
        Mock Start-Sleep -ModuleName FixRunner { }
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { @{ NeedsReboot = $true } } }, @{ Name = 'b'; Run = { $script:ran.Add('b') } }) -Verify { @{ Passed = $false; Detail = 'No internet connection; the search could not run.' } }
        $fix.NeedsNet = $true
        $ctx = New-Ctx; $ctx.ResumeNetWaitSec = 0; $ctx.TestInternet = { $false }
        $prior = @([pscustomobject]@{ Name = 'a'; Status = 'Completed'; Detail = ''; RolledBack = $false; Seconds = 1 })
        $r = Invoke-Fix -Fix $fix -Context $ctx -StartStep 1 -PriorSteps $prior
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Be 'No internet connection after restart; the result could not be checked.'
        $r.ReportNote | Should -Match 'could not be checked'
        $r.ReportNote | Should -Not -Match '(?i)RepairKit|automat|script|winget'
        $script:ran.Count | Should -Be 0
        Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
        $text = & (Get-Module CustomerReport) { param($x) Get-CustomerStatusText $x } $r
        $text | Should -Not -Match '(?i)not performed'
    }
    It 'on resume offline with no completed earlier step, still reports no internet' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }, @{ Name = 'b'; Run = { } }) -Verify { @{ Passed = $false; Detail = 'offline' } }
        $fix.NeedsNet = $true
        $ctx = New-Ctx; $ctx.ResumeNetWaitSec = 0; $ctx.TestInternet = { $false }
        $r = Invoke-Fix -Fix $fix -Context $ctx -StartStep 1 -PriorSteps @([pscustomobject]@{ Name = 'a'; Status = 'Declined'; Detail = ''; RolledBack = $false; Seconds = 0 })
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'No internet connection.'
    }
    It 'records a step that returns Declined, skips Verify for it and goes on' {
        $script:verifies = 0
        $fix = New-Fix -Steps @(
            @{ Name = 'ask'; Run = { $script:ran.Add('ask'); @{ Declined = $true; Detail = 'Nothing was chosen.' } } },
            @{ Name = 'next'; Run = { $script:ran.Add('next') } }
        ) -Verify { $script:verifies++; @{ Passed = $true; Detail = 'ok' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Steps[0].Status | Should -Be 'Declined'
        $r.Steps[0].Detail | Should -Be 'Nothing was chosen.'
        @($script:ran) | Should -Be @('ask', 'next')
        $script:verifies | Should -Be 1
        $r.Status | Should -Be 'Fixed'
        @($script:logs | Where-Object { $_.status -eq 'Declined' -and $_.step -eq 'ask' }).Count | Should -Be 1
    }
    It 'finishes Skipped when the only step that ran returned Declined' {
        $fix = New-Fix -Steps @(@{ Name = 'ask'; Run = { @{ Declined = $true; NeedsReboot = $true } } }) -Verify { @{ Passed = $false; Detail = 'no' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Not approved by technician.'
        $r.Steps[0].Detail | Should -Be 'Not approved by technician.'
        $r.NextStep | Should -Be 0
    }
    It 'treats Declined = $false as a normal completed step' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { @{ Declined = $false } } }) -Verify { @{ Passed = $true; Detail = 'ok' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Steps[0].Status | Should -Be 'Completed'
        $r.Status | Should -Be 'Fixed'
    }
    It 'copies the last Verify Report to the result as ReportNote' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $false; Detail = 'd'; Report = 'Two updates could not be installed.' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.ReportNote | Should -Be 'Two updates could not be installed.'
        $fix2 = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $true; Detail = 'd'; Report = 'Display driver updates were not installed.' } }
        (Invoke-Fix -Fix $fix2 -Context (New-Ctx)).ReportNote | Should -Be 'Display driver updates were not installed.'
    }
    It 'adds no ReportNote when Verify has no Report or an empty one' {
        foreach ($vb in @({ @{ Passed = $true; Detail = 'd' } }, { @{ Passed = $true; Detail = 'd'; Report = '' } }, { @{ Passed = $true; Detail = 'd'; Report = $null } })) {
            $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify $vb
            $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
            $r.Status | Should -Be 'Fixed'
            $r.PSObject.Properties['ReportNote'] | Should -BeNullOrEmpty
        }
    }
    It 'on resume after a reboot on the last step, keeps the failing Verify detail and its Report' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $false; Detail = 'x'; Report = 'r' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep 1
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'x'
        $r.ReportNote | Should -Be 'r'
        $script:ran.Count | Should -Be 0
    }
    It 'treats a Detect that throws as Failed, never as Fixed' {
        $fix = New-Fix -Detect { throw 'wmi broken' } -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'wmi broken'
    }
    It 'on resume, a Verify that throws fails the fix and runs no steps' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { throw 'verify broke' }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep 1
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'Check failed'
        $script:ran.Count | Should -Be 0
    }
    It 'rejects a negative StartStep before any step can run' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $false; Detail = '' } }
        { Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep -1 } | Should -Throw -ExceptionType ([System.Management.Automation.ParameterBindingException])
        $script:ran.Count | Should -Be 0
    }
    It 'stops the ladder when a rollback fails, and does not run the next step' {
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $false; Errors = @('denied') } }
        $fix = New-Fix -Steps @(
            @{ Name = 'breaks'; Run = { $script:ran.Add('breaks'); throw 'boom' } },
            @{ Name = 'next'; Run = { $script:ran.Add('next') } }
        ) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'Rollback failed'
        $r.Steps[0].RolledBack | Should -BeFalse
        $r.Steps[0].Detail | Should -Match 'denied'
        @($script:ran) | Should -Be @('breaks')
    }
    It 'stops the ladder when Restore-Snapshot itself throws' {
        Mock Restore-Snapshot -ModuleName FixRunner { throw 'restore exploded' }
        $fix = New-Fix -Steps @(
            @{ Name = 'breaks'; Run = { $script:ran.Add('breaks'); throw 'boom' } },
            @{ Name = 'next'; Run = { $script:ran.Add('next') } }
        ) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'Rollback failed'
        @($script:ran) | Should -Be @('breaks')
    }
    It 'does not treat a Verify emitting two failing hashtables as Fixed' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify { 'noise'; @{ Passed = $false; Detail = 'first' }; @{ Passed = $false; Detail = 'second' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
    }
    It 'pauses for a reboot even when the step also writes stray output' {
        $fix = New-Fix -Steps @(
            @{ Name = 'reboot'; Run = { 'noise'; @{ NeedsReboot = $true } } },
            @{ Name = 'after'; Run = { $script:ran.Add('after') } }
        ) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'PendingReboot'
        $r.NextStep | Should -Be 1
        $script:ran.Count | Should -Be 0
    }
    It 'fails when Detect returns a non-hashtable' {
        $fix = New-Fix -Detect { 'yes' } -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Be 'Check failed: Detect returned an invalid result'
        $script:ran.Count | Should -Be 0
    }
    It 'does not run a step whose When returns a non-boolean' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; When = { 'yes' }; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $false; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Steps[0].Status | Should -Be 'Skipped'
        $script:ran.Count | Should -Be 0
    }
}
