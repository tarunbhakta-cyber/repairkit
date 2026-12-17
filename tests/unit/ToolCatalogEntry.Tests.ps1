BeforeAll {
    $script:script = Join-Path $PSScriptRoot '..\..\dev\Add-ToolCatalogEntry.ps1'
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    function New-EmptyCatalog { $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json'); Set-Content -LiteralPath $p -Value '{"schema":1,"tools":[]}' -Encoding ASCII; $p }
}

Describe 'Add-ToolCatalogEntry' {
    It 'adds a pinned-hash entry from a download and keeps the catalog valid' {
        Mock Save-ToolDownload { Set-Content -LiteralPath $OutFile -Value 'module-bytes' -Encoding ASCII -NoNewline; 'https://cdn.example.com/x.nupkg' }
        $cat = New-EmptyCatalog
        & $script:script -Id 'lenovo.lsuclient' -Title 'LSUClient' -Url 'https://www.example.com/api/v2/package/LSUClient/1.8.2' -FileName 'lsuclient.1.8.2.nupkg' -Hosts @('www.example.com', 'cdn.example.com') -PinSha256 -Version '1.8.2' -CatalogPath $cat | Out-Null
        $c = Read-ToolCatalog -Path $cat
        $e = Get-ToolEntry -Catalog $c -Id 'lenovo.lsuclient'
        $e.verify.type | Should -Be 'sha256'
        $e.verify.sha256 | Should -Be ([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::ASCII.GetBytes('module-bytes'))).Replace('-', '').ToLowerInvariant())
        $e.version | Should -Be '1.8.2'
        [IO.File]::ReadAllText($cat).Contains("`r") | Should -BeFalse
    }
    It 'replaces an existing entry with the same id' {
        Mock Save-ToolDownload { Set-Content -LiteralPath $OutFile -Value 'v1' -Encoding ASCII -NoNewline; 'https://www.example.com/f' }
        $cat = New-EmptyCatalog
        & $script:script -Id 'a.b' -Title 'T' -Url 'https://www.example.com/f' -FileName 'f.bin' -Hosts @('www.example.com') -PinSha256 -Version '1' -CatalogPath $cat | Out-Null
        Mock Save-ToolDownload { Set-Content -LiteralPath $OutFile -Value 'v2' -Encoding ASCII -NoNewline; 'https://www.example.com/f' }
        & $script:script -Id 'a.b' -Title 'T' -Url 'https://www.example.com/f' -FileName 'f.bin' -Hosts @('www.example.com') -PinSha256 -Version '2' -CatalogPath $cat | Out-Null
        $c = Read-ToolCatalog -Path $cat
        @($c.tools).Count | Should -Be 1
        (Get-ToolEntry -Catalog $c -Id 'a.b').version | Should -Be '2'
    }
    It 'refuses a signed entry whose signer does not match, and leaves the catalog unchanged' {
        Mock Save-ToolDownload { Set-Content -LiteralPath $OutFile -Value 'x' -Encoding ASCII; 'https://www.example.com/f.exe' }
        Mock Get-AuthenticodeSignature -ModuleName ToolCache { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Evil, O=Evil Ltd' } } }
        $cat = New-EmptyCatalog
        $before = Get-Content -LiteralPath $cat -Raw
        { & $script:script -Id 'dell.dcu' -Title 'DCU' -Url 'https://www.example.com/f.exe' -FileName 'f.exe' -Hosts @('www.example.com') -Publisher 'Dell Inc' -CatalogPath $cat } | Should -Throw '*not signed by Dell Inc*'
        Get-Content -LiteralPath $cat -Raw | Should -Be $before
    }
    It 'shows the refused hop when a redirect host is missing' {
        Mock Save-ToolDownload { throw 'Download refused: https://cdn.other.com/f.exe is not https or its host is not allowed for this tool.' }
        { & $script:script -Id 'a.b' -Title 'T' -Url 'https://www.example.com/f' -FileName 'f.bin' -Hosts @('www.example.com') -PinSha256 -CatalogPath (New-EmptyCatalog) } | Should -Throw '*cdn.other.com*'
        $msg = $null
        try { & $script:script -Id 'a.b' -Title 'T' -Url 'https://www.example.com/f' -FileName 'f.bin' -Hosts @('www.example.com') -PinSha256 -CatalogPath (New-EmptyCatalog) } catch { $msg = $_.Exception.Message }
        $msg | Should -Match 'cdn\.other\.com'
        $msg | Should -Not -Match 'Exception calling'
    }
}
