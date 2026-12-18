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
        { Test-FixDefinition -Fix $f } | Should -Throw "*Id 'bad id' must look like*"
    }
    It 'rejects an id with a trailing newline' {
        $f = New-MinimalFix "A.One`n"
        { Test-FixDefinition -Fix $f } | Should -Throw '*must look like*'
    }
    It 'rejects a bad risk value' {
        $f = New-MinimalFix 'A.One'; $f.Risk = 'Scary'
        { Test-FixDefinition -Fix $f } | Should -Throw '*Risk must be*'
    }
    It 'rejects a lowercase risk value' {
        $f = New-MinimalFix 'A.One'; $f.Risk = 'low'
        { Test-FixDefinition -Fix $f } | Should -Throw '*Risk must be*'
    }
    It 'rejects a missing Verify' {
        $f = New-MinimalFix 'A.One'; $f.Remove('Verify')
        { Test-FixDefinition -Fix $f } | Should -Throw "*'Verify' must be a scriptblock*"
    }
    It 'rejects a step without Run' {
        $f = New-MinimalFix 'A.One'; $f.Steps = @(@{ Name = 'x' })
        { Test-FixDefinition -Fix $f } | Should -Throw '*missing Run*'
    }
    It 'rejects NeedsNet given as a string' {
        $f = New-MinimalFix 'A.One'; $f.NeedsNet = 'yes'
        { Test-FixDefinition -Fix $f } | Should -Throw "*'NeedsNet' must be a boolean*"
    }
    It 'rejects MaxMinutes of zero' {
        $f = New-MinimalFix 'A.One'; $f.MaxMinutes = 0
        { Test-FixDefinition -Fix $f } | Should -Throw "*'MaxMinutes' must be a positive integer*"
    }
    It 'rejects a step Name that is not a string' {
        $f = New-MinimalFix 'A.One'; $f.Steps = @(@{ Name = 5; Run = { } })
        { Test-FixDefinition -Fix $f } | Should -Throw '*Name must be a non-empty string*'
    }
    It 'rejects Confirm given as a string' {
        $f = New-MinimalFix 'A.One'; $f.Steps = @(@{ Name = 'x'; Run = { }; Confirm = 'true' })
        { Test-FixDefinition -Fix $f } | Should -Throw '*Confirm must be a boolean*'
    }
    It 'rejects Preparatory given as a string and accepts a boolean' {
        $f = New-MinimalFix 'A.One'; $f.Steps = @(@{ Name = 'x'; Run = { }; Preparatory = 'yes' })
        { Test-FixDefinition -Fix $f } | Should -Throw '*Preparatory must be a boolean*'
        $f = New-MinimalFix 'A.One'; $f.Steps = @(@{ Name = 'x'; Run = { }; Preparatory = $true })
        { Test-FixDefinition -Fix $f } | Should -Not -Throw
    }
    It 'rejects a trigger that is not a valid regex' {
        $f = New-MinimalFix 'A.One' -Triggers @('(')
        { Test-FixDefinition -Fix $f } | Should -Throw '*is not a valid regex*'
    }
}

