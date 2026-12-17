BeforeAll {
    $script:oldRkTest = $env:RK_TEST
    $env:RK_TEST = '1'
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    $script:key = New-ReleaseKey -KeySize 2048
    $script:r100 = New-TestRelease -Version '1.0.0' -OutDir (Join-Path $TestDrive 'r100') -Key $script:key
    $script:r101 = New-TestRelease -Version '1.0.1' -OutDir (Join-Path $TestDrive 'r101') -Key $script:key
    $script:pub = Join-Path $script:r100.OutDir 'test-release-key.xml'
    $script:maker = Join-Path $PSScriptRoot '..\..\launcher\New-RepairKitStick.ps1'
    function New-Stick {
        param([string]$Name, [string]$Source = $script:r100.OutDir)
        $t = Join-Path $TestDrive $Name
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:maker -Target $t -Source $Source -PublicKeyPath $script:pub | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "New-RepairKitStick failed with $LASTEXITCODE" }
        $t
    }
    function Set-StickSource { param([string]$Stick, [string]$Source)
        $p = Join-Path $Stick 'config\settings.json'
        ([ordered]@{ updateSource = $Source } | ConvertTo-Json) | Set-Content -LiteralPath $p -Encoding ASCII }
    function Invoke-Launcher { param([string]$Stick, [string[]]$Arguments)
        $l = Join-Path $Stick 'kit\launcher\Start-RepairKit.ps1'
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $l @Arguments 2>&1
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String) } }
}

Describe 'New-RepairKitStick' {
    It 'lays out a working stick from an update source' {
        $s = New-Stick 'stick1'
        Test-Path -LiteralPath (Join-Path $s 'RepairKit.cmd') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\Start-RepairKit.ps1') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\verified') | Should -BeFalse
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
        Test-Path -LiteralPath (Join-Path $s 'config\labor-times.json') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $s 'config\settings.json') -Raw | ConvertFrom-Json).updateSource | Should -Be $script:r100.OutDir
        foreach ($d in 'cache', 'tools', 'output') { Test-Path -LiteralPath (Join-Path $s $d) | Should -BeTrue }
    }
    It 'keeps existing config files' {
        $s = New-Stick 'stick2'
        Set-Content -LiteralPath (Join-Path $s 'config\labor-times.json') -Value '{"custom":true}' -Encoding ASCII
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:maker -Target $s -Source $script:r100.OutDir -PublicKeyPath $script:pub | Out-Null
        (Get-Content -LiteralPath (Join-Path $s 'config\labor-times.json') -Raw) | Should -Match 'custom'
    }
}

