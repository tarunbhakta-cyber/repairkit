BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    $script:key = New-ReleaseKey -KeySize 2048
    $script:rel = New-TestRelease -Version '1.1.0' -OutDir (Join-Path $TestDrive 'rel110') -Key $script:key
    $script:manifest = Read-ReleaseManifest -Path $script:rel.ManifestPath
    function New-Layout { $l = Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))); New-Item -ItemType Directory -Path $l.Versions -Force | Out-Null; $l }
    function Copy-Manifest { param($M) $M | ConvertTo-Json -Depth 6 | ConvertFrom-Json }
}

Describe 'Release sources' {
    It 'parses github:owner/repo' {
        $s = Get-ReleaseSource -Source 'github:my-shop/RepairKit'
        $s.Kind | Should -Be 'GitHub'; $s.Owner | Should -Be 'my-shop'; $s.Repo | Should -Be 'RepairKit'
    }
    It 'accepts an existing folder and rejects anything else' {
        (Get-ReleaseSource -Source $script:rel.OutDir).Kind | Should -Be 'Folder'
        { Get-ReleaseSource -Source (Join-Path $TestDrive 'missing') } | Should -Throw '*github:owner/repo*'
        { Get-ReleaseSource -Source 'github:bad name/x' } | Should -Throw
    }
    It 'reads the latest release from a folder' {
        $r = Get-LatestRelease -Source (Get-ReleaseSource -Source $script:rel.OutDir)
        $r.Version | Should -Be '1.1.0'
        $r.Manifest | Should -Be $script:rel.ManifestPath
        $r.Signature | Should -Be $script:rel.SignaturePath
        $r.Zip | Should -Be $script:rel.ZipPath
    }
    It 'reads the latest release from GitHub (mocked)' {
        Mock Invoke-RestMethod -ModuleName KitUpdate {
            [pscustomobject]@{ tag_name = 'v1.2.3'; assets = @(
                [pscustomobject]@{ name = 'manifest.json'; browser_download_url = 'https://github.com/o/r/releases/download/v1.2.3/manifest.json' },
                [pscustomobject]@{ name = 'manifest.sig'; browser_download_url = 'https://github.com/o/r/releases/download/v1.2.3/manifest.sig' },
                [pscustomobject]@{ name = 'repairkit-1.2.3.zip'; browser_download_url = 'https://github.com/o/r/releases/download/v1.2.3/repairkit-1.2.3.zip' }) }
        }
        $r = Get-LatestRelease -Source (Get-ReleaseSource -Source 'github:o/r') -TimeoutSec 7
        $r.Version | Should -Be '1.2.3'
        $r.Zip | Should -Be 'https://github.com/o/r/releases/download/v1.2.3/repairkit-1.2.3.zip'
        Should -Invoke Invoke-RestMethod -ModuleName KitUpdate -Times 1 -ParameterFilter { $Uri -eq 'https://api.github.com/repos/o/r/releases/latest' -and $TimeoutSec -eq 7 -and $Headers['User-Agent'] }
    }
    It 'rejects a GitHub asset URL that is not https' {
        Mock Invoke-RestMethod -ModuleName KitUpdate {
            [pscustomobject]@{ tag_name = 'v1.2.3'; assets = @(
                [pscustomobject]@{ name = 'manifest.json'; browser_download_url = 'https://github.com/o/r/manifest.json' },
                [pscustomobject]@{ name = 'manifest.sig'; browser_download_url = '\\host\share\manifest.sig' },
                [pscustomobject]@{ name = 'repairkit-1.2.3.zip'; browser_download_url = 'https://github.com/o/r/repairkit-1.2.3.zip' }) }
        }
        { Get-LatestRelease -Source (Get-ReleaseSource -Source 'github:o/r') } | Should -Throw '*not an https URL*'
    }
    It 'rejects a folder manifest whose zip name does not match the version' {
        $d = Join-Path $TestDrive 'badzipname'; New-Item -ItemType Directory -Path $d | Out-Null
        $m = Copy-Manifest $script:manifest; $m.zip.name = 'evil.zip'
        $m | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $d 'manifest.json')
        { Get-LatestRelease -Source (Get-ReleaseSource -Source $d) } | Should -Throw '*zip name*'
    }
    It 'throws when a GitHub release lacks an asset or has a non-version tag' {
        Mock Invoke-RestMethod -ModuleName KitUpdate { [pscustomobject]@{ tag_name = 'v1.2.3'; assets = @([pscustomobject]@{ name = 'manifest.json'; browser_download_url = 'https://x/manifest.json' }) } }
        { Get-LatestRelease -Source (Get-ReleaseSource -Source 'github:o/r') } | Should -Throw '*manifest.sig*'
        Mock Invoke-RestMethod -ModuleName KitUpdate { [pscustomobject]@{ tag_name = 'latest'; assets = @() } }
        { Get-LatestRelease -Source (Get-ReleaseSource -Source 'github:o/r') } | Should -Throw '*not a version*'
    }
    It 'copies folder assets and refuses plain http' {
        $to = Join-Path $TestDrive 'copied.json'
        Save-ReleaseAsset -From $script:rel.ManifestPath -To $to
        (Get-FileSha256 $to) | Should -Be (Get-FileSha256 $script:rel.ManifestPath)
        { Save-ReleaseAsset -From 'http://example.com/x.zip' -To (Join-Path $TestDrive 'x.zip') } | Should -Throw '*https*'
    }
    It 'downloads https assets with a timeout (mocked)' {
        Mock Invoke-WebRequest -ModuleName KitUpdate { }
        Save-ReleaseAsset -From 'https://github.com/o/r/a.zip' -To (Join-Path $TestDrive 'a.zip') -TimeoutSec 42
        Should -Invoke Invoke-WebRequest -ModuleName KitUpdate -Times 1 -ParameterFilter { $Uri -eq 'https://github.com/o/r/a.zip' -and $TimeoutSec -eq 42 -and $UseBasicParsing }
    }
}

