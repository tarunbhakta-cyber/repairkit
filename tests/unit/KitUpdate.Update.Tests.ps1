BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    $script:key = New-ReleaseKey -KeySize 2048
    $script:otherKey = New-ReleaseKey -KeySize 2048
    $script:r100 = New-TestRelease -Version '1.0.0' -OutDir (Join-Path $TestDrive 'r100') -Key $script:key
    $script:r101 = New-TestRelease -Version '1.0.1' -OutDir (Join-Path $TestDrive 'r101') -Key $script:key -LauncherVersion '1.0.1'
    $script:rWrongKey = New-TestRelease -Version '1.0.2' -OutDir (Join-Path $TestDrive 'rwrong') -Key $script:otherKey
    $script:rNeedsLauncher = New-TestRelease -Version '1.0.3' -OutDir (Join-Path $TestDrive 'rneeds') -Key $script:key -LauncherVersion '2.0.0' -MinLauncher '2.0.0'
    $script:rNoLauncher = New-TestRelease -Version '1.0.4' -OutDir (Join-Path $TestDrive 'rnolauncher') -Key $script:key -MinLauncher '2.0.0'
    $script:tampered = Join-Path $TestDrive 'rtampered'
    Copy-Item -LiteralPath $script:r101.OutDir -Destination $script:tampered -Recurse
    $mp = Join-Path $script:tampered 'manifest.json'
    $before = Get-Content -LiteralPath $mp -Raw
    $after = ($before -replace '("version":\s*)"1\.0\.1"', '$1"1.0.9"') -replace 'repairkit-1\.0\.1\.zip', 'repairkit-1.0.9.zip'
    $after | Set-Content -LiteralPath $mp -Encoding ASCII -NoNewline
    $script:tamperedChanged = ($after -ne $before) -and ((Get-Content -LiteralPath $mp -Raw) -match '1\.0\.9')
    function New-Layout { Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) }
    function Update { param($Layout, $Source, [string]$Launcher = '1.0.0', [switch]$InstallLauncher)
        Invoke-KitUpdate -Layout $Layout -Source $Source -PublicKeyXml $script:key.PublicXml -LauncherVersion $Launcher -InstallLauncher:$InstallLauncher }
}