Describe 'Start-RepairKit' {
    It 'updates at startup, then runs the new version' {
        $s = New-Stick 'up1'
        Set-StickSource $s $script:r101.OutDir
        $r = Invoke-Launcher $s @('-ListFixes')
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'Updated RepairKit 1.0.0 -> 1.0.1'
        $r.Text | Should -Match 'Print\.Spooler'
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.1'
    }
    It 'creates the stick cache folder and passes -CacheRoot to the console' {
        $s = New-Stick 'cache1'
        Remove-Item -LiteralPath (Join-Path $s 'cache') -Recurse -Force -ErrorAction SilentlyContinue
        $r = Invoke-Launcher $s @('-NoUpdate', '-ListFixes')
        $r.Code | Should -Be 0
        Test-Path -LiteralPath (Join-Path $s 'cache') -PathType Container | Should -BeTrue
    }
    It 'skips the update with -NoUpdate' {
        $s = New-Stick 'up2'
        Set-StickSource $s $script:r101.OutDir
        (Invoke-Launcher $s @('-NoUpdate', '-ListFixes')).Code | Should -Be 0
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
    }
    It 'does not update while a session is unfinished' {
        $s = New-Stick 'up3'
        Set-StickSource $s $script:r101.OutDir
        $d = Join-Path $s 'output\T-1'; New-Item -ItemType Directory -Path $d | Out-Null
        '{"State":"PendingReboot","StartedAt":"2026-12-17T10:00:00","KitVersion":"1.0.0"}' | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
        $r = Invoke-Launcher $s @('-ListFixes')
        $r.Text | Should -Match 'unfinished session'
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
    }
    It 'warns when the unfinished session version is no longer on the stick' {
        $s = New-Stick 'up3b'
        $d = Join-Path $s 'output\T-1'; New-Item -ItemType Directory -Path $d | Out-Null
        '{"State":"PendingReboot","StartedAt":"2026-12-17T10:00:00","KitVersion":"0.9.0"}' | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
        $r = Invoke-Launcher $s @('-NoUpdate', '-ListFixes')
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'started with RepairKit 0\.9\.0, which is no longer on this stick'
        $r.Text | Should -Match 'continue with 1\.0\.0'
    }
    It 'runs without updating when no update source is set' {
        $s = New-Stick 'up4'
        Remove-Item -LiteralPath (Join-Path $s 'config\settings.json')
        $r = Invoke-Launcher $s @('-ListFixes')
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'no update source'
    }
    It 'rolls back with -Rollback -Yes' {
        $s = New-Stick 'up5'
        Set-StickSource $s $script:r101.OutDir
        Invoke-Launcher $s @('-ListFixes') | Out-Null
        $r = Invoke-Launcher $s @('-Rollback', '-Yes')
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'Rolled back RepairKit 1.0.1 -> 1.0.0'
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
    }
    It 'fails clearly when no version is installed' {
        $s = New-Stick 'up6'
        Remove-Item -LiteralPath (Join-Path $s 'kit\versions') -Recurse -Force
        $r = Invoke-Launcher $s @('-NoUpdate', '-ListFixes')
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'No RepairKit version is installed'
    }
}

Describe 'Read-only media' {
    It 'seeds the local cache from the stick cache on read-only media, with and without -CopyToLocal' {
        $s = New-Stick 'rocache'
        $tool = Join-Path $s 'cache\ms.defender-defs'
        New-Item -ItemType Directory -Path $tool -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $tool 'mpam-fe.exe') -Value 'cached-bytes' -Encoding ASCII -NoNewline
        Set-Content -LiteralPath (Join-Path $tool 'mpam-fe.exe.json') -Value '{"id":"ms.defender-defs","downloadedAt":"2026-12-17T00:00:00.0000000Z"}' -Encoding ASCII
        $kit = Join-Path $s 'kit'
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $deny = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'CreateFiles, CreateDirectories, WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
        $acl = Get-Acl -LiteralPath $kit; $acl.AddAccessRule($deny); Set-Acl -LiteralPath $kit -AclObject $acl
        try {
            $local = Join-Path $TestDrive 'localcache'
            $r = Invoke-Launcher $s @('-LocalRoot', $local, '-NoLocalAcl', '-ListFixes')
            $r.Code | Should -Be 0
            Get-Content -LiteralPath (Join-Path $local 'cache\ms.defender-defs\mpam-fe.exe') -Raw | Should -Be 'cached-bytes'
            $local2 = Join-Path $TestDrive 'localcache2'
            $r2 = Invoke-Launcher $s @('-LocalRoot', $local2, '-CopyToLocal', '-NoLocalAcl', '-ListFixes')
            $r2.Code | Should -Be 0
            Get-Content -LiteralPath (Join-Path $local2 'cache\ms.defender-defs\mpam-fe.exe') -Raw | Should -Be 'cached-bytes'
        } finally {
            $acl = Get-Acl -LiteralPath $kit; [void]$acl.RemoveAccessRule($deny); Set-Acl -LiteralPath $kit -AclObject $acl
        }
    }
    It 'runs from read-only media without updating, and copies to this PC with -CopyToLocal' {
        $s = New-Stick 'ro'
        Set-StickSource $s $script:r101.OutDir
        $kit = Join-Path $s 'kit'
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $deny = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'CreateFiles, CreateDirectories, WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
        $acl = Get-Acl -LiteralPath $kit; $acl.AddAccessRule($deny); Set-Acl -LiteralPath $kit -AclObject $acl
        try {
            $local = Join-Path $TestDrive 'local'
            $r = Invoke-Launcher $s @('-LocalRoot', $local, '-NoLocalAcl', '-ListFixes')
            $r.Code | Should -Be 0
            $r.Text | Should -Match 'read-only'
            (Get-Content -LiteralPath (Join-Path $kit 'current.txt') -Raw).Trim() | Should -Be '1.0.0'
            $r2 = Invoke-Launcher $s @('-LocalRoot', $local, '-CopyToLocal', '-NoLocalAcl', '-ListFixes')
            $r2.Code | Should -Be 0
            $r2.Text | Should -Match ([regex]::Escape($local))
            (Get-Content -LiteralPath (Join-Path $local 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.1'
            Test-Path -LiteralPath (Join-Path $local 'config\labor-times.json') | Should -BeTrue
        } finally {
            $acl = Get-Acl -LiteralPath $kit; [void]$acl.RemoveAccessRule($deny); Set-Acl -LiteralPath $kit -AclObject $acl
        }
    }
    It 'builds a folder ACL for Administrators and SYSTEM only' {
        $sec = New-KitFolderSecurity
        $sec.AreAccessRulesProtected | Should -BeTrue
        $rules = @($sec.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier]))
        @($rules | ForEach-Object { $_.IdentityReference.Value } | Sort-Object) | Should -Be @('S-1-5-18', 'S-1-5-32-544')
        foreach ($r in $rules) { $r.FileSystemRights.ToString() | Should -Match 'FullControl'; $r.AccessControlType | Should -Be 'Allow' }
    }
}

