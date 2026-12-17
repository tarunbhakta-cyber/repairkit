BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Defender.psm1') -Force
    function New-Status { param([bool]$On = $true, [int]$AgeHours = 2)
        [pscustomobject]@{ AMServiceEnabled = $On; AntivirusEnabled = $On; AntivirusSignatureLastUpdated = (Get-Date).AddHours(-$AgeHours)
            AntivirusSignatureVersion = '1.467.49.0'; QuickScanEndTime = (Get-Date).AddDays(-1); FullScanEndTime = $null } }
}

Describe 'Get-DefenderState' {
    It 'reports an active Defender with the definitions age' {
        Mock Get-MpComputerStatus -ModuleName Defender { New-Status -AgeHours 30 }
        $s = Get-DefenderState
        $s.Available | Should -BeTrue; [int]$s.SignatureAgeHours | Should -Be 30; $s.SignatureVersion | Should -Be '1.467.49.0'
    }
    It 'treats passive mode as not the active antivirus, and a missing AMRunningMode as active' {
        Mock Get-MpComputerStatus -ModuleName Defender { $o = New-Status; $o | Add-Member AMRunningMode 'Passive Mode'; $o }
        $s = Get-DefenderState
        $s.Available | Should -BeFalse; $s.Reason | Should -Match 'not the active antivirus'
        Mock Get-MpComputerStatus -ModuleName Defender { $o = New-Status; $o | Add-Member AMRunningMode 'Normal'; $o }
        (Get-DefenderState).Available | Should -BeTrue
        Mock Get-MpComputerStatus -ModuleName Defender { $o = New-Status; $o | Add-Member AMRunningMode 'SxS Passive Mode'; $o }
        (Get-DefenderState).Available | Should -BeFalse
        Mock Get-MpComputerStatus -ModuleName Defender { $o = New-Status; $o | Add-Member AMRunningMode 'EDR Block Mode'; $o }
        (Get-DefenderState).Available | Should -BeTrue
        Mock Get-MpComputerStatus -ModuleName Defender { New-Status }
        (Get-DefenderState).Available | Should -BeTrue
    }
    It 'reports Defender as unavailable when it is off or missing' {
        Mock Get-MpComputerStatus -ModuleName Defender { New-Status -On $false }
        (Get-DefenderState).Available | Should -BeFalse
        Mock Get-MpComputerStatus -ModuleName Defender { throw 'not found' }
        $s = Get-DefenderState
        $s.Available | Should -BeFalse; $s.Reason | Should -Match 'not available'
    }
}

Describe 'Get-DefenderActiveThreats' {
    It 'returns only active threats' {
        Mock Get-MpThreat -ModuleName Defender { @([pscustomobject]@{ ThreatName = 'A'; IsActive = $true }, [pscustomobject]@{ ThreatName = 'B'; IsActive = $false }) }
        @(Get-DefenderActiveThreats).ThreatName | Should -Be @('A')
    }
}

Describe 'Get-MpCmdRunPath' {
    It 'prefers the newest platform folder' {
        $pd = Join-Path $TestDrive 'pd'; $pf = Join-Path $TestDrive 'pf'
        foreach ($v in '4.18.24090.11-0', '4.18.25010.11-0') { $d = Join-Path $pd "Microsoft\Windows Defender\Platform\$v"; New-Item -ItemType Directory $d -Force | Out-Null; Set-Content (Join-Path $d 'MpCmdRun.exe') 'x' }
        $old = $env:ProgramData; $oldPf = $env:ProgramFiles
        try {
            $env:ProgramData = $pd; $env:ProgramFiles = $pf
            Get-MpCmdRunPath | Should -Match '4\.18\.25010\.11-0\\MpCmdRun\.exe$'
            Remove-Item (Join-Path $pd 'Microsoft') -Recurse -Force
            { Get-MpCmdRunPath } | Should -Throw '*MpCmdRun.exe was not found*'
            $d = Join-Path $pf 'Windows Defender'; New-Item -ItemType Directory $d -Force | Out-Null; Set-Content (Join-Path $d 'MpCmdRun.exe') 'x'
            Get-MpCmdRunPath | Should -Be (Join-Path $d 'MpCmdRun.exe')
        } finally { $env:ProgramData = $old; $env:ProgramFiles = $oldPf }
    }
}

Describe 'Update-DefenderSignatures' {
    BeforeEach { Mock Get-MpCmdRunPath -ModuleName Defender { 'C:\fake\MpCmdRun.exe' } }
    It 'updates online when it works' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        $script:pkgCalls = 0
        (Update-DefenderSignatures -Online $true -GetPackage { $script:pkgCalls++; 'C:\pkg\mpam-fe.exe' }).Source | Should -Be 'online'
        $script:pkgCalls | Should -Be 0
        Should -Invoke Invoke-Tool -ModuleName Defender -ParameterFilter { $FilePath -eq 'C:\fake\MpCmdRun.exe' -and ($ArgumentList -join ' ') -eq '-SignatureUpdate' }
    }
    It 'falls back to the offline package when the online update fails, and uses it directly when offline' {
        Mock Invoke-Tool -ModuleName Defender -ParameterFilter { $FilePath -like '*MpCmdRun.exe' } { [pscustomobject]@{ ExitCode = 2; Output = 'no connection'; TimedOut = $false } }
        Mock Invoke-Tool -ModuleName Defender -ParameterFilter { $FilePath -like '*mpam-fe.exe' } { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        (Update-DefenderSignatures -Online $true -GetPackage { 'C:\pkg\mpam-fe.exe' }).Source | Should -Be 'offline package'
        (Update-DefenderSignatures -Online $false -GetPackage { 'C:\pkg\mpam-fe.exe' }).Source | Should -Be 'offline package'
        Should -Invoke Invoke-Tool -ModuleName Defender -Times 1 -ParameterFilter { $FilePath -like '*MpCmdRun.exe' }
    }
    It 'throws with both reasons when nothing works' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 5; Output = 'bad'; TimedOut = $false } }
        { Update-DefenderSignatures -Online $true -GetPackage { throw 'The tool is not available offline.' } } | Should -Throw '*online update failed*not available offline*'
    }
}

Describe 'Start-DefenderScan' {
    BeforeEach { Mock Get-MpCmdRunPath -ModuleName Defender { 'C:\fake\MpCmdRun.exe' } }
    It 'runs the scan type and accepts threat-found exit codes' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 2; Output = ''; TimedOut = $false } }
        (Start-DefenderScan -Type Full -TimeoutSec 60).ExitCode | Should -Be 2
        Should -Invoke Invoke-Tool -ModuleName Defender -ParameterFilter { ($ArgumentList -join ' ') -eq '-Scan -ScanType 2' -and $TimeoutSec -eq 60 }
    }
    It 'throws on a timeout or an error' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        { Start-DefenderScan -Type Quick -TimeoutSec 120 } | Should -Throw '*did not finish within 2 minute*'
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 5; Output = 'denied'; TimedOut = $false } }
        { Start-DefenderScan -Type Quick } | Should -Throw '*exit 5*denied*'
    }
}
