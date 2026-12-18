BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    function Rec { param([string]$Id, [string]$Title, [string[]]$Cats = @('Security Updates'), [bool]$BrowseOnly = $false, [string]$DriverClass = '')
        [pscustomobject]@{ Id = $Id; Title = $Title; KBs = @(); Categories = $Cats; BrowseOnly = $BrowseOnly; IsDownloaded = $true; RebootBehavior = 0; DriverClass = $DriverClass } }
}

Describe 'Select-WuUpdates' {
    It 'drops previews, optional, feature updates and excluded ids' {
        $u = @(
            (Rec 'cu' '2026-12 Cumulative Update for Windows 11'),
            (Rec 'pv' '2026-12 Cumulative Update Preview for Windows 11'),
            (Rec 'opt' 'Optional thing' -BrowseOnly $true),
            (Rec 'fu' 'Windows 11, version 26H2 Feature update'),
            (Rec 'up' 'Something' -Cats @('Upgrades')),
            (Rec 'gone' 'Failed one')
        )
        @(Select-WuUpdates -Updates $u -Exclude @('gone')).Id | Should -Be @('cu')
        @(Select-WuUpdates -Updates $u -Exclude @('gone') -IncludeFeature).Id | Should -Be @('cu', 'fu', 'up')
    }
    It 'never selects firmware, whatever the filter' {
        $u = @((Rec 'fw' 'Bios' -DriverClass 'Firmware'), (Rec 'fw2' 'Other fw' -DriverClass 'firmware'), (Rec 'net' 'Net' -DriverClass 'Net'))
        foreach ($flt in 'All', 'NonDisplay', 'Display') { @(Select-WuUpdates -Updates $u -DriverFilter $flt).Id | Should -Not -Contain 'fw'; @(Select-WuUpdates -Updates $u -DriverFilter $flt).Id | Should -Not -Contain 'fw2' }
        @(Select-WuUpdates -Updates $u).Id | Should -Be @('net')
    }
    It 'never selects an update titled as firmware, BIOS or UEFI, whatever the filter or class' {
        $u = @((Rec 'b' 'Dell Inc. - BIOS 1.2.3' -DriverClass 'System'), (Rec 'f' 'Lenovo - Firmware 4.5' -DriverClass ''), (Rec 'e' 'Intel - UEFI capsule' -DriverClass 'Display'),
            (Rec 'net' 'Intel - Net' -DriverClass 'Net'), (Rec 'gpu' 'NVIDIA - Display' -DriverClass 'Display'), (Rec 'cu' '2026-12 Cumulative Update'))
        @(Select-WuUpdates -Updates $u).Id | Should -Be @('net', 'gpu', 'cu')
        @(Select-WuUpdates -Updates $u -IncludeFeature).Id | Should -Be @('net', 'gpu', 'cu')
        @(Select-WuUpdates -Updates $u -DriverFilter NonDisplay).Id | Should -Be @('net', 'cu')
        @(Select-WuUpdates -Updates $u -DriverFilter Display).Id | Should -Be @('gpu')
    }
    It 'splits display drivers from the rest' {
        $u = @((Rec 'net' 'Intel - Net' -DriverClass 'Net'), (Rec 'gpu' 'NVIDIA - Display' -DriverClass 'Display'))
        @(Select-WuUpdates -Updates $u -DriverFilter NonDisplay).Id | Should -Be @('net')
        @(Select-WuUpdates -Updates $u -DriverFilter Display).Id | Should -Be @('gpu')
        @(Select-WuUpdates -Updates $u).Count | Should -Be 2
    }
}

