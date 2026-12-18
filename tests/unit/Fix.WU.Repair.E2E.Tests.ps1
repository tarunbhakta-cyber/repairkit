# End to end: the real WU.Repair fix file under the real Invoke-Fix. Every PC-changing command is mocked.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsRepair.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\WU.Repair.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function Get-StatusText { param($Result) & (Get-Module CustomerReport) { param($x) Get-CustomerStatusText $x } $Result }
    $script:os = [pscustomobject]@{ Build = 26100; Ubr = 2605; EditionId = 'Professional'; Architecture = 'x64'; Language = 'en-US' }
    $script:healthy = [pscustomobject]@{ State = 'Healthy'; ExitCode = 0; Detail = 'The component store is healthy.' }
    $script:repairable = [pscustomobject]@{ State = 'Repairable'; ExitCode = 0; Detail = 'The component store is damaged and can be repaired.' }
}

Describe 'WU.Repair under Invoke-Fix' {
    BeforeEach {
        $script:dir = New-Dir
        $script:tools = New-Dir
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = { param($m) $false }
        $script:ctx = @{
            SessionDirectory = $script:dir; ToolsDir = $script:tools; TestInternet = { $true }; Findings = @()
            Confirm = { param($m) $script:asked.Add($m); [bool](& $script:answer $m) }
            ServiceWaitMs = 200; ServicePollMs = 10; ResumeNetWaitSec = 0
        }
        # The engine snapshots before each step: keep it on paper.
        Mock New-Snapshot -ModuleName FixRunner { Join-Path $TestDrive 'manifest.json' }
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $true; Errors = @() } }
        # Services answer sc.exe at once; cache folders are "renamed" on paper.
        $script:svc = @{ wuauserv = 'Running'; bits = 'Running'; cryptsvc = 'Running' }
        Mock Get-Service { [pscustomobject]@{ Name = [string]$Name; Status = $script:svc[[string]$Name]; StartType = 'Manual' } }
        Mock Invoke-Tool {
            $a = @($ArgumentList)
            if ($a[0] -eq 'stop') { $script:svc[$a[1]] = 'Stopped' }
            if ($a[0] -eq 'start') { $script:svc[$a[1]] = 'Running' }
            [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false }
        }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*\SoftwareDistribution' -or $LiteralPath -like '*\catroot2' }
        Mock Rename-Item { }
        Mock Remove-Item { throw 'nothing is ever deleted' }
        Mock Start-Process { }
        Mock Mount-RepairIso { throw 'no ISO is mounted in these scenarios' }
        Mock Invoke-RepairUpgrade { throw 'setup must not run' }
        Mock Test-WuPrecondition { @{ Ok = $true; Reason = '' } }
        Mock Get-PendingRebootReason { }
        Mock Get-WuPolicyNote { '' }
        Mock Invoke-WuaWorker { @() }
        Mock Get-DismHealth { $script:repairable }
        Mock Invoke-DismRestoreHealth { throw 'DISM RestoreHealth failed (exit 0x800F081F): The source files could not be found.' }
        Mock Get-OsImageInfo { $script:os }
        Mock Get-OsImageInfo -ModuleName WindowsRepair { $script:os }
        Mock Test-ReinstallViaWuSupported { $false }
        Mock Test-BitLockerOn { $null }
    }

    It 'fails after the online repair with no ISO, names the ISO needed and recommends a reinstall (I-1)' {
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        @($r.Steps | ForEach-Object { $_.Status }) | Should -Be @('Completed', 'Failed', 'Skipped', 'Skipped', 'Skipped')
        $r.Message | Should -Match 'No Windows ISO in the tools folder\.'
        $r.Message | Should -Match 'Needed: an official Windows ISO for x64, language en-US, edition Professional, build 26100'
        $r.ReportNote | Should -Be 'A Windows reinstall that keeps files and apps is recommended to finish this repair.'
        Get-StatusText $r | Should -Be 'Could not be completed - see recommendations below'
        Should -Invoke Mount-RepairIso -Times 0
    }
    It 'pauses for a restart when the reinstall through Windows Update is started, then is fixed on resume' {
        Mock Test-ReinstallViaWuSupported { $true }
        $script:answer = { param($m) $true }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'PendingReboot'
        $r.NextStep | Should -Be 4
        $r.Steps[3].Name | Should -Be 'Reinstall Windows through Windows Update'
        $r.Steps[3].Status | Should -Be 'Completed'
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'ms-settings:recovery' }
        Get-StatusText $r | Should -Be 'In progress - restart required'

        Mock Get-DismHealth { $script:healthy }
        $r2 = Invoke-Fix -Fix $script:fix -Context $script:ctx -StartStep 4 -PriorSteps @($r.Steps)
        $r2.Status | Should -Be 'Fixed'
        @($r2.Steps).Count | Should -Be 0
        Should -Invoke Invoke-RepairUpgrade -Times 0
        Get-StatusText $r2 | Should -Be 'Completed'
    }
    It 'under -Yes declines rungs 4 and 5 after rungs 1-2 ran, and ends Failed, not Skipped' {
        Mock Test-ReinstallViaWuSupported { $true }
        Mock Resolve-RepairMedia { [pscustomobject]@{ Found = $true; Path = 'D:\t\w.iso'; ImageRelative = 'sources\install.wim'; Index = 6; ImageVersion = '10.0.26100.1742'; Reasons = @(); Needed = 'Needed: an ISO.' } }
        Mock Test-CbsPayloadNewer { $true }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        @($r.Steps | ForEach-Object { $_.Status }) | Should -Be @('Completed', 'Failed', 'Skipped', 'Declined', 'Declined')
        $r.Status | Should -Be 'Failed'
        Get-StatusText $r | Should -Not -Match '(?i)not performed'
        Should -Invoke Start-Process -Times 0
        Should -Invoke Invoke-RepairUpgrade -Times 0
    }
    It 'records the in-place upgrade as Declined when the BitLocker key backup is not confirmed' {
        Mock Resolve-RepairMedia { [pscustomobject]@{ Found = $true; Path = 'D:\t\w.iso'; ImageRelative = 'sources\install.wim'; Index = 6; ImageVersion = '10.0.26100.1742'; Reasons = @(); Needed = 'Needed: an ISO.' } }
        Mock Test-CbsPayloadNewer { $true }
        $script:answer = { param($m) $m -notlike '*BitLocker*' }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $last = $r.Steps[4]
        $last.Name | Should -Be 'In-place repair upgrade from installation media'
        $last.Status | Should -Be 'Declined'
        $last.Detail | Should -Match 'BitLocker recovery key backup was not confirmed'
        @($script:asked | Where-Object { $_ -like '*BitLocker*' }).Count | Should -Be 1
        $r.Status | Should -Be 'Failed'
        Should -Invoke Mount-RepairIso -Times 0
        Should -Invoke Invoke-RepairUpgrade -Times 0
    }
}
