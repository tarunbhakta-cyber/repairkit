BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsRepair.psm1') -Force
    function New-OsInfo {
        param([int]$Build = 26100, [int]$Ubr = 2605, [string]$Edition = 'Professional', [string]$Arch = 'x64', [string]$Lang = 'en-US')
        [pscustomobject]@{ Build = $Build; Ubr = $Ubr; Version = [version]"10.0.$Build.$Ubr"; EditionId = $Edition; Architecture = $Arch; Language = $Lang; ProductName = 'Windows 11 Pro'; DisplayVersion = '24H2' }
    }
    function New-WimInfo {
        param([int]$Index, [string]$Edition, [object]$Arch = 9, [string]$Version = '10.0.26100.1742', [int]$SPBuild = 1742, [string[]]$Langs = @('en-US'))
        [pscustomobject]@{ ImageIndex = $Index; ImageName = "Windows 11 $Edition"; EditionId = $Edition; Architecture = $Arch; Version = $Version; SPBuild = $SPBuild; Languages = $Langs }
    }
    function Add-Iso {
        param([string]$Name, [string]$Image)
        Set-Content -LiteralPath (Join-Path $script:tools "$Name.iso") -Value 'x' -Encoding ASCII
        $src = Join-Path $script:tools "mnt-$Name\sources"
        New-Item -ItemType Directory -Path $src -Force | Out-Null
        if ($Image) { Set-Content -LiteralPath (Join-Path $src $Image) -Value 'x' -Encoding ASCII }
    }
}

Describe 'Get-PendingRebootReason' {
    It 'is empty when no marker is set' {
        Mock Test-Path -ModuleName WindowsRepair { $false }
        Mock Get-ItemProperty -ModuleName WindowsRepair { $null }
        @(Get-PendingRebootReason).Count | Should -Be 0
    }
    It 'names each marker that is set' {
        Mock Test-Path -ModuleName WindowsRepair { $true }
        Mock Get-ItemProperty -ModuleName WindowsRepair { [pscustomobject]@{ PendingFileRenameOperations = @('\??\C:\x.tmp', '') } }
        $r = @(Get-PendingRebootReason)
        $r.Count | Should -Be 3
        ($r -join ' ') | Should -Match 'RebootPending'
        ($r -join ' ') | Should -Match 'RebootRequired'
        ($r -join ' ') | Should -Match 'PendingFileRenameOperations'
    }
    It 'ignores an empty PendingFileRenameOperations value' {
        Mock Test-Path -ModuleName WindowsRepair { $false }
        Mock Get-ItemProperty -ModuleName WindowsRepair { [pscustomobject]@{ PendingFileRenameOperations = @('') } }
        @(Get-PendingRebootReason).Count | Should -Be 0
    }
}

Describe 'DISM health and repair' {
    It 'parses the CheckHealth verdicts' {
        ConvertFrom-DismHealthText 'No component store corruption detected.' | Should -Be 'Healthy'
        ConvertFrom-DismHealthText 'The component store is repairable.' | Should -Be 'Repairable'
        ConvertFrom-DismHealthText 'The component store cannot be repaired.' | Should -Be 'NotRepairable'
        ConvertFrom-DismHealthText 'Error: 87' | Should -Be 'Unknown'
    }
    It 'runs CheckHealth read-only and in English' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = "Deployment Image Servicing`r`nThe component store is repairable.`r`nThe operation completed successfully."; TimedOut = $false } }
        $h = Get-DismHealth
        $h.State | Should -Be 'Repairable'
        $h.Detail | Should -Match 'can be repaired'
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -Times 1 -ParameterFilter { $FilePath -like '*\System32\dism.exe' -and ($ArgumentList -join ' ') -eq '/English /Online /Cleanup-Image /CheckHealth' }
    }
    It 'reports Unknown with the exit code when DISM gives no verdict' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 87; Output = 'Error: 87'; TimedOut = $false } }
        $h = Get-DismHealth
        $h.State | Should -Be 'Unknown'
        $h.Detail | Should -Match 'exit 87'
    }
    It 'runs RestoreHealth online and needs no restart on success' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = 'The restore operation completed successfully.'; TimedOut = $false } }
        (Invoke-DismRestoreHealth).NeedsReboot | Should -BeFalse
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -ParameterFilter { ($ArgumentList -join ' ') -eq '/English /Online /Cleanup-Image /RestoreHealth' -and $TimeoutSec -eq 7200 }
    }
    It 'adds the source and LimitAccess when a source is given' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        Invoke-DismRestoreHealth -Source 'WIM:E:\sources\install.wim:6' | Out-Null
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -ParameterFilter { ($ArgumentList -join ' ') -eq '/English /Online /Cleanup-Image /RestoreHealth /Source:WIM:E:\sources\install.wim:6 /LimitAccess' }
    }
    It 'asks for a restart on exit 3010' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 3010; Output = ''; TimedOut = $false } }
        (Invoke-DismRestoreHealth).NeedsReboot | Should -BeTrue
    }
    It 'throws with the code and the error lines on failure' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -2146498529; Output = "Error: 0x800f081f`r`n`r`nThe source files could not be found.`r`nUse the Source option to specify the location."; TimedOut = $false } }
        { Invoke-DismRestoreHealth } | Should -Throw '*0x800F081F*source files could not be found*'
    }
    It 'throws on timeout' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        { Invoke-DismRestoreHealth -TimeoutSec 60 } | Should -Throw '*did not finish*'
    }
}

