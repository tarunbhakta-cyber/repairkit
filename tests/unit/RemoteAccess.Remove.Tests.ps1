BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    $script:anydeskTool = $script:cat.Tools | Where-Object { $_.Id -eq 'anydesk' }
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function New-ToolSummary {
        param([string]$Id = 'anydesk', [string]$Name = 'AnyDesk', [bool]$Trusted = $false, [object[]]$Entries = @(), [string[]]$Services = @(), [int[]]$ProcessIds = @(), [string[]]$Portable = @())
        $kinds = @(); $hits = @()
        if ($Entries.Count) { $kinds += 'Installed'; foreach ($e in $Entries) { $hits += $e } }
        if ($Services.Count) { $kinds += 'Service'; foreach ($s in $Services) { $hits += [pscustomobject]@{ Kind = 'Service'; Source = 'Service'; Path = 'C:\p\svc.exe'; ServiceName = $s } } }
        if ($Portable.Count) { $kinds += 'Portable'; foreach ($p in $Portable) { $hits += [pscustomobject]@{ Kind = 'Portable'; Source = 'File in a user folder'; Path = $p } } }
        [pscustomobject]@{ Id = $Id; Name = $Name; Trusted = $Trusted; Kinds = $kinds; InstallDate = '2026-12-10'; Running = $false; Signer = ''
            Entries = $Entries; Services = $Services; ProcessIds = $ProcessIds; PortableFiles = $Portable; Evidence = @(); Hits = $hits }
    }
    $script:entry = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\AnyDesk'
        DisplayName = 'AnyDesk'; UninstallString = '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall'; QuietUninstallString = '' }
}