Describe 'Session state' {
    It 'starts empty and round-trips' {
        $d = Join-Path $TestDrive 's1'; New-Item -ItemType Directory $d | Out-Null
        $s = Read-WuState -SessionDirectory $d -Name 'Update.Windows'
        $s.attempts.Count | Should -Be 0; @($s.installed).Count | Should -Be 0; $s.done | Should -BeFalse
        $s.attempts['a'] = 1; $s.titles['a'] = 'A'; $s.installed = @('b'); $s.givenUp = @('c'); $s.done = $true; $s.allowDisplay = $true; $s.allowNonDisplay = $true; $s.displayAsked = $true; $s.nonDisplayAsked = $true
        Save-WuState -SessionDirectory $d -Name 'Update.Windows' -State $s
        $t = Read-WuState -SessionDirectory $d -Name 'Update.Windows'
        $t.attempts['a'] | Should -Be 1; $t.titles['a'] | Should -Be 'A'; @($t.installed) | Should -Be @('b'); @($t.givenUp) | Should -Be @('c')
        $t.done | Should -BeTrue; $t.allowDisplay | Should -BeTrue; $t.allowNonDisplay | Should -BeTrue; $t.displayAsked | Should -BeTrue; $t.nonDisplayAsked | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $d 'wu-Update.Windows.json') | Should -BeTrue
    }
    It 'round-trips workerErrors and defaults it to 0 for older state files' {
        $d = Join-Path $TestDrive 's4'; New-Item -ItemType Directory $d | Out-Null
        (Read-WuState -SessionDirectory $d -Name 'Update.Windows').workerErrors | Should -Be 0
        [IO.File]::WriteAllText((Join-Path $d 'wu-Update.Windows.json'), '{"done":false,"installed":["a"]}')
        (Read-WuState -SessionDirectory $d -Name 'Update.Windows').workerErrors | Should -Be 0
        $s = Read-WuState -SessionDirectory $d -Name 'Update.Windows'; $s.workerErrors = 1
        Save-WuState -SessionDirectory $d -Name 'Update.Windows' -State $s
        (Read-WuState -SessionDirectory $d -Name 'Update.Windows').workerErrors | Should -Be 1
    }
    It 'keeps non-ASCII titles intact' {
        $d = Join-Path $TestDrive 's2'; New-Item -ItemType Directory $d | Out-Null
        $s = Read-WuState -SessionDirectory $d -Name 'Update.Windows'
        $s.titles['a'] = "Intel$([char]0x00AE) Driver"
        Save-WuState -SessionDirectory $d -Name 'Update.Windows' -State $s
        $t = Read-WuState -SessionDirectory $d -Name 'Update.Windows'
        $t.titles['a'] | Should -Be "Intel$([char]0x00AE) Driver"
    }
    It 'returns defaults when the state file is not valid JSON' {
        $d = Join-Path $TestDrive 's3'; New-Item -ItemType Directory $d | Out-Null
        [IO.File]::WriteAllText((Join-Path $d 'wu-Update.Windows.json'), 'not json')
        $s = Read-WuState -SessionDirectory $d -Name 'Update.Windows'
        $s.attempts.Count | Should -Be 0; @($s.installed).Count | Should -Be 0; @($s.givenUp).Count | Should -Be 0; $s.done | Should -BeFalse
    }
}

