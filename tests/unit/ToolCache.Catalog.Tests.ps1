BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    function New-Catalog {
        param([hashtable]$Override = @{}, [object[]]$Tools)
        $tool = [ordered]@{
            id = 'ms.defender-defs'; title = 'Defender definitions'
            url = 'https://go.microsoft.com/fwlink/?LinkID=121721&arch=x64'; fileName = 'mpam-fe.exe'
            hosts = @('go.microsoft.com', 'definitionupdates.microsoft.com', '*.download.microsoft.com')
            verify = [ordered]@{ type = 'authenticode'; publisher = 'Microsoft Corporation' }
            version = $null; maxAgeHours = 24
        }
        foreach ($k in $Override.Keys) { $tool[$k] = $Override[$k] }
        if (-not $Tools) { $Tools = @($tool) }
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        Set-Content -LiteralPath $p -Value (ConvertTo-Json -InputObject ([ordered]@{ schema = 1; tools = $Tools }) -Depth 6) -Encoding ASCII
        $p
    }
}

Describe 'Read-ToolCatalog' {
    It 'reads the shipped catalog' {
        $c = Read-ToolCatalog -Path (Join-Path $PSScriptRoot '..\..\engine\tool-catalog.json')
        (Get-ToolEntry -Catalog $c -Id 'ms.defender-defs').fileName | Should -Be 'mpam-fe.exe'
        $l = Get-ToolEntry -Catalog $c -Id 'lenovo.lsuclient'
        $l.verify.type | Should -Be 'sha256'
        $l.version | Should -Be '1.8.2'
        Test-ToolHost -Url 'https://cdn.powershellgallery.com/packages/lsuclient.1.8.2.nupkg' -Hosts @($l.hosts) | Should -BeTrue
    }
    It 'reads a valid catalog and finds tools by id' {
        $c = Read-ToolCatalog -Path (New-Catalog)
        (Get-ToolEntry -Catalog $c -Id 'ms.defender-defs').verify.publisher | Should -Be 'Microsoft Corporation'
        { Get-ToolEntry -Catalog $c -Id 'nope.tool' } | Should -Throw "*Unknown tool 'nope.tool'*"
    }
    It 'rejects bad entries' -TestCases @(
        @{ Key = 'url'; Value = 'http://go.microsoft.com/x' },
        @{ Key = 'url'; Value = 'https://evil.example.com/x' },
        @{ Key = 'fileName'; Value = '..\x.exe' },
        @{ Key = 'fileName'; Value = '' },
        @{ Key = 'id'; Value = 'Bad Id' },
        @{ Key = 'hosts'; Value = @() },
        @{ Key = 'verify'; Value = [ordered]@{ type = 'sha256'; sha256 = 'abc' } },
        @{ Key = 'verify'; Value = [ordered]@{ type = 'authenticode'; publisher = '' } },
        @{ Key = 'verify'; Value = [ordered]@{ type = 'none' } },
        @{ Key = 'maxAgeHours'; Value = 0 },
        @{ Key = 'title'; Value = '' }
    ) {
        param($Key, $Value)
        { Read-ToolCatalog -Path (New-Catalog @{ $Key = $Value }) } | Should -Throw '*Tool catalog is invalid*'
    }
    It 'rejects duplicate ids and an unknown schema' {
        $t = [ordered]@{ id = 'a.b'; title = 't'; url = 'https://x.example.com/f.exe'; fileName = 'f.exe'; hosts = @('x.example.com'); verify = [ordered]@{ type = 'sha256'; sha256 = ('a' * 64) }; version = '1.0'; maxAgeHours = 24 }
        { Read-ToolCatalog -Path (New-Catalog -Tools @($t, $t)) } | Should -Throw '*duplicate*'
        $p = Join-Path $TestDrive 's2.json'
        Set-Content -LiteralPath $p -Value '{"schema":2,"tools":[]}' -Encoding ASCII
        { Read-ToolCatalog -Path $p } | Should -Throw '*schema*'
    }
}

Describe 'Test-ToolHost' {
    It 'allows exact and wildcard-subdomain hosts over https only' {
        $h = @('go.microsoft.com', '*.download.microsoft.com')
        Test-ToolHost -Url 'https://go.microsoft.com/fwlink/?x=1' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://GO.Microsoft.com/a' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://a.download.microsoft.com/f.exe' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://x.y.download.microsoft.com/f.exe' -Hosts $h | Should -BeTrue
        Test-ToolHost -Url 'https://download.microsoft.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'https://evildownload.microsoft.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'https://go.microsoft.com.evil.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'http://go.microsoft.com/f.exe' -Hosts $h | Should -BeFalse
        Test-ToolHost -Url 'not a url' -Hosts $h | Should -BeFalse
    }
    It 'compares the normalized IDN host ordinally, so a soft hyphen cannot slip a different host through' {
        $shy = [string][char]0x00AD
        $h = @('go.microsoft.com', '*.download.microsoft.com')
        # IdnHost drops the soft hyphen, so this IS the allowed host and is compared as such.
        Test-ToolHost -Url ('https://x.download.micro' + $shy + 'soft.com/f.exe') -Hosts $h | Should -BeTrue
        Test-ToolHost -Url ('https://x.download.micro' + $shy + 'soft.com.evil.com/f.exe') -Hosts $h | Should -BeFalse
        Test-ToolHost -Url ('https://go.micro' + $shy + 'soft.evil.com/f.exe') -Hosts $h | Should -BeFalse
    }
}

Describe 'Test-ToolPublisher' {
    It 'matches the O= value exactly, ignoring case' {
        Test-ToolPublisher -Subject 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' -Publisher 'Microsoft Corporation' | Should -BeTrue
        Test-ToolPublisher -Subject 'CN=HP Inc., O=HP Inc., L=Palo Alto, S=California, C=US' -Publisher 'hp inc.' | Should -BeTrue
        Test-ToolPublisher -Subject 'CN="Dell Inc", O="Dell Inc", L=Round Rock, C=US' -Publisher 'Dell Inc' | Should -BeTrue
        Test-ToolPublisher -Subject 'CN=Dell Inc, O=Evil Ltd, OU=Dell Inc, C=US' -Publisher 'Dell Inc' | Should -BeFalse
        Test-ToolPublisher -Subject 'CN=Microsoft Corporation, O=Microsoft Corporation Fake, C=US' -Publisher 'Microsoft Corporation' | Should -BeFalse
        Test-ToolPublisher -Subject '' -Publisher 'Dell Inc' | Should -BeFalse
    }
}
