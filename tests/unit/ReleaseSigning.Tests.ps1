BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    $script:key = New-ReleaseKey -KeySize 2048
    $script:other = New-ReleaseKey -KeySize 2048
    $script:pass = ConvertTo-SecureString 'correct horse battery' -AsPlainText -Force

    function New-TestManifest {
        param([string]$Dir, [hashtable]$Override = @{})
        New-Item -ItemType Directory -Path $Dir -Force | Out-Null
        $m = [ordered]@{
            schema = 1; version = '1.1.0'; released = '2026-12-17T10:00:00Z'; minLauncher = '1.0.0'
            zip = [ordered]@{ name = 'repairkit-1.1.0.zip'; sha256 = ('a' * 64) }
            files = @([ordered]@{ path = 'RepairKit-Console.ps1'; sha256 = ('b' * 64) }, [ordered]@{ path = 'engine/Common.psm1'; sha256 = ('c' * 64) })
            launcher = [ordered]@{ version = '1.0.0'; files = @([ordered]@{ path = 'Start-RepairKit.ps1'; sha256 = ('d' * 64) }) }
            tools = @()
        }
        foreach ($k in $Override.Keys) { $m[$k] = $Override[$k] }
        $p = Join-Path $Dir 'manifest.json'
        [IO.File]::WriteAllText($p, (ConvertTo-Json -InputObject $m -Depth 6), (New-Object Text.UTF8Encoding($false)))
        New-ReleaseSignature -DataPath $p -SignaturePath (Join-Path $Dir 'manifest.sig') -PrivateXml $script:key.PrivateXml
        $p
    }
}

Describe 'Release keys and signatures' {
    It 'creates a key pair of the requested size' {
        $k = New-ReleaseKey -KeySize 2048
        $k.PublicXml | Should -Match '<Modulus>'
        $k.PublicXml | Should -Not -Match '<D>'
        $k.PrivateXml | Should -Match '<D>'
    }
    It 'verifies a signature made with the matching key' {
        $p = New-TestManifest (Join-Path $TestDrive 'ok')
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'ok\manifest.sig') -PublicKeyXml $script:key.PublicXml | Should -BeTrue
    }
    It 'rejects a manifest changed by one byte' {
        $p = New-TestManifest (Join-Path $TestDrive 'tamper')
        $bytes = [IO.File]::ReadAllBytes($p); $bytes[10] = $bytes[10] -bxor 1; [IO.File]::WriteAllBytes($p, $bytes)
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'tamper\manifest.sig') -PublicKeyXml $script:key.PublicXml | Should -BeFalse
    }
    It 'rejects a signature from another key' {
        $p = New-TestManifest (Join-Path $TestDrive 'wrongkey')
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'wrongkey\manifest.sig') -PublicKeyXml $script:other.PublicXml | Should -BeFalse
    }
    It 'rejects garbage keys and missing files without throwing' {
        Test-ManifestSignature -ManifestPath (Join-Path $TestDrive 'none.json') -SignaturePath (Join-Path $TestDrive 'none.sig') -PublicKeyXml 'not xml' | Should -BeFalse
    }
    It 'rejects keys smaller than 2048 bits' {
        $small = New-ReleaseKey -KeySize 1024
        $d = Join-Path $TestDrive 'small'; New-Item -ItemType Directory -Path $d | Out-Null
        $p = Join-Path $d 'manifest.json'; Set-Content -LiteralPath $p -Value '{}' -Encoding ASCII
        New-ReleaseSignature -DataPath $p -SignaturePath (Join-Path $d 'manifest.sig') -PrivateXml $small.PrivateXml
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $d 'manifest.sig') -PublicKeyXml $small.PublicXml | Should -BeFalse
    }
}

Describe 'Key backup' {
    It 'round-trips the private key with the passphrase' {
        $f = Join-Path $TestDrive 'key.backup'
        Protect-KeyBackup -PrivateXml $script:key.PrivateXml -Passphrase $script:pass -Path $f
        Get-Content -LiteralPath $f -Raw | Should -Not -Match '<D>'
        Unprotect-KeyBackup -Path $f -Passphrase $script:pass | Should -Be $script:key.PrivateXml
    }
    It 'throws on a wrong passphrase' {
        $f = Join-Path $TestDrive 'key2.backup'
        Protect-KeyBackup -PrivateXml $script:key.PrivateXml -Passphrase $script:pass -Path $f
        { Unprotect-KeyBackup -Path $f -Passphrase (ConvertTo-SecureString 'wrong wrong wrong' -AsPlainText -Force) } | Should -Throw '*passphrase*'
    }
}

