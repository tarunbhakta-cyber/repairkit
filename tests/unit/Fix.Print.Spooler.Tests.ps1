BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Print.Spooler.ps1'))
    $script:spool = Join-Path $TestDrive 'PRINTERS'
    New-Item -ItemType Directory -Path $script:spool -Force | Out-Null
}
Describe 'Print.Spooler' {
    BeforeEach {
        Get-ChildItem $script:spool | Remove-Item -Force
        Mock Get-ItemProperty { [pscustomobject]@{ DefaultSpoolDirectory = $script:spool } } -ParameterFilter { $Path -like '*Control\Print\Printers*' }
    }
    It 'does not apply when the spooler is healthy and the queue is clear' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        (& $script:fix.Detect @{}).Applies | Should -BeFalse
    }
    It 'applies when the spooler is stopped' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Stopped'; StartType = 'Automatic' } }
        (& $script:fix.Detect @{}).Applies | Should -BeTrue
    }
    It 'applies when print jobs are stuck' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        $f = New-Item -ItemType File -Path (Join-Path $script:spool '00012.SPL')
        $f.LastWriteTime = (Get-Date).AddHours(-1)
        (& $script:fix.Detect @{}).Applies | Should -BeTrue
    }
    It 'does not apply when the spooler service does not exist' {
        Mock Get-Service { $null }
        (& $script:fix.Detect @{}).Applies | Should -BeFalse
    }
    It 'stops, clears only spool files, sets automatic start and starts' {
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Invoke-Tool { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        New-Item -ItemType File -Path (Join-Path $script:spool '1.SPL') | Out-Null
        New-Item -ItemType File -Path (Join-Path $script:spool '1.SHD') | Out-Null
        New-Item -ItemType File -Path (Join-Path $script:spool 'keep.txt') | Out-Null
        & $script:fix.Steps[0].Run @{}
        @((Get-ChildItem $script:spool).Name) | Should -Be @('keep.txt')
        Should -Invoke Invoke-Tool -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq 'config Spooler start= auto' }
        Should -Invoke Start-Service -Times 1
    }
    It 'throws when sc.exe fails so the engine rolls back' {
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Invoke-Tool { [pscustomobject]@{ ExitCode = 5; Output = 'Access is denied.'; TimedOut = $false } }
        { & $script:fix.Steps[0].Run @{} } | Should -Throw '*Access is denied*'
    }
    It 'verifies running, automatic and empty queue' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        (& $script:fix.Verify @{}).Passed | Should -BeTrue
    }
    Context 'spool directory value missing (falls back to the system default)' {
        BeforeEach {
            Mock Get-ChildItem { @() }
            Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        }
        It 'Detect and Verify do not throw when the key has no DefaultSpoolDirectory' {
            Mock Get-ItemProperty { [pscustomobject]@{ Other = 1 } } -ParameterFilter { $Path -like '*Control\Print\Printers*' }
            (& $script:fix.Detect @{}).Applies | Should -BeFalse
            (& $script:fix.Verify @{}).Passed | Should -BeTrue
            Should -Invoke Get-ChildItem -ParameterFilter { $LiteralPath -like '*System32\spool\PRINTERS' }
        }
        It 'Detect and Verify do not throw when the key is missing' {
            Mock Get-ItemProperty { $null } -ParameterFilter { $Path -like '*Control\Print\Printers*' }
            (& $script:fix.Detect @{}).Applies | Should -BeFalse
            (& $script:fix.Verify @{}).Passed | Should -BeTrue
        }
    }
}
