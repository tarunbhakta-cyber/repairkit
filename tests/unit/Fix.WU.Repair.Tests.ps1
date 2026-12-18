BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsRepair.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\WU.Repair.ps1'))
    function Get-Step { param([string]$Name) @($script:fix.Steps | Where-Object { $_.Name -eq $Name })[0] }
    function New-Media {
        param([bool]$Found = $true, [string]$Rel = 'sources\install.wim')
        [pscustomobject]@{
            Found = $Found; Path = 'D:\kit\tools\Win11_24H2_x64.iso'; ImageRelative = $Rel; Index = 6; ImageVersion = '10.0.26100.1742'
            Reasons = @('Win10.iso: build 19045 is older than this PC''s build 26100.')
            Needed = 'Needed: an official Windows ISO for x64, language en-US, edition Professional, build 26100 or newer, in the tools folder.'
        }
    }
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    $script:healthy = [pscustomobject]@{ State = 'Healthy'; ExitCode = 0; Detail = 'The component store is healthy.' }
    $script:repairable = [pscustomobject]@{ State = 'Repairable'; ExitCode = 0; Detail = 'The component store is damaged and can be repaired.' }
}

Describe 'WU.Repair definition' {
    It 'is a disk-heavy, online, restart-capable fix with five rungs, weakest first' {
        $script:fix.Area | Should -Be 'Windows Update / corruption'
        $script:fix.DiskHeavy | Should -BeTrue
        $script:fix.NeedsNet | Should -BeTrue
        $script:fix.MayReboot | Should -BeTrue
        @($script:fix.Steps | ForEach-Object { $_.Name }) | Should -Be @(
            'Reset Windows Update components',
            'Repair the component store online',
            'Repair the component store from installation media',
            'Reinstall Windows through Windows Update',
            'In-place repair upgrade from installation media'
        )
        (Get-Step 'Reinstall Windows through Windows Update').Confirm | Should -BeTrue
        (Get-Step 'In-place repair upgrade from installation media').Confirm | Should -BeTrue
    }
    It 'is recommended for Windows Update failures and component store corruption only' {
        foreach ($k in 'wu-KB5034441', 'rel-wu', 'dism-corrupt') { @(Get-RecommendedFixIds -Library @($script:fix) -FindingKeys @($k)) | Should -Be @('WU.Repair') }
        @(Get-RecommendedFixIds -Library @($script:fix) -FindingKeys @('tdr', 'SFC /verifyonly found integrity violations in Windows system files.')).Count | Should -Be 0
    }
}

