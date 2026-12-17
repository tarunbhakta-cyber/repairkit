BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    $script:subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US'
    function New-TestCatalog {
        param([string]$Version = $null, [int]$MaxAge = 24, [string]$PinnedSha)
        $verify = [ordered]@{ type = 'authenticode'; publisher = 'Microsoft Corporation' }
        if ($PinnedSha) { $verify = [ordered]@{ type = 'sha256'; sha256 = $PinnedSha } }
        $t = [ordered]@{ id = 'ms.defender-defs'; title = 'Defs'; url = 'https://go.microsoft.com/fwlink/?LinkID=121721&arch=x64'; fileName = 'mpam-fe.exe'
            hosts = @('go.microsoft.com', 'definitionupdates.microsoft.com'); verify = $verify; version = $Version; maxAgeHours = $MaxAge }
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        Set-Content -LiteralPath $p -Value (ConvertTo-Json -InputObject ([ordered]@{ schema = 1; tools = @($t) }) -Depth 6) -Encoding ASCII
        $p
    }
    function Set-ValidSignature {
        Mock Get-AuthenticodeSignature -ModuleName ToolCache {
            [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } }
    }
    function Set-DownloadWrites { param([string]$Content = 'payload-new')
        $script:dlContent = $Content
        Mock Save-ToolDownload -ModuleName ToolCache { Set-Content -LiteralPath $OutFile -Value $script:dlContent -Encoding ASCII -NoNewline; 'https://definitionupdates.microsoft.com/f/mpam-fe.exe' } }
    function New-CachedTool { param([string]$Root, [string]$Content = 'payload-old', [datetime]$At = (Get-Date).ToUniversalTime(), [string]$Version)
        $d = Join-Path $Root 'ms.defender-defs'; New-Item -ItemType Directory -Path $d -Force | Out-Null
        $f = Join-Path $d 'mpam-fe.exe'; Set-Content -LiteralPath $f -Value $Content -Encoding ASCII -NoNewline
        $sc = [ordered]@{ id = 'ms.defender-defs'; version = $Version; sha256 = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant(); signer = $script:subject; downloadedAt = $At.ToString('o'); url = 'u'; finalUrl = 'u' }
        Set-Content -LiteralPath "$f.json" -Value (ConvertTo-Json -InputObject $sc) -Encoding ASCII
        $f }
}

Describe 'Test-ToolFile' {
    It 'accepts a valid signature from the named publisher' {
        Set-ValidSignature
        $f = Join-Path $TestDrive 'a.exe'; Set-Content -LiteralPath $f -Value 'x' -Encoding ASCII
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog)) -Id 'ms.defender-defs'
        $r = Test-ToolFile -Entry $e -Path $f
        $r.Ok | Should -BeTrue; $r.Signer | Should -Be $script:subject
    }
    It 'rejects an invalid signature and a different publisher' {
        $f = Join-Path $TestDrive 'b.exe'; Set-Content -LiteralPath $f -Value 'x' -Encoding ASCII
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog)) -Id 'ms.defender-defs'
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } }
        (Test-ToolFile -Entry $e -Path $f).Reason | Should -Match 'HashMismatch'
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Evil, O=Evil Ltd' } } }
        $r = Test-ToolFile -Entry $e -Path $f
        $r.Ok | Should -BeFalse; $r.Reason | Should -Match 'not signed by Microsoft Corporation'
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'NotSigned'; SignerCertificate = $null } }
        (Test-ToolFile -Entry $e -Path $f).Ok | Should -BeFalse
    }
    It 'checks a pinned SHA-256 and reports a missing file' {
        $f = Join-Path $TestDrive 'c.bin'; Set-Content -LiteralPath $f -Value 'pinned' -Encoding ASCII -NoNewline
        $sha = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -PinnedSha $sha)) -Id 'ms.defender-defs'
        (Test-ToolFile -Entry $e -Path $f).Ok | Should -BeTrue
        Set-Content -LiteralPath $f -Value 'changed' -Encoding ASCII -NoNewline
        (Test-ToolFile -Entry $e -Path $f).Reason | Should -Match 'does not match the pinned SHA-256'
        (Test-ToolFile -Entry $e -Path (Join-Path $TestDrive 'missing.bin')).Reason | Should -Match 'missing'
    }
}

