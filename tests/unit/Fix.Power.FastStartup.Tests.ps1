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
