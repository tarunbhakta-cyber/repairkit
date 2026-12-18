# End to end: the real Security.RemoteAccess fix under the real Invoke-Fix. No remote tool is ever run:
# the scan, uninstallers and services are mocked.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Security.RemoteAccess.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function Get-StatusText { param($Result) & (Get-Module CustomerReport) { param($x) Get-CustomerStatusText $x } $Result }
    function New-AnyDesk { param($Exe)
        $exe = $Exe
        $script:entry = [pscustomobject]@{ Kind = 'Installed'; Scope = 'Machine'; Source = 'Uninstall entry'; Path = 'HKLM\x\AnyDesk'; DisplayName = 'AnyDesk'
            UninstallString = ('"{0}" --uninstall' -f $exe); QuietUninstallString = '' }
        $script:anydesk = [pscustomobject]@{ Id = 'anydesk'; Name = 'AnyDesk'; Trusted = $false; Kinds = @('Installed', 'Service'); InstallDate = '2026-12-10'; Running = $true
            Signer = 'AnyDesk Software GmbH'; Entries = @($script:entry); Services = @('AnyDesk'); ProcessIds = @(); PortableFiles = @(); Evidence = @('Uninstall entry: display name ''AnyDesk'' (HKLM\x\AnyDesk)')
            Hits = @($script:entry, [pscustomobject]@{ Kind = 'Service'; Source = 'Service'; Path = $exe; ServiceName = 'AnyDesk' }) }
    }
    $script:kaseya = [pscustomobject]@{ Id = 'kaseya'; Name = 'Kaseya agent'; Trusted = $true; Kinds = @('Service'); InstallDate = ''; Running = $true; Signer = ''
        Entries = @(); Services = @('Kaseya Agent'); ProcessIds = @(); PortableFiles = @(); Evidence = @(); Hits = @([pscustomobject]@{ Kind = 'Service'; Source = 'Service'; Path = 'C:\k\AgentMon.exe'; ServiceName = 'Kaseya Agent' }) }
}

Describe 'Security.RemoteAccess under Invoke-Fix' {
    BeforeEach {
        $script:dir = New-Dir
        # A real (empty) file inside a TestDrive folder that stands for Program Files is the uninstaller;
        # Get-RaFileFacts says it is validly signed by the vendor.
        $script:savedPf = $env:ProgramFiles
        $script:pf = New-Dir
        $env:ProgramFiles = $script:pf
        $adDir = Join-Path $script:pf 'AnyDesk'
        New-Item -ItemType Directory -Path $adDir | Out-Null
        $adExe = Join-Path $adDir 'AnyDesk.exe'
        Set-Content -LiteralPath $adExe -Value 'x'
        New-AnyDesk -Exe $adExe
        $script:present = $true
        $script:exit = 0
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = $true
        $script:ctx = @{
            SessionDirectory = $script:dir; TestInternet = { $true }; Unattended = $false
            Confirm = { param($m) $script:asked.Add($m); $script:answer }
            ServiceWaitMs = 200; ServicePollMs = 10
        }
        $script:scan = { $list = @($script:kaseya); if ($script:present) { $list += $script:anydesk }; $list }
        # Detect and Snapshot (caller scope) and the removal round and Verify (inside the module) see the same PC.
        Mock Get-RemoteAccessTool { & $script:scan }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { & $script:scan }
        Mock New-Snapshot -ModuleName FixRunner { Join-Path $TestDrive 'manifest.json' }
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $true; Errors = @() } }
        Mock Get-Service -ModuleName RemoteAccess { [pscustomobject]@{ Name = $Name; Status = 'Stopped' } }
        Mock Invoke-Tool -ModuleName RemoteAccess {
            if ($FilePath -like '*AnyDesk.exe' -and $script:exit -eq 0) { $script:present = $false }
            [pscustomobject]@{ ExitCode = $script:exit; Output = ''; TimedOut = $false }
        }
        Mock Invoke-Tool { throw 'nothing runs outside the module' }
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-RaFileFacts -ModuleName RemoteAccess { [pscustomobject]@{ Product = 'AnyDesk'; OriginalName = 'AnyDesk.exe'; Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid' } }
        Mock Move-ItemToQuarantine -ModuleName RemoteAccess { throw 'no portable copy in these scenarios' }
    }
    AfterEach { $env:ProgramFiles = $script:savedPf }

    It 'removes an approved tool and ends Fixed; the shop tool is never asked about' {
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Fixed'
        @($r.Steps | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Should -Be @('Choose and remove remote-control programs=Completed')
        $script:asked.Count | Should -Be 1
        $script:asked[0] | Should -Match 'AnyDesk'
        $script:asked[0] | Should -Not -Match 'Kaseya'
        $r.Message | Should -Match 'Removed 1 of 1'
        $r.Message | Should -Match 'Shop tool left in place: Kaseya agent'
        Get-StatusText $r | Should -Be 'Completed'
        Should -Invoke New-Snapshot -ModuleName FixRunner -Times 1 -ParameterFilter { @($Items | ForEach-Object { $_.Name }) -contains 'AnyDesk' -and @($Items | ForEach-Object { $_.Name }) -notcontains 'Kaseya Agent' }
    }
    It 'ends declined when the technician keeps the tool' {
        $script:answer = $false
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Not approved by technician.'
        Get-StatusText $r | Should -Be 'Not performed - declined by technician'
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].outcome | Should -Be 'Kept'
    }
    It 'asks nothing and changes nothing under -Yes' {
        $script:ctx.Unattended = $true
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        $script:asked.Count | Should -Be 0
        Should -Invoke Invoke-Tool -ModuleName RemoteAccess -Times 0
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].decision | Should -Be 'not-asked'
    }
    It 'fails with a customer note when the uninstaller fails' {
        $script:exit = 1603
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $r.ReportNote | Should -Be 'Remote-control software that could not be removed: AnyDesk. Further service is recommended.'
        $r.Message | Should -Match 'Still present: AnyDesk\.'
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].text | Should -Match 'exit code 1603'
        Get-StatusText $r | Should -Be 'Could not be completed - see recommendations below'
    }
    It 'is not needed when only the shop tool is present' {
        $script:present = $false
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Match 'Shop tool left in place: Kaseya agent'
        $script:asked.Count | Should -Be 0
    }
    It 'defers Verify on a 3010 exit: PendingReboot, never reported as not removed' {
        $script:exit = 3010
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'PendingReboot'
        $r.Message | Should -Not -Match 'could not be removed|Still present'
        $r.ReportNote | Should -BeNullOrEmpty
    }
    It 'never offers a trusted Kaseya summary to Confirm when it is the only tool' {
        $script:present = $false
        $null = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $script:asked.Count | Should -Be 0
        @($script:asked | Where-Object { $_ -match 'Kaseya' }).Count | Should -Be 0
    }
}

