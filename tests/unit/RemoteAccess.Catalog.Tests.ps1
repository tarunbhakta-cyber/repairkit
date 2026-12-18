BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    function New-CatalogFile {
        param([object[]]$Tools, [int]$Schema = 1)
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        $doc = [ordered]@{ schema = $Schema; knownGoodSigners = @('Microsoft Corporation'); ports = @(5900); tools = $Tools }
        [IO.File]::WriteAllText($p, (ConvertTo-Json -InputObject $doc -Depth 6))
        $p
    }
    function New-ToolDef { param([string]$Id = 'sample-tool', [bool]$Trusted = $false)
        [ordered]@{ id = $Id; name = 'Sample Tool'; trusted = $Trusted; displayNames = @('Sample Tool*'); processes = @('SampleTool.exe') }
    }
}

Describe 'The shipped catalog' {
    It 'covers every tool named in the spec' {
        $ids = @($script:cat.Tools | ForEach-Object { $_.Id })
        foreach ($id in 'anydesk', 'teamviewer', 'ultraviewer', 'screenconnect', 'supremo', 'rustdesk', 'logmein-rescue', 'logmein', 'goto-resolve',
            'splashtop', 'aeroadmin', 'ammyy-admin', 'remotepc', 'zoho-assist', 'dwservice', 'hoptodesk', 'iperius-remote', 'isl-light', 'ninjaone',
            'atera', 'action1', 'chrome-remote-desktop', 'realvnc', 'tightvnc', 'ultravnc', 'tigervnc', 'remote-utilities', 'netsupport', 'radmin', 'kaseya') {
            $ids | Should -Contain $id
        }
    }
    It 'trusts Kaseya only' {
        @($script:cat.Tools | Where-Object { $_.Trusted } | ForEach-Object { $_.Id }) | Should -Be @('kaseya')
        $k = $script:cat.Tools | Where-Object { $_.Id -eq 'kaseya' }
        $k.Exes | Should -Contain 'AgentMon.exe'
    }
    It 'lists LogMeIn Rescue before LogMeIn so the narrower entry wins' {
        $ids = @($script:cat.Tools | ForEach-Object { $_.Id })
        [array]::IndexOf($ids, 'logmein-rescue') | Should -BeLessThan ([array]::IndexOf($ids, 'logmein'))
    }
    It 'never uses a signer pattern that matches a known-good signer' {
        foreach ($t in $script:cat.Tools) {
            foreach ($p in $t.Signers) {
                foreach ($k in @($script:cat.KnownGoodSigners) + 'Microsoft Corporation', 'Google LLC', 'GoTo Technologies USA, LLC', 'IDrive, Inc.') {
                    ($k -like $p) | Should -BeFalse -Because "$($t.Id) signer '$p' vs '$k'"
                }
            }
        }
    }
    It 'carries the documented silent uninstall switches' {
        ($script:cat.Tools | Where-Object { $_.Id -eq 'anydesk' }).SilentArgs | Should -Be '--remove'
        ($script:cat.Tools | Where-Object { $_.Id -eq 'ultraviewer' }).SilentArgs | Should -Be '/VERYSILENT /NORESTART'
        ($script:cat.Tools | Where-Object { $_.Id -eq 'rustdesk' }).SilentArgs | Should -Be '--uninstall'
    }
    It 'has known-good signers and remote-control ports' {
        $script:cat.KnownGoodSigners | Should -Contain 'Microsoft Corporation'
        $script:cat.Ports | Should -Contain 5900
    }
    It 'is pure ASCII' {
        $bytes = [IO.File]::ReadAllBytes((Get-RemoteToolCatalogPath))
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe 'Read-RemoteToolCatalog validation' {
    It 'reads a minimal valid catalog and merges processes and files into Exes' {
        $t = New-ToolDef; $t['files'] = @('SampleTool*.exe')
        $c = Read-RemoteToolCatalog -Path (New-CatalogFile @($t))
        $c.Tools[0].Exes | Should -Be @('SampleTool.exe', 'SampleTool*.exe')
        $c.Tools[0].Signers.Count | Should -Be 0
    }
    It 'rejects <Case>' -ForEach @(
        @{ Case = 'an unknown schema'; Make = { New-CatalogFile @(New-ToolDef) -Schema 2 }; Msg = '*unsupported schema*' }
        @{ Case = 'a duplicate id'; Make = { New-CatalogFile @((New-ToolDef), (New-ToolDef)) }; Msg = '*duplicate id*' }
        @{ Case = 'a trusted tool that is not Kaseya'; Make = { New-CatalogFile @(New-ToolDef -Trusted $true) }; Msg = '*only the shop tool*' }
        @{ Case = 'a second trusted tool whose id starts with kaseya'; Make = { New-CatalogFile @((New-ToolDef -Id 'kaseya-evil' -Trusted $true)) }; Msg = '*only the shop tool*' }
        @{ Case = 'a processes pattern of *.exe'; Make = { $t = New-ToolDef; $t['processes'] = @('*.exe'); New-CatalogFile @($t) }; Msg = '*too broad*' }
        @{ Case = 'a files pattern of ?.exe'; Make = { $t = New-ToolDef; $t['files'] = @('?.exe'); New-CatalogFile @($t) }; Msg = '*too broad*' }
        @{ Case = 'a processes pattern of ??.exe'; Make = { $t = New-ToolDef; $t['processes'] = @('??.exe'); New-CatalogFile @($t) }; Msg = '*too broad*' }
        @{ Case = 'a pattern that matches almost anything'; Make = { $t = New-ToolDef; $t['displayNames'] = @('*'); New-CatalogFile @($t) }; Msg = '*too broad*' }
        @{ Case = 'an exe pattern without .exe'; Make = { $t = New-ToolDef; $t['processes'] = @('SampleTool'); New-CatalogFile @($t) }; Msg = '*must end in .exe*' }
        @{ Case = 'a tool with nothing to match on'; Make = { New-CatalogFile @([ordered]@{ id = 'empty-tool'; name = 'Empty'; trusted = $false; services = @('EmptySvc') }) }; Msg = '*nothing to match on*' }
        @{ Case = 'a bad id'; Make = { $t = New-ToolDef -Id 'Bad_Id'; New-CatalogFile @($t) }; Msg = "*bad id*" }
    ) {
        { Read-RemoteToolCatalog -Path (& $Make) } | Should -Throw $Msg
    }
}

Describe 'Matching helpers' {
    It 'matches wildcards case-insensitively and never matches an empty value' {
        Test-RaLike -Value 'anydesk.EXE' -Patterns @('AnyDesk*.exe') | Should -BeTrue
        Test-RaLike -Value '' -Patterns @('AnyDesk*') | Should -BeFalse
        Test-RaLike -Value 'chrome.exe' -Patterns @('AnyDesk*.exe') | Should -BeFalse
    }
    It 'reads the organisation from a quoted certificate subject' {
        Get-RaSignerName -Subject 'CN="ConnectWise, LLC", O="ConnectWise, LLC", L=Tampa, S=Florida, C=US' | Should -Be 'ConnectWise, LLC'
        Get-RaSignerName -Subject 'CN=Only Common Name' | Should -Be 'Only Common Name'
        Get-RaSignerName -Subject '' | Should -Be ''
    }
    It 'finds a tool by display name, publisher, service, file name, signer, product and original name' {
        (Find-RemoteToolMatch -Catalog $script:cat -DisplayName 'AnyDesk').Tool.Id | Should -Be 'anydesk'
        (Find-RemoteToolMatch -Catalog $script:cat -DisplayName 'Some App' -Publisher 'TeamViewer Germany GmbH').Tool.Id | Should -Be 'teamviewer'
        (Find-RemoteToolMatch -Catalog $script:cat -ServiceName 'ScreenConnect Client (0123456789abcdef)').Tool.Id | Should -Be 'screenconnect'
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'AnyDesk.exe').Matched | Should -Be "file name 'AnyDesk.exe'"
        $renamed = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; Product = ''; OriginalName = '' }
        $m = Find-RemoteToolMatch -Catalog $script:cat -FileName 'invoice.exe' -Facts $renamed
        $m.Tool.Id | Should -Be 'anydesk'
        $m.Matched | Should -Be "signed by 'AnyDesk Software GmbH'"
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'x.exe' -Facts ([pscustomobject]@{ Signer = ''; Product = 'RustDesk'; OriginalName = '' })).Tool.Id | Should -Be 'rustdesk'
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'x.exe' -Facts ([pscustomobject]@{ Signer = ''; Product = ''; OriginalName = 'AnyDesk.exe' })).Tool.Id | Should -Be 'anydesk'
    }
    It 'does not match ordinary software' {
        Find-RemoteToolMatch -Catalog $script:cat -FileName 'chrome.exe' -Facts ([pscustomobject]@{ Signer = 'Google LLC'; Product = 'Google Chrome'; OriginalName = 'chrome.exe' }) | Should -BeNullOrEmpty
        Find-RemoteToolMatch -Catalog $script:cat -DisplayName 'Microsoft Edge' -Publisher 'Microsoft Corporation' | Should -BeNullOrEmpty
    }
    It 'splits command lines with and without quotes' {
        $a = Split-RaCommandLine -CommandLine '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall'
        $a.Exe | Should -Be 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'
        $a.Rest | Should -Be '--uninstall'
        $b = Split-RaCommandLine -CommandLine 'C:\Program Files\Tool\unins000.exe /SILENT'
        $b.Exe | Should -Be 'C:\Program Files\Tool\unins000.exe'
        $b.Rest | Should -Be '/SILENT'
        (Split-RaCommandLine -CommandLine 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}').Exe | Should -Be 'MsiExec.exe'
        (Split-RaCommandLine -CommandLine '%SystemRoot%\x.exe').Exe | Should -Be (Join-Path $env:SystemRoot 'x.exe')
    }
}
