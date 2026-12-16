BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    function New-MinimalFix([string]$Id, [string[]]$DependsOn = @(), [string[]]$Triggers = @()) {
        @{
            Id = $Id; Title = "T $Id"; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'step'; Run = { } })
            Verify = { @{ Passed = $true; Detail = '' } }
            DependsOn = $DependsOn; Triggers = $Triggers
        }
    }
}

Describe 'Test-FixDefinition' {
    It 'fills defaults' {
        $f = Test-FixDefinition -Fix (New-MinimalFix 'A.One')
        $f.NeedsNet | Should -BeFalse
        $f.DiskHeavy | Should -BeFalse
        $f.MaxMinutes | Should -Be 30
    }
    It 'rejects a bad id' {
        $f = New-MinimalFix 'bad id'
        { Test-FixDefinition -Fix $f } | Should -Throw '*Id*'
    }
    It 'rejects a bad risk value' {
        $f = New-MinimalFix 'A.One'; $f.Risk = 'Scary'
        { Test-FixDefinition -Fix $f } | Should -Throw '*Risk*'
    }
    It 'rejects a missing Verify' {
        $f = New-MinimalFix 'A.One'; $f.Remove('Verify')
        { Test-FixDefinition -Fix $f } | Should -Throw '*Verify*'
    }
    It 'rejects a step without Run' {
        $f = New-MinimalFix 'A.One'; $f.Steps = @(@{ Name = 'x' })
        { Test-FixDefinition -Fix $f } | Should -Throw '*Run*'
    }
}

Describe 'Get-FixLibrary' {
    It 'loads the fixture fix' {
        $lib = Get-FixLibrary -Path (Join-Path $PSScriptRoot '..\fixtures\fixes')
        @($lib).Count | Should -Be 1
        $lib[0].Id | Should -Be 'Test.One'
    }
    It 'rejects a file whose name does not match its Id' {
        $dir = Join-Path $TestDrive 'lib'; New-Item -ItemType Directory $dir | Out-Null
        Copy-Item (Join-Path $PSScriptRoot '..\fixtures\fixes\Test.One.ps1') (Join-Path $dir 'Wrong.Name.ps1')
        { Get-FixLibrary -Path $dir } | Should -Throw '*Wrong.Name*'
    }
}

Describe 'Resolve-FixPlan' {
    BeforeAll {
        $script:lib = @(
            (Test-FixDefinition (New-MinimalFix 'WU.Repair' -DependsOn @('Net.Reset', 'Time.Sync'))),
            (Test-FixDefinition (New-MinimalFix 'Time.Sync' -DependsOn @('Net.Reset'))),
            (Test-FixDefinition (New-MinimalFix 'Net.Reset')),
            (Test-FixDefinition (New-MinimalFix 'Print.Spooler'))
        )
    }
    It 'orders dependencies first' {
        $ids = (Resolve-FixPlan -Library $script:lib -SelectedIds 'WU.Repair', 'Print.Spooler', 'Net.Reset', 'Time.Sync') | ForEach-Object { $_.Id }
        [array]::IndexOf($ids, 'Net.Reset') | Should -BeLessThan ([array]::IndexOf($ids, 'Time.Sync'))
        [array]::IndexOf($ids, 'Time.Sync') | Should -BeLessThan ([array]::IndexOf($ids, 'WU.Repair'))
        $ids.Count | Should -Be 4
    }
    It 'does not add unselected dependencies' {
        $ids = (Resolve-FixPlan -Library $script:lib -SelectedIds 'WU.Repair') | ForEach-Object { $_.Id }
        $ids | Should -Be @('WU.Repair')
    }
    It 'throws on an unknown id' {
        { Resolve-FixPlan -Library $script:lib -SelectedIds 'No.Such' } | Should -Throw '*No.Such*'
    }
    It 'throws on a cycle' {
        $cyc = @((Test-FixDefinition (New-MinimalFix 'A.A' -DependsOn @('B.B'))), (Test-FixDefinition (New-MinimalFix 'B.B' -DependsOn @('A.A'))))
        { Resolve-FixPlan -Library $cyc -SelectedIds 'A.A', 'B.B' } | Should -Throw '*cycle*'
    }
}

Describe 'Get-RecommendedFixIds' {
    It 'matches triggers against finding keys' {
        $lib = @(
            (Test-FixDefinition (New-MinimalFix 'Power.FastStartup' -Triggers @('^kp41-shutdown-hang$'))),
            (Test-FixDefinition (New-MinimalFix 'WU.Repair' -Triggers @('^wu-KB\d+$', '^dism-corrupt$')))
        )
        $ids = Get-RecommendedFixIds -Library $lib -FindingKeys @('wu-KB5135566', 'tdr')
        $ids | Should -Be @('WU.Repair')
    }
}