Describe 'Key container' {
    BeforeAll { $script:container = 'RepairKit-Test-' + [guid]::NewGuid().ToString('N') }
    AfterAll { Remove-ReleaseKeyContainer -ContainerName $script:container }
    It 'imports, signs with and removes a named key container' {
        Test-ReleaseKeyContainer -ContainerName $script:container | Should -BeFalse
        Import-ReleaseKey -ContainerName $script:container -PrivateXml $script:key.PrivateXml
        Test-ReleaseKeyContainer -ContainerName $script:container | Should -BeTrue
        Get-ReleasePublicKey -ContainerName $script:container | Should -Be $script:key.PublicXml
        $d = Join-Path $TestDrive 'container'; New-Item -ItemType Directory -Path $d | Out-Null
        $p = Join-Path $d 'm.json'; Set-Content -LiteralPath $p -Value '{"a":1}' -Encoding ASCII
        New-ReleaseSignature -DataPath $p -SignaturePath (Join-Path $d 'm.sig') -ContainerName $script:container
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $d 'm.sig') -PublicKeyXml $script:key.PublicXml | Should -BeTrue
        Remove-ReleaseKeyContainer -ContainerName $script:container
        Test-ReleaseKeyContainer -ContainerName $script:container | Should -BeFalse
    }
}

Describe 'New-SigningKey.ps1' {
    BeforeAll { $script:container2 = 'RepairKit-Test-' + [guid]::NewGuid().ToString('N') }
    AfterAll { Remove-ReleaseKeyContainer -ContainerName $script:container2 }
    It 'creates the container, the public key file and an encrypted backup, then restores from the backup' {
        $script = Join-Path $PSScriptRoot '..\..\dev\New-SigningKey.ps1'
        $pub = Join-Path $TestDrive 'release-key.xml'; $bak = Join-Path $TestDrive 'signing.backup'
        & $script -BackupPath $bak -ContainerName $script:container2 -PublicKeyPath $pub -Passphrase $script:pass -KeySize 2048 | Out-Null
        Test-ReleaseKeyContainer -ContainerName $script:container2 | Should -BeTrue
        $publicXml = Get-Content -LiteralPath $pub -Raw
        $publicXml | Should -Not -Match '<D>'
        { & $script -BackupPath $bak -ContainerName $script:container2 -PublicKeyPath $pub -Passphrase $script:pass -KeySize 2048 } | Should -Throw '*already exists*'
        Remove-ReleaseKeyContainer -ContainerName $script:container2
        Remove-Item -LiteralPath $pub
        & $script -Restore -BackupPath $bak -ContainerName $script:container2 -PublicKeyPath $pub -Passphrase $script:pass | Out-Null
        Get-ReleasePublicKey -ContainerName $script:container2 | Should -Be $publicXml
        (Get-Content -LiteralPath $pub -Raw) | Should -Be $publicXml
    }
    It 'rejects a passphrase confirmation that differs only in case' {
        $script = Join-Path $PSScriptRoot '..\..\dev\New-SigningKey.ps1'
        $global:RkAnswers = [System.Collections.Queue]@((ConvertTo-SecureString 'Correct Horse Battery' -AsPlainText -Force), (ConvertTo-SecureString 'correct horse battery' -AsPlainText -Force))
        Mock Read-Host { $global:RkAnswers.Dequeue() }
        { & $script -BackupPath (Join-Path $TestDrive 'y.backup') -ContainerName ('RepairKit-Test-' + [guid]::NewGuid().ToString('N')) -PublicKeyPath (Join-Path $TestDrive 'y.xml') -KeySize 2048 } | Should -Throw '*do not match*'
        Test-Path -LiteralPath (Join-Path $TestDrive 'y.backup') | Should -BeFalse
        Remove-Variable -Name RkAnswers -Scope Global
    }
    It 'refuses a key size below 2048' {
        $script = Join-Path $PSScriptRoot '..\..\dev\New-SigningKey.ps1'
        { & $script -BackupPath (Join-Path $TestDrive 'z.backup') -ContainerName ('RepairKit-Test-' + [guid]::NewGuid().ToString('N')) -PublicKeyPath (Join-Path $TestDrive 'z.xml') -Passphrase $script:pass -KeySize 1024 } | Should -Throw
    }
    It 'refuses a short passphrase' {
        $script = Join-Path $PSScriptRoot '..\..\dev\New-SigningKey.ps1'
        { & $script -BackupPath (Join-Path $TestDrive 'x.backup') -ContainerName ('RepairKit-Test-' + [guid]::NewGuid().ToString('N')) -PublicKeyPath (Join-Path $TestDrive 'x.xml') -Passphrase (ConvertTo-SecureString 'short' -AsPlainText -Force) -KeySize 2048 } | Should -Throw '*12 characters*'
    }
}

