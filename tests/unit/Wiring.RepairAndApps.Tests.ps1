BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    $script:root = Join-Path $PSScriptRoot '..\..'
    $script:lib = @(Get-FixLibrary -Path (Join-Path $script:root 'fixes'))
}

Describe 'Tool catalog entries for Update.Apps' {
    BeforeAll { $script:cat = Read-ToolCatalog -Path (Join-Path $script:root 'engine\tool-catalog.json') }
    It 'pins the Microsoft.WinGet.Client package by SHA-256' {
        $e = Get-ToolEntry -Catalog $script:cat -Id 'ms.winget-client'
        $e.url | Should -Be 'https://www.powershellgallery.com/api/v2/package/Microsoft.WinGet.Client/1.30.320'
        $e.verify.type | Should -Be 'sha256'
        $e.verify.sha256 | Should -Be '6cffac6e5ddc61d10512e9b03235df2578825327b92a76d9b24ddf43ab33e8d9'
        $e.version | Should -Be '1.30.320'
        @($e.hosts) | Should -Contain 'www.powershellgallery.com'
    }
    It 'takes App Installer from Microsoft, signed by Microsoft Corporation' {
        $e = Get-ToolEntry -Catalog $script:cat -Id 'ms.appinstaller'
        $e.url | Should -Be 'https://aka.ms/getwinget'
        $e.verify.type | Should -Be 'authenticode'
        $e.verify.publisher | Should -Be 'Microsoft Corporation'
        $e.fileName | Should -Be 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle'
        foreach ($h in 'aka.ms', 'github.com', 'release-assets.githubusercontent.com') { @($e.hosts) | Should -Contain $h }
    }
}

Describe 'Labor minutes' {
    It 'has minutes for every step of the new fixes' {
        $l = Get-Content -LiteralPath (Join-Path $script:root 'labor-times.json') -Raw | ConvertFrom-Json
        foreach ($id in 'WU.Repair', 'Update.Apps') {
            $f = $script:lib | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            foreach ($s in @($f.Steps)) { $l.fixes.$id.($s.Name) | Should -BeGreaterThan 0 }
        }
    }
}

Describe 'Plan order and recommendations' {
    It 'runs WU.Repair before the update fixes when they are selected together' {
        $ids = @((Resolve-FixPlan -Library $script:lib -SelectedIds 'Update.Windows', 'Update.Drivers', 'WU.Repair') | ForEach-Object { $_.Id })
        $ids[0] | Should -Be 'WU.Repair'
        $ids.Count | Should -Be 3
    }
    It 'does not add WU.Repair when it was not selected' {
        @((Resolve-FixPlan -Library $script:lib -SelectedIds 'Update.Windows') | ForEach-Object { $_.Id }) | Should -Be @('Update.Windows')
    }
    It 'recommends WU.Repair from the analyzer findings' {
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('wu-KB5034441')) | Should -Contain 'WU.Repair'
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('dism-corrupt')) | Should -Contain 'WU.Repair'
    }
}

Describe 'Console wiring' {
    BeforeAll { $script:c = Get-Content -LiteralPath (Join-Path $script:root 'RepairKit-Console.ps1') -Raw }
    It 'imports the new modules' {
        $script:c | Should -Match "'WindowsRepair'"
        $script:c | Should -Match "'WinGet'"
    }
    It 'gives Detect the findings, the tools folder and tool access during selection' {
        $m = [regex]::Match($script:c, '(?s)\$detectContext = @\{(.*?)\n        \}')
        $m.Success | Should -BeTrue
        $m.Groups[1].Value | Should -Match 'Findings = \$findings'
        $m.Groups[1].Value | Should -Match 'ToolsDir = '
        $m.Groups[1].Value | Should -Match 'ToolCatalogPath = \$toolCatalog'
        $m.Groups[1].Value | Should -Match 'GetTool = \{ param\(\$Id\) Get-KitTool'
    }
}
