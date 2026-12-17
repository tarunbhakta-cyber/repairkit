BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Add-Type -AssemblyName System.IO.Compression
    function New-FakeNupkg {
        param([string]$Path, [hashtable]$Entries)
        $fs = [IO.File]::Create($Path)
        try {
            $zip = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($k in $Entries.Keys) {
                    $w = New-Object IO.StreamWriter($zip.CreateEntry($k).Open())
                    try { $w.Write([string]$Entries[$k]) } finally { $w.Dispose() }
                }
            } finally { $zip.Dispose() }
        } finally { $fs.Dispose() }
        [pscustomobject]@{ Id = 'test.module'; Available = $true; Path = $Path; Sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant(); Reason = '' }
    }
    $script:good = @{
        'RkFakeModule.psd1' = "@{ RootModule = 'RkFakeModule.psm1'; ModuleVersion = '1.0.0'; FunctionsToExport = @('Get-RkFake') }"
        'RkFakeModule.psm1' = "function Get-RkFake { 'fake-ok' }"
        'Private/Helper.ps1' = '# helper'
        'RkFakeModule.nuspec' = '<package/>'
        '_rels/.rels' = '<rels/>'
        'package/services/metadata/core-properties/x.psmdcp' = '<x/>'
        '[Content_Types].xml' = '<types/>'
    }
}
AfterAll { Remove-Module RkFakeModule -Force -ErrorAction SilentlyContinue }

Describe 'Import-KitToolModule' {
    It 'extracts the module without NuGet metadata and imports it' {
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'good.nupkg') -Entries $script:good
        $dest = Join-Path $TestDrive 'mods1'
        $m = Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination $dest
        $m.Name | Should -Be 'RkFakeModule'
        Get-RkFake | Should -Be 'fake-ok'
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\Private\Helper.ps1') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\_rels') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\package') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\RkFakeModule.nuspec') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $dest 'RkFakeModule\[Content_Types].xml') | Should -BeFalse
    }
    It 'refuses a file that changed after it was verified' {
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'changed.nupkg') -Entries $script:good
        $tool.Sha256 = ('0' * 64)
        { Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination (Join-Path $TestDrive 'mods2') } | Should -Throw '*changed since it was verified*'
        Test-Path -LiteralPath (Join-Path $TestDrive 'mods2\RkFakeModule\RkFakeModule.psm1') | Should -BeFalse
    }
    It 'refuses an unavailable tool and a bad module name' {
        { Import-KitToolModule -Tool ([pscustomobject]@{ Id = 'x.y'; Available = $false; Path = $null; Sha256 = $null; Reason = 'The tool is not available offline.' }) -ModuleName 'RkFakeModule' -Destination $TestDrive } | Should -Throw '*not available offline*'
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'name.nupkg') -Entries $script:good
        { Import-KitToolModule -Tool $tool -ModuleName '..\evil' -Destination $TestDrive } | Should -Throw '*Bad module name*'
    }
    It 'refuses a package entry that escapes the module folder' {
        $e = $script:good.Clone(); $e['../../evil.ps1'] = 'bad'
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'slip.nupkg') -Entries $e
        { Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination (Join-Path $TestDrive 'mods3\a') } | Should -Throw '*Unsafe path in package*'
        Test-Path -LiteralPath (Join-Path $TestDrive 'evil.ps1') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $TestDrive 'mods3\evil.ps1') | Should -BeFalse
    }
    It 'refuses a package without the module manifest' {
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'nomani.nupkg') -Entries @{ 'Other.psm1' = '#' }
        { Import-KitToolModule -Tool $tool -ModuleName 'RkFakeModule' -Destination (Join-Path $TestDrive 'mods4') } | Should -Throw '*has no RkFakeModule.psd1*'
    }
    It 'refuses dot-only module names without deleting anything beside Destination' {
        $base = Join-Path $TestDrive 'mods6'
        $dest = Join-Path $base 'dest'
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $base 'sibling') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $base 'keep.txt') -Value 'keep'
        $tool = New-FakeNupkg -Path (Join-Path $TestDrive 'dots.nupkg') -Entries $script:good
        foreach ($n in '..', '.') {
            { Import-KitToolModule -Tool $tool -ModuleName $n -Destination $dest } | Should -Throw '*Bad module name*'
        }
        Test-Path -LiteralPath (Join-Path $base 'sibling') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $base 'keep.txt') | Should -BeTrue
        Test-Path -LiteralPath $dest | Should -BeTrue
    }
}
