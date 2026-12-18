BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $script:key = New-ReleaseKey -KeySize 2048
    $script:out = Join-Path $TestDrive 'rel'
    $script:build = New-TestRelease -Version '1.4.2' -OutDir $script:out -Key $script:key -LauncherVersion '1.0.3'
    $script:manifest = Read-ReleaseManifest -Path $script:build.ManifestPath
    $script:x = Join-Path $TestDrive 'x'
    [IO.Compression.ZipFile]::ExtractToDirectory($script:build.ZipPath, $script:x)
}

AfterAll {
    # The bad-repo test loads Common from a temp repo; drop it so later test files see one copy.
    Remove-Module Common, KitUpdate -Force -ErrorAction SilentlyContinue
}

Describe 'Build-Release' {
    It 'writes manifest, signature and zip into the output folder' {
        $script:build.Version | Should -Be '1.4.2'
        Test-Path -LiteralPath (Join-Path $script:out 'manifest.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:out 'manifest.sig') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:out 'repairkit-1.4.2.zip') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:out -Directory).Count | Should -Be 0
    }
    It 'signs the manifest with the given key' {
        Test-ManifestSignature -ManifestPath $script:build.ManifestPath -SignaturePath $script:build.SignaturePath -PublicKeyXml $script:key.PublicXml | Should -BeTrue
    }
    It 'records version, launcher version, minLauncher and the zip hash' {
        $script:manifest.version | Should -Be '1.4.2'
        $script:manifest.minLauncher | Should -Be '1.0.0'
        $script:manifest.launcher.version | Should -Be '1.0.3'
        $script:manifest.zip.sha256 | Should -Be (Get-FileSha256 $script:build.ZipPath)
    }
    It 'packages the kit and leaves out tests, docs and dev tools' {
        foreach ($f in 'RepairKit-Console.ps1', 'RepairKit.cmd', 'engine\FixRunner.psm1', 'fixes\Print.Spooler.ps1', 'launcher\KitUpdate.psm1', 'labor-times.json', 'engine\remote-tools.json') {
            Test-Path -LiteralPath (Join-Path $script:x $f) | Should -BeTrue -Because $f
        }
        foreach ($d in 'tests', 'docs', 'dev', '.superpowers') { Test-Path -LiteralPath (Join-Path $script:x $d) | Should -BeFalse -Because $d }
        Test-Path -LiteralPath (Join-Path $script:x '.gitignore') | Should -BeFalse
    }
    It 'stamps VERSION, the launcher version and the public key into the package' {
        (Get-Content -LiteralPath (Join-Path $script:x 'VERSION') -Raw).Trim() | Should -Be '1.4.2'
        (Get-Content -LiteralPath (Join-Path $script:x 'launcher\launcher-version.txt') -Raw).Trim() | Should -Be '1.0.3'
        (Get-Content -LiteralPath (Join-Path $script:x 'launcher\release-key.xml') -Raw) | Should -Be $script:key.PublicXml
    }
    It 'lists every packaged file with its hash, and nothing else' {
        $actual = @(Get-ChildItem -LiteralPath $script:x -Recurse -File | ForEach-Object { $_.FullName.Substring($script:x.Length + 1) -replace '\\', '/' } | Sort-Object)
        @($script:manifest.files | ForEach-Object { $_.path } | Sort-Object) | Should -Be $actual
        foreach ($f in @($script:manifest.files)) {
            Get-FileSha256 (Join-Path $script:x ($f.path -replace '/', '\')) | Should -Be $f.sha256
        }
    }
    It 'lists the launcher files relative to launcher/' {
        @($script:manifest.launcher.files | ForEach-Object { $_.path }) | Should -Contain 'KitUpdate.psm1'
        @($script:manifest.launcher.files | ForEach-Object { $_.path }) | Should -Contain 'release-key.xml'
    }
    It 'refuses a malformed version and a missing public key' {
        $b = Join-Path $PSScriptRoot '..\..\dev\Build-Release.ps1'
        { & $b -OutDir (Join-Path $TestDrive 'bad1') -Version '1.4' -PrivateKeyXml $script:key.PrivateXml -PublicKeyPath (Join-Path $script:out 'test-release-key.xml') } | Should -Throw '*1.2.3*'
        { & $b -OutDir (Join-Path $TestDrive 'bad2') -Version '1.4.3' -PrivateKeyXml $script:key.PrivateXml -PublicKeyPath (Join-Path $TestDrive 'nokey.xml') } | Should -Throw '*New-SigningKey*'
    }
    It 'validates its own manifest and fails on a file name the launcher would reject' {
        $repo = Join-Path $TestDrive 'badrepo'
        $root = Join-Path $PSScriptRoot '..\..'
        New-Item -ItemType Directory -Path (Join-Path $repo 'engine'), (Join-Path $repo 'launcher') -Force | Out-Null
        Copy-Item (Join-Path $root 'engine\Common.psm1') (Join-Path $repo 'engine\Common.psm1')
        Copy-Item (Join-Path $root 'launcher\KitUpdate.psm1') (Join-Path $repo 'launcher\KitUpdate.psm1')
        Set-Content -LiteralPath (Join-Path $repo 'VERSION') -Value '1.0.0'
        Set-Content -LiteralPath (Join-Path $repo 'launcher\launcher-version.txt') -Value '1.0.0'
        Set-Content -LiteralPath (Join-Path $repo 'bad+name.txt') -Value 'x'
        & git -C $repo init -q
        & git -C $repo add -A
        $b = Join-Path $PSScriptRoot '..\..\dev\Build-Release.ps1'
        $pub = Join-Path $script:out 'test-release-key.xml'
        $o = Join-Path $TestDrive 'badout'
        { & $b -OutDir $o -Version '1.0.1' -PrivateKeyXml $script:key.PrivateXml -PublicKeyPath $pub -RepoRoot $repo } | Should -Throw '*unsafe path*bad+name.txt*'
        Test-Path -LiteralPath (Join-Path $o 'manifest.sig') | Should -BeFalse
    }
}
