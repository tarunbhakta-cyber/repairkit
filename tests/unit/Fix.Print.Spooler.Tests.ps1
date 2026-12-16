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
    Context 'bounded restart' {
        BeforeEach {
            # Short deadline and poll so stuck cases finish fast. Status follows the sc.exe/taskkill calls.
            $script:ctx = @{ ServiceWaitMs = 200; ServicePollMs = 10 }
            $script:svcState = 'Running'
            $script:stopTo = 'Stopped'
            $script:killTo = 'Stopped'
            $script:startTo = 'Running'
            $script:scExit = 0
            Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = $script:svcState; StartType = 'Automatic' } }
            Mock Invoke-Tool {
                $a = @($ArgumentList) -join ' '
                if ($FilePath -eq 'taskkill.exe') { $script:svcState = $script:killTo }
                elseif ($a -eq 'stop Spooler') { $script:svcState = $script:stopTo }
                elseif ($a -eq 'start Spooler') { $script:svcState = $script:startTo }
                elseif ($a -like 'config*') { return [pscustomobject]@{ ExitCode = $script:scExit; Output = 'Access is denied.'; TimedOut = $false } }
                [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false }
            }
            Mock Stop-Service { throw 'unbounded Stop-Service must not be used' }
            Mock Start-Service { throw 'unbounded Start-Service must not be used' }
        }
        It 'stops, clears only spool files, sets automatic start and starts' {
            New-Item -ItemType File -Path (Join-Path $script:spool '1.SPL') | Out-Null
            New-Item -ItemType File -Path (Join-Path $script:spool '1.SHD') | Out-Null
            New-Item -ItemType File -Path (Join-Path $script:spool 'keep.txt') | Out-Null
            & $script:fix.Steps[0].Run $script:ctx
            @((Get-ChildItem $script:spool).Name) | Should -Be @('keep.txt')
            Should -Invoke Invoke-Tool -Times 1 -ParameterFilter { $FilePath -eq 'sc.exe' -and ($ArgumentList -join ' ') -eq 'stop Spooler' }
            Should -Invoke Invoke-Tool -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq 'config Spooler start= auto' }
            Should -Invoke Invoke-Tool -Times 1 -ParameterFilter { $FilePath -eq 'sc.exe' -and ($ArgumentList -join ' ') -eq 'start Spooler' }
            Should -Invoke Invoke-Tool -Times 0 -ParameterFilter { $FilePath -eq 'taskkill.exe' }
            Should -Invoke Invoke-Tool -ParameterFilter { $TimeoutSec -le 0 -or $TimeoutSec -gt 60 } -Times 0
            $script:svcState | Should -Be 'Running'
        }
        It 'throws when sc.exe config fails so the engine rolls back' {
            $script:scExit = 5
            { & $script:fix.Steps[0].Run $script:ctx } | Should -Throw '*Access is denied*'
        }
        It 'ends spoolsv.exe when the spooler is stuck in StopPending, then continues' {
            $script:stopTo = 'StopPending'
            New-Item -ItemType File -Path (Join-Path $script:spool '2.SPL') | Out-Null
            & $script:fix.Steps[0].Run $script:ctx
            Should -Invoke Invoke-Tool -Times 1 -ParameterFilter { $FilePath -eq 'taskkill.exe' -and ($ArgumentList -join ' ') -eq '/F /IM spoolsv.exe' }
            Test-Path (Join-Path $script:spool '2.SPL') | Should -BeFalse
            $script:svcState | Should -Be 'Running'
        }
        It 'throws without clearing files when the spooler is still not stopped after taskkill' {
            $script:stopTo = 'StopPending'; $script:killTo = 'StopPending'
            New-Item -ItemType File -Path (Join-Path $script:spool '3.SPL') | Out-Null
            $sw = [Diagnostics.Stopwatch]::StartNew()
            { & $script:fix.Steps[0].Run $script:ctx } | Should -Throw '*did not stop*'
            $sw.Elapsed.TotalSeconds | Should -BeLessThan 5
            Test-Path (Join-Path $script:spool '3.SPL') | Should -BeTrue
            Should -Invoke Invoke-Tool -Times 0 -ParameterFilter { ($ArgumentList -join ' ') -eq 'start Spooler' }
        }
        It 'throws when the spooler is not Running by the deadline after start' {
            $script:startTo = 'StartPending'
            { & $script:fix.Steps[0].Run $script:ctx } | Should -Throw '*did not start*'
        }
    }
    It 'verifies running, automatic and empty queue' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        (& $script:fix.Verify @{}).Passed | Should -BeTrue
    }
    It 'Verify fails with a readable detail when the service is missing' {
        Mock Get-Service { $null }
        $v = & $script:fix.Verify @{}
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'not found'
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
