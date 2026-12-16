BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Snapshot.psm1') -Force
    $script:key = "HKCU:\Software\RepairKitTest\$([guid]::NewGuid().ToString('N'))"
    New-Item -Path $script:key -Force | Out-Null
}
AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'File snapshot backup' {
    It 'throws when a File item cannot be backed up' {
        $src = Join-Path $TestDrive 'locked.txt'
        Set-Content -LiteralPath $src -Value 'x'
        $fs = [System.IO.File]::Open($src, 'Open', 'Read', 'None')
        try {
            { New-Snapshot -Directory $TestDrive -Name 'locked' -Items @(@{ Type = 'File'; Path = $src }) } | Should -Throw
        } finally { $fs.Dispose() }
    }
}

Describe 'Registry snapshot' {
    It 'restores a changed DWORD value' {
        New-ItemProperty -Path $script:key -Name 'Flag' -Value 1 -PropertyType DWord -Force | Out-Null
        $m = New-Snapshot -Directory $TestDrive -Name 'reg1' -Items @(@{ Type = 'Registry'; Path = $script:key; Value = 'Flag' })
        Set-ItemProperty -Path $script:key -Name 'Flag' -Value 0
        (Restore-Snapshot -ManifestPath $m).Success | Should -BeTrue
        (Get-ItemProperty -Path $script:key).Flag | Should -Be 1
    }
    It 'removes a value that did not exist before' {
        $m = New-Snapshot -Directory $TestDrive -Name 'reg2' -Items @(@{ Type = 'Registry'; Path = $script:key; Value = 'NewOne' })
        New-ItemProperty -Path $script:key -Name 'NewOne' -Value 'x' -PropertyType String -Force | Out-Null
        Restore-Snapshot -ManifestPath $m | Out-Null
        (Get-Item -Path $script:key).GetValueNames() | Should -Not -Contain 'NewOne'
    }
    It 'restores string, expandable and multi-string kinds' {
        New-ItemProperty -Path $script:key -Name 'S' -Value 'abc' -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $script:key -Name 'E' -Value '%windir%\x' -PropertyType ExpandString -Force | Out-Null
        New-ItemProperty -Path $script:key -Name 'M' -Value @('a', 'b') -PropertyType MultiString -Force | Out-Null
        $items = 'S', 'E', 'M' | ForEach-Object { @{ Type = 'Registry'; Path = $script:key; Value = $_ } }
        $m = New-Snapshot -Directory $TestDrive -Name 'reg3' -Items $items
        Remove-ItemProperty -Path $script:key -Name 'S', 'E', 'M'
        Restore-Snapshot -ManifestPath $m | Out-Null
        $k = Get-Item -Path $script:key
        $k.GetValue('S') | Should -Be 'abc'
        $k.GetValue('E', $null, 'DoNotExpandEnvironmentNames') | Should -Be '%windir%\x'
        $k.GetValueKind('E') | Should -Be 'ExpandString'
        @($k.GetValue('M')) | Should -Be @('a', 'b')
    }
    It 'reports a failed value removal instead of hiding it' {
        $m = New-Snapshot -Directory $TestDrive -Name 'reg4' -Items @(@{ Type = 'Registry'; Path = $script:key; Value = 'Doomed' })
        New-ItemProperty -Path $script:key -Name 'Doomed' -Value 'x' -PropertyType String -Force | Out-Null
        Mock Remove-ItemProperty -ModuleName Snapshot { param([string]$ErrorAction = 'Continue') Write-Error 'simulated denial' -ErrorAction $ErrorAction }
        $r = Restore-Snapshot -ManifestPath $m
        Remove-ItemProperty -Path $script:key -Name 'Doomed' -ErrorAction SilentlyContinue
        $r.Success | Should -BeFalse
        $r.Errors[0] | Should -Match 'simulated denial'
    }
}