Describe 'Invoke-WuRound' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null }

    It 'installs the selected updates and asks for a restart when Windows needs one' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'a' 'A'), (Rec 'p' 'A Preview')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $true; Results = @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 2; HResult = 0 }) } }
        $r = Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows'
        $r.NeedsReboot | Should -BeTrue; $r.Installed | Should -Be 1
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' -and (@($Ids) -join ',') -eq 'a' }
        @((Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').installed) | Should -Be @('a')
    }
    It 'marks the run done when nothing is left' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate { @() }
        $r = Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows'
        $r.Installed | Should -Be 0; $r.NeedsReboot | Should -BeFalse
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').done | Should -BeTrue
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -Times 0 -ParameterFilter { $Action -eq 'Install' }
    }
    It 'gives an update up after two failures and stops offering it' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'bad' 'Bad update')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $false; Results = @([pscustomobject]@{ Id = 'bad'; Title = 'Bad update'; ResultCode = 4; HResult = -2145124318 }) } }
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw '*Bad update (0x80240022)*'
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').attempts['bad'] | Should -Be 1
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw
        @((Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').givenUp) | Should -Be @('bad')
        (Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows').Installed | Should -Be 0
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -Times 2 -ParameterFilter { $Action -eq 'Install' }
    }
    It 'reports an empty install result as no result, not an empty message' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'a' 'A')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $false; Results = @() } }
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw '*Windows Update returned no result.*'
    }
    It 'marks the run done after two search worker failures in a row' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { throw 'Windows Update did not answer within 20 minute(s) (Search).' }
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw '*did not answer*'
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'
        $s.workerErrors | Should -Be 1; $s.done | Should -BeFalse
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw '*did not answer*'
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'
        $s.workerErrors | Should -Be 2; $s.done | Should -BeTrue
    }
    It 'resets the worker error count after a successful worker call' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.workerErrors = 1
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'a' 'A')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $false; Results = @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 2; HResult = 0 }) } }
        Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' | Out-Null
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').workerErrors | Should -Be 0
    }
    It 'counts an install worker failure as an attempt for every update and gives them up after two' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'a' 'Update A'), (Rec 'b' 'Update B')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } { throw 'The Windows Update worker failed (Install, exit 1)' }
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw '*worker failed*'
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'
        $s.attempts['a'] | Should -Be 1; $s.attempts['b'] | Should -Be 1
        $s.titles['a'] | Should -Be 'Update A'
        @($s.givenUp).Count | Should -Be 0
        $s.workerErrors | Should -Be 1; $s.done | Should -BeFalse
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw '*worker failed*'
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'
        @($s.givenUp) | Should -Be @('a', 'b')
        $s.attempts['a'] | Should -Be 2
        # The search succeeded in between, so the count restarted: one failure, not done.
        $s.workerErrors | Should -Be 1; $s.done | Should -BeFalse
        (Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows').Installed | Should -Be 0
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').done | Should -BeTrue
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -Times 2 -ParameterFilter { $Action -eq 'Install' }
    }
    It 'passes the driver filter and type through' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'gpu' 'GPU' -DriverClass 'Display'), (Rec 'net' 'Net' -DriverClass 'Net')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $false; Results = @([pscustomobject]@{ Id = 'net'; Title = 'Net'; ResultCode = 2; HResult = 0 }) } }
        Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Drivers' -Type Driver -DriverFilter NonDisplay | Out-Null
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' -and $Type -eq 'Driver' -and (@($Ids) -join ',') -eq 'net' }
    }
}

Describe 'Test-WuComplete' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null }

    It 'passes when nothing is left and history confirms every install' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.installed = @('a'); $s.titles['a'] = 'A'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @() }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'History' } { @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 2; HResult = 0; Operation = 1; Date = '' }) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Passed | Should -BeTrue; $v.Detail | Should -Match 'Installed 1 update'
    }
    It 'fails when history does not confirm an install' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.installed = @('a'); $s.titles['a'] = 'Cumulative A'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @() }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'History' } { @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 4; HResult = 1; Operation = 1; Date = '' }) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Passed | Should -BeFalse; $v.Detail | Should -Match 'Not confirmed by update history: Cumulative A'
    }
    It 'does not count an uninstall history entry as an install' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.installed = @('a'); $s.titles['a'] = 'A'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @() }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'History' } { @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 2; HResult = 0; Operation = 2; Date = '' }) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Passed | Should -BeFalse; $v.Detail | Should -Match 'Not confirmed by update history: A'
    }
    It 'fails and lists updates still pending or given up' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.givenUp = @('bad'); $s.titles['bad'] = 'Bad update'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'bad' 'Bad update'), (Rec 'new' 'New update')) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match '1 still pending: New update'
        $v.Detail | Should -Match 'Failed twice and skipped for this session: Bad update'
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -Times 0 -ParameterFilter { $Action -eq 'History' }
    }
}

Describe 'Test-WuComplete report note' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null }

    It 'names the updates given up and counts those still pending' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.givenUp = @('bad'); $s.titles['bad'] = 'Bad update'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'bad' 'Bad update'), (Rec 'n1' 'New 1'), (Rec 'n2' 'New 2')) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Report | Should -Be 'Windows updates that could not be installed: Bad update. 2 still pending.'
    }
    It 'uses driver wording for driver updates' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Drivers'; $s.givenUp = @('x'); $s.titles['x'] = 'Intel - Net'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Drivers' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @() }
        (Test-WuComplete -SessionDirectory $script:d -Name 'Update.Drivers' -Type Driver).Report | Should -Be 'Driver updates that could not be installed: Intel - Net.'
    }
    It 'is empty when nothing was given up and nothing is pending' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @() }
        (Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows').Report | Should -Be ''
    }
}

