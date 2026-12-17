Describe 'Kit version identity' {
    BeforeAll {
        $script:root = Join-Path $PSScriptRoot '..\..'
        Import-Module (Join-Path $script:root 'engine\Session.psm1') -Force
        Remove-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Recurse -Force -ErrorAction SilentlyContinue
    }
    AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

    It 'has a VERSION file with major.minor.patch' {
        (Get-Content -LiteralPath (Join-Path $script:root 'VERSION') -Raw).Trim() | Should -Match '^\d+\.\d+\.\d+$'
    }
    It 'records the kit version in session.json' {
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'a') -Ticket 'kv' -KitVersion '1.2.3'
        $s.KitVersion | Should -Be '1.2.3'
        (Get-Content -LiteralPath (Join-Path $s.Directory 'session.json') -Raw | ConvertFrom-Json).KitVersion | Should -Be '1.2.3'
    }
    It 'the console stamps sessions with the VERSION file' {
        $out = Join-Path $TestDrive 'out'; $reports = Join-Path $TestDrive 'reports'
        New-Item -ItemType Directory -Path $reports -Force | Out-Null
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $fixtures = Join-Path $PSScriptRoot '..\fixtures\fixes'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -Ticket 'KV' -Scan None -Fix 'Test.One' -Yes -SkipRestorePoint -NoAdminCheck -FixesPath $fixtures -OutputRoot $out -ReportFolder $reports | Out-Null
        $LASTEXITCODE | Should -Be 0
        $dir = (Get-ChildItem -LiteralPath $out -Directory | Select-Object -First 1).FullName
        $session = Get-Content -LiteralPath (Join-Path $dir 'session.json') -Raw | ConvertFrom-Json
        $session.KitVersion | Should -Be ((Get-Content -LiteralPath (Join-Path $script:root 'VERSION') -Raw).Trim())
    }
}