Describe 'Get-RaUninstallCommand' {
    It 'turns an MSI uninstall string into a quiet msiexec /x' {
        $e = [pscustomobject]@{ UninstallString = 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' }
        $c = Get-RaUninstallCommand -Entry $e
        $c.FilePath | Should -Be 'msiexec.exe'
        $c.Arguments | Should -Be @('/x', '{11111111-2222-3333-4444-555555555555}', '/qn', '/norestart')
        $c.Source | Should -Be 'msi'
    }
    It 'uses the entry''s own quiet uninstall string' {
        $e = [pscustomobject]@{ UninstallString = '"C:\p\unins000.exe"'; QuietUninstallString = '"C:\p\unins000.exe" /VERYSILENT /SUPPRESSMSGBOXES' }
        $c = Get-RaUninstallCommand -Entry $e
        $c.FilePath | Should -Be 'C:\p\unins000.exe'
        $c.Arguments | Should -Be @('/VERYSILENT', '/SUPPRESSMSGBOXES')
        $c.Source | Should -Be 'quiet'
    }
    It 'falls back to the catalog switch with the uninstaller from the entry' {
        $c = Get-RaUninstallCommand -Entry $script:entry -Tool $script:anydeskTool
        $c.FilePath | Should -Be 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'
        $c.Arguments | Should -Be @('--remove')
        $c.Source | Should -Be 'catalog'
    }
    It 'returns nothing when there is no silent way' {
        Get-RaUninstallCommand -Entry ([pscustomobject]@{ UninstallString = '"C:\p\setup.exe" /uninstall'; QuietUninstallString = '' }) -Tool ([pscustomobject]@{ SilentArgs = '' }) | Should -BeNullOrEmpty
    }
    It 'keeps quoted arguments together' {
        @(ConvertTo-RaArgumentList '"a b" c') | Should -Be @('a b', 'c')
    }
}

Describe 'Move-ItemToQuarantine' {
    It 'moves the file into the session quarantine, records it in the manifest and never deletes' {
        Mock Remove-Item -ModuleName RemoteAccess { throw 'nothing is deleted' }
        $s = New-Dir
        $src = Join-Path (New-Dir) 'AnyDesk.exe'
        Set-Content -LiteralPath $src -Value 'fake tool'
        $hash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash.ToLowerInvariant()
        $r = Move-ItemToQuarantine -SessionDirectory $s -Path $src -Reason 'Remote-control program: AnyDesk'
        Test-Path -LiteralPath $src | Should -BeFalse
        Test-Path -LiteralPath $r.quarantined | Should -BeTrue
        $r.quarantined | Should -BeLike (Join-Path $s 'quarantine\*-AnyDesk.exe.quarantine')
        $r.sha256 | Should -Be $hash
        $src2 = Join-Path (New-Dir) 'second.exe'
        Set-Content -LiteralPath $src2 -Value 'x'
        $null = Move-ItemToQuarantine -SessionDirectory $s -Path $src2
        $m = @([IO.File]::ReadAllText((Join-Path $s 'quarantine\manifest.json')) | ConvertFrom-Json | ForEach-Object { $_ })
        $m.Count | Should -Be 2
        $m[0].original | Should -Be $src
    }
    It 'throws for a missing file' {
        { Move-ItemToQuarantine -SessionDirectory (New-Dir) -Path (Join-Path $TestDrive 'none.exe') } | Should -Throw '*not found*'
    }
}

Describe 'Stopping a tool' {
    It 'stops and disables a service within the wait' {
        $script:state = 'Running'
        $script:calls = New-Object System.Collections.Generic.List[string]
        Mock Get-Service -ModuleName RemoteAccess { [pscustomobject]@{ Name = $Name; Status = $script:state } }
        Mock Invoke-Tool -ModuleName RemoteAccess { $script:calls.Add((@($ArgumentList) -join ' ')); if (@($ArgumentList)[0] -eq 'stop') { $script:state = 'Stopped' }; [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        Stop-RaToolService -Name 'AnyDesk' -WaitMs 200 -PollMs 10 | Should -BeTrue
        @($script:calls) | Should -Be @('stop AnyDesk', 'config AnyDesk start= disabled')
    }
    It 'reports a service that does not stop, and still disables it' {
        $script:calls = New-Object System.Collections.Generic.List[string]
        Mock Get-Service -ModuleName RemoteAccess { [pscustomobject]@{ Name = $Name; Status = 'StopPending' } }
        Mock Invoke-Tool -ModuleName RemoteAccess { $script:calls.Add((@($ArgumentList) -join ' ')); [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        Stop-RaToolService -Name 'AnyDesk' -WaitMs 50 -PollMs 10 | Should -BeFalse
        @($script:calls)[-1] | Should -Be 'config AnyDesk start= disabled'
    }
    It 'ends processes and returns the ones still running' {
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess { if ($Id -eq 2) { [pscustomobject]@{ Id = 2 } } }
        @(Stop-RaToolProcess -ProcessIds @(1, 2) -WaitMs 50 -PollMs 10) | Should -Be @(2)
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 2 -Exactly
    }
}

Describe 'Invoke-RemoteToolRemoval and Test-RemoteToolsRemoved' {
    BeforeEach {
        $script:dir = New-Dir
        $script:present = $true
        $script:tool = New-ToolSummary -Entries @($script:entry) -Services @('AnyDesk') -ProcessIds @(4242)
        $script:shop = $null
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = $true
        $script:exit = 0
        $script:confirm = { param($m) $script:asked.Add($m); $script:answer }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { $list = @(); if ($script:present) { $list += $script:tool }; if ($script:shop) { $list += $script:shop }; $list }
        Mock Stop-RaToolProcess -ModuleName RemoteAccess { }
        Mock Stop-RaToolService -ModuleName RemoteAccess { $true }
        $script:run = New-Object System.Collections.Generic.List[string]
        Mock Invoke-Tool -ModuleName RemoteAccess {
            $script:run.Add("$FilePath $(@($ArgumentList) -join ' ')")
            if (@(0, 3010) -contains $script:exit) { if ($script:exit -eq 0) { $script:present = $false } }
            [pscustomobject]@{ ExitCode = $script:exit; Output = ''; TimedOut = $false }
        }
    }
    It 'asks once per tool, stops it, uninstalls it silently and records it as removed' {
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Removed | Should -Be 1
        $r.NeedsReboot | Should -BeFalse
        $script:asked.Count | Should -Be 1
        $script:asked[0] | Should -Match '^Remove remote-control program: AnyDesk \(Installed, Service\); since 2026-12-10'
        $script:asked[0] | Should -Match 'cannot be undone'
        @($script:run) | Should -Be @('C:\Program Files (x86)\AnyDesk\AnyDesk.exe --remove')
        Should -Invoke Stop-RaToolProcess -ModuleName RemoteAccess -Times 1 -ParameterFilter { @($ProcessIds) -contains 4242 }
        Should -Invoke Stop-RaToolService -ModuleName RemoteAccess -Times 1 -ParameterFilter { $Name -eq 'AnyDesk' }
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].decision | Should -Be 'approved'
        $s.tools['anydesk'].outcome | Should -Be 'Removed'
        $v = Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Report | Should -Be ''
    }
    It 'keeps a declined tool and returns Declined without changing anything' {
        $script:answer = $false
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Declined | Should -BeTrue
        $script:run.Count | Should -Be 0
        Should -Invoke Stop-RaToolService -ModuleName RemoteAccess -Times 0
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].decision | Should -Be 'declined'
        $s.tools['anydesk'].outcome | Should -Be 'Kept'
    }
    It 'does not ask at all when unattended' {
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm -Unattended
        $r.Declined | Should -BeTrue
        $script:asked.Count | Should -Be 0
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.unattended | Should -BeTrue
        $s.tools['anydesk'].decision | Should -Be 'not-asked'
        $s.tools['anydesk'].outcome | Should -Be 'NotRemoved'
    }
    It 'never offers the trusted shop tool' {
        $script:present = $false
        $script:shop = New-ToolSummary -Id 'kaseya' -Name 'Kaseya agent' -Trusted $true -Services @('Kaseya Agent')
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Removed | Should -Be 0
        $script:asked.Count | Should -Be 0
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools.Count | Should -Be 0
        $v = Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
    }
    It 'records a failing uninstaller and Verify names the tool for the customer' {
        $script:exit = 1603
        $null = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].outcome | Should -Be 'Failed'
        $s.tools['anydesk'].text | Should -Match 'exit code 1603'
        $s.tools['anydesk'].text | Should -Match 'Still present'
        $v = Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Report | Should -Be 'Remote-control software that could not be removed: AnyDesk. Further service is recommended.'
        $v.Detail | Should -Match 'Removed 0 of 1'
    }
    It 'asks for a restart when the uninstaller needs one' {
        $script:exit = 3010
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.NeedsReboot | Should -BeTrue
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].text | Should -Match 'A restart finishes the removal'
    }
    It 'moves a portable copy to quarantine' {
        $p = Join-Path (New-Dir) 'AnyDesk.exe'
        Set-Content -LiteralPath $p -Value 'portable'
        $script:tool = New-ToolSummary -Portable @($p)
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { if (Test-Path -LiteralPath $script:tool.PortableFiles[0]) { @($script:tool) } }
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Removed | Should -Be 1
        Test-Path -LiteralPath $p | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Join-Path $script:dir 'quarantine') -Filter '*.quarantine').Count | Should -Be 1
        $script:run.Count | Should -Be 0
    }
    It 'never removes a trusted tool even when called directly' {
        $k = New-ToolSummary -Id 'kaseya' -Name 'Kaseya agent' -Trusted $true -Services @('Kaseya Agent')
        $r = Remove-RemoteTool -Tool $k -Catalog $script:cat -SessionDirectory $script:dir
        $r.Outcome | Should -Be 'Failed'
        Should -Invoke Stop-RaToolService -ModuleName RemoteAccess -Times 0
        Should -Invoke Invoke-Tool -ModuleName RemoteAccess -Times 0
    }
    It 'Verify fails before the review happened' {
        (Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir).Passed | Should -BeFalse
    }
}