Describe 'Get-OsImageInfo' {
    It 'reads build, UBR and edition from the registry' {
        Mock Get-ItemProperty -ModuleName WindowsRepair { [pscustomobject]@{ CurrentBuildNumber = '22631'; UBR = 3235; EditionID = 'Core'; ProductName = 'Windows 10 Home'; DisplayVersion = '23H2' } }
        $o = Get-OsImageInfo
        $o.Build | Should -Be 22631
        $o.Ubr | Should -Be 3235
        $o.Version | Should -Be ([version]'10.0.22631.3235')
        $o.EditionId | Should -Be 'Core'
        $o.Architecture | Should -BeIn @('x64', 'x86', 'arm64')
        $o.Language | Should -Match '^[a-z]{2,3}(-|$)'
    }
}

Describe 'CBS heuristic' {
    BeforeAll {
        $script:cbs = Join-Path $TestDrive 'CBS.log'
        Set-Content -LiteralPath $script:cbs -Encoding ASCII -Value @(
            '2026-12-10 10:00:01, Info                  CBS    Exec: Processing complete.',
            '2026-12-10 10:00:02, Info                  CSI    00000123 [SR] Cannot repair member file [l:11]''shell32.dll'' of Microsoft-Windows-Shell32, version 10.0.26100.2605, arch amd64',
            "2026-12-10 10:00:03, Info                  CBS    (p)`tCSI Payload Corrupt`t(n)`t`t`tamd64_microsoft-windows-shell32_31bf3856ad364e35_10.0.26100.2605_none_0123456789abcdef\shell32.dll",
            "2026-12-10 10:00:03, Info                  CBS    (p)`tCSI Payload Corrupt`t(n)`t`t`twow64_microsoft-windows-gdi32_31bf3856ad364e35_10.0.26100.1_none_fedcba9876543210\gdi32.dll",
            '2026-12-10 10:00:03, Info                  CBS    Repair failed: Missing replacement payload.'
        )
        $script:clean = Join-Path $TestDrive 'CBS-clean.log'
        Set-Content -LiteralPath $script:clean -Encoding ASCII -Value '2026-12-10 10:00:01, Info CBS Exec: Processing complete. version 10.0.26100.9999'
    }
    It 'extracts each corrupt payload version once' {
        $v = @(Get-CbsCorruptPayloadVersion -Path $script:cbs)
        $v.Count | Should -Be 2
        $v | Should -Contain ([version]'10.0.26100.2605')
        $v | Should -Contain ([version]'10.0.26100.1')
    }
    It 'says the payload is newer when any corrupt version is newer than the image' {
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.1742') -Path $script:cbs | Should -BeTrue
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.3000') -Path $script:cbs | Should -BeFalse
    }
    It 'says not newer when the log has no corrupt payload or is missing' {
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.1742') -Path $script:clean | Should -BeFalse
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.1742') -Path (Join-Path $TestDrive 'nope.log') | Should -BeFalse
    }
    It 'ignores legacy payloads versioned outside the image Major.Minor (Internet Explorer 11.0.x)' {
        $ie = Join-Path $TestDrive 'CBS-ie.log'
        Set-Content -LiteralPath $ie -Encoding ASCII -Value "2026-12-10 10:00:03, Info                  CBS    (p)`tCSI Payload Corrupt`t(n)`t`t`tamd64_microsoft-windows-ie-htmlrendering_31bf3856ad364e35_11.0.26100.1_none_0123456789abcdef\mshtml.dll"
        @(Get-CbsCorruptPayloadVersion -Path $ie) | Should -Contain ([version]'11.0.26100.1')
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.1742') -Path $ie | Should -BeFalse
    }
}