Describe 'WU.Repair checks are read-only' {
    BeforeEach {
        Mock Rename-Item { throw 'write: Rename-Item' }
        Mock Start-Process { throw 'write: Start-Process' }
        Mock Set-ItemProperty { throw 'write: Set-ItemProperty' }
        Mock Invoke-DismRestoreHealth { throw 'write: RestoreHealth' }
        Mock Invoke-RepairUpgrade { throw 'write: setup' }
        Mock Mount-RepairIso { throw 'write: mount' }
        Mock Invoke-Tool { throw 'no external command in a check' }
        Mock Get-WuPolicyNote { '' }
        $script:ctx = @{ SessionDirectory = (New-Dir); TestInternet = { $true }; Findings = @() }
    }
    Context 'Detect' {
        It 'applies offline without checking, so the engine reports no internet' {
            Mock Get-DismHealth { throw 'must not run offline' }
            $script:ctx.TestInternet = { $false }
            (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
            Should -Invoke Get-DismHealth -Times 0
        }
        It 'does not apply when the store is healthy and the search works' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeFalse
            $d.Why | Should -Match 'healthy'
            Should -Invoke Invoke-WuaWorker -ParameterFilter { $Action -eq 'Search' -and $Type -eq 'Software' }
        }
        It 'applies when the component store is damaged' {
            Mock Get-DismHealth { $script:repairable }
            Mock Invoke-WuaWorker { @() }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'can be repaired'
        }
        It 'applies when the Windows Update search fails' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { throw 'Windows Update error (Search): 0x80244022' }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match '0x80244022'
        }
        It 'applies when the diagnosis recorded failed update installs' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $script:ctx.Findings = @([pscustomobject]@{ Key = 'wu-KB5034441' }, [pscustomobject]@{ Key = 'tdr' })
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'failed Windows Update installs \(1\)'
        }
        It 'works with a context that has no Findings key' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $script:ctx.Remove('Findings')
            (& $script:fix.Detect $script:ctx).Applies | Should -BeFalse
        }
    }
    Context 'Precheck' {
        BeforeEach {
            Mock Test-WuPrecondition { @{ Ok = $true; Reason = '' } }
            Mock Get-PendingRebootReason { }
            Mock Get-Service { [pscustomobject]@{ Name = [string]$Name; Status = 'Stopped'; StartType = 'Manual' } }
        }
        It 'passes when nothing blocks' {
            (& $script:fix.Precheck $script:ctx).Ok | Should -BeTrue
        }
        It 'passes the battery or disk reason through' {
            Mock Test-WuPrecondition { @{ Ok = $false; Reason = 'Battery is at 12%. Connect the charger before installing updates.' } }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'Battery'
        }
        It 'asks for a restart first when one is pending, with a customer-safe note' {
            Mock Get-PendingRebootReason { 'Windows Update is waiting for a restart (RebootRequired).' }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'Restart the PC first'
            $p.Reason | Should -Match 'RebootRequired'
            $p.Report | Should -Match 'restart'
            $p.Report | Should -Not -Match '(?i)RepairKit|automat|script'
        }
        It 'never re-enables a disabled update service' {
            Mock Get-Service { [pscustomobject]@{ Name = [string]$Name; Status = 'Stopped'; StartType = $(if ([string]$Name -eq 'wuauserv') { 'Disabled' } else { 'Manual' }) } }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'wuauserv'
            $p.Report | Should -Not -Match '(?i)RepairKit|automat|script'
        }
    }
    Context 'Verify' {
        It 'passes when the store is healthy and the search works' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeTrue
            $v.Detail | Should -Match 'search succeeded'
        }
        It 'fails with the DISM detail while corruption remains' {
            Mock Get-DismHealth { $script:repairable }
            Mock Invoke-WuaWorker { @() }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match 'can be repaired'
        }
        It 'fails when the search fails' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { throw 'Windows Update error (Search): 0x80070422' }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match '0x80070422'
        }
        It 'fails offline without searching' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { throw 'must not search offline' }
            $script:ctx.TestInternet = { $false }
            (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
            Should -Invoke Invoke-WuaWorker -Times 0
        }
        It 'names the ISO needed and leaves a customer-safe note when no media matched' {
            Mock Get-DismHealth { $script:repairable }
            Mock Invoke-WuaWorker { @() }
            $s = Read-WuRepairState -SessionDirectory $script:ctx.SessionDirectory
            $s.media = New-Media -Found $false
            $s.cbsNewer = $true
            Save-WuRepairState -SessionDirectory $script:ctx.SessionDirectory -State $s
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match 'Needed: an official Windows ISO'
            $v.Detail | Should -Match 'newer than the Windows ISO'
            $v.Report | Should -Match 'reinstall that keeps files and apps'
            $v.Report | Should -Not -Match '(?i)RepairKit|automat|script|tools folder|ISO'
        }
    }
}