Describe 'RepairKit.cmd starter' {
    It 'swaps in a verified staged launcher, then runs it' {
        $s = New-Stick 'cmd1'
        $new = Join-Path $s 'kit\launcher.new'
        Copy-Item -LiteralPath (Join-Path $s 'kit\launcher') -Destination $new -Recurse
        Set-Content -LiteralPath (Join-Path $new 'marker-new.txt') -Value 'new' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $new 'verified') -Value '1.0.9' -Encoding ASCII
        $env:RK_TEST = '1'
        try { $out = & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-String } finally { $env:RK_TEST = '1' }
        $LASTEXITCODE | Should -Be 0
        $out | Should -Match 'Print\.Spooler'
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\marker-new.txt') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\verified') | Should -BeFalse
        Test-Path -LiteralPath $new | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher.old') | Should -BeFalse
    }
    It 'ignores a staged launcher without the verified marker' {
        $s = New-Stick 'cmd2'
        $new = Join-Path $s 'kit\launcher.new'
        New-Item -ItemType Directory -Path $new | Out-Null
        Set-Content -LiteralPath (Join-Path $new 'Start-RepairKit.ps1') -Value 'exit 9' -Encoding ASCII
        $env:RK_TEST = '1'
        try { & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-Null } finally { $env:RK_TEST = '1' }
        $LASTEXITCODE | Should -Be 0
        Test-Path -LiteralPath $new | Should -BeTrue
    }
    It 'recovers a launcher left as launcher.old by an interrupted swap' {
        $s = New-Stick 'cmd3'
        $kit = Join-Path $s 'kit'
        Move-Item -LiteralPath (Join-Path $kit 'launcher') -Destination (Join-Path $kit 'launcher.old')
        $env:RK_TEST = '1'
        try { $out = & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-String } finally { $env:RK_TEST = '1' }
        $LASTEXITCODE | Should -Be 0
        $out | Should -Match 'Print\.Spooler'
        Test-Path -LiteralPath (Join-Path $kit 'launcher\Start-RepairKit.ps1') | Should -BeTrue
    }
    It 'recovers launcher.old when kit\launcher exists but is empty' {
        $s = New-Stick 'cmd4'
        $kit = Join-Path $s 'kit'
        Move-Item -LiteralPath (Join-Path $kit 'launcher') -Destination (Join-Path $kit 'launcher.old')
        New-Item -ItemType Directory -Path (Join-Path $kit 'launcher') | Out-Null
        $env:RK_TEST = '1'
        try { $out = & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-String } finally { $env:RK_TEST = '1' }
        $LASTEXITCODE | Should -Be 0
        $out | Should -Match 'Print\.Spooler'
        Test-Path -LiteralPath (Join-Path $kit 'launcher\Start-RepairKit.ps1') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $kit 'launcher\launcher') | Should -BeFalse
    }
    It 'reports a missing launcher instead of falling back to dev mode' {
        $s = New-Stick 'cmd5'
        Remove-Item -LiteralPath (Join-Path $s 'kit\launcher') -Recurse -Force
        $env:RK_TEST = '1'
        try { $out = & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-String } finally { $env:RK_TEST = '1' }
        $LASTEXITCODE | Should -Be 1
        $out | Should -Match 'launcher is missing on this stick'
    }
    It 'has CRLF line endings' {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '..\..\RepairKit.cmd'))
        $text = [Text.Encoding]::ASCII.GetString($bytes)
        ($text -split "`r`n").Count | Should -BeGreaterThan 5
        $text -match "[^`r]`n" | Should -BeFalse
    }
}

