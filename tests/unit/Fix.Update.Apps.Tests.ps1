BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WinGet.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Update.Apps.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    $script:exe = [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320' }
    $script:psd1 = 'C:\s\modules\Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1'
}

Describe 'Update.Apps definition' {
    It 'is an online, restart-capable software update fix with two steps and no step-level prompt' {
        $script:fix.Area | Should -Be 'Software updates'
        $script:fix.NeedsNet | Should -BeTrue
        $script:fix.MayReboot | Should -BeTrue
        @($script:fix.Steps | ForEach-Object { $_.Name }) | Should -Be @('Repair winget', 'Choose and update apps')
        @($script:fix.Steps | Where-Object { $_.ContainsKey('Confirm') -and $_.Confirm }).Count | Should -Be 0
        $script:fix.ContainsKey('Snapshot') | Should -BeFalse
    }
    It 'marks the winget repair as preparatory only' {
        $script:fix.Steps[0].Preparatory | Should -BeTrue
        $script:fix.Steps[1].ContainsKey('Preparatory') | Should -BeFalse
    }
}

Describe 'Update.Apps checks are read-only' {
    BeforeEach {
        Mock Invoke-Tool { throw 'no external command in a check' }
        Mock Repair-WinGet { throw 'write: repair' }
        Mock Invoke-WinGetAppRound { throw 'write: update round' }
        Mock Update-WinGetApp { throw 'write: update' }
        Mock Add-AppxPackage { throw 'write: Add-AppxPackage' }
        Mock Test-RunningAsSystem { $false }
        Mock Find-WinGetExe { $script:exe }
        Mock Get-WinGetClientModulePath { $script:psd1 }
        Mock Get-WinGetPinnedIds { @() }
        $script:ctx = @{ SessionDirectory = (New-Dir); TestInternet = { $true }; GetTool = { param($Id) throw 'mocked away' }; ToolCatalogPath = 'c.json' }
    }
    Context 'Detect' {
        It 'applies as SYSTEM so the precheck can skip with the reason' {
            Mock Test-RunningAsSystem { $true }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'SYSTEM'
        }
        It 'applies offline without checking' {
            $script:ctx.TestInternet = { $false }
            (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
            Should -Invoke Find-WinGetExe -Times 0
        }
        It 'applies when winget is missing, so it is repaired first' {
            Mock Find-WinGetExe { $null }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'repaired first'
        }
        It 'does not apply when no app has an update' {
            Mock Get-WinGetUpgradable { @() }
            (& $script:fix.Detect $script:ctx).Applies | Should -BeFalse
        }
        It 'lists the apps with updates' {
            Mock Get-WinGetUpgradable { @([pscustomobject]@{ Id = 'Git.Git'; Name = 'Git'; InstalledVersion = '2.40.0'; AvailableVersion = '2.47.1'; Source = 'winget' }) }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match '1 app update\(s\) available: Git'
            Should -Invoke Get-WinGetUpgradable -ParameterFilter { $ModulePath -eq $script:psd1 }
        }
        It 'does not count pinned apps, and does not apply when every app with an update is pinned' {
            Mock Get-WinGetUpgradable { @(
                [pscustomobject]@{ Id = 'Git.Git'; Name = 'Git'; InstalledVersion = '2.40.0'; AvailableVersion = '2.47.1'; Source = 'winget' },
                [pscustomobject]@{ Id = '7zip.7zip'; Name = '7-Zip'; InstalledVersion = '23.01'; AvailableVersion = '24.09'; Source = 'winget' }
            ) }
            Mock Get-WinGetPinnedIds { @('7zip.7zip') }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match '^1 app update\(s\) available: Git$'
            Should -Invoke Get-WinGetPinnedIds -ParameterFilter { $Exe -eq 'C:\w\winget.exe' -and (@($Ids) -join ',') -eq 'Git.Git,7zip.7zip' }
            Mock Get-WinGetPinnedIds { @('7zip.7zip', 'Git.Git') }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeFalse
            $d.Why | Should -Match 'pinned to its current version: Git; 7-Zip'
        }
        It 'counts every app when the pins cannot be read' {
            Mock Get-WinGetUpgradable { @([pscustomobject]@{ Id = 'Git.Git'; Name = 'Git'; InstalledVersion = '2.40.0'; AvailableVersion = '2.47.1'; Source = 'winget' }) }
            Mock Get-WinGetPinnedIds { throw 'winget pin list failed (exit 1).' }
            (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
        }
        It 'still applies, with the reason, when the apps cannot be listed' {
            Mock Get-WinGetClientModulePath { throw 'The Microsoft.WinGet.Client module is not available: offline' }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'could not be listed'
        }
        It 'applies without listing when the context has no tool access' {
            $script:ctx.Remove('GetTool')
            (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
            Should -Invoke Get-WinGetClientModulePath -Times 0
        }
    }
    Context 'Precheck' {
        It 'skips as SYSTEM with a customer-safe note' {
            Mock Test-RunningAsSystem { $true }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'SYSTEM'
            $p.Report | Should -Be 'App updates need a signed-in user and were not installed.'
        }
        It 'passes in the user session' {
            (& $script:fix.Precheck $script:ctx).Ok | Should -BeTrue
        }
    }
    Context 'Verify' {
        It 'fails before the apps were reviewed, without listing' {
            Mock Test-WinGetAppsDone { throw 'must not list' }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match 'not been reviewed'
        }
        It 'checks the approved apps with the cached module' {
            $s = Read-AppsState -SessionDirectory $script:ctx.SessionDirectory
            $s.asked = $true
            Save-AppsState -SessionDirectory $script:ctx.SessionDirectory -State $s
            Mock Test-WinGetAppsDone { @{ Passed = $true; Detail = 'Updated 1 of 1 chosen app(s).'; Report = '' } }
            (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
            Should -Invoke Test-WinGetAppsDone -ParameterFilter { $ModulePath -eq $script:psd1 -and $SessionDirectory -eq $script:ctx.SessionDirectory }
        }
        It 'fails offline' {
            $s = Read-AppsState -SessionDirectory $script:ctx.SessionDirectory
            $s.asked = $true
            Save-AppsState -SessionDirectory $script:ctx.SessionDirectory -State $s
            $script:ctx.TestInternet = { $false }
            Mock Test-WinGetAppsDone { throw 'must not list offline' }
            (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        }
    }
}

Describe 'Update.Apps steps' {
    BeforeEach {
        $script:ctx = @{ SessionDirectory = (New-Dir); TestInternet = { $true }; GetTool = { param($Id) $null }; ToolCatalogPath = 'C:\kit\engine\tool-catalog.json'; Confirm = { param($m) $false } }
        Mock Get-WinGetClientModulePath { $script:psd1 }
    }
    It 'repairs winget only when it does not run' {
        Mock Find-WinGetExe { $null }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeTrue
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeFalse
        Mock Find-WinGetExe { $script:exe }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeTrue
    }
    It 'repairs with the verified cached tools' {
        Mock Repair-WinGet { [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320'; Method = 'App Installer package' } }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        Should -Invoke Repair-WinGet -Times 1 -ParameterFilter { $SessionDirectory -eq $script:ctx.SessionDirectory -and $CatalogPath -eq 'C:\kit\engine\tool-catalog.json' -and $null -ne $GetTool }
    }
    It 'fails the repair step with the reasons when winget cannot be repaired' {
        Mock Repair-WinGet { throw 'winget could not be repaired. Repair-WinGetPackageManager: no internet App Installer: not cached' }
        { & $script:fix.Steps[0].Run $script:ctx } | Should -Throw '*could not be repaired*'
    }
    It 'updates the apps through the per-app round with the technician prompt' {
        Mock Find-WinGetExe { $script:exe }
        Mock Invoke-WinGetAppRound { @{ NeedsReboot = $true; Updated = 1 } }
        $out = & $script:fix.Steps[1].Run $script:ctx
        $out.NeedsReboot | Should -BeTrue
        Should -Invoke Invoke-WinGetAppRound -Times 1 -ParameterFilter { $Exe -eq 'C:\w\winget.exe' -and $ModulePath -eq $script:psd1 -and $SessionDirectory -eq $script:ctx.SessionDirectory -and $null -ne $Confirm }
    }
    It 'passes a Declined round on to the engine' {
        Mock Find-WinGetExe { $script:exe }
        Mock Invoke-WinGetAppRound { @{ Declined = $true; Detail = 'No app was chosen for update.' } }
        (& $script:fix.Steps[1].Run $script:ctx).Declined | Should -BeTrue
    }
    It 'passes a round with every chosen app still open on as a normal result, not Declined' {
        Mock Find-WinGetExe { $script:exe }
        Mock Invoke-WinGetAppRound { @{ NeedsReboot = $false; Updated = 0 } }
        $out = & $script:fix.Steps[1].Run $script:ctx
        $out.ContainsKey('Declined') | Should -BeFalse
        $out.Updated | Should -Be 0
    }
}