Describe 'Install-KitVersion' {
    It 'installs a release whose files match the manifest' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        $p | Should -Be (Join-Path $l.Versions '1.1.0')
        Test-Path -LiteralPath (Join-Path $p 'RepairKit-Console.ps1') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $p 'VERSION') -Raw).Trim() | Should -Be '1.1.0'
        Test-Path -LiteralPath "$p.tmp" | Should -BeFalse
    }
    It 'rejects a zip whose checksum differs' {
        $l = New-Layout
        $bad = Join-Path $TestDrive 'bad.zip'; Copy-Item -LiteralPath $script:rel.ZipPath -Destination $bad
        $fs = [IO.File]::Open($bad, 'Append'); $fs.WriteByte(0); $fs.Close()
        { Install-KitVersion -Layout $l -ZipPath $bad -Manifest $script:manifest } | Should -Throw '*checksum*'
        @(Get-ChildItem -LiteralPath $l.Versions).Count | Should -Be 0
    }
    It 'rejects a changed file' {
        $l = New-Layout
        $m = Copy-Manifest $script:manifest
        ($m.files | Where-Object { $_.path -eq 'RepairKit-Console.ps1' }).sha256 = ('0' * 64)
        { Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $m } | Should -Throw '*RepairKit-Console.ps1*'
        @(Get-ChildItem -LiteralPath $l.Versions).Count | Should -Be 0
    }
    It 'rejects a file the manifest does not list, and a listed file that is missing' {
        $l = New-Layout
        $m = Copy-Manifest $script:manifest
        $m.files = @($m.files | Where-Object { $_.path -ne 'VERSION' })
        { Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $m } | Should -Throw '*Unexpected file: VERSION*'
        $m2 = Copy-Manifest $script:manifest
        $m2.files = @($m2.files) + [pscustomobject]@{ path = 'engine/Ghost.psm1'; sha256 = ('1' * 64) }
        { Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $m2 } | Should -Throw '*Missing file: engine/Ghost.psm1*'
    }
    It 'rejects a zip with an entry the manifest does not list before extracting' {
        $l = New-Layout
        $bad = Join-Path $TestDrive 'extra.zip'; Copy-Item -LiteralPath $script:rel.ZipPath -Destination $bad
        Add-Type -AssemblyName System.IO.Compression
        $z = [IO.Compression.ZipFile]::Open($bad, 'Update')
        $e = $z.CreateEntry('evil/payload.ps1'); $w = New-Object IO.StreamWriter($e.Open()); $w.Write('x'); $w.Dispose(); $z.Dispose()
        $m = Copy-Manifest $script:manifest; $m.zip.sha256 = (Get-FileSha256 $bad)
        { Install-KitVersion -Layout $l -ZipPath $bad -Manifest $m } | Should -Throw '*Unexpected file: evil/payload.ps1*'
        @(Get-ChildItem -LiteralPath $l.Versions -Force).Count | Should -Be 0
    }
    It 'rejects a manifest with a bad version' {
        $l = New-Layout
        $m = Copy-Manifest $script:manifest; $m.version = '..\..\x'
        { Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $m } | Should -Throw '*bad version*'
    }
    It 'replaces a leftover folder of the same version' {
        $l = New-Layout
        $old = Join-Path $l.Versions '1.1.0'; New-Item -ItemType Directory -Path $old | Out-Null
        Set-Content -LiteralPath (Join-Path $old 'stale.txt') -Value 'x'
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        Test-Path -LiteralPath (Join-Path $p 'stale.txt') | Should -BeFalse
    }
}

Describe 'Child processes and the self-test' {
    It 'captures exit code and output' {
        $r = Invoke-ChildProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-Command', 'Write-Output "hi there"; exit 3') -TimeoutSec 60
        $r.ExitCode | Should -Be 3
        $r.Output | Should -Match 'hi there'
        $r.TimedOut | Should -BeFalse
    }
    It 'does not deadlock on large stdout and stderr' {
        $cmd = '$s = "x" * 1000; 1..200 | ForEach-Object { [Console]::Out.WriteLine($s); [Console]::Error.WriteLine($s) }; exit 0'
        $r = Invoke-ChildProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-Command', $cmd) -TimeoutSec 60
        $r.ExitCode | Should -Be 0
        $r.TimedOut | Should -BeFalse
        $r.Output.Length | Should -BeGreaterThan 300000
    }
    It 'kills a child that runs too long' {
        $r = Invoke-ChildProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 30') -TimeoutSec 2
        $r.TimedOut | Should -BeTrue
    }
    It 'passes an installed release' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        $t = Test-KitVersion -VersionPath $p
        $t.Detail | Should -Match 'passed'
        $t.Passed | Should -BeTrue
    }
    It 'fails a version with a file that does not parse' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        Add-Content -LiteralPath (Join-Path $p 'engine\Common.psm1') -Value 'function Broken {'
        $t = Test-KitVersion -VersionPath $p
        $t.Passed | Should -BeFalse
        $t.Detail | Should -Match 'Common.psm1'
    }
    It 'fails a version whose console lists no fixes' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        Get-ChildItem -LiteralPath (Join-Path $p 'fixes') -File | Remove-Item
        $t = Test-KitVersion -VersionPath $p
        $t.Passed | Should -BeFalse
        $t.Detail | Should -Match 'no fixes'
    }
    It 'fails a folder without a console' {
        (Test-KitVersion -VersionPath $TestDrive).Passed | Should -BeFalse
    }
}