Describe 'Start-RepairKit on read-only media: rollback and sessions' {
    BeforeAll {
        function Set-KitDeny { param([string]$Kit)
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'CreateFiles, CreateDirectories, WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
            $acl = Get-Acl -LiteralPath $Kit; $acl.AddAccessRule($rule); Set-Acl -LiteralPath $Kit -AclObject $acl
            $rule }
        function Clear-KitDeny { param([string]$Kit, $Rule)
            $acl = Get-Acl -LiteralPath $Kit; [void]$acl.RemoveAccessRule($Rule); Set-Acl -LiteralPath $Kit -AclObject $acl }
    }
    It 'refuses -Rollback on read-only media with a clear message' {
        $s = New-Stick 'ro2'
        $kit = Join-Path $s 'kit'
        $rule = Set-KitDeny $kit
        try {
            $r = Invoke-Launcher $s @('-Rollback', '-Yes')
            $r.Code | Should -Be 1
            $r.Text | Should -Match 'not possible on read-only media'
            $r.Text | Should -Not -Match 'Exception|At line|At C:'
        } finally { Clear-KitDeny $kit $rule }
    }
    It 'says so and exits 1 on -Rollback when no version is installed' {
        $s = New-Stick 'rb0'
        Remove-Item -LiteralPath (Join-Path $s 'kit\versions') -Recurse -Force
        $r = Invoke-Launcher $s @('-Rollback')
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'No RepairKit version is installed'
    }
    It 'sees an unfinished session on the stick when the stick is read-only' {
        $s = New-Stick 'ro3'
        $d = Join-Path $s 'output\T-9'; New-Item -ItemType Directory -Path $d | Out-Null
        '{"State":"PendingReboot","StartedAt":"2026-12-17T10:00:00","KitVersion":"1.0.0"}' | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
        $kit = Join-Path $s 'kit'
        $rule = Set-KitDeny $kit
        try {
            $r = Invoke-Launcher $s @('-LocalRoot', (Join-Path $TestDrive 'local3'), '-NoLocalAcl', '-ListFixes')
            $r.Code | Should -Be 0
            $r.Text | Should -Match 'unfinished session'
            $r.Text | Should -Match 'T-9'
        } finally { Clear-KitDeny $kit $rule }
    }
    It 'runs the version of a pending session found on read-only media and keeps output on this PC' {
        $s = New-Stick 'ro4'
        Set-StickSource $s $script:r101.OutDir
        Invoke-Launcher $s @('-ListFixes') | Out-Null
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.1'
        $d = Join-Path $s 'output\T-8'; New-Item -ItemType Directory -Path $d | Out-Null
        '{"State":"Running","StartedAt":"2026-12-17T10:00:00","KitVersion":"1.0.0"}' | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
        $kit = Join-Path $s 'kit'
        $rule = Set-KitDeny $kit
        try {
            $local = Join-Path $TestDrive 'local4'
            $r = Invoke-Launcher $s @('-LocalRoot', $local, '-NoLocalAcl', '-ListFixes')
            $r.Code | Should -Be 0
            $r.Text | Should -Match 'cannot be resumed there'
            $r.Text | Should -Match 'Starting RepairKit 1\.0\.0 '
            Test-Path -LiteralPath (Join-Path $local 'output') | Should -BeTrue
        } finally { Clear-KitDeny $kit $rule }
    }
}
Describe 'Local root trust' {
    It 'treats a missing or normal folder as trusted and a junction as untrusted' {
        Test-KitLocalRootTrusted -Path (Join-Path $TestDrive 'does-not-exist') | Should -BeTrue
        $real = Join-Path $TestDrive 'trust-real'; New-Item -ItemType Directory -Path $real | Out-Null
        Test-KitLocalRootTrusted -Path $real | Should -BeTrue
        $junction = Join-Path $TestDrive 'trust-junction'
        & cmd.exe /c mklink /J "$junction" "$real" | Out-Null
        Test-Path -LiteralPath $junction | Should -BeTrue
        Test-KitLocalRootTrusted -Path $junction | Should -BeFalse
        & cmd.exe /c rmdir "$junction" | Out-Null
    }
    It 'moves an untrusted local root aside and copies the real version' {
        $s = New-Stick 'trust1'
        $l = Get-KitLayout -Root $s
        $local = Join-Path $TestDrive 'planted-local'
        $planted = Join-Path $local 'kit\versions\1.0.0'
        New-Item -ItemType Directory -Path $planted -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $planted 'RepairKit-Console.ps1') -Value 'planted' -Encoding ASCII
        $global:rkTrustCalls = 0
        Mock -ModuleName KitUpdate Test-KitLocalRootTrusted { $global:rkTrustCalls++; $global:rkTrustCalls -gt 1 }
        Copy-KitToLocal -Layout $l -LocalRoot $local -NoAcl | Out-Null
        @(Get-ChildItem -LiteralPath $TestDrive -Directory -Filter 'planted-local.untrusted-*').Count | Should -Be 1
        $got = Get-Content -LiteralPath (Join-Path $local 'kit\versions\1.0.0\RepairKit-Console.ps1') -Raw
        $got | Should -Not -Match 'planted'
    }
    It 'replaces a trusted existing local version folder with a fresh copy' {
        $s = New-Stick 'trust2'
        $l = Get-KitLayout -Root $s
        $local = Join-Path $TestDrive 'fresh-local'
        Copy-KitToLocal -Layout $l -LocalRoot $local -NoAcl | Out-Null
        $f = Join-Path $local 'kit\versions\1.0.0\RepairKit-Console.ps1'
        Add-Content -LiteralPath $f -Value '# tampered'
        Copy-KitToLocal -Layout $l -LocalRoot $local -NoAcl | Out-Null
        (Get-Content -LiteralPath $f -Raw) | Should -Not -Match 'tampered'
        Test-Path -LiteralPath ($f -replace 'RepairKit-Console.ps1$', '') | Should -BeTrue
    }
}