Describe 'Get-FixLibrary' {
    It 'loads the fixture fix' {
        $lib = @(Get-FixLibrary -Path (Join-Path $PSScriptRoot '..\fixtures\fixes'))
        @($lib).Count | Should -Be 1
        $lib[0].Id | Should -Be 'Test.One'
    }
    It 'returns a flat array of one for the one-file fixture' {
        @(Get-FixLibrary -Path (Join-Path $PSScriptRoot '..\fixtures\fixes')).Count | Should -Be 1
    }
    It 'rejects a file whose name does not match its Id' {
        $dir = Join-Path $TestDrive 'lib'; New-Item -ItemType Directory $dir | Out-Null
        Copy-Item (Join-Path $PSScriptRoot '..\fixtures\fixes\Test.One.ps1') (Join-Path $dir 'Wrong.Name.ps1')
        { Get-FixLibrary -Path $dir } | Should -Throw '*Wrong.Name.ps1 must be named Test.One.ps1*'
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
        $ids = @((Resolve-FixPlan -Library $script:lib -SelectedIds 'WU.Repair') | ForEach-Object { $_.Id })
        $ids | Should -Be @('WU.Repair')
    }
    It 'returns a flat array of one for one id' {
        $plan = @(Resolve-FixPlan -Library $script:lib -SelectedIds 'WU.Repair')
        $plan.Count | Should -Be 1
        $plan[0].Id | Should -Be 'WU.Repair'
    }
    It 'returns nothing and does not throw for empty ids' {
        { $script:plan = @(Resolve-FixPlan -Library $script:lib -SelectedIds @()) } | Should -Not -Throw
        $script:plan.Count | Should -Be 0
    }
    It 'throws on an unknown id' {
        { Resolve-FixPlan -Library $script:lib -SelectedIds 'No.Such' } | Should -Throw "*Unknown fix id 'No.Such'*"
    }
    It 'throws on a cycle' {
        $cyc = @((Test-FixDefinition (New-MinimalFix 'A.A' -DependsOn @('B.B'))), (Test-FixDefinition (New-MinimalFix 'B.B' -DependsOn @('A.A'))))
        { Resolve-FixPlan -Library $cyc -SelectedIds 'A.A', 'B.B' } | Should -Throw '*cycle*'
    }
}

Describe 'Get-RecommendedFixIds' {
    BeforeAll {
        $script:recLib = @(
            (Test-FixDefinition (New-MinimalFix 'Power.FastStartup' -Triggers @('^kp41-shutdown-hang$'))),
            (Test-FixDefinition (New-MinimalFix 'WU.Repair' -Triggers @('^wu-KB\d+$', '^dism-corrupt$')))
        )
    }
    It 'matches triggers against finding keys' {
        $ids = Get-RecommendedFixIds -Library $script:recLib -FindingKeys @('wu-KB5135566', 'tdr')
        $ids | Should -Be @('WU.Repair')
    }
    It 'returns a flat array of one for a single match' {
        $r = @(Get-RecommendedFixIds -Library $script:recLib -FindingKeys @('wu-KB5135566'))
        $r.Count | Should -Be 1
        $r[0] | Should -Be 'WU.Repair'
    }
    It 'returns nothing and does not throw with no finding keys' {
        $r = @(Get-RecommendedFixIds -Library $script:recLib -FindingKeys @())
        $r.Count | Should -Be 0
    }
    It 'returns nothing and does not throw with an empty library' {
        $r = @(Get-RecommendedFixIds -Library @() -FindingKeys @('wu-KB5135566'))
        $r.Count | Should -Be 0
    }
}

Describe 'Fix scriptblocks loaded by Get-FixLibrary' {
    It 'find Invoke-Tool with only FixLibrary imported' {
        $dir = Join-Path $TestDrive 'scope'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'Scope.Probe.ps1') -Encoding ASCII -Value @'
@{
    Id = 'Scope.Probe'; Title = 'Probe'; Summary = 's'; Area = 'A'; Risk = 'Low'
    Detect = { @{ Applies = [bool](Get-Command Invoke-Tool -ErrorAction SilentlyContinue); Why = '' } }
    Steps = @(@{ Name = 'x'; Run = { } })
    Verify = { @{ Passed = $true; Detail = '' } }
}
'@
        $lib = Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1'
        $cmd = "Import-Module '$lib'; `$f = @(Get-FixLibrary -Path '$dir'); [string](& `$f[0].Detect @{}).Applies; [string][bool](Get-Module Common)"
        $out = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -Command $cmd)
        $out[0] | Should -Be 'True'
        # Common is not imported into the caller's (global) scope, only into FixLibrary's.
        $out[1] | Should -Be 'False'
    }
}
