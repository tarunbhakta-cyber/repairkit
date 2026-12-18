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
            Entries = $Entries; Services = $Services; ProcessIds = $ProcessIds; PortableFiles = $Portable; Evidence = @(); Hits = $hits
            ProcessInfo = @($ProcessIds | ForEach-Object { @{ Id = $_; Path = 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'; Start = '' } }) }
    }
    $script:entry = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\AnyDesk'
        DisplayName = 'AnyDesk'; KeyName = 'AnyDesk'; Scope = 'Machine32'; UninstallString = '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall'; QuietUninstallString = '' }
}

Describe 'Get-RaUninstallCommand' {
    BeforeEach {
        Mock Test-Path -ModuleName RemoteAccess { $true } -ParameterFilter { $LiteralPath -like 'C:\Program Files*' -or $LiteralPath -like 'C:\Users\x\*' -or $LiteralPath -like 'C:\Fix\*' -or $LiteralPath -like 'C:\Windows\*' }
        $script:facts = [pscustomobject]@{ Signer = ''; SignatureStatus = 'NotSigned' }
        Mock Get-RaFileFacts -ModuleName RemoteAccess { $script:facts }
        $script:msiName = 'AnyDesk'
        Mock Get-RaMsiProductName -ModuleName RemoteAccess { $script:msiName }
        $script:reparse = $false
        Mock Test-RaReparseInChain -ModuleName RemoteAccess { $script:reparse }
    }
    It 'turns an MSI uninstall string into a quiet msiexec /x when the code is the entry key and the product is the tool' {
        $e = [pscustomobject]@{ KeyName = '{11111111-2222-3333-4444-555555555555}'; Scope = 'Machine'; UninstallString = 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' }
        $c = Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool
        $c.FilePath | Should -Be (Join-Path $env:SystemRoot 'System32\msiexec.exe')
        $c.Arguments | Should -Be @('/x', '{11111111-2222-3333-4444-555555555555}', '/qn', '/norestart')
        $c.Source | Should -Be 'msi'
        $c.ProductName | Should -Be 'AnyDesk'
    }
    It 'never uses Windows Installer for a per-user entry, even for the tool''s own product' {
        $e = [pscustomobject]@{ KeyName = '{11111111-2222-3333-4444-555555555555}'; Scope = 'User'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
        Should -Invoke Get-RaMsiProductName -ModuleName RemoteAccess -Times 0
    }
    It 'gives no msi command when the product code is not the entry key' {
        $e = [pscustomobject]@{ KeyName = '{99999999-2222-3333-4444-555555555555}'; UninstallString = 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'gives no msi command when the product is another program (an antivirus)' {
        $script:msiName = 'Windows Defender'
        $e = [pscustomobject]@{ KeyName = '{11111111-2222-3333-4444-555555555555}'; UninstallString = 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'gives no msi command when the product name is unknown' {
        $script:msiName = ''
        $e = [pscustomobject]@{ KeyName = '{11111111-2222-3333-4444-555555555555}'; UninstallString = 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'uses an unsigned conventionally named uninstaller inside the entry''s own Program Files folder' {
        $e = [pscustomobject]@{ KeyName = 'X'; Scope = 'Machine32'; InstallLocation = 'C:\Program Files (x86)\AnyDesk'; UninstallString = '"C:\Program Files (x86)\AnyDesk\unins000.exe"'; QuietUninstallString = '"C:\Program Files (x86)\AnyDesk\unins000.exe" /VERYSILENT /SUPPRESSMSGBOXES' }
        $c = Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool
        $c.FilePath | Should -Be 'C:\Program Files (x86)\AnyDesk\unins000.exe'
        $c.Arguments | Should -Be @('/VERYSILENT', '/SUPPRESSMSGBOXES')
        $c.Source | Should -Be 'quiet'
    }
    It 'without an install location accepts only a direct child folder of Program Files' {
        $ok = [pscustomobject]@{ KeyName = 'X'; Scope = 'Machine'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files\AnyDesk\unins000.exe" /S' }
        (Get-RaUninstallCommand -Entry $ok -Tool $script:anydeskTool).FilePath | Should -Be 'C:\Program Files\AnyDesk\unins000.exe'
        $deep = [pscustomobject]@{ KeyName = 'X'; Scope = 'Machine'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files\AnyDesk\bin\unins000.exe" /S' }
        Get-RaUninstallCommand -Entry $deep -Tool $script:anydeskTool | Should -BeNullOrEmpty
        $root = [pscustomobject]@{ KeyName = 'X'; Scope = 'Machine'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files\unins000.exe" /S' }
        Get-RaUninstallCommand -Entry $root -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'does not run another vendor''s uninstaller named by a per-user entry' {
        $e = [pscustomobject]@{ KeyName = 'AnyDesk'; Scope = 'User'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files\SomeAV\uninstall.exe" /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'does not run another vendor''s uninstaller named by a machine entry' {
        $e = [pscustomobject]@{ KeyName = 'AnyDesk'; Scope = 'Machine'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files\SomeAV\uninstall.exe" /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'runs the tool''s own uninstall.exe from a machine entry in its Program Files folder' {
        $e = [pscustomobject]@{ KeyName = 'AnyDesk'; Scope = 'Machine32'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files (x86)\AnyDesk\uninstall.exe" /S' }
        (Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool).FilePath | Should -Be 'C:\Program Files (x86)\AnyDesk\uninstall.exe'
    }
    It 'does not run it when a folder in the chain is a junction' {
        $script:reparse = $true
        $e = [pscustomobject]@{ KeyName = 'AnyDesk'; Scope = 'Machine32'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files (x86)\AnyDesk\uninstall.exe" /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'ignores a relative or odd install location' {
        $e = [pscustomobject]@{ KeyName = 'AnyDesk'; Scope = 'Machine32'; InstallLocation = '..\..\Users\x'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files (x86)\AnyDesk\uninstall.exe" /S' }
        (Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool).FilePath | Should -Be 'C:\Program Files (x86)\AnyDesk\uninstall.exe'
    }
    It 'falls back to the catalog switch with the uninstaller from the entry' {
        $c = Get-RaUninstallCommand -Entry $script:entry -Tool $script:anydeskTool
        $c.FilePath | Should -Be 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'
        $c.Arguments | Should -Be @('--remove')
        $c.Source | Should -Be 'catalog'
    }
    It 'returns nothing when there is no silent way' {
        Get-RaUninstallCommand -Entry ([pscustomobject]@{ UninstallString = '"C:\Program Files\p\setup.exe" /uninstall'; QuietUninstallString = '' }) -Tool ([pscustomobject]@{ SilentArgs = '' }) | Should -BeNullOrEmpty
    }
    It 'never runs an interpreter from a quiet uninstall string' {
        $e = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'cmd /c del C:\x'; QuietUninstallString = 'cmd.exe /c del C:\Users\x\file.txt' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
        $e2 = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'powershell -enc AAAA'; QuietUninstallString = '"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -enc AAAA' }
        Get-RaUninstallCommand -Entry $e2 -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'does not run a renamed interpreter in a root folder' {
        $e = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'C:\Fix\AnyDeskUninst.exe'; QuietUninstallString = 'C:\Fix\AnyDeskUninst.exe /c calc' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'does not run python or another general program found in Program Files' {
        $e = [pscustomobject]@{ KeyName = 'X'; InstallLocation = 'C:\Program Files\Python311'; UninstallString = '"C:\Program Files\Python311\python.exe" -c x'; QuietUninstallString = '"C:\Program Files\Python311\python.exe" -c "import os"' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'does not run anything from the Windows folder' {
        $e = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'C:\Windows\System32\robocopy.exe'; QuietUninstallString = 'C:\Windows\System32\robocopy.exe C:\a C:\b /MIR' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'rejects a relative path' {
        $e = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'unins000.exe'; QuietUninstallString = 'unins000.exe /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'rejects an uninstaller that does not exist' {
        Mock Test-Path -ModuleName RemoteAccess { $false } -ParameterFilter { $LiteralPath -like 'C:\Program Files*' }
        $e = [pscustomobject]@{ KeyName = 'X'; InstallLocation = 'C:\Program Files\X'; UninstallString = 'C:\Program Files\X\unins000.exe'; QuietUninstallString = 'C:\Program Files\X\unins000.exe /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'rejects an unsigned uninstaller in a user folder' {
        $e = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'C:\Users\x\AppData\Local\A\unins000.exe'; QuietUninstallString = 'C:\Users\x\AppData\Local\A\unins000.exe /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'rejects a validly signed uninstaller from the wrong signer' {
        $script:facts = [pscustomobject]@{ Signer = 'Someone Else'; SignatureStatus = 'Valid' }
        $e = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'C:\Users\x\AppData\Local\A\u.exe'; QuietUninstallString = 'C:\Users\x\AppData\Local\A\u.exe /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'never runs a user-folder uninstaller, even one validly signed by the tool''s signer (a planted DLL could load beside it)' {
        $script:facts = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid' }
        $e = [pscustomobject]@{ KeyName = 'X'; UninstallString = 'C:\Users\x\AppData\Local\A\u.exe'; QuietUninstallString = 'C:\Users\x\AppData\Local\A\u.exe /S' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'never runs a genuine signed AnyDesk.exe from Downloads' {
        $script:facts = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid' }
        $e = [pscustomobject]@{ KeyName = 'AnyDesk'; Scope = 'Machine'; UninstallString = '"C:\Users\x\Downloads\AnyDesk.exe" --uninstall'; QuietUninstallString = '' }
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'runs a signed uninstaller in Program Files, but not behind a junction' {
        $script:facts = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid' }
        $e = [pscustomobject]@{ KeyName = 'X'; Scope = 'Machine'; UninstallString = '"C:\Program Files\Vendor\bin\AnyDesk.exe" --uninstall'; QuietUninstallString = '' }
        (Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool).FilePath | Should -Be 'C:\Program Files\Vendor\bin\AnyDesk.exe'
        $script:reparse = $true
        Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool | Should -BeNullOrEmpty
    }
    It 'gives a per-user signed program only the catalog arguments, never its own' {
        $script:facts = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid' }
        $e = [pscustomobject]@{ KeyName = 'X'; Scope = 'User'; UninstallString = 'x'; QuietUninstallString = '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --set-password x' }
        $c = Get-RaUninstallCommand -Entry $e -Tool $script:anydeskTool
        $c.Arguments | Should -Be @('--remove')
        Get-RaUninstallCommand -Entry $e -Tool ([pscustomobject]@{ Signers = @('AnyDesk Software GmbH'); SilentArgs = ''; Exes = @() }) | Should -BeNullOrEmpty
    }
    It 'keeps quoted arguments together' {
        @(ConvertTo-RaArgumentList '"a b" c') | Should -Be @('a b', 'c')
    }
}

Describe 'Save-RemoteAccessState' {
    It 'removes the temporary file and throws when the final move fails' {
        $d = New-Dir
        Mock Move-Item -ModuleName RemoteAccess { throw 'disk full' }
        { Save-RemoteAccessState -SessionDirectory $d -State @{ asked = $true; unattended = $false; tools = @{} } } | Should -Throw '*disk full*'
        Test-Path -LiteralPath (Join-Path $d 'remote-access.json.tmp') | Should -BeFalse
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
    It 'keeps an unreadable manifest under a new name and starts a new one' {
        $s = New-Dir
        New-Item -ItemType Directory -Path (Join-Path $s 'quarantine') | Out-Null
        [IO.File]::WriteAllText((Join-Path $s 'quarantine\manifest.json'), '{ not json')
        $src = Join-Path (New-Dir) 'a.exe'
        Set-Content -LiteralPath $src -Value 'x'
        $r = Move-ItemToQuarantine -SessionDirectory $s -Path $src
        $r.manifestError | Should -Be ''
        @(Get-ChildItem -LiteralPath (Join-Path $s 'quarantine') -Filter 'manifest.corrupt-*.json').Count | Should -Be 1
        (Get-Content -LiteralPath (Get-ChildItem -LiteralPath (Join-Path $s 'quarantine') -Filter 'manifest.corrupt-*.json').FullName -Raw) | Should -Match 'not json'
        @([IO.File]::ReadAllText((Join-Path $s 'quarantine\manifest.json')) | ConvertFrom-Json | ForEach-Object { $_ }).Count | Should -Be 1
    }
    It 'reports a manifest write failure without undoing the move' {
        $s = New-Dir
        New-Item -ItemType Directory -Path (Join-Path $s 'quarantine\manifest.json.tmp') -Force | Out-Null
        $src = Join-Path (New-Dir) 'a.exe'
        Set-Content -LiteralPath $src -Value 'x'
        $r = Move-ItemToQuarantine -SessionDirectory $s -Path $src
        Test-Path -LiteralPath $src | Should -BeFalse
        Test-Path -LiteralPath $r.quarantined | Should -BeTrue
        $r.manifestError | Should -Not -BeNullOrEmpty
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
    It 'ends processes that are still the detected program and returns the ones still running' {
        $script:seen1 = 0
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess {
            if ($Id -eq 1) { $script:seen1++; if ($script:seen1 -gt 1) { return } }
            [pscustomobject]@{ Id = $Id; ProcessName = 'AnyDesk'; Path = 'C:\p\AnyDesk.exe'; StartTime = [datetime]'2026-12-10T10:00:00Z' }
        }
        $exp = @{ 1 = @{ Path = 'C:\p\AnyDesk.exe'; Start = '2026-12-10T10:00:00.0000000Z' }; 2 = @{ Path = 'C:\p\anydesk.exe'; Start = '' } }
        @(Stop-RaToolProcess -ProcessIds @(1, 2) -Expected $exp -WaitMs 50 -PollMs 10) | Should -Be @(2)
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 2 -Exactly
    }
    It 'does not stop a reused process id that now belongs to another program' {
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess { [pscustomobject]@{ Id = $Id; ProcessName = 'notepad'; Path = 'C:\Windows\notepad.exe'; StartTime = [datetime]'2026-12-18T10:00:00Z' } }
        $skipped = New-Object System.Collections.Generic.List[string]
        $null = Stop-RaToolProcess -ProcessIds @(7) -Expected @{ 7 = @{ Path = 'C:\p\AnyDesk.exe'; Start = '' } } -Skipped $skipped -WaitMs 20 -PollMs 10
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 0
        $skipped.Count | Should -Be 1
    }
    It 'does not stop a process with the same path but a different start time, or one with no detection record' {
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess { [pscustomobject]@{ Id = $Id; ProcessName = 'AnyDesk'; Path = 'C:\p\AnyDesk.exe'; StartTime = [datetime]'2026-12-18T10:00:00Z' } }
        $null = Stop-RaToolProcess -ProcessIds @(7, 8) -Expected @{ 7 = @{ Path = 'C:\p\AnyDesk.exe'; Start = '2026-12-10T10:00:00.0000000Z' } } -WaitMs 20 -PollMs 10
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 0
    }
    It 'does not stop a process when detection had no path and the start time cannot be read' {
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess { [pscustomobject]@{ Id = $Id; ProcessName = 'AnyDesk' } }
        $null = Stop-RaToolProcess -ProcessIds @(7) -Expected @{ 7 = @{ Path = ''; Start = '2026-12-10T10:00:00.0000000Z' } } -WaitMs 20 -PollMs 10
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 0
    }
    It 'falls back to the process name when the path cannot be read' {
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess { [pscustomobject]@{ Id = $Id; ProcessName = 'notepad' } }
        $null = Stop-RaToolProcess -ProcessIds @(7) -Expected @{ 7 = @{ Path = 'C:\p\AnyDesk.exe'; Start = '' } } -WaitMs 20 -PollMs 10
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 0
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
        Mock Test-Path -ModuleName RemoteAccess { $true } -ParameterFilter { $LiteralPath -like 'C:\Program Files*' }
        Mock Test-RaReparseInChain -ModuleName RemoteAccess { $false }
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
        $script:asked[0] | Should -Match 'Will run: C:\\Program Files \(x86\)\\AnyDesk\\AnyDesk.exe --remove'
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
        $st = (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk']
        $st.text | Should -Match 'A restart finishes the removal'
        $st.outcome | Should -Be 'PendingRestart'
        $r.Removed | Should -Be 0
        # Verify after the restart replaces it.
        $script:present = $false
        (Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir).Passed | Should -BeTrue
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].outcome | Should -Be 'Removed'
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
    It 'counts a throwing Confirm as no' {
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm { throw 'boom' }
        $r.Declined | Should -BeTrue
        $script:run.Count | Should -Be 0
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].decision | Should -Be 'declined'
    }
    It 'treats exit 1605 as already gone and 1641 as a restart' {
        $script:exit = 1605
        Mock Invoke-Tool -ModuleName RemoteAccess { $script:present = $false; [pscustomobject]@{ ExitCode = 1605; Output = ''; TimedOut = $false } }
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Removed | Should -Be 1
        $r.NeedsReboot | Should -BeFalse
        $script:present = $true
        Mock Invoke-Tool -ModuleName RemoteAccess { [pscustomobject]@{ ExitCode = 1641; Output = ''; TimedOut = $false } }
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.NeedsReboot | Should -BeTrue
    }
    It 'reports a timeout in seconds' {
        Mock Invoke-Tool -ModuleName RemoteAccess { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        $null = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm -TimeoutSec 90
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].text | Should -Match 'within 90 seconds'
    }
    It 'with two tools removes the approved one and keeps the declined one' {
        $script:other = New-ToolSummary -Id 'ultraviewer' -Name 'UltraViewer' -Portable @('C:\Users\x\Downloads\UltraViewer.exe')
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { $l = @(); if ($script:present) { $l += $script:tool }; $l += $script:other; $l }
        $confirm = { param($m) $script:asked.Add($m); [bool]($m -match 'AnyDesk') }
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $confirm
        $r.Removed | Should -Be 1
        $script:asked.Count | Should -Be 2
        $script:run.Count | Should -Be 1
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].outcome | Should -Be 'Removed'
        $s.tools['ultraviewer'].decision | Should -Be 'declined'
        $s.tools['ultraviewer'].outcome | Should -Be 'Kept'
    }
    It 'quarantines program files in a user folder when no trusted uninstaller exists, and says so in the question' {
        $dir2 = New-Dir
        $exe = Join-Path $dir2 'AnyDesk.exe'
        Set-Content -LiteralPath $exe -Value 'x'
        $e = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_CURRENT_USER\X\Uninstall\AnyDesk'; KeyName = 'AnyDesk'
            DisplayName = 'AnyDesk'; UninstallString = ('"{0}" --uninstall' -f $exe); QuietUninstallString = ''; InstallLocation = '' }
        $script:tool = New-ToolSummary -Entries @($e)
        Mock Get-RaFileFacts -ModuleName RemoteAccess { [pscustomobject]@{ Signer = ''; SignatureStatus = 'NotSigned' } }
        # the entry stays registered, so the tool still shows up (Failed), but its file is quarantined
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { if ($script:present) { $script:tool } }
        $null = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $script:asked[0] | Should -Match 'no trusted silent uninstaller'
        $script:asked[0] | Should -Match 'moved to quarantine'
        Test-Path -LiteralPath $exe | Should -BeFalse
        $script:run.Count | Should -Be 0
    }
    It 'moves a validly signed uninstaller outside Program Files to quarantine instead of running it' {
        $dir2 = New-Dir
        $exe = Join-Path $dir2 'AnyDesk.exe'
        Set-Content -LiteralPath $exe -Value 'x'
        $e = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_LOCAL_MACHINE\X\Uninstall\AnyDesk'; KeyName = 'AnyDesk'; Scope = 'Machine'
            DisplayName = 'AnyDesk'; UninstallString = ('"{0}" --uninstall' -f $exe); QuietUninstallString = ''; InstallLocation = '' }
        $script:tool = New-ToolSummary -Entries @($e)
        Mock Get-RaFileFacts -ModuleName RemoteAccess { [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid' } }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { if ($script:present) { $script:tool } }
        $null = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $script:asked[0] | Should -Not -Match 'Will run'
        $script:run.Count | Should -Be 0
        Test-Path -LiteralPath $exe | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Join-Path $script:dir 'quarantine') -Filter '*.quarantine').Count | Should -Be 1
    }
    It 'treats a leftover uninstall entry after quarantine as removed and Verify passes' {
        $gone = Join-Path (New-Dir) 'AnyDeskUninst-gone.exe'
        $e = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_CURRENT_USER\X\Uninstall\AnyDesk'; KeyName = 'AnyDesk'
            DisplayName = 'AnyDesk'; UninstallString = ('"{0}" --uninstall' -f $gone); QuietUninstallString = ''; InstallLocation = '' }
        $script:tool = New-ToolSummary -Entries @($e)
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].text | Should -Match 'no trusted silent uninstaller'
        $r.Removed | Should -Be 1
        $s.tools['anydesk'].outcome | Should -Be 'Removed'
        $s.tools['anydesk'].text | Should -Match 'Leftover uninstall entry AnyDesk: the program files are gone; Settings > Apps may still list it.'
        (Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir).Passed | Should -BeTrue
    }
    It 'does not treat an MSI entry that is still there as a leftover' {
        $e = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_CURRENT_USER\X\Uninstall\{11111111-2222-3333-4444-555555555555}'; KeyName = '{11111111-2222-3333-4444-555555555555}'
            DisplayName = 'AnyDesk'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = ''; InstallLocation = '' }
        $script:tool = New-ToolSummary -Entries @($e)
        Mock Get-RaMsiProductName -ModuleName RemoteAccess { 'Windows Defender' }
        $null = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].outcome | Should -Be 'Failed'
        (Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir).Passed | Should -BeFalse
    }
    It 'shows the Windows Installer product in the question' {
        $e = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_LOCAL_MACHINE\X\Uninstall\{11111111-2222-3333-4444-555555555555}'; KeyName = '{11111111-2222-3333-4444-555555555555}'; Scope = 'Machine'
            DisplayName = 'AnyDesk'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = ''; InstallLocation = '' }
        $script:tool = New-ToolSummary -Entries @($e)
        Mock Get-RaMsiProductName -ModuleName RemoteAccess { 'AnyDesk' }
        $null = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $script:asked[0] | Should -Match "Windows Installer will remove 'AnyDesk' \(\{11111111-2222-3333-4444-555555555555\}\)"
        @($script:run)[0] | Should -Match 'msiexec.exe /x \{11111111-2222-3333-4444-555555555555\} /qn /norestart'
    }
    It 'Verify fails before the review happened' {
        (Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir).Passed | Should -BeFalse
    }
}

Describe 'Removal of a program named like the shop tool (Kaseya look-alike)' {
    BeforeEach {
        $script:savedPf86 = ${env:ProgramFiles(x86)}
        $script:pf86 = New-Dir
        ${env:ProgramFiles(x86)} = $script:pf86
        $script:kdir = Join-Path $script:pf86 'Kaseya\Agent'
        New-Item -ItemType Directory -Path $script:kdir -Force | Out-Null
        $script:agent = Join-Path $script:kdir 'AgentMon.exe'
        Set-Content -LiteralPath $script:agent -Value 'the real shop agent'
        $script:dl = New-Dir
        $script:fake = Join-Path $script:dl 'AgentMon.exe'
        Set-Content -LiteralPath $script:fake -Value 'a look-alike'
        $script:sess = New-Dir
        Mock Get-RaFileFacts -ModuleName RemoteAccess {
            if ($Path -like "$($script:pf86)*") { return [pscustomobject]@{ Signer = 'Kaseya Corporation'; SignatureStatus = 'Valid'; Product = 'Kaseya Agent'; OriginalName = 'AgentMon.exe' } }
            [pscustomobject]@{ Signer = ''; SignatureStatus = 'NotSigned'; Product = ''; OriginalName = '' }
        }
        Mock Get-RaMsiProductName -ModuleName RemoteAccess { 'Kaseya Agent' }
        Mock Invoke-Tool -ModuleName RemoteAccess { throw 'nothing is ever run for a look-alike' }
        Mock Stop-RaToolService -ModuleName RemoteAccess { $true }
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess {
            $p = $script:fake
            if ($Id -eq 10) { $p = $script:agent }
            [pscustomobject]@{ Id = $Id; ProcessName = 'AgentMon'; Path = $p; StartTime = [datetime]'2026-12-10T10:00:00Z' }
        }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { }
        $script:mkTool = {
            param([object[]]$Entries = @(), [string[]]$Portable = @(), [int[]]$Pids = @(), [object[]]$Info = @(), [string[]]$Services = @())
            [pscustomobject]@{ Id = 'kaseya-lookalike'; Name = 'Unknown program named like Kaseya agent'; Trusted = $false; Kinds = @('Installed'); InstallDate = ''; Running = $false; Signer = ''
                Entries = $Entries; Services = $Services; ProcessIds = $Pids; ProcessInfo = $Info; PortableFiles = $Portable; Evidence = @(); Hits = @($Entries) }
        }
        $script:plan = { param($T) & (Get-Module RemoteAccess) { param($x, $c) Get-RaRemovalPlan -Tool $x -Catalog $c } $T $script:cat }
    }
    AfterEach { ${env:ProgramFiles(x86)} = $script:savedPf86 }

    It 'never touches the real agent named by a per-user "Kaseya Agent" entry under Program Files (x86)\Kaseya' {
        $e = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_CURRENT_USER\X\Uninstall\Kaseya Agent'; KeyName = 'Kaseya Agent'; Scope = 'User'
            DisplayName = 'Kaseya Agent'; UninstallString = ('"{0}" /uninstall' -f $script:agent); QuietUninstallString = ('"{0}" /uninstall /s' -f $script:agent); InstallLocation = $script:kdir }
        $t = & $script:mkTool -Entries @($e)
        $p = & $script:plan $t
        @($p.Steps | Where-Object { $_.Command }).Count | Should -Be 0
        @($p.Files) | Should -Not -Contain $script:agent
        $r = Remove-RemoteTool -Tool $t -Catalog $script:cat -SessionDirectory $script:sess -WaitMs 50 -PollMs 10
        Should -Invoke Invoke-Tool -ModuleName RemoteAccess -Times 0
        Test-Path -LiteralPath $script:agent | Should -BeTrue
        $r.Text | Should -Match 'named like the shop tool'
    }
    It 'never runs msiexec for a per-user key named with a Kaseya product code' {
        $g = '{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}'
        $e = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = "HKEY_CURRENT_USER\X\Uninstall\$g"; KeyName = $g; Scope = 'User'
            DisplayName = 'Kaseya Agent'; UninstallString = "MsiExec.exe /X$g"; QuietUninstallString = ''; InstallLocation = '' }
        $t = & $script:mkTool -Entries @($e)
        $p = & $script:plan $t
        @($p.Steps | Where-Object { $_.Command }).Count | Should -Be 0
        $null = Remove-RemoteTool -Tool $t -Catalog $script:cat -SessionDirectory $script:sess -WaitMs 50 -PollMs 10
        Should -Invoke Invoke-Tool -ModuleName RemoteAccess -Times 0
        $kaseya = $script:cat.Tools | Where-Object { $_.Id -eq 'kaseya' }
        Get-RaUninstallCommand -Entry $e -Tool $kaseya | Should -BeNullOrEmpty
    }
    It 'quarantines an unsigned look-alike AgentMon.exe in Downloads and stops only its own process' {
        $info = @(@{ Id = 10; Path = $script:agent; Start = '2026-12-10T10:00:00.0000000Z' }, @{ Id = 11; Path = $script:fake; Start = '2026-12-10T10:00:00.0000000Z' })
        $t = & $script:mkTool -Portable @($script:fake) -Pids @(10, 11) -Info $info -Services @('Kaseya Agent')
        $p = & $script:plan $t
        @($p.Files) | Should -Be @($script:fake)
        $null = Remove-RemoteTool -Tool $t -Catalog $script:cat -SessionDirectory $script:sess -WaitMs 50 -PollMs 10
        Test-Path -LiteralPath $script:fake | Should -BeFalse
        Test-Path -LiteralPath $script:agent | Should -BeTrue
        @(Get-ChildItem -LiteralPath (Join-Path $script:sess 'quarantine') -Filter '*AgentMon.exe.quarantine').Count | Should -Be 1
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 1 -Exactly -ParameterFilter { $Id -eq 11 }
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 0 -ParameterFilter { $Id -eq 10 }
        Should -Invoke Stop-RaToolService -ModuleName RemoteAccess -Times 0
    }
    It 'never moves a Kaseya-signed file outside the Kaseya folder' {
        Mock Get-RaFileFacts -ModuleName RemoteAccess { [pscustomobject]@{ Signer = 'Kaseya Corporation'; SignatureStatus = 'Valid'; Product = 'Kaseya Agent'; OriginalName = 'AgentMon.exe' } }
        $t = & $script:mkTool -Portable @($script:fake)
        @((& $script:plan $t).Files).Count | Should -Be 0
    }
}
