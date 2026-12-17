BeforeAll {
    $script:root = Join-Path $PSScriptRoot '..\..'
    Import-Module (Join-Path $script:root 'engine\Session.psm1') -Force
}

Describe 'Session and resume carry the cache folder' {
    It 'stores CacheRoot in session.json' {
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'out') -Ticket 'c' -CacheRoot 'E:\cache'
        (Get-Content -LiteralPath (Join-Path $s.Directory 'session.json') -Raw | ConvertFrom-Json).CacheRoot | Should -Be 'E:\cache'
    }
    It 'passes -CacheRoot on the resume task command line' {
        # Only Register-ScheduledTask is mocked; the builders run for real (in-memory objects only).
        Mock Register-ScheduledTask -ModuleName Session { }
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'out2') -Ticket 'c' -CacheRoot 'E:\'
        Register-ResumeTask -Session $s -LauncherPath 'C:\kit\RepairKit-Console.ps1'
        Should -Invoke Register-ScheduledTask -ModuleName Session -ParameterFilter { $Action.Arguments -match '-CacheRoot "E:\\\."' }
    }
}

Describe 'Console -RefreshCache' {
    It 'refreshes the cache offline and reports a tool that is not cached' {
        $cache = Join-Path $TestDrive 'cache'
        $probe = Join-Path $TestDrive 'probe.ps1'
        # Run the real console with Test-Internet skipped (offline) through the test-only switch.
        Set-Content -LiteralPath $probe -Encoding ASCII -Value @"
`$console = '$((Join-Path $script:root 'RepairKit-Console.ps1'))'
`$env:RK_TEST = '1'
& `$console -RefreshCache -CacheRoot '$cache' -OfflineForTest
exit `$LASTEXITCODE
"@
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $probe 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $out | Should -Match 'ms\.defender-defs'
        $out | Should -Match 'Not available'
        $out | Should -Match 'not available offline'
    }
    It 'prints a plain message and exits 1 when the cache folder cannot be used' {
        $blocker = 'C:\bad|name'
        $probe = Join-Path $TestDrive 'probe2.ps1'
        Set-Content -LiteralPath $probe -Encoding ASCII -Value @"
`$console = '$((Join-Path $script:root 'RepairKit-Console.ps1'))'
`$env:RK_TEST = '1'
& `$console -RefreshCache -CacheRoot '$blocker' -OfflineForTest
exit `$LASTEXITCODE
"@
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $probe 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $out | Should -Match 'Could not refresh the tool cache'
        $out | Should -Match 'administrator'
    }
}