Describe 'Test-ToolFresh' {
    It 'uses age for rolling links and the version when one is pinned' {
        $now = [datetime]'2026-12-17T12:00:00Z'
        $rolling = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -MaxAge 24)) -Id 'ms.defender-defs'
        Test-ToolFresh -Entry $rolling -Sidecar ([pscustomobject]@{ downloadedAt = $now.AddHours(-23).ToString('o') }) -Now $now | Should -BeTrue
        Test-ToolFresh -Entry $rolling -Sidecar ([pscustomobject]@{ downloadedAt = $now.AddHours(-25).ToString('o') }) -Now $now | Should -BeFalse
        Test-ToolFresh -Entry $rolling -Sidecar $null -Now $now | Should -BeFalse
        Test-ToolFresh -Entry $rolling -Sidecar ([pscustomobject]@{ downloadedAt = 'garbage' }) -Now $now | Should -BeFalse
        $pinned = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -Version '5.7.0')) -Id 'ms.defender-defs'
        Test-ToolFresh -Entry $pinned -Sidecar ([pscustomobject]@{ version = '5.7.0'; downloadedAt = $now.AddDays(-90).ToString('o') }) -Now $now | Should -BeTrue
        Test-ToolFresh -Entry $pinned -Sidecar ([pscustomobject]@{ version = '5.6.0'; downloadedAt = $now.ToString('o') }) -Now $now | Should -BeFalse
    }
}

Describe 'Test-ToolFresh signed minimum version' {
    It 'treats a signed catalog version as a minimum' {
        $now = [datetime]'2026-12-17T12:00:00Z'
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -Version '5.7.0')) -Id 'ms.defender-defs'
        Test-ToolFresh -Entry $e -Sidecar ([pscustomobject]@{ version = '5.7.0' }) -Now $now | Should -BeTrue
        Test-ToolFresh -Entry $e -Sidecar ([pscustomobject]@{ version = '5.10.1.0 (build)' }) -Now $now | Should -BeTrue
        Test-ToolFresh -Entry $e -Sidecar ([pscustomobject]@{ version = '5.6.9' }) -Now $now | Should -BeFalse
        Test-ToolFresh -Entry $e -Sidecar ([pscustomobject]@{ version = 'unknown' }) -Now $now | Should -BeFalse
        Test-ToolFresh -Entry $e -Sidecar ([pscustomobject]@{ version = $null }) -Now $now | Should -BeFalse
    }
    It 'keeps exact equality for pinned-hash entries' {
        $now = [datetime]'2026-12-17T12:00:00Z'
        $e = Get-ToolEntry -Catalog (Read-ToolCatalog -Path (New-TestCatalog -Version '1.8.2' -PinnedSha ('a' * 64))) -Id 'ms.defender-defs'
        Test-ToolFresh -Entry $e -Sidecar ([pscustomobject]@{ version = '1.8.2' }) -Now $now | Should -BeTrue
        Test-ToolFresh -Entry $e -Sidecar ([pscustomobject]@{ version = '1.9.0' }) -Now $now | Should -BeFalse
    }
}