Describe 'Test-RepairImage' {
    BeforeEach {
        $script:wims = @{ 1 = (New-WimInfo 1 'Core'); 6 = (New-WimInfo 6 'Professional') }
        Mock Get-WindowsImage -ModuleName WindowsRepair {
            if ($Index) { $script:wims[[int]$Index] }
            else { @($script:wims.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ ImageIndex = $_ } }) }
        }
    }
    It 'returns the index of the installed edition' {
        $t = Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)
        $t.Ok | Should -BeTrue
        $t.Index | Should -Be 6
        $t.Version | Should -Be '10.0.26100.1742'
    }
    It 'accepts the formatted architecture and default-language text' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Arch 'x64' -Langs @('en-US (Default)')
        (Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Ok | Should -BeTrue
    }
    It 'rejects another architecture' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Arch 12
        $t = Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)
        $t.Ok | Should -BeFalse
        ($t.Reasons -join ' ') | Should -Match 'architecture is arm64'
    }
    It 'rejects a language the PC does not use' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Langs @('de-DE')
        ($(Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Reasons -join ' ') | Should -Match 'language is de-DE'
    }
    It 'rejects an older build' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Version '10.0.22631.2861' -SPBuild 2861
        ($(Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Reasons -join ' ') | Should -Match 'build 22631 is older'
    }
    It 'uses SPBuild when the version has three parts' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Version '10.0.26100' -SPBuild 1742
        (Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Version | Should -Be '10.0.26100.1742'
    }
    It 'reports a missing edition' {
        $t = Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo -Edition 'Enterprise')
        $t.Ok | Should -BeFalse
        ($t.Reasons -join ' ') | Should -Match 'no image for edition Enterprise'
    }
}

Describe 'Find-RepairMedia' {
    BeforeEach {
        $script:tools = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:tools | Out-Null
        Mock Mount-RepairIso -ModuleName WindowsRepair {
            if ($Path -like '*Bad.iso') { throw 'The file or directory is corrupted and unreadable.' }
            [pscustomobject]@{ Root = (Join-Path $script:tools ('mnt-' + [IO.Path]::GetFileNameWithoutExtension($Path))) + '\'; MountedByKit = $true }
        }
        Mock Dismount-RepairIso -ModuleName WindowsRepair { }
    }
    It 'reports when the tools folder has no ISO, and names the ISO needed' {
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeFalse
        $m.Reasons[0] | Should -Match 'No Windows ISO'
        $m.Needed | Should -Match 'x64.*en-US.*Professional.*26100'
    }
    It 'reports an ISO without install.wim or install.esd and dismounts it' {
        Add-Iso 'Empty' ''
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeFalse
        ($m.Reasons -join ' ') | Should -Match 'Empty\.iso: no sources'
        Should -Invoke Dismount-RepairIso -ModuleName WindowsRepair -Times 1
    }
    It 'returns the first ISO that passes the image checks' {
        Add-Iso 'A-old' 'install.wim'
        Add-Iso 'B-good' 'install.esd'
        Mock Test-RepairImage -ModuleName WindowsRepair {
            if ($ImagePath -like '*mnt-A-old*') { [pscustomobject]@{ Ok = $false; Index = 0; Version = ''; Reasons = @('build 22631 is older than this PC''s build 26100') } }
            else { [pscustomobject]@{ Ok = $true; Index = 6; Version = '10.0.26100.1742'; Reasons = @() } }
        }
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeTrue
        $m.Path | Should -BeLike '*B-good.iso'
        $m.ImageRelative | Should -Be 'sources\install.esd'
        $m.Index | Should -Be 6
        $m.ImageVersion | Should -Be '10.0.26100.1742'
        $m.Reasons[0] | Should -Match 'A-old\.iso: build 22631'
        Should -Invoke Dismount-RepairIso -ModuleName WindowsRepair -Times 2
    }
    It 'reports a mount failure and goes on' {
        Add-Iso 'Bad' 'install.wim'
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeFalse
        ($m.Reasons -join ' ') | Should -Match 'Bad\.iso: The file or directory is corrupted'
    }
}

Describe 'Resolve-RepairMedia' {
    It 'checks the media once per session and caches the verdict' {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $dir | Out-Null
        Mock Get-OsImageInfo -ModuleName WindowsRepair { New-OsInfo }
        Mock Find-RepairMedia -ModuleName WindowsRepair { [pscustomobject]@{ Found = $true; Path = 'D:\t\w.iso'; ImageRelative = 'sources\install.wim'; Index = 6; ImageVersion = '10.0.26100.1742'; Reasons = @(); Needed = 'n' } }
        $a = Resolve-RepairMedia -SessionDirectory $dir -ToolsDir 'D:\t'
        $b = Resolve-RepairMedia -SessionDirectory $dir -ToolsDir 'D:\t'
        $a.Index | Should -Be 6
        $b.Path | Should -Be 'D:\t\w.iso'
        [bool]$b.Found | Should -BeTrue
        Should -Invoke Find-RepairMedia -ModuleName WindowsRepair -Times 1
        (Read-WuRepairState -SessionDirectory $dir).cbsNewer | Should -BeFalse
    }
    It 'round-trips the CBS verdict' {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $dir | Out-Null
        $s = Read-WuRepairState -SessionDirectory $dir
        $s.cbsNewer = $true
        Save-WuRepairState -SessionDirectory $dir -State $s
        (Read-WuRepairState -SessionDirectory $dir).cbsNewer | Should -BeTrue
    }
}

Describe 'Test-ReinstallViaWuSupported' {
    It 'follows the documented builds' {
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 26100 -Ubr 1) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 26200 -Ubr 7000) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 22631 -Ubr 3235) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 22621 -Ubr 3235) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 22631 -Ubr 3155) | Should -BeFalse
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 19045 -Ubr 5247) | Should -BeFalse
    }
}