Describe 'File snapshot' {
    It 'restores file content' {
        $f = Join-Path $TestDrive 'hosts.txt'
        Set-Content -LiteralPath $f -Value 'original'
        $m = New-Snapshot -Directory $TestDrive -Name 'file1' -Items @(@{ Type = 'File'; Path = $f })
        Set-Content -LiteralPath $f -Value 'changed'
        Restore-Snapshot -ManifestPath $m | Out-Null
        Get-Content -LiteralPath $f | Should -Be 'original'
    }
    It 'removes a file that did not exist before' {
        $f = Join-Path $TestDrive 'new.txt'
        $m = New-Snapshot -Directory $TestDrive -Name 'file2' -Items @(@{ Type = 'File'; Path = $f })
        Set-Content -LiteralPath $f -Value 'created'
        Restore-Snapshot -ManifestPath $m | Out-Null
        Test-Path -LiteralPath $f | Should -BeFalse
    }
    It 'reports failure when a file cannot be restored' {
        $f = Join-Path $TestDrive 'locked.txt'
        Set-Content -LiteralPath $f -Value 'original'
        $m = New-Snapshot -Directory $TestDrive -Name 'file3' -Items @(@{ Type = 'File'; Path = $f })
        Set-Content -LiteralPath $f -Value 'changed'
        $lock = [System.IO.File]::Open($f, 'Open', 'ReadWrite', 'None')
        try { $r = Restore-Snapshot -ManifestPath $m } finally { $lock.Close() }
        $r.Success | Should -BeFalse
        $r.Errors[0] | Should -Match ([regex]::Escape($f))
    }
    It 'never removes a directory found at a path recorded as absent' {
        $d = Join-Path $TestDrive 'dirpath'
        $m = New-Snapshot -Directory $TestDrive -Name 'file4' -Items @(@{ Type = 'File'; Path = $d })
        New-Item -ItemType Directory -Path $d | Out-Null
        Restore-Snapshot -ManifestPath $m | Out-Null
        Test-Path -LiteralPath $d -PathType Container | Should -BeTrue
    }
}

Describe 'Service snapshot' {
    It 'restores delayed-auto start and running state via sc.exe' {
        Mock Get-ItemProperty -ModuleName Snapshot { [pscustomobject]@{ Start = 2; DelayedAutostart = 1 } }
        Mock Get-Service -ModuleName Snapshot { [pscustomobject]@{ Name = 'FakeSvc'; Status = 'Running' } }
        Mock Invoke-Tool -ModuleName Snapshot { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false; Duration = [TimeSpan]::Zero } }
        Mock Start-Service -ModuleName Snapshot { }
        $m = New-Snapshot -Directory $TestDrive -Name 'svc1' -Items @(@{ Type = 'Service'; Name = 'FakeSvc' })
        (Restore-Snapshot -ManifestPath $m).Success | Should -BeTrue
        Should -Invoke Invoke-Tool -ModuleName Snapshot -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq 'config FakeSvc start= delayed-auto' }
        Should -Invoke Start-Service -ModuleName Snapshot -Times 1
    }
    It 'reports an error instead of throwing when sc.exe fails' {
        Mock Get-ItemProperty -ModuleName Snapshot { [pscustomobject]@{ Start = 4 } }
        Mock Get-Service -ModuleName Snapshot { [pscustomobject]@{ Name = 'FakeSvc'; Status = 'Stopped' } }
        Mock Invoke-Tool -ModuleName Snapshot { [pscustomobject]@{ ExitCode = 5; Output = 'Access is denied.'; TimedOut = $false; Duration = [TimeSpan]::Zero } }
        Mock Stop-Service -ModuleName Snapshot { }
        $m = New-Snapshot -Directory $TestDrive -Name 'svc2' -Items @(@{ Type = 'Service'; Name = 'FakeSvc' })
        $r = Restore-Snapshot -ManifestPath $m
        $r.Success | Should -BeFalse
        $r.Errors[0] | Should -Match 'Access is denied'
    }
}