Describe 'WU.Repair rungs' {
    Context 'reset' {
        BeforeEach {
            $script:ctx = @{ SessionDirectory = (New-Dir); ServiceWaitMs = 200; ServicePollMs = 10 }
            $script:svc = @{ wuauserv = 'Running'; bits = 'Running'; cryptsvc = 'Running' }
            $script:stopTo = @{ wuauserv = 'Stopped'; bits = 'Stopped'; cryptsvc = 'Stopped' }
            $script:startTo = @{ wuauserv = 'Running'; bits = 'Running'; cryptsvc = 'Running' }
            $script:sc = New-Object System.Collections.Generic.List[string]
            $script:renamed = New-Object System.Collections.Generic.List[string]
            $script:failRename = ''
            Mock Get-Service { [pscustomobject]@{ Name = [string]$Name; Status = $script:svc[[string]$Name]; StartType = 'Manual' } }
            Mock Invoke-Tool {
                $a = @($ArgumentList)
                $script:sc.Add(($a -join ' '))
                if ($a[0] -eq 'stop') { $script:svc[$a[1]] = $script:stopTo[$a[1]] }
                if ($a[0] -eq 'start') { $script:svc[$a[1]] = $script:startTo[$a[1]] }
                [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false }
            }
            Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*\SoftwareDistribution' -or $LiteralPath -like '*\catroot2' }
            Mock Rename-Item {
                if ($script:failRename -and $LiteralPath -like "*\$($script:failRename)") { throw 'The process cannot access the file because it is being used by another process.' }
                $script:renamed.Add("$(Split-Path -Leaf $LiteralPath) -> $NewName")
            }
            Mock Remove-Item { throw 'nothing is ever deleted' }
            Mock Stop-Service { throw 'unbounded Stop-Service must not be used' }
            Mock Start-Service { throw 'unbounded Start-Service must not be used' }
            Mock Resolve-RepairMedia { New-Media -Found $false }
            $script:run = (Get-Step 'Reset Windows Update components').Run
        }
        It 'looks for repair media first, so every later Verify can name the ISO needed' {
            $script:ctx.ToolsDir = 'D:\kit\tools'
            & $script:run $script:ctx
            Should -Invoke Resolve-RepairMedia -Times 1 -ParameterFilter { $SessionDirectory -eq $script:ctx.SessionDirectory -and $ToolsDir -eq 'D:\kit\tools' }
        }
        It 'still resets when looking for media fails' {
            Mock Resolve-RepairMedia { throw 'Get-WindowsImage failed' }
            & $script:run $script:ctx
            $script:renamed.Count | Should -Be 2
        }
        It 'stops the services, renames both caches with a timestamp and starts the services' {
            & $script:run $script:ctx
            @($script:sc) | Should -Be @('stop wuauserv', 'stop bits', 'stop cryptsvc', 'start cryptsvc', 'start bits', 'start wuauserv')
            $script:renamed.Count | Should -Be 2
            $script:renamed[0] | Should -Match '^SoftwareDistribution -> SoftwareDistribution\.bak-\d{14}$'
            $script:renamed[1] | Should -Match '^catroot2 -> catroot2\.bak-\d{14}$'
        }
        It 'keeps catroot2 when Cryptographic Services will not stop' {
            $script:stopTo.cryptsvc = 'Running'
            & $script:run $script:ctx
            $script:renamed.Count | Should -Be 1
            $script:renamed[0] | Should -Match '^SoftwareDistribution -> '
        }
        It 'renames nothing when Windows Update will not stop' {
            $script:stopTo.wuauserv = 'StopPending'
            { & $script:run $script:ctx } | Should -Throw '*wuauserv service did not stop*'
            $script:renamed.Count | Should -Be 0
        }
        It 'puts SoftwareDistribution back when catroot2 cannot be renamed' {
            $script:failRename = 'catroot2'
            { & $script:run $script:ctx } | Should -Throw '*Could not rename the update cache folders*'
            $script:renamed.Count | Should -Be 2
            $script:renamed[0] | Should -Match '^SoftwareDistribution -> SoftwareDistribution\.bak-\d{14}$'
            $script:renamed[1] | Should -Match '^SoftwareDistribution\.bak-\d{14} -> SoftwareDistribution$'
        }
        It 'names the folder that could not be put back when the rename-back also fails' {
            $script:failRename = 'catroot2'
            Mock Rename-Item {
                if ($NewName -eq 'SoftwareDistribution') { throw 'Access is denied.' }
                if ($LiteralPath -like '*\catroot2') { throw 'in use' }
                $script:renamed.Add("$(Split-Path -Leaf $LiteralPath) -> $NewName")
            }
            { & $script:run $script:ctx } | Should -Throw '*Could not put back: *SoftwareDistribution.bak-*Access is denied*'
        }
        It 'fails when a service does not start again' {
            $script:startTo.wuauserv = 'Stopped'
            { & $script:run $script:ctx } | Should -Throw '*wuauserv service did not start*'
        }
        It 'snapshots the three services' {
            $items = @(& $script:fix.Snapshot $script:ctx)
            @($items | ForEach-Object { $_.Type }) | Should -Be @('Service', 'Service', 'Service')
            @($items | ForEach-Object { $_.Name }) | Should -Be @('wuauserv', 'bits', 'cryptsvc')
        }
    }
    Context 'DISM rungs' {
        BeforeEach {
            $script:ctx = @{ SessionDirectory = (New-Dir); ToolsDir = 'D:\kit\tools' }
            Mock Mount-RepairIso { [pscustomobject]@{ Root = 'E:\'; MountedByKit = $true } }
            Mock Dismount-RepairIso { }
        }
        It 'repairs online through Windows Update' {
            Mock Resolve-RepairMedia { New-Media -Found $false }
            Mock Invoke-DismRestoreHealth { @{ NeedsReboot = $false } }
            $out = & (Get-Step 'Repair the component store online').Run $script:ctx
            $out.NeedsReboot | Should -BeFalse
            Should -Invoke Invoke-DismRestoreHealth -Times 1 -ParameterFilter { -not $Source -and $TimeoutSec -eq 7200 }
        }
        It 'looks for repair media before the online repair, so a failed repair can name the ISO needed' {
            Mock Resolve-RepairMedia { New-Media -Found $false }
            Mock Invoke-DismRestoreHealth { throw 'DISM RestoreHealth failed (exit 0x800F081F)' }
            { & (Get-Step 'Repair the component store online').Run $script:ctx } | Should -Throw '*0x800F081F*'
            Should -Invoke Resolve-RepairMedia -Times 1 -ParameterFilter { $SessionDirectory -eq $script:ctx.SessionDirectory -and $ToolsDir -eq 'D:\kit\tools' }
        }
        It 'still repairs online when looking for media fails' {
            Mock Resolve-RepairMedia { throw 'Get-WindowsImage failed' }
            Mock Invoke-DismRestoreHealth { @{ NeedsReboot = $false } }
            & (Get-Step 'Repair the component store online').Run $script:ctx | Out-Null
            Should -Invoke Invoke-DismRestoreHealth -Times 1
        }
        It 'passes a DISM restart request on' {
            Mock Resolve-RepairMedia { New-Media -Found $false }
            Mock Invoke-DismRestoreHealth { @{ NeedsReboot = $true } }
            (& (Get-Step 'Repair the component store online').Run $script:ctx).NeedsReboot | Should -BeTrue
        }
        It 'skips the media rung when no matching ISO is found' {
            Mock Resolve-RepairMedia { New-Media -Found $false }
            Mock Test-CbsPayloadNewer { throw 'not needed without media' }
            (& (Get-Step 'Repair the component store from installation media').When $script:ctx) | Should -BeFalse
            Should -Invoke Resolve-RepairMedia -ParameterFilter { $ToolsDir -eq 'D:\kit\tools' }
        }
        It 'skips the media rung when the damaged files are newer than the ISO, and records it' {
            Mock Resolve-RepairMedia { New-Media }
            Mock Test-CbsPayloadNewer { $true }
            (& (Get-Step 'Repair the component store from installation media').When $script:ctx) | Should -BeFalse
            (Read-WuRepairState -SessionDirectory $script:ctx.SessionDirectory).cbsNewer | Should -BeTrue
            Should -Invoke Test-CbsPayloadNewer -ParameterFilter { $ImageVersion -eq [version]'10.0.26100.1742' }
        }
        It 'uses the ISO as a WIM source and dismounts it' {
            Mock Resolve-RepairMedia { New-Media }
            Mock Test-CbsPayloadNewer { $false }
            Mock Invoke-DismRestoreHealth { @{ NeedsReboot = $false } }
            $step = Get-Step 'Repair the component store from installation media'
            (& $step.When $script:ctx) | Should -BeTrue
            & $step.Run $script:ctx | Out-Null
            Should -Invoke Invoke-DismRestoreHealth -Times 1 -ParameterFilter { $Source -eq 'WIM:E:\sources\install.wim:6' }
            Should -Invoke Dismount-RepairIso -Times 1 -ParameterFilter { $Path -eq 'D:\kit\tools\Win11_24H2_x64.iso' }
        }
        It 'uses ESD syntax for install.esd and dismounts after a failure' {
            Mock Resolve-RepairMedia { New-Media -Rel 'sources\install.esd' }
            Mock Invoke-DismRestoreHealth { throw 'DISM RestoreHealth failed (exit 0x800F081F): The source files could not be found.' }
            { & (Get-Step 'Repair the component store from installation media').Run $script:ctx } | Should -Throw '*0x800F081F*'
            Should -Invoke Invoke-DismRestoreHealth -ParameterFilter { $Source -eq 'ESD:E:\sources\install.esd:6' }
            Should -Invoke Dismount-RepairIso -Times 1
        }
    }
    Context 'reinstall through Windows Update' {
        BeforeEach {
            $script:asked = New-Object System.Collections.Generic.List[string]
            $script:answer = $true
            $script:ctx = @{ SessionDirectory = (New-Dir); Confirm = { param($m) $script:asked.Add($m); $script:answer } }
            Mock Start-Process { }
            Mock Get-OsImageInfo { [pscustomobject]@{ Build = 26100; Ubr = 2605 } }
            $script:step = Get-Step 'Reinstall Windows through Windows Update'
        }
        It 'is offered only where Windows has the option' {
            Mock Test-ReinstallViaWuSupported { $false }
            (& $script:step.When $script:ctx) | Should -BeFalse
            Mock Test-ReinstallViaWuSupported { $true }
            (& $script:step.When $script:ctx) | Should -BeTrue
        }
        It 'opens Recovery settings, says what to click and waits for the restart when it started' {
            $out = & $script:step.Run $script:ctx
            $out.NeedsReboot | Should -BeTrue
            Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'ms-settings:recovery' }
            $script:asked.Count | Should -Be 1
            $script:asked[0] | Should -Match 'Fix problems using Windows Update'
            $script:asked[0] | Should -Match 'Reinstall now'
        }
        It 'is declined when the reinstall was not started' {
            $script:answer = $false
            $out = & $script:step.Run $script:ctx
            $out.Declined | Should -BeTrue
            $out.Detail | Should -Match 'not started'
            $out.ContainsKey('NeedsReboot') | Should -BeFalse
        }
    }
    Context 'in-place repair upgrade' {
        BeforeEach {
            $script:asked = New-Object System.Collections.Generic.List[string]
            $script:answer = $true
            $script:ctx = @{ SessionDirectory = (New-Dir); ToolsDir = 'D:\kit\tools'; Confirm = { param($m) $script:asked.Add($m); $script:answer } }
            Mock Test-WuPrecondition { @{ Ok = $true; Reason = '' } }
            Mock Test-BitLockerOn { $false }
            Mock Resolve-RepairMedia { New-Media }
            Mock Mount-RepairIso { [pscustomobject]@{ Root = 'E:\'; MountedByKit = $true } }
            Mock Dismount-RepairIso { }
            Mock Invoke-RepairUpgrade { [pscustomobject]@{ ExitCode = 0 } }
            $script:step = Get-Step 'In-place repair upgrade from installation media'
        }
        It 'needs matching installation media' {
            (& $script:step.When $script:ctx) | Should -BeTrue
            Mock Resolve-RepairMedia { New-Media -Found $false }
            (& $script:step.When $script:ctx) | Should -BeFalse
        }
        It 'checks AC power and 20 GB free before anything else' {
            Mock Test-WuPrecondition { @{ Ok = $false; Reason = 'Battery is at 100%. Connect the charger before installing updates.' } }
            { & $script:step.Run $script:ctx } | Should -Throw '*Connect the charger*'
            Should -Invoke Test-WuPrecondition -ParameterFilter { $MinBatteryPercent -eq 100 -and $MinFreeGB -eq 20 }
            Should -Invoke Mount-RepairIso -Times 0
            Should -Invoke Invoke-RepairUpgrade -Times 0
        }
        It 'asks for the BitLocker key backup and stops when it is not confirmed' {
            Mock Test-BitLockerOn { $true }
            $script:answer = $false
            $out = & $script:step.Run $script:ctx
            $out.Declined | Should -BeTrue
            $out.Detail | Should -Match 'recovery key'
            $script:asked[0] | Should -Match 'recovery key'
            Should -Invoke Mount-RepairIso -Times 0
            Should -Invoke Invoke-RepairUpgrade -Times 0
        }
        It 'asks about BitLocker when its status is unknown' {
            Mock Test-BitLockerOn { $null }
            (& $script:step.Run $script:ctx).NeedsReboot | Should -BeTrue
            $script:asked.Count | Should -Be 1
        }
        It 'runs setup from the ISO, keeps it mounted and asks for a restart' {
            (& $script:step.Run $script:ctx).NeedsReboot | Should -BeTrue
            Should -Invoke Invoke-RepairUpgrade -Times 1 -ParameterFilter { $SetupPath -eq 'E:\setup.exe' -and $LogDir -like '*\setup-logs' }
            Should -Invoke Dismount-RepairIso -Times 0
            $script:asked.Count | Should -Be 0
        }
        It 'dismounts the ISO when setup fails' {
            Mock Invoke-RepairUpgrade { throw 'Windows Setup failed (exit 0xC1900208: an app or device blocks the upgrade).' }
            { & $script:step.Run $script:ctx } | Should -Throw '*0xC1900208*'
            Should -Invoke Dismount-RepairIso -Times 1
        }
    }
}