Describe 'Get-KitTool' {
    BeforeEach { $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); $script:cat = New-TestCatalog }

    It 'downloads, verifies, caches and writes a sidecar' {
        Set-ValidSignature; Set-DownloadWrites
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Available | Should -BeTrue; $r.Source | Should -Be 'download'
        $r.Path | Should -Be (Join-Path $script:root 'ms.defender-defs\mpam-fe.exe')
        Get-Content -LiteralPath $r.Path -Raw | Should -Be 'payload-new'
        $sc = Get-ToolSidecar -Path $r.Path
        $sc.sha256 | Should -Be (Get-FileHash -LiteralPath $r.Path -Algorithm SHA256).Hash.ToLowerInvariant()
        $sc.signer | Should -Be $script:subject
        $sc.finalUrl | Should -Be 'https://definitionupdates.microsoft.com/f/mpam-fe.exe'
        $r.Sha256 | Should -Be $sc.sha256
        @(Get-ChildItem -LiteralPath (Join-Path $script:root 'ms.defender-defs') -Directory).Count | Should -Be 0
    }
    It 'uses a fresh cached copy without downloading' {
        Set-ValidSignature; Mock Save-ToolDownload -ModuleName ToolCache { throw 'no download expected' }
        New-CachedTool -Root $script:root | Out-Null
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Source | Should -Be 'cache'; $r.Available | Should -BeTrue
        Should -Invoke Save-ToolDownload -ModuleName ToolCache -Times 0
    }
    It 'refreshes a stale copy, and -Force refreshes a fresh one' {
        Set-ValidSignature; Set-DownloadWrites
        New-CachedTool -Root $script:root -At ((Get-Date).ToUniversalTime().AddHours(-30)) | Out-Null
        (Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat).Source | Should -Be 'download'
        (Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Force).Source | Should -Be 'download'
        Should -Invoke Save-ToolDownload -ModuleName ToolCache -Times 2
    }
    It 'offline: uses a stale but valid cached copy, otherwise reports not available offline' {
        Set-ValidSignature; Mock Save-ToolDownload -ModuleName ToolCache { throw 'no download offline' }
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Offline
        $r.Available | Should -BeFalse; $r.Source | Should -Be 'none'; $r.Reason | Should -Match 'not available offline'
        New-CachedTool -Root $script:root -At ((Get-Date).ToUniversalTime().AddDays(-10)) | Out-Null
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Offline
        $r.Available | Should -BeTrue; $r.Source | Should -Be 'cache'; $r.Reason | Should -Match 'offline'
        Should -Invoke Save-ToolDownload -ModuleName ToolCache -Times 0
    }
    It 'never hands out a cached file that no longer verifies' {
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = $null } }
        Mock Save-ToolDownload -ModuleName ToolCache { throw 'offline' }
        New-CachedTool -Root $script:root | Out-Null
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat -Offline
        $r.Available | Should -BeFalse; $r.Path | Should -BeNullOrEmpty
    }
    It 'keeps the old copy when a fresh download fails verification' {
        Set-DownloadWrites -Content 'tampered'
        $script:calls = 0
        Mock Get-AuthenticodeSignature -ModuleName ToolCache {
            if ((Get-Content -LiteralPath $FilePath -Raw) -eq 'tampered') { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = $null } }
            else { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } } }
        $f = New-CachedTool -Root $script:root -At ((Get-Date).ToUniversalTime().AddHours(-30))
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Available | Should -BeTrue; $r.Source | Should -Be 'cache'; $r.Reason | Should -Match 'HashMismatch'
        Get-Content -LiteralPath $f -Raw | Should -Be 'payload-old'
        @(Get-ChildItem -LiteralPath (Join-Path $script:root 'ms.defender-defs') -Directory).Count | Should -Be 0
    }
    It 'rejects a signed download older than the catalog minimum version' {
        Set-ValidSignature; Set-DownloadWrites
        Mock Get-ToolFileVersion -ModuleName ToolCache { '5.6.0.1' }
        $cat = New-TestCatalog -Version '5.7.0'
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $cat
        $r.Available | Should -BeFalse; $r.Reason | Should -Match 'older than the required 5.7.0'
        Test-Path -LiteralPath (Join-Path $script:root 'ms.defender-defs\mpam-fe.exe') | Should -BeFalse
    }
    It 'rejects a signed download whose version cannot be read when a minimum is set' {
        Set-ValidSignature; Set-DownloadWrites
        Mock Get-ToolFileVersion -ModuleName ToolCache { $null }
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath (New-TestCatalog -Version '5.7.0')
        $r.Available | Should -BeFalse; $r.Reason | Should -Match 'could not be read'
    }
    It 'accepts a newer signed download and records the file version, not the catalog version' {
        Set-ValidSignature; Set-DownloadWrites
        Mock Get-ToolFileVersion -ModuleName ToolCache { '5.8.1.0' }
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath (New-TestCatalog -Version '5.7.0')
        $r.Available | Should -BeTrue; $r.Version | Should -Be '5.8.1.0'
        (Get-ToolSidecar -Path $r.Path).version | Should -Be '5.8.1.0'
        (Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath (New-TestCatalog -Version '5.7.0')).Source | Should -Be 'cache'
    }
    It 'takes sha256, version and signer from the fresh download and leaves no stray stage files' {
        Set-ValidSignature; Set-DownloadWrites -Content 'payload-fresh'
        New-CachedTool -Root $script:root -At ((Get-Date).ToUniversalTime().AddHours(-30)) | Out-Null
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Source | Should -Be 'download'
        $r.Sha256 | Should -Be (Get-FileHash -LiteralPath $r.Path -Algorithm SHA256).Hash.ToLowerInvariant()
        (Get-ToolSidecar -Path $r.Path).sha256 | Should -Be $r.Sha256
        @(Get-ChildItem -LiteralPath (Join-Path $script:root 'ms.defender-defs') -Recurse -File | Where-Object { $_.Name -like '*.seed-*' -or $_.Directory.Name -like 'download-*' }).Count | Should -Be 0
    }
    It 'reports a failed download with no cache as unavailable' {
        Mock Save-ToolDownload -ModuleName ToolCache { throw 'Download refused: HTTP 404 from x.' }
        $r = Get-KitTool -Id 'ms.defender-defs' -CacheRoot $script:root -CatalogPath $script:cat
        $r.Available | Should -BeFalse; $r.Reason | Should -Match 'HTTP 404'
    }
    It 'throws on an unknown tool id' {
        { Get-KitTool -Id 'nope.tool' -CacheRoot $script:root -CatalogPath $script:cat } | Should -Throw "*Unknown tool*"
    }
    It 'Update-KitToolCache returns one result per catalog tool' {
        Set-ValidSignature; Set-DownloadWrites
        $all = @(Update-KitToolCache -CacheRoot $script:root -CatalogPath $script:cat)
        $all.Count | Should -Be 1
        $all[0].Id | Should -Be 'ms.defender-defs'; $all[0].Available | Should -BeTrue
    }
}
