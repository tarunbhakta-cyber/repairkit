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
    It 'the display step allows display drivers for the rest of the run' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Drivers').allowDisplay | Should -BeTrue
        Should -Invoke Invoke-WuRound -ParameterFilter { $DriverFilter -eq 'Display' -and $Type -eq 'Driver' -and $Name -eq 'Update.Drivers' }
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Invoke-WuRound -ParameterFilter { $DriverFilter -eq 'All' }
    }
    It 'without the display step, other steps and Verify leave display drivers out' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'ok' } }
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
}
