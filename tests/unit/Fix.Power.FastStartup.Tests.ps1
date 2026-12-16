BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Power.FastStartup.ps1'))
}
Describe 'Power.FastStartup' {
    It 'applies when Fast Startup is on' {
        Mock Get-ItemProperty { [pscustomobject]@{ HiberbootEnabled = 1 } }
        (& $script:fix.Detect @{}).Applies | Should -BeTrue
    }
    It 'does not apply when Fast Startup is already off' {
        Mock Get-ItemProperty { [pscustomobject]@{ HiberbootEnabled = 0 } }
        (& $script:fix.Detect @{}).Applies | Should -BeFalse
    }
    It 'does not throw and does not apply when the value is missing from the key' {
        Mock Get-ItemProperty { [pscustomobject]@{ Other = 1 } }
        $r = & $script:fix.Detect @{}
        $r.Applies | Should -BeFalse
        $r.Why | Should -Not -BeNullOrEmpty
    }
    It 'does not throw and does not apply when the key is missing' {
        Mock Get-ItemProperty { $null }
        (& $script:fix.Detect @{}).Applies | Should -BeFalse
    }
    It 'fails verification with a readable detail when the value is missing' {
        Mock Get-ItemProperty { [pscustomobject]@{ Other = 1 } }
        $r = & $script:fix.Verify @{}
        $r.Passed | Should -BeFalse
        $r.Detail | Should -Match 'not set'
        Mock Get-ItemProperty { $null }
        (& $script:fix.Verify @{}).Passed | Should -BeFalse
    }
    It 'sets HiberbootEnabled to 0' {
        Mock Set-ItemProperty { }
        & $script:fix.Steps[0].Run @{}
        Should -Invoke Set-ItemProperty -Times 1 -ParameterFilter { $Name -eq 'HiberbootEnabled' -and $Value -eq 0 }
    }
    It 'verifies by reading the value back' {
        Mock Get-ItemProperty { [pscustomobject]@{ HiberbootEnabled = 0 } }
        (& $script:fix.Verify @{}).Passed | Should -BeTrue
    }
    It 'snapshots the registry value it changes' {
        $items = @(& $script:fix.Snapshot @{})
        $items[0].Type | Should -Be 'Registry'
        $items[0].Value | Should -Be 'HiberbootEnabled'
    }
    It 'is triggered by an unfinished shutdown finding' {
        'kp41-shutdown-hang' -match $script:fix.Triggers[0] | Should -BeTrue
    }
}