Describe 'Local root hardening' {
    It 'refuses -NoLocalAcl outside test mode' {
        $s = New-Stick 'noacl1'
        $env:RK_TEST = $null
        try { $r = Invoke-Launcher $s @('-NoLocalAcl', '-ListFixes') } finally { $env:RK_TEST = '1' }
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'only for tests'
    }
    It 'does not trust the current user as owner outside test mode' {
        $d = Join-Path $TestDrive 'me-owned'; New-Item -ItemType Directory -Path $d | Out-Null
        Test-KitLocalRootTrusted -Path $d | Should -BeTrue
        $env:RK_TEST = $null
        try { Test-KitLocalRootTrusted -Path $d | Should -BeFalse } finally { $env:RK_TEST = '1' }
    }
    It 'reports a root with a junction below it as untrusted' {
        $root = Join-Path $TestDrive 'deep-root'; $real = Join-Path $TestDrive 'deep-real'
        New-Item -ItemType Directory -Path (Join-Path $root 'kit') -Force | Out-Null
        New-Item -ItemType Directory -Path $real | Out-Null
        $j = Join-Path $root 'kit\versions'
        & cmd.exe /c mklink /J "$j" "$real" | Out-Null
        try { Test-KitLocalRootTrusted -Path $root | Should -BeFalse } finally { & cmd.exe /c rmdir "$j" | Out-Null }
    }
    It 'throws for -NoAcl outside test mode' {
        $env:RK_TEST = $null
        try { { Initialize-KitLocalRoot -LocalRoot (Join-Path $TestDrive 'x-noacl') -NoAcl } | Should -Throw '*test mode*' } finally { $env:RK_TEST = '1' }
    }
    It 'refuses to recreate a stick that holds an unfinished session' {
        $s = New-Stick 'pend-stick'
        $d = Join-Path $s 'output\T-7'; New-Item -ItemType Directory -Path $d | Out-Null
        '{"State":"Running","StartedAt":"2026-12-17T10:00:00","KitVersion":"1.0.0"}' | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:maker -Target $s -Source $script:r100.OutDir -PublicKeyPath $script:pub 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $out | Should -Match 'unfinished session'
    }
    It 'uses a custom -OutputRoot for the pending-session check' {
        $s = New-Stick 'custom-out'
        Set-StickSource $s $script:r101.OutDir
        $custom = Join-Path $TestDrive 'custom-out-root'
        $d = Join-Path $custom 'T-6'; New-Item -ItemType Directory -Path $d -Force | Out-Null
        '{"State":"Running","StartedAt":"2026-12-17T10:00:00","KitVersion":"1.0.0"}' | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
        $r = Invoke-Launcher $s @('-ListFixes', '-OutputRoot', $custom)
        $r.Text | Should -Match 'unfinished session'
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
    }
}

