# End to end: the real Update.Apps fix file and the real app round under the real Invoke-Fix.
# winget itself is never run: the listing, pins, running apps and upgrades are mocked.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WinGet.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Update.Apps.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function Get-StatusText { param($Result) & (Get-Module CustomerReport) { param($x) Get-CustomerStatusText $x } $Result }
    function New-App { param([string]$Id, [string]$Name, [string]$Installed = '1.0', [string]$Available = '2.0') [pscustomobject]@{ Id = $Id; Name = $Name; InstalledVersion = $Installed; AvailableVersion = $Available; Source = 'winget' } }
}

Describe 'Update.Apps under Invoke-Fix' {
    BeforeEach {
        $script:dir = New-Dir
        $script:repaired = $true
        $script:apps = @(New-App 'Google.Chrome' 'Google Chrome')
        $script:pins = @()
        $script:open = @()
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = $false
        $script:ctx = @{
            SessionDirectory = $script:dir; TestInternet = { $true }; GetTool = { param($Id) $null }; ToolCatalogPath = 'C:\kit\engine\tool-catalog.json'
            Confirm = { param($m) $script:asked.Add($m); $script:answer }; ResumeNetWaitSec = 0
        }
        # Called by the fix scriptblocks (caller scope).
        Mock Test-RunningAsSystem { $false }
        Mock Find-WinGetExe { if ($script:repaired) { [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320' } } }
        Mock Repair-WinGet { $script:repaired = $true; [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320'; Method = 'App Installer package' } }
        Mock Get-WinGetClientModulePath { 'C:\s\modules\Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1' }
        Mock Get-WinGetUpgradable { @($script:apps) }
        Mock Get-WinGetPinnedIds { @($script:pins) }
        # Called inside the WinGet module by the round and its Verify.
        Mock Get-WinGetUpgradable -ModuleName WinGet { @($script:apps) }
        Mock Get-WinGetPinnedIds -ModuleName WinGet { @($script:pins) }
        Mock Get-RunningAppIds -ModuleName WinGet { @($script:open) }
        Mock Update-WinGetApp -ModuleName WinGet { throw 'no app may be updated in this scenario' }
        Mock Invoke-Tool -ModuleName WinGet { throw 'winget must not run' }
        Mock Invoke-Tool { throw 'winget must not run' }
    }

    It 'repairs winget, then ends declined (not failed) when the technician ticks no app (I-3)' {
        $script:repaired = $false
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        @($r.Steps | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Should -Be @('Repair winget=Completed', 'Choose and update apps=Declined')
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Not approved by technician.'
        Get-StatusText $r | Should -Be 'Not performed - declined by technician'
        Should -Invoke Repair-WinGet -Times 1
        # The repair did work, so it is still charged.
        $labor = [pscustomobject]@{ fixes = [pscustomobject]@{ 'Update.Apps' = [pscustomobject]@{ 'Repair winget' = 10; 'Choose and update apps' = 15 } } }
        Get-FixLaborMinutes -Result $r -LaborTable $labor | Should -Be 10
    }
    It 'fails with an in-use note when every ticked app is still open (I-2)' {
        $script:open = @('Google.Chrome')
        $script:answer = $true
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'No app was updated'
        $r.Message | Should -Match 'Left because they were open: Google Chrome'
        $r.ReportNote | Should -Be 'Apps not updated because they were in use: Google Chrome.'
        @($script:asked)[0] | Should -Match 'close it first'
        Get-StatusText $r | Should -Not -Match '(?i)^Completed'
    }
    It 'is not needed when every app with an update is pinned (I-2)' {
        $script:pins = @('Google.Chrome')
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Match 'pinned to its current version: Google Chrome'
        $script:asked.Count | Should -Be 0
    }
    It 'pauses for a restart after an update that needs one, then verifies on resume' {
        $script:answer = $true
        Mock Update-WinGetApp -ModuleName WinGet { [pscustomobject]@{ Id = $Id; ExitCode = -1978334967; Outcome = 'UpdatedRestart'; Ok = $true; Reboot = $true; Text = 'updated; a restart finishes the install' } }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'PendingReboot'
        $r.NextStep | Should -Be 2
        $script:apps = @()
        $r2 = Invoke-Fix -Fix $script:fix -Context $script:ctx -StartStep 2 -PriorSteps @($r.Steps)
        $r2.Status | Should -Be 'Fixed'
        $r2.Message | Should -Match 'Updated 1 of 1 chosen app'
        Get-StatusText $r2 | Should -Be 'Completed'
    }
    It 'is fixed when winget reported success and the app is still listed with a new installed version (I-4)' {
        $script:answer = $true
        Mock Update-WinGetApp -ModuleName WinGet {
            $script:apps = @(New-App 'Google.Chrome' 'Google Chrome' '2.0' '2.0.1')
            [pscustomobject]@{ Id = $Id; ExitCode = 0; Outcome = 'Updated'; Ok = $true; Reboot = $false; Text = 'updated' }
        }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Fixed'
        $r.Message | Should -Match 'a newer version is still listed: Google Chrome'
        $r.PSObject.Properties['ReportNote'] | Should -BeNullOrEmpty
    }
    It 'stays failed when winget reported success but the installed version did not change' {
        $script:answer = $true
        Mock Update-WinGetApp -ModuleName WinGet { [pscustomobject]@{ Id = $Id; ExitCode = 0; Outcome = 'Updated'; Ok = $true; Reboot = $false; Text = 'updated' } }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $r.ReportNote | Should -Be 'App updates that could not be installed: Google Chrome.'
    }
}