Describe 'Test-WuPrecondition' {
    BeforeEach {
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { @() }
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' } { [pscustomobject]@{ DeviceID = 'C:'; FreeSpace = [uint64]50GB } }
    }
    It 'is Ok on a desktop with plenty of space' {
        $r = Test-WuPrecondition
        $r.Ok | Should -BeTrue
        Should -Invoke Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' -and $Filter -eq "DeviceID='$env:SystemDrive'" }
    }
    It 'blocks on battery at 30% or less' {
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { [pscustomobject]@{ BatteryStatus = 1; EstimatedChargeRemaining = 25 } }
        $r = Test-WuPrecondition
        $r.Ok | Should -BeFalse
        $r.Reason | Should -Be 'Battery is at 25%. Connect the charger before installing updates.'
    }
    It 'allows a low battery on AC power, or a battery above 30%' {
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { [pscustomobject]@{ BatteryStatus = 2; EstimatedChargeRemaining = 10 } }
        (Test-WuPrecondition).Ok | Should -BeTrue
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { [pscustomobject]@{ BatteryStatus = 1; EstimatedChargeRemaining = 31 } }
        (Test-WuPrecondition).Ok | Should -BeTrue
    }
    It 'counts charging states 6 to 9 as on AC power' {
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { [pscustomobject]@{ BatteryStatus = $script:bs; EstimatedChargeRemaining = 20 } }
        foreach ($st in 6, 7, 8, 9) {
            $script:bs = $st
            (Test-WuPrecondition).Ok | Should -BeTrue
        }
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { [pscustomobject]@{ BatteryStatus = 1; EstimatedChargeRemaining = 20 } }
        (Test-WuPrecondition).Ok | Should -BeFalse
    }
    It 'counts Fully Charged (3) as on AC power, so a plugged-in laptop at 100% passes a 100% minimum' {
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { [pscustomobject]@{ BatteryStatus = 3; EstimatedChargeRemaining = 100 } }
        (Test-WuPrecondition -MinBatteryPercent 100).Ok | Should -BeTrue
    }
    It 'still blocks a discharging battery at 100% against a 100% minimum' {
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_Battery' } { [pscustomobject]@{ BatteryStatus = 1; EstimatedChargeRemaining = 100 } }
        (Test-WuPrecondition -MinBatteryPercent 100).Ok | Should -BeFalse
    }
    It 'blocks when the system drive has under 10 GB free' {
        Mock Get-CimInstance -ModuleName WindowsUpdate -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' } { [pscustomobject]@{ DeviceID = 'C:'; FreeSpace = [uint64]4GB } }
        $r = Test-WuPrecondition
        $r.Ok | Should -BeFalse
        $r.Reason | Should -Match '^Only 4 GB free on .+\. Updates need at least 10 GB\.$'
    }
    It 'does not block when the CIM reads fail' {
        Mock Get-CimInstance -ModuleName WindowsUpdate { throw 'CIM broken' }
        (Test-WuPrecondition).Ok | Should -BeTrue
    }
}

Describe 'Get-WuPolicyNote' {
    It 'warns when a Windows Update policy is set, and is silent otherwise' {
        Mock Get-ItemProperty -ModuleName WindowsUpdate { $null }
        Get-WuPolicyNote | Should -Be ''
        Mock Get-ItemProperty -ModuleName WindowsUpdate -ParameterFilter { $Path -like '*\WindowsUpdate' } { [pscustomobject]@{ WUServer = 'http://wsus' } }
        Get-WuPolicyNote | Should -Match 'managed by a policy'
        Mock Get-ItemProperty -ModuleName WindowsUpdate -ParameterFilter { $Path -like '*\WindowsUpdate' } { $null }
        Mock Get-ItemProperty -ModuleName WindowsUpdate -ParameterFilter { $Path -like '*\AU' } { [pscustomobject]@{ NoAutoUpdate = 1 } }
        Get-WuPolicyNote | Should -Match 'managed by a policy'
    }
}