Describe 'Release manifest checks' {
    It 'accepts a signed, newer release' {
        $p = New-TestManifest (Join-Path $TestDrive 'm1')
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm1\manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeTrue
        $r.LauncherTooOld | Should -BeFalse
        $r.Manifest.version | Should -Be '1.1.0'
    }
    It 'treats no installed version as 0.0.0' {
        $p = New-TestManifest (Join-Path $TestDrive 'm2')
        (Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm2\manifest.sig') -PublicKeyXml $script:key.PublicXml -LauncherVersion '1.0.0').Valid | Should -BeTrue
    }
    It 'rejects a release that is not newer (no downgrade or replay)' {
        $p = New-TestManifest (Join-Path $TestDrive 'm3')
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm3\manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.1.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeFalse
        $r.Reason | Should -Match 'not newer'
    }
    It 'rejects a bad signature before reading the manifest' {
        $p = New-TestManifest (Join-Path $TestDrive 'm4')
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm4\manifest.sig') -PublicKeyXml $script:other.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeFalse
        $r.Reason | Should -Match 'signature'
    }
    It 'flags a release that needs a newer launcher' {
        $p = New-TestManifest (Join-Path $TestDrive 'm5') @{ minLauncher = '2.0.0' }
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm5\manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeTrue
        $r.LauncherTooOld | Should -BeTrue
    }
    It 'rejects unsafe file paths even when signed' -TestCases @(
        @{ Bad = '../evil.ps1' }, @{ Bad = 'engine\Common.psm1' }, @{ Bad = '/abs.ps1' }, @{ Bad = 'C:/x.ps1' }, @{ Bad = 'a/./b.ps1' }, @{ Bad = '' },
        @{ Bad = 'a//b' }, @{ Bad = 'dir/' }, @{ Bad = 'a/../b' }, @{ Bad = 'C:x' }, @{ Bad = '//srv/x' }, @{ Bad = 'NUL.txt' }, @{ Bad = 'a./b' }, @{ Bad = 'config/settings.json' }
    ) {
        param($Bad)
        $dir = Join-Path $TestDrive ('p' + [guid]::NewGuid().ToString('N'))
        $p = New-TestManifest $dir @{ files = @([ordered]@{ path = $Bad; sha256 = ('b' * 64) }) }
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $dir 'manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeFalse
        $r.Reason | Should -Match 'unsafe path'
    }
    It 'rejects duplicate paths that differ only in case' {
        $dir = Join-Path $TestDrive 'dup'
        $p = New-TestManifest $dir @{ files = @([ordered]@{ path = 'engine/Common.psm1'; sha256 = ('b' * 64) }, [ordered]@{ path = 'Engine/common.psm1'; sha256 = ('c' * 64) }) }
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $dir 'manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeFalse
        $r.Reason | Should -Match 'duplicate path'
    }
    It 'accepts real shipped file names' {
        $dir = Join-Path $TestDrive 'real'
        $files = @('Run-RepairDiagnostics.cmd', 'templates/analysis-report.md', 'fixes/Power.FastStartup.ps1', 'engine/Common.psm1') | ForEach-Object { [ordered]@{ path = $_; sha256 = ('b' * 64) } }
        $p = New-TestManifest $dir @{ files = @($files) }
        (Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $dir 'manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0').Valid | Should -BeTrue
    }
    It 'rejects malformed hashes, versions and zip names' -TestCases @(
        @{ Key = 'zip'; Value = [ordered]@{ name = 'repairkit-1.1.0.zip'; sha256 = 'xyz' } },
        @{ Key = 'zip'; Value = [ordered]@{ name = 'other-1.1.0.zip'; sha256 = ('a' * 64) } },
        @{ Key = 'version'; Value = '1.1' },
        @{ Key = 'schema'; Value = 2 },
        @{ Key = 'files'; Value = @() }
    ) {
        param($Key, $Value)
        $dir = Join-Path $TestDrive ('q' + [guid]::NewGuid().ToString('N'))
        $p = New-TestManifest $dir @{ $Key = $Value }
        (Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $dir 'manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0').Valid | Should -BeFalse
    }
}