Describe 'Invoke-KitUpdate' {
    It 'installs the first version on an empty stick and installs the launcher directly' {
        $l = New-Layout
        $r = Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher
        $r.Updated | Should -BeTrue
        $r.Version | Should -Be '1.0.0'
        $r.Reason | Should -Match 'Installed RepairKit 1.0.0'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        Test-Path -LiteralPath (Join-Path $l.Launcher 'Start-RepairKit.ps1') | Should -BeTrue
        Test-Path -LiteralPath $l.LauncherNew | Should -BeFalse
        Test-Path -LiteralPath $l.Staging | Should -BeFalse
    }
    It 'updates to a newer release, keeps the previous version and stages a newer launcher' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:r101.OutDir
        $r.Updated | Should -BeTrue
        $r.Reason | Should -Match '1.0.0 -> 1.0.1'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.1'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.1', '1.0.0')
        $r.LauncherStaged | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $l.LauncherNew 'verified') -Raw).Trim() | Should -Be '1.0.1'
        Test-Path -LiteralPath (Join-Path $l.LauncherNew 'KitUpdate.psm1') | Should -BeTrue
    }
    It 'says up to date and does nothing for the same or an older release' {
        $l = New-Layout
        Update $l $script:r101.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:r101.OutDir -Launcher '1.0.1'
        $r.Updated | Should -BeFalse; $r.Reason | Should -Match 'up to date'
        $r = Update $l $script:r100.OutDir -Launcher '1.0.1'
        $r.Updated | Should -BeFalse
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.1'
    }
    It 'rejects a release signed with another key' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:rWrongKey.OutDir
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'rejected.*signature'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.0')
    }
    It 'rejects a tampered manifest' {
        $script:tamperedChanged | Should -BeTrue
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:tampered
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'signature'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
    }
    It 'stages the launcher but does not switch when the release needs a newer launcher' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:rNeedsLauncher.OutDir
        $r.Updated | Should -BeFalse
        $r.LauncherStaged | Should -BeTrue
        $r.Reason | Should -Match 'restart RepairKit'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        (Get-Content -LiteralPath (Join-Path $l.LauncherNew 'verified') -Raw).Trim() | Should -Be '2.0.0'
        Test-Path -LiteralPath (Join-Path $l.Versions '1.0.3') | Should -BeTrue
    }
    It 'does not update and says so when the release needs a launcher it does not ship' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:rNoLauncher.OutDir
        $r.Updated | Should -BeFalse
        $r.LauncherStaged | Should -BeFalse
        $r.Reason | Should -Not -Match 'staged'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.0')
    }
    It 'never throws, even when reading the current version fails' {
        $l = New-Layout
        Mock Get-CurrentKitVersion -ModuleName KitUpdate { throw 'pointer unreadable' }
        $r = Update $l $script:r100.OutDir
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'Update check failed'
    }
    It 'removes a stale launcher.new that is not newer than the running launcher' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        New-Item -ItemType Directory -Path $l.LauncherNew -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $l.LauncherNew 'verified') -Value '1.0.0' -Encoding ASCII
        Update $l $script:r100.OutDir -Launcher '1.0.0' | Out-Null
        Test-Path -LiteralPath $l.LauncherNew | Should -BeFalse
    }
    It 'keeps a launcher.new that is newer than the running launcher' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        New-Item -ItemType Directory -Path $l.LauncherNew -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $l.LauncherNew 'verified') -Value '1.5.0' -Encoding ASCII
        Update $l $script:r100.OutDir -Launcher '1.0.0' | Out-Null
        Test-Path -LiteralPath $l.LauncherNew | Should -BeTrue
    }
    It 'removes launcher.new after a direct launcher install' {
        $l = New-Layout
        New-Item -ItemType Directory -Path $l.LauncherNew -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $l.LauncherNew 'verified') -Value '9.0.0' -Encoding ASCII
        $r = Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher
        $r.Updated | Should -BeTrue
        Test-Path -LiteralPath $l.LauncherNew | Should -BeFalse
    }
    It 'still reports success when cleanup fails after the switch' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Mock Remove-OldKitVersions -ModuleName KitUpdate { throw 'locked' }
        $r = Update $l $script:r101.OutDir
        $r.Updated | Should -BeTrue
        $r.Reason | Should -Match 'cleanup warning: locked'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.1'
    }
    It 'keeps the current version when the source is unreachable' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l (Join-Path $TestDrive 'nowhere')
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'Update check failed'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
    }
    It 'throws away a version that fails its self-test' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Mock Test-KitVersion -ModuleName KitUpdate { [pscustomobject]@{ Passed = $false; Detail = 'boom' } }
        $r = Update $l $script:r101.OutDir
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'self-test: boom'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.0')
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
    }
}

Describe 'Rollback and hold' {
    It 'rolls back to the previous version and holds the bad one' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Update $l $script:r101.OutDir | Out-Null
        $r = Invoke-KitRollback -Layout $l
        $r.RolledBack | Should -BeTrue
        $r.From | Should -Be '1.0.1'; $r.To | Should -Be '1.0.0'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        Get-KitHold -Layout $l | Should -Be '1.0.1'
        $u = Update $l $script:r101.OutDir
        $u.Updated | Should -BeFalse
        $u.Reason | Should -Match 'on hold'
    }
    It 'rolls back to the immediately previous of three versions' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Update $l $script:r101.OutDir | Out-Null
        Copy-Item -LiteralPath (Join-Path $l.Versions '1.0.1') -Destination (Join-Path $l.Versions '1.0.2') -Recurse
        Set-CurrentKitVersion -Layout $l -Version '1.0.2'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.2', '1.0.1', '1.0.0')
        $r = Invoke-KitRollback -Layout $l
        $r.To | Should -Be '1.0.1'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.1'
        Get-KitHold -Layout $l | Should -Be '1.0.2'
    }
    It 'clears the hold when a newer release installs' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Set-KitHold -Layout $l -Version '1.0.0'
        Update $l $script:r101.OutDir | Out-Null
        Get-KitHold -Layout $l | Should -BeNullOrEmpty
    }
    It 'says so when there is nothing to roll back to' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Invoke-KitRollback -Layout $l
        $r.RolledBack | Should -BeFalse
        $r.Reason | Should -Match 'No earlier'
    }
}

Describe 'Save-LauncherUpdate' {
    It 'refuses launcher files that do not match the manifest' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $vp = Join-Path $l.Versions '1.0.0'
        Add-Content -LiteralPath (Join-Path $vp 'launcher\KitUpdate.psm1') -Value '# changed'
        $m = Read-ReleaseManifest -Path $script:r100.ManifestPath
        { Save-LauncherUpdate -Layout $l -VersionPath $vp -Manifest $m -Destination $l.LauncherNew } | Should -Throw '*KitUpdate.psm1*'
        Test-Path -LiteralPath $l.LauncherNew | Should -BeFalse
    }
}
