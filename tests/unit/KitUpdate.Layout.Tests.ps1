BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    function New-FakeVersion {
        param($Layout, [string]$Version)
        $d = Join-Path $Layout.Versions $Version
        New-Item -ItemType Directory -Path $d -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $d 'RepairKit-Console.ps1') -Value '# fake' -Encoding ASCII
        $d
    }
    function New-FakeSession {
        param([string]$OutputRoot, [string]$Name, [string]$State, [string]$KitVersion, [string]$StartedAt)
        $d = Join-Path $OutputRoot $Name
        New-Item -ItemType Directory -Path $d -Force | Out-Null
        $o = [ordered]@{ State = $State; StartedAt = $StartedAt }
        if ($KitVersion) { $o.KitVersion = $KitVersion }
        ($o | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
    }
}

Describe 'Get-KitLayout' {
    It 'derives every folder from the root' {
        $l = Get-KitLayout -Root (Join-Path $TestDrive 'stick')
        $l.Kit | Should -Be (Join-Path $TestDrive 'stick\kit')
        $l.Launcher | Should -Be (Join-Path $TestDrive 'stick\kit\launcher')
        $l.LauncherNew | Should -Be (Join-Path $TestDrive 'stick\kit\launcher.new')
        $l.Versions | Should -Be (Join-Path $TestDrive 'stick\kit\versions')
        $l.Current | Should -Be (Join-Path $TestDrive 'stick\kit\current.txt')
        $l.Hold | Should -Be (Join-Path $TestDrive 'stick\kit\hold.txt')
        $l.Staging | Should -Be (Join-Path $TestDrive 'stick\kit\staging')
        $l.Config | Should -Be (Join-Path $TestDrive 'stick\config')
        $l.Output | Should -Be (Join-Path $TestDrive 'stick\output')
    }
    It 'handles a drive root with a trailing backslash' {
        (Get-KitLayout -Root 'E:\').Kit | Should -Be 'E:\kit'
    }
}

Describe 'Version pointer' {
    BeforeEach {
        $script:l = Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString()))
        New-Item -ItemType Directory -Path $script:l.Versions -Force | Out-Null
    }
    It 'parses only major.minor.patch' {
        ConvertTo-KitVersion '1.2.3' | Should -Be ([version]'1.2.3')
        ConvertTo-KitVersion '1.2' | Should -BeNullOrEmpty
        ConvertTo-KitVersion 'v1.2.3' | Should -BeNullOrEmpty
        ConvertTo-KitVersion '' | Should -BeNullOrEmpty
    }
    It 'lists installed versions newest first, ignoring folders without a console' {
        New-FakeVersion $script:l '1.2.0' | Out-Null
        New-FakeVersion $script:l '1.10.0' | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:l.Versions '2.0.0') | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:l.Versions 'junk') | Out-Null
        @(Get-InstalledKitVersions -Layout $script:l) | Should -Be @('1.10.0', '1.2.0')
    }
    It 'switches and reads current.txt' {
        New-FakeVersion $script:l '1.0.0' | Out-Null
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.0.0'
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.0.0'
        Set-CurrentKitVersion -Layout $script:l -Version '1.1.0'
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.1.0'
        Test-Path -LiteralPath ($script:l.Current + '.tmp') | Should -BeFalse
        Test-Path -LiteralPath ($script:l.Current + '.bak') | Should -BeFalse
    }
    It 'refuses to point at a version that is not installed' {
        { Set-CurrentKitVersion -Layout $script:l -Version '9.9.9' } | Should -Throw '*not installed*'
    }
    It 'falls back to current.txt.tmp, then the newest installed version' {
        New-FakeVersion $script:l '1.0.0' | Out-Null
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-Content -LiteralPath ($script:l.Current + '.tmp') -Value '1.0.0' -Encoding ASCII
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.0.0'
        Remove-Item -LiteralPath ($script:l.Current + '.tmp')
        Set-Content -LiteralPath $script:l.Current -Value 'garbage' -Encoding ASCII
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.1.0'
    }
    It 'returns null when nothing is installed' {
        Get-CurrentKitVersion -Layout $script:l | Should -BeNullOrEmpty
    }
    It 'keeps, sets and clears a hold' {
        Get-KitHold -Layout $script:l | Should -BeNullOrEmpty
        Set-KitHold -Layout $script:l -Version '1.1.0'
        Get-KitHold -Layout $script:l | Should -Be '1.1.0'
        Clear-KitHold -Layout $script:l
        Get-KitHold -Layout $script:l | Should -BeNullOrEmpty
    }
    It 'removes old versions but keeps current and the keep list' {
        foreach ($v in '1.0.0', '1.1.0', '1.2.0') { New-FakeVersion $script:l $v | Out-Null }
        New-Item -ItemType Directory -Path (Join-Path $script:l.Versions '1.3.0.tmp') | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.2.0'
        Remove-OldKitVersions -Layout $script:l -Keep @('1.1.0')
        @(Get-ChildItem -LiteralPath $script:l.Versions -Directory | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('1.1.0', '1.2.0')
    }
    It 'empties and recreates staging' {
        New-Item -ItemType Directory -Path $script:l.Staging -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:l.Staging 'x.zip') -Value 'x'
        Clear-KitStaging -Layout $script:l
        Test-Path -LiteralPath $script:l.Staging | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:l.Staging).Count | Should -Be 0
    }
}