Describe 'Local copy needing a newer launcher' {
    BeforeAll {
        function Set-KitDeny { param([string]$Kit)
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'CreateFiles, CreateDirectories, WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
            $acl = Get-Acl -LiteralPath $Kit; $acl.AddAccessRule($rule); Set-Acl -LiteralPath $Kit -AclObject $acl
            $rule }
        function Clear-KitDeny { param([string]$Kit, $Rule)
            $acl = Get-Acl -LiteralPath $Kit; [void]$acl.RemoveAccessRule($Rule); Set-Acl -LiteralPath $Kit -AclObject $acl }
    }
    It 'tells the tech to update the stick and removes the staged local launcher' {
        $r2 = New-TestRelease -Version '1.0.1' -OutDir (Join-Path $TestDrive 'r-minl') -Key $script:key -MinLauncher '2.0.0' -LauncherVersion '2.0.0'
        $s = New-Stick 'minl'
        Set-StickSource $s $r2.OutDir
        $kit = Join-Path $s 'kit'
        $rule = Set-KitDeny $kit
        try {
            $local = Join-Path $TestDrive 'local-minl'
            $r = Invoke-Launcher $s @('-LocalRoot', $local, '-CopyToLocal', '-NoLocalAcl', '-ListFixes')
            $r.Code | Should -Be 0
            $r.Text | Should -Match 'newer launcher'
            Test-Path -LiteralPath (Join-Path $local 'kit\launcher.new') | Should -BeFalse
        } finally { Clear-KitDeny $kit $rule }
    }
}

Describe 'Test mode and atomic root create' {
    It 'is off when RK_TEST=1 but the process is elevated' {
        $env:RK_TEST = '1'
        Mock -ModuleName KitUpdate Test-KitElevated { $true }
        InModuleScope KitUpdate { Test-KitTestMode } | Should -BeFalse
        { Initialize-KitLocalRoot -LocalRoot (Join-Path $TestDrive 'elev-root') -NoAcl } | Should -Throw '*test mode*'
        Mock -ModuleName KitUpdate Test-KitElevated { $false }
        InModuleScope KitUpdate { Test-KitTestMode } | Should -BeTrue
    }
    It 'throws instead of reusing a folder that already exists at the target' {
        $p = Join-Path $TestDrive 'atomic-root'; New-Item -ItemType Directory -Path $p | Out-Null
        { New-KitRootAtomic -Path $p } | Should -Throw
        @(Get-ChildItem -LiteralPath $TestDrive -Directory -Filter 'atomic-root.new-*').Count | Should -Be 0
        $q = Join-Path $TestDrive 'atomic-fresh'
        New-KitRootAtomic -Path $q
        Test-Path -LiteralPath $q | Should -BeTrue
    }
}

AfterAll { $env:RK_TEST = $script:oldRkTest }
