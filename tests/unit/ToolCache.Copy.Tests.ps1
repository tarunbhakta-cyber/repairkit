BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    $script:subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US'
    function New-CopyCatalog {
        $t = [ordered]@{ id = 'ms.defender-defs'; title = 'Defs'; url = 'https://go.microsoft.com/fwlink/?LinkID=121721'; fileName = 'mpam-fe.exe'
            hosts = @('go.microsoft.com'); verify = [ordered]@{ type = 'authenticode'; publisher = 'Microsoft Corporation' }; version = $null; maxAgeHours = 24 }
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        Set-Content -LiteralPath $p -Value (ConvertTo-Json -InputObject ([ordered]@{ schema = 1; tools = @($t) }) -Depth 6) -Encoding ASCII
        $p
    }
    function New-ToolFile { param([string]$Dir, [string]$Content = 'tool-bytes', [datetime]$At = (Get-Date).ToUniversalTime())
        New-Item -ItemType Directory -Path $Dir -Force | Out-Null
        $f = Join-Path $Dir 'mpam-fe.exe'; Set-Content -LiteralPath $f -Value $Content -Encoding ASCII -NoNewline
        $sc = [ordered]@{ id = 'ms.defender-defs'; sha256 = 'x'; downloadedAt = $At.ToString('o') }
        Set-Content -LiteralPath "$f.json" -Value (ConvertTo-Json -InputObject $sc) -Encoding ASCII
        $f }
    function New-ToolResult { param([string]$Path)
        [pscustomobject]@{ Id = 'ms.defender-defs'; Available = $true; Path = $Path; Reason = ''
            Sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() } }
}

Describe 'Copy-KitToolForUse' {
    It 'copies verified bytes into the destination and returns the copy path' {
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } }
        $f = New-ToolFile -Dir (Join-Path $TestDrive 'c1')
        $dest = Join-Path $TestDrive 'session1\tools'
        $p = Copy-KitToolForUse -Tool (New-ToolResult $f) -Destination $dest -CatalogPath (New-CopyCatalog)
        $p | Should -Be (Join-Path $dest 'mpam-fe.exe')
        Get-Content -LiteralPath $p -Raw | Should -Be 'tool-bytes'
    }
    It 'throws and writes nothing when the file changed since it was verified' {
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = $script:subject } } }
        $f = New-ToolFile -Dir (Join-Path $TestDrive 'c2')
        $tool = New-ToolResult $f
        Set-Content -LiteralPath $f -Value 'swapped' -Encoding ASCII -NoNewline
        $dest = Join-Path $TestDrive 'session2'
        { Copy-KitToolForUse -Tool $tool -Destination $dest -CatalogPath (New-CopyCatalog) } | Should -Throw '*changed since it was verified*'
        Test-Path -LiteralPath (Join-Path $dest 'mpam-fe.exe') | Should -BeFalse
    }
    It 'deletes the copy when its signature check fails' {
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'HashMismatch'; SignerCertificate = $null } }
        $f = New-ToolFile -Dir (Join-Path $TestDrive 'c3')
        $dest = Join-Path $TestDrive 'session3'
        { Copy-KitToolForUse -Tool (New-ToolResult $f) -Destination $dest -CatalogPath (New-CopyCatalog) } | Should -Throw '*failed verification*HashMismatch*'
        Test-Path -LiteralPath (Join-Path $dest 'mpam-fe.exe') | Should -BeFalse
    }
    It 'throws for an unavailable tool' {
        $t = [pscustomobject]@{ Id = 'ms.defender-defs'; Available = $false; Path = $null; Reason = 'not available offline'; Sha256 = $null }
        { Copy-KitToolForUse -Tool $t -Destination (Join-Path $TestDrive 's4') -CatalogPath (New-CopyCatalog) } | Should -Throw '*not available*'
    }
}

Describe 'Copy-KitToolCache' {
    It 'copies files and sidecars that are missing locally' {
        $from = Join-Path $TestDrive 'stick1'; $to = Join-Path $TestDrive 'local1'
        New-ToolFile -Dir (Join-Path $from 'ms.defender-defs') | Out-Null
        Copy-KitToolCache -From $from -To $to | Should -Be 1
        Get-Content -LiteralPath (Join-Path $to 'ms.defender-defs\mpam-fe.exe') -Raw | Should -Be 'tool-bytes'
        Test-Path -LiteralPath (Join-Path $to 'ms.defender-defs\mpam-fe.exe.json') | Should -BeTrue
    }
    It 'replaces an older local copy, keeps a newer one, and is a no-op when the stick has no cache' {
        $from = Join-Path $TestDrive 'stick2'; $to = Join-Path $TestDrive 'local2'
        $now = (Get-Date).ToUniversalTime()
        New-ToolFile -Dir (Join-Path $from 'ms.defender-defs') -Content 'stick' -At $now | Out-Null
        New-ToolFile -Dir (Join-Path $to 'ms.defender-defs') -Content 'old-local' -At $now.AddHours(-5) | Out-Null
        Copy-KitToolCache -From $from -To $to | Should -Be 1
        Get-Content -LiteralPath (Join-Path $to 'ms.defender-defs\mpam-fe.exe') -Raw | Should -Be 'stick'
        New-ToolFile -Dir (Join-Path $to 'ms.defender-defs') -Content 'newer-local' -At $now.AddHours(1) | Out-Null
        Copy-KitToolCache -From $from -To $to | Should -Be 0
        Get-Content -LiteralPath (Join-Path $to 'ms.defender-defs\mpam-fe.exe') -Raw | Should -Be 'newer-local'
        Copy-KitToolCache -From (Join-Path $TestDrive 'nope') -To $to | Should -Be 0
    }
    It 'skips folders with bad names, nested folders and stray sidecars, and does not throw' {
        $from = Join-Path $TestDrive 'stick3'; $to = Join-Path $TestDrive 'local3'
        New-ToolFile -Dir (Join-Path $from 'ms.defender-defs') | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $from 'ms.defender-defs\download-abc') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $from 'ms.defender-defs\download-abc\x.exe') -Value 'x'
        New-ToolFile -Dir (Join-Path $from 'Bad Name') | Out-Null
        Set-Content -LiteralPath (Join-Path $from 'ms.defender-defs\orphan.exe.json') -Value '{}'
        Copy-KitToolCache -From $from -To $to | Should -Be 1
        Test-Path -LiteralPath (Join-Path $to 'Bad Name') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $to 'ms.defender-defs\download-abc') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $to 'ms.defender-defs\orphan.exe.json') | Should -BeFalse
    }
}
