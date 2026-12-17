BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Update.Windows.ps1'))
    function Rec { param([string]$Id, [string]$Title) [pscustomobject]@{ Id = $Id; Title = $Title; KBs = @(); Categories = @('Security Updates'); BrowseOnly = $false; IsDownloaded = $true; RebootBehavior = 0; DriverClass = '' } }
}

Describe 'Update.Windows' {
    BeforeEach {
        $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null
        $script:ctx = @{ SessionDirectory = $script:d; TestInternet = { $true }; IncludeFeatureUpdates = $false }
        Mock Get-WuPolicyNote { '' }
    }
    It 'has 8 round steps and needs the internet' {
        @($script:fix.Steps).Count | Should -Be 8
        $script:fix.Steps[0].Name | Should -Be 'Install Windows updates (round 1)'
        $script:fix.Steps[7].Name | Should -Be 'Install Windows updates (round 8)'
        $script:fix.NeedsNet | Should -BeTrue; $script:fix.MayReboot | Should -BeTrue
    }
    It 'applies when updates are pending and lists them' {
        Mock Invoke-WuaWorker { @((Rec 'a' '2026-12 Cumulative Update'), (Rec 'p' 'Something Preview')) }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeTrue; $d.Why | Should -Match '1 Windows update\(s\) to install: 2026-12 Cumulative Update'
    }
    It 'does not apply when Windows is up to date, and adds the policy note' {
        Mock Invoke-WuaWorker { @() }
        Mock Get-WuPolicyNote { 'Windows Update is managed by a policy.' }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeFalse; $d.Why | Should -Match 'up to date'; $d.Why | Should -Match 'managed by a policy'
    }
    It 'applies offline without searching, so the engine reports no internet' {
        Mock Invoke-WuaWorker { throw 'should not search offline' }
        $script:ctx.TestInternet = { $false }
        (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
        Should -Invoke Invoke-WuaWorker -Times 0
    }
    It 'runs a round with the context feature-update choice' {
        Mock Invoke-WuRound { @{ NeedsReboot = $true; Installed = 1 } }
        $script:ctx.IncludeFeatureUpdates = $true
        $out = & $script:fix.Steps[0].Run $script:ctx
        $out.NeedsReboot | Should -BeTrue
        Should -Invoke Invoke-WuRound -ParameterFilter { $Name -eq 'Update.Windows' -and $Type -eq 'Software' -and $IncludeFeature -and $SessionDirectory -eq $script:d }
    }
    It 'skips later rounds once a round found nothing to do' {
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeTrue
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.done = $true
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeFalse
    }
    It 'verifies through update history' {
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'Installed 3 update(s).' } }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
        Should -Invoke Test-WuComplete -ParameterFilter { $Name -eq 'Update.Windows' -and $Type -eq 'Software' -and -not $IncludeFeature }
    }
}

Describe 'Labor and console wiring' {
    It 'has labor minutes for every round' {
        $l = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\labor-times.json') -Raw | ConvertFrom-Json
        foreach ($n in 1..8) { $l.fixes.'Update.Windows'."Install Windows updates (round $n)" | Should -BeGreaterThan 0 }
    }
    It 'imports the module and passes the new context keys' {
        $c = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\RepairKit-Console.ps1') -Raw
        $c | Should -Match "'WindowsUpdate'"
        $c | Should -Match "Mode = 'Repair'"
        $c | Should -Match 'IncludeFeatureUpdates = \$false'
        $c | Should -Match 'SessionStartedAt = '
    }
}
