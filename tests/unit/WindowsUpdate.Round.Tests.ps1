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
