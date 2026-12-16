BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Safety.psm1') -Force
    $script:plan = @(
        @{ Id = 'WU.Repair'; DiskHeavy = $true },
        @{ Id = 'Net.Reset'; DiskHeavy = $false }
    )
}

Describe 'Test-SafetyGate' {
    It 'allows everything when there are no flags' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @(); Bench = @() }) -Plan $script:plan
        $g.Allowed | Should -BeTrue
        @($g.LockedIds).Count | Should -Be 0
    }
    It 'blocks everything when flagged and no override is given' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @('SMART failing'); Bench = @() }) -Plan $script:plan
        $g.Allowed | Should -BeFalse
        $g.LockedIds | Should -Be @('WU.Repair', 'Net.Reset')
    }
    It 'with override, still locks disk-heavy fixes when the disk is failing' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @('SMART failing'); Bench = @() }) -OverrideReason 'customer approved, backup done' -Plan $script:plan
        $g.Allowed | Should -BeTrue
        $g.LockedIds | Should -Be @('WU.Repair')
    }
    It 'with override on a bench flag only, locks nothing' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @(); Bench = @('WHEA') }) -OverrideReason 'reason' -Plan $script:plan
        @($g.LockedIds).Count | Should -Be 0
    }
}

Describe 'New-SafetyRestorePoint' {
    It 'reports failure and restores the frequency setting' {
        Mock Enable-ComputerRestore -ModuleName Safety { }
        Mock Get-ItemProperty -ModuleName Safety { $null }
        Mock New-ItemProperty -ModuleName Safety { }
        Mock Remove-ItemProperty -ModuleName Safety { }
        Mock Checkpoint-Computer -ModuleName Safety { throw 'System Protection is off' }
        $r = New-SafetyRestorePoint -Description 'test'
        $r.Created | Should -BeFalse
        $r.Message | Should -Match 'System Protection'
        Should -Invoke Remove-ItemProperty -ModuleName Safety -Times 1
    }
    It 'reports success' {
        Mock Enable-ComputerRestore -ModuleName Safety { }
        Mock Get-ItemProperty -ModuleName Safety { [pscustomobject]@{ SystemRestorePointCreationFrequency = 1440 } }
        Mock New-ItemProperty -ModuleName Safety { }
        Mock Remove-ItemProperty -ModuleName Safety { }
        Mock Checkpoint-Computer -ModuleName Safety { }
        (New-SafetyRestorePoint -Description 'test').Created | Should -BeTrue
        Should -Invoke New-ItemProperty -ModuleName Safety -ParameterFilter { $Value -eq 1440 }
    }
}