Describe 'Test-BitLockerOn' {
    It 'is on when protection is on or the volume is encrypted' {
        Mock Get-CimInstance -ModuleName WindowsRepair { [pscustomobject]@{ ProtectionStatus = 1; ConversionStatus = 1 } }
        Test-BitLockerOn | Should -BeTrue
        Mock Get-CimInstance -ModuleName WindowsRepair { [pscustomobject]@{ ProtectionStatus = 0; ConversionStatus = 1 } }
        Test-BitLockerOn | Should -BeTrue
    }
    It 'is off for a fully decrypted, unprotected volume' {
        Mock Get-CimInstance -ModuleName WindowsRepair { [pscustomobject]@{ ProtectionStatus = 0; ConversionStatus = 0 } }
        Test-BitLockerOn | Should -BeFalse
    }
    It 'is unknown when the status cannot be read' {
        Mock Get-CimInstance -ModuleName WindowsRepair { throw 'Invalid namespace' }
        Test-BitLockerOn | Should -BeNullOrEmpty
    }
    It 'is unknown (not off) when no volume matches the system drive' {
        Mock Get-CimInstance -ModuleName WindowsRepair { }
        $r = Test-BitLockerOn
        $null -eq $r | Should -BeTrue
    }
}

Describe 'Invoke-RepairUpgrade' {
    It 'runs setup unattended with the repair switches and no reboot' {
        $logs = Join-Path $TestDrive 'setup-logs'
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        (Invoke-RepairUpgrade -SetupPath 'E:\setup.exe' -LogDir $logs).ExitCode | Should -Be 0
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -Times 1 -ParameterFilter {
            $FilePath -eq 'E:\setup.exe' -and $TimeoutSec -eq 10800 -and
            ($ArgumentList -join ' ') -eq "/auto upgrade /eula accept /quiet /noreboot /dynamicupdate disable /compat ignorewarning /copylogs $logs"
        }
        Test-Path -LiteralPath $logs -PathType Container | Should -BeTrue
    }
    It 'explains known setup failure codes' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -1047526904; Output = ''; TimedOut = $false } }
        { Invoke-RepairUpgrade -SetupPath 'E:\setup.exe' -LogDir (Join-Path $TestDrive 'l2') } | Should -Throw '*0xC1900208*blocks the upgrade*'
    }
    It 'throws on timeout' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        { Invoke-RepairUpgrade -SetupPath 'E:\setup.exe' -LogDir (Join-Path $TestDrive 'l3') -TimeoutSec 60 } | Should -Throw '*did not finish*'
    }
}
