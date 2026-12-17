BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Update.Drivers.ps1'))
    function Rec { param([string]$Id, [string]$Title, [string]$Class) [pscustomobject]@{ Id = $Id; Title = $Title; KBs = @(); Categories = @('Drivers'); BrowseOnly = $false; IsDownloaded = $true; RebootBehavior = 0; DriverClass = $Class } }
}

Describe 'Update.Drivers' {
    BeforeEach {
        $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null
        $script:ctx = @{ SessionDirectory = $script:d; TestInternet = { $true }; Mode = 'Repair' }
        # Never reach the real Windows Update or registry from a test.
        Mock Get-WuPolicyNote { '' }
        Mock Invoke-WuaWorker { @() }
    }
    It 'has the display step first, both confirmed, then an unconfirmed second pass' {
        @($script:fix.Steps).Name | Should -Be @('Install display driver updates', 'Install driver updates', 'Install driver updates (second pass)')
        $script:fix.Steps[0].Confirm | Should -BeTrue; $script:fix.Steps[1].Confirm | Should -BeTrue
        $script:fix.Steps[2].ContainsKey('Confirm') | Should -BeFalse
    }
    It 'detects offered drivers and counts display ones' {
        Mock Invoke-WuaWorker { @((Rec 'n' 'Intel - Net' 'Net'), (Rec 'g' 'NVIDIA - Display' 'Display')) }
        $r = & $script:fix.Detect $script:ctx
        $r.Applies | Should -BeTrue; $r.Why | Should -Match '2 driver update\(s\)'; $r.Why | Should -Match '1 display'
        Should -Invoke Invoke-WuaWorker -ParameterFilter { $Type -eq 'Driver' }
    }
    It 'does not apply when no drivers are offered' {
        Mock Invoke-WuaWorker { @() }
        (& $script:fix.Detect $script:ctx).Applies | Should -BeFalse
    }
    It 'offers the display step only when display drivers exist and the mode allows it' {
        Mock Invoke-WuaWorker { @((Rec 'g' 'GPU' 'Display')) }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeTrue
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
        $script:ctx.VendorSuppliedDisplay = $false
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeTrue
        Mock Invoke-WuaWorker { @((Rec 'n' 'Net' 'Net')) }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
    }
    It 'the display step allows display drivers for the rest of the run, and all kinds once both are confirmed' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Drivers').allowDisplay | Should -BeTrue
        Should -Invoke Invoke-WuRound -ParameterFilter { $DriverFilter -eq 'Display' -and $Type -eq 'Driver' -and $Name -eq 'Update.Drivers' }
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Invoke-WuRound -Times 2 -ParameterFilter { $DriverFilter -eq 'Display' }
        & $script:fix.Steps[1].Run $script:ctx | Out-Null
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Drivers').allowNonDisplay | Should -BeTrue
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Invoke-WuRound -ParameterFilter { $DriverFilter -eq 'All' }
    }
    It 'without the display step, other steps and Verify leave display drivers out' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'ok' } }
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        & $script:fix.Steps[0].When $script:ctx | Out-Null
        & $script:fix.Steps[1].Run $script:ctx | Out-Null
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Invoke-WuRound -Times 2 -ParameterFilter { $DriverFilter -eq 'NonDisplay' }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
        Should -Invoke Test-WuComplete -ParameterFilter { $DriverFilter -eq 'NonDisplay' -and $Type -eq 'Driver' }
    }
    It 'has labor minutes for every step' {
        $l = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\labor-times.json') -Raw | ConvertFrom-Json
        foreach ($s in @($script:fix.Steps)) { $l.fixes.'Update.Drivers'.($s.Name) | Should -BeGreaterThan 0 }
    }
    It 'second pass is skipped when the tech confirmed neither kind' {
        (& $script:fix.Steps[2].When $script:ctx) | Should -BeFalse
    }
    It 'second pass uses only Display when only display was confirmed' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        (& $script:fix.Steps[2].When $script:ctx) | Should -BeTrue
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Invoke-WuRound -Times 2 -ParameterFilter { $DriverFilter -eq 'Display' }
        Should -Invoke Invoke-WuRound -Times 0 -ParameterFilter { $DriverFilter -eq 'All' }
    }
    It 'does not offer display drivers in NewPC with vendor display, even when only a display driver is offered' {
        Mock Invoke-WuaWorker { @((Rec 'g' 'GPU' 'Display')) }
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        (& $script:fix.Detect $script:ctx).Applies | Should -BeFalse
    }
    It 'lists every offered driver title' {
        Mock Invoke-WuaWorker { @(1..6 | ForEach-Object { Rec "id$_" "Drv $_" 'Net' }) }
        $r = & $script:fix.Detect $script:ctx
        $r.Why | Should -Match '6 driver update\(s\)'
        foreach ($n in 1..6) { $r.Why | Should -Match "Drv $n" }
    }
    It 'Verify says display drivers were not included when they were not allowed' {
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'ok' } }
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        & $script:fix.Steps[0].When $script:ctx | Out-Null
        $v = & $script:fix.Verify $script:ctx
        $v.Passed | Should -BeTrue
        $v.Detail | Should -Match 'Display drivers were not included\.'
    }
    It 'after only the display step, Verify keeps non-display drivers in scope' {
        Mock Invoke-WuaWorker { @((Rec 'g' 'GPU' 'Display')) }
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'ok' } }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeTrue
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
        Should -Invoke Test-WuComplete -ParameterFilter { $DriverFilter -eq 'All' -and $Type -eq 'Driver' }
    }
    It 'Verify drops a declined display kind and keeps non-display, with a note' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'ok' } }
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
        & $script:fix.Steps[1].Run $script:ctx | Out-Null
        $v = & $script:fix.Verify $script:ctx
        $v.Detail | Should -Match 'Display drivers were not included'
        Should -Invoke Test-WuComplete -ParameterFilter { $DriverFilter -eq 'NonDisplay' }
    }
    It 'Detect names the policy when the search fails, and adds it to Why' {
        Mock Get-WuPolicyNote { 'Windows Update is managed by a policy.' }
        Mock Invoke-WuaWorker { throw 'Windows Update error (Search): blocked (0x8024002E)' }
        { & $script:fix.Detect $script:ctx } | Should -Throw '*blocked (0x8024002E) Windows Update is managed by a policy.'
        Mock Invoke-WuaWorker { @() }
        (& $script:fix.Detect $script:ctx).Why | Should -Match 'No driver updates.*managed by a policy'
        Mock Invoke-WuaWorker { @((Rec 'n' 'Intel - Net' 'Net')) }
        (& $script:fix.Detect $script:ctx).Why | Should -Match 'Intel - Net.*managed by a policy'
    }
    It 'Precheck uses the shared update precondition' {
        Mock Test-WuPrecondition { @{ Ok = $false; Reason = 'Only 4 GB free on C:. Updates need at least 10 GB.' } }
        (& $script:fix.Precheck $script:ctx).Reason | Should -Match 'Only 4 GB free'
    }
    It 'Verify does not search while the internet is down' {
        Mock Test-WuComplete { throw 'should not search offline' }
        $script:ctx.TestInternet = { $false }
        $v = & $script:fix.Verify $script:ctx
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Be 'No internet connection; updates could not be checked.'
        Should -Invoke Test-WuComplete -Times 0
    }
    It 'Verify reports display driver updates left out, and carries the Test-WuComplete report' {
        Mock Test-WuComplete { @{ Passed = $false; Detail = 'd'; Report = 'Driver updates that could not be installed: Net.' } }
        Mock Invoke-WuaWorker { @((Rec 'g' 'NVIDIA - Display' 'Display')) }
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        & $script:fix.Steps[0].When $script:ctx | Out-Null
        (& $script:fix.Verify $script:ctx).Report | Should -Be 'Driver updates that could not be installed: Net. Display driver updates were not installed.'
    }
    It 'Verify does not mention display drivers to the customer when none are waiting' {
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'ok'; Report = '' } }
        Mock Invoke-WuaWorker { @((Rec 'n' 'Net' 'Net')) }
        & $script:fix.Steps[0].When $script:ctx | Out-Null
        $v = & $script:fix.Verify $script:ctx
        $v.Report | Should -Be ''
        $v.Detail | Should -Match 'Display drivers were not included'
    }
    It 'the second step records that non-display drivers were asked and always returns true' {
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeTrue
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Drivers').nonDisplayAsked | Should -BeTrue
    }
    It 'the display step records that display was considered even when it returns false' {
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Drivers').displayAsked | Should -BeTrue
    }
}
