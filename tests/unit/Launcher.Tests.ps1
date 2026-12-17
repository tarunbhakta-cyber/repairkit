BeforeAll {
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
    It 'runs from read-only media without updating, and copies to this PC with -CopyToLocal' {
        $s = New-Stick 'ro'
        Set-StickSource $s $script:r101.OutDir
        $kit = Join-Path $s 'kit'
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $deny = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'CreateFiles, CreateDirectories, WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
        $acl = Get-Acl -LiteralPath $kit; $acl.AddAccessRule($deny); Set-Acl -LiteralPath $kit -AclObject $acl
        try {
            $local = Join-Path $TestDrive 'local'
            $r = Invoke-Launcher $s @('-LocalRoot', $local, '-ListFixes')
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
        try { $out = & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-String } finally { Remove-Item Env:\RK_TEST }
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
        try { & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-Null } finally { Remove-Item Env:\RK_TEST }
        $LASTEXITCODE | Should -Be 0
        Test-Path -LiteralPath $new | Should -BeTrue
    }
    It 'recovers a launcher left as launcher.old by an interrupted swap' {
        $s = New-Stick 'cmd3'
        $kit = Join-Path $s 'kit'
        Move-Item -LiteralPath (Join-Path $kit 'launcher') -Destination (Join-Path $kit 'launcher.old')
        $env:RK_TEST = '1'
        try { $out = & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-String } finally { Remove-Item Env:\RK_TEST }
        $LASTEXITCODE | Should -Be 0
        $out | Should -Match 'Print\.Spooler'
        Test-Path -LiteralPath (Join-Path $kit 'launcher\Start-RepairKit.ps1') | Should -BeTrue
    }
    It 'has CRLF line endings' {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '..\..\RepairKit.cmd'))
        $text = [Text.Encoding]::ASCII.GetString($bytes)
        ($text -split "`r`n").Count | Should -BeGreaterThan 5
        $text -match "[^`r]`n" | Should -BeFalse
    }
}