Describe 'Writable media' {
    It 'is writable for a normal folder' { Test-KitWritable -Path $TestDrive | Should -BeTrue }
    It 'is not writable for a missing folder' { Test-KitWritable -Path (Join-Path $TestDrive 'nope') | Should -BeFalse }
    It 'leaves no probe files behind' {
        Test-KitWritable -Path $TestDrive | Out-Null
        @(Get-ChildItem -LiteralPath $TestDrive -Force -Filter '.rk-write-test-*').Count | Should -Be 0
    }
}

Describe 'Pending sessions and the version to run' {
    BeforeEach {
        $script:l = Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString()))
        New-Item -ItemType Directory -Path $script:l.Versions, $script:l.Output -Force | Out-Null
    }
    It 'returns null with no unfinished session' {
        New-FakeSession $script:l.Output 'a' 'Completed' '1.0.0' '2026-12-17T10:00:00'
        Get-PendingSessionVersion -OutputRoot $script:l.Output | Should -BeNullOrEmpty
        Get-PendingSessionVersion -OutputRoot (Join-Path $TestDrive 'missing') | Should -BeNullOrEmpty
    }
    It 'returns the newest Running or PendingReboot session' {
        New-FakeSession $script:l.Output 'a' 'Running' '1.0.0' '2026-12-17T10:00:00'
        New-FakeSession $script:l.Output 'b' 'PendingReboot' '1.1.0' '2026-12-17T11:00:00'
        $p = Get-PendingSessionVersion -OutputRoot $script:l.Output
        $p.KitVersion | Should -Be '1.1.0'
        $p.Directory | Should -Be (Join-Path $script:l.Output 'b')
    }
    It 'reports an empty KitVersion for sessions from before versioning' {
        New-FakeSession $script:l.Output 'a' 'Running' $null '2026-12-17T10:00:00'
        (Get-PendingSessionVersion -OutputRoot $script:l.Output).KitVersion | Should -Be ''
    }
    It 'skips unreadable session files' {
        $d = Join-Path $script:l.Output 'bad'; New-Item -ItemType Directory -Path $d | Out-Null
        Set-Content -LiteralPath (Join-Path $d 'session.json') -Value '{not json' -Encoding ASCII
        Get-PendingSessionVersion -OutputRoot $script:l.Output | Should -BeNullOrEmpty
    }
    It 'runs the version of an unfinished session when it is installed' {
        New-FakeVersion $script:l '1.0.0' | Out-Null
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.1.0'
        New-FakeSession $script:l.Output 'a' 'PendingReboot' '1.0.0' '2026-12-17T10:00:00'
        $r = Resolve-RunVersion -Layout $script:l -OutputRoot $script:l.Output
        $r.Version | Should -Be '1.0.0'
        $r.Path | Should -Be (Join-Path $script:l.Versions '1.0.0')
        $r.Reason | Should -Match 'unfinished session'
    }
    It 'runs current otherwise, and null when nothing is installed' {
        (Resolve-RunVersion -Layout $script:l -OutputRoot $script:l.Output).Version | Should -BeNullOrEmpty
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.1.0'
        (Resolve-RunVersion -Layout $script:l -OutputRoot $script:l.Output).Version | Should -Be '1.1.0'
    }
}