Describe 'Security.RemoteAccess mixed outcomes through Invoke-Fix and the customer report' {
    BeforeEach {
        $script:dir = New-Dir
        $script:savedPf = $env:ProgramFiles
        $script:pf = New-Dir
        $env:ProgramFiles = $script:pf
        $dl = New-Dir
        foreach ($n in 'AnyDesk', 'TeamViewer') { New-Item -ItemType Directory -Path (Join-Path $script:pf $n) | Out-Null }
        $script:adExe = Join-Path $script:pf 'AnyDesk\AnyDesk.exe'
        $script:tvExe = Join-Path $script:pf 'TeamViewer\TeamViewer.exe'
        $script:rdExe = Join-Path $dl 'rustdesk.exe'
        $script:fake = Join-Path $dl 'AgentMon.exe'
        foreach ($f in $script:adExe, $script:tvExe, $script:rdExe, $script:fake) { Set-Content -LiteralPath $f -Value 'x' }
        $script:adPresent = $true; $script:tvPresent = $true
        $mkEntry = { param($Name, $Exe) [pscustomobject]@{ Kind = 'Installed'; Scope = 'Machine'; Source = 'Uninstall entry'; Path = "HKLM\x\$Name"; KeyName = $Name; DisplayName = $Name
            UninstallString = ('"{0}" --uninstall' -f $Exe); QuietUninstallString = ''; InstallLocation = '' } }
        $mkTool = { param($Id, $Name, $Entries, $Portable)
            $hits = @($Entries) + @(@($Portable) | ForEach-Object { [pscustomobject]@{ Kind = 'Portable'; Source = 'File in a user folder'; Path = $_ } })
            $kinds = @(); if (@($Entries).Count) { $kinds += 'Installed' }; if (@($Portable).Count) { $kinds += 'Portable' }
            [pscustomobject]@{ Id = $Id; Name = $Name; Trusted = $false; Kinds = $kinds; InstallDate = ''; Running = $false; Signer = ''
                Entries = @($Entries); Services = @(); ProcessIds = @(); ProcessInfo = @(); PortableFiles = @($Portable); Evidence = @(); Hits = $hits } }
        $script:ad = & $mkTool 'anydesk' 'AnyDesk' @(& $mkEntry 'AnyDesk' $script:adExe) @()
        $script:tv = & $mkTool 'teamviewer' 'TeamViewer' @(& $mkEntry 'TeamViewer' $script:tvExe) @()
        $script:rd = & $mkTool 'rustdesk' 'RustDesk' @() @($script:rdExe)
        $script:ka = & $mkTool 'kaseya-lookalike' 'Unknown program named like Kaseya agent' @() @($script:fake)
        $script:scan = {
            $l = @()
            if ($script:adPresent) { $l += $script:ad }
            if ($script:tvPresent) { $l += $script:tv }
            if (Test-Path -LiteralPath $script:rdExe) { $l += $script:rd }
            if (Test-Path -LiteralPath $script:fake) { $l += $script:ka }
            $l
        }
        Mock Get-RemoteAccessTool { & $script:scan }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { & $script:scan }
        Mock New-Snapshot -ModuleName FixRunner { Join-Path $TestDrive 'manifest.json' }
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $true; Errors = @() } }
        Mock Get-RaFileFacts -ModuleName RemoteAccess {
            if ($Path -eq $script:adExe) { return [pscustomobject]@{ Product = 'AnyDesk'; OriginalName = 'AnyDesk.exe'; Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid' } }
            if ($Path -eq $script:tvExe) { return [pscustomobject]@{ Product = 'TeamViewer'; OriginalName = 'TeamViewer.exe'; Signer = 'TeamViewer Germany GmbH'; SignatureStatus = 'Valid' } }
            [pscustomobject]@{ Product = ''; OriginalName = ''; Signer = ''; SignatureStatus = 'NotSigned' }
        }
        $script:ran = New-Object System.Collections.Generic.List[string]
        Mock Invoke-Tool -ModuleName RemoteAccess {
            $script:ran.Add([string]$FilePath)
            if ($FilePath -eq $script:adExe) { $script:adPresent = $false; return [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
            if ($FilePath -eq $script:tvExe) { return [pscustomobject]@{ ExitCode = 3010; Output = ''; TimedOut = $false } }
            throw "unexpected program $FilePath"
        }
        Mock Invoke-Tool { throw 'nothing runs outside the module' }
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Service -ModuleName RemoteAccess { }
        $script:ctx = @{
            SessionDirectory = $script:dir; TestInternet = { $true }; Unattended = $false
            Confirm = { param($m) -not ($m -match 'RustDesk') }
            ServiceWaitMs = 50; ServicePollMs = 10
        }
    }
    AfterEach { $env:ProgramFiles = $script:savedPf }

    It 'records removed, restart-pending, declined and a look-alike, and the customer report says each exactly' {
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'PendingReboot'
        @($script:ran) | Should -Be @($script:adExe, $script:tvExe)
        $st = Read-RemoteAccessState -SessionDirectory $script:dir
        $st.tools['anydesk'].outcome | Should -Be 'Removed'
        $st.tools['teamviewer'].outcome | Should -Be 'PendingRestart'
        $st.tools['rustdesk'].decision | Should -Be 'declined'
        $st.tools['kaseya-lookalike'].outcome | Should -Be 'Removed'
        Test-Path -LiteralPath $script:fake | Should -BeFalse
        Test-Path -LiteralPath $script:rdExe | Should -BeTrue
        # No scam-scan.json in this session: the report still lists every tool from the removal round.
        Test-Path -LiteralPath (Join-Path $script:dir 'scam-scan.json') | Should -BeFalse
        $session = [pscustomobject]@{ Directory = $script:dir; Ticket = ''; Computer = 'PC1'; ComputerModel = ''; ScanType = 'None'; Attention = @(); Results = @($r); CustomerReportPath = $null }
        $html = Write-CustomerReport -Session $session -LaborTable ([pscustomobject]@{}) -Folder (New-Dir)
        $c = Get-Content -LiteralPath $html -Raw
        $want = @{ Removed = 'Removed'; PendingRestart = 'Removal finishes after a restart' }
        foreach ($id in 'anydesk', 'teamviewer', 'kaseya-lookalike') {
            $c | Should -Match ([regex]::Escape("$($st.tools[$id].name)</td><td>$($want[$st.tools[$id].outcome])</td>"))
        }
        $c | Should -Match ([regex]::Escape('RustDesk</td><td>Kept at your request</td>'))
        $c | Should -Not -Match 'TeamViewer</td><td>Removed<'
    }
}
