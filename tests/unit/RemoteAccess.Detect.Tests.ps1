BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    $script:pf86 = ${env:ProgramFiles(x86)}
    if (-not $script:pf86) { $script:pf86 = $env:ProgramFiles }
    $script:dl = 'C:\Users\Someone\Downloads'
}

Describe 'Find-RemoteAccessHit and Get-RemoteAccessTool' {
    BeforeEach {
        $script:arp = @(); $script:svc = @(); $script:proc = @(); $script:task = @(); $script:startup = @(); $script:files = @(); $script:facts = @{}
        Mock Get-ArpEntry -ModuleName RemoteAccess { @($script:arp) }
        Mock Get-RaService -ModuleName RemoteAccess { @($script:svc) }
        Mock Get-RaProcess -ModuleName RemoteAccess { @($script:proc) }
        Mock Get-RaScheduledTask -ModuleName RemoteAccess { @($script:task) }
        Mock Get-RaStartupEntry -ModuleName RemoteAccess { @($script:startup) }
        Mock Get-RaUserFolder -ModuleName RemoteAccess { @($script:dl) }
        Mock Get-RaPortableCandidate -ModuleName RemoteAccess { @($script:files) }
        Mock Get-RaCachedFacts -ModuleName RemoteAccess {
            if ($Path -and $script:facts.ContainsKey($Path)) { return $script:facts[$Path] }
            [pscustomobject]@{ Signer = ''; SignatureStatus = 'NotSigned'; Product = ''; OriginalName = '' }
        }
    }

    It 'reports an installed, running AnyDesk with its entry, service, process and install date' {
        $dir = Join-Path $script:pf86 'AnyDesk'
        $script:arp = @([pscustomobject]@{ DisplayName = 'AnyDesk'; Publisher = 'AnyDesk Software GmbH'; InstallDate = '20261210'; InstallLocation = "`"$dir`"";
            UninstallString = "`"$dir\AnyDesk.exe`" --uninstall"; QuietUninstallString = ''; KeyPath = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\AnyDesk'; Scope = 'Machine32' })
        $script:svc = @([pscustomobject]@{ Name = 'AnyDesk'; DisplayName = 'AnyDesk Service'; State = 'Running'; StartMode = 'Auto'; Path = "$dir\AnyDesk.exe" })
        $script:proc = @([pscustomobject]@{ Id = 4242; Name = 'AnyDesk.exe'; Path = "$dir\AnyDesk.exe" })
        $script:facts["$dir\AnyDesk.exe"] = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid'; Product = 'AnyDesk'; OriginalName = 'AnyDesk.exe' }
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        $tools.Count | Should -Be 1
        $t = $tools[0]
        $t.Id | Should -Be 'anydesk'
        $t.Trusted | Should -BeFalse
        $t.Kinds | Should -Be @('Installed', 'Service', 'Process')
        $t.Running | Should -BeTrue
        $t.InstallDate | Should -Be '2026-12-10'
        $t.Signer | Should -Be 'AnyDesk Software GmbH'
        @($t.Entries).Count | Should -Be 1
        $t.Entries[0].UninstallString | Should -Match '--uninstall'
        $t.Services | Should -Be @('AnyDesk')
        $t.ProcessIds | Should -Be @(4242)
        @($t.PortableFiles).Count | Should -Be 0
        ($t.Evidence -join "`n") | Should -Match "Uninstall entry: display name 'AnyDesk'"
    }
    It 'catches a renamed portable copy in Downloads by its signer' {
        $p = "$script:dl\invoice.exe"
        $script:files = @([pscustomobject]@{ Path = $p; Name = 'invoice.exe'; Length = 5000000; Created = [datetime]'2026-12-11'; Modified = [datetime]'2026-12-11' })
        $script:facts[$p] = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'anydesk'
        $t.Kinds | Should -Be @('Portable')
        $t.PortableFiles | Should -Be @($p)
        $t.InstallDate | Should -Be '2026-12-11'
        $t.Running | Should -BeFalse
        $t.Hits[0].Matched | Should -Be "signed by 'AnyDesk Software GmbH'"
    }
    It 'marks a portable copy that is running from Downloads, once' {
        $p = "$script:dl\support.exe"
        $script:files = @([pscustomobject]@{ Path = $p; Name = 'support.exe'; Length = 100; Created = [datetime]'2026-12-11'; Modified = [datetime]'2026-12-11' })
        $script:proc = @([pscustomobject]@{ Id = 77; Name = 'support.exe'; Path = $p })
        $script:facts[$p] = [pscustomobject]@{ Signer = ''; SignatureStatus = 'NotSigned'; Product = 'RustDesk'; OriginalName = 'rustdesk.exe' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'rustdesk'
        $t.Kinds | Should -Be @('Portable')
        $t.Running | Should -BeTrue
        $t.ProcessIds | Should -Be @(77)
        $t.PortableFiles | Should -Be @($p)
    }
    It 'treats the installed Kaseya agent as the trusted shop tool' {
        $dir = Join-Path $script:pf86 'Kaseya\ABC123'
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = '20250101'; InstallLocation = $dir; UninstallString = "$dir\KASetup.exe"; QuietUninstallString = ''; KeyPath = 'HKLM\x'; Scope = 'Machine32' })
        $script:proc = @([pscustomobject]@{ Id = 5; Name = 'AgentMon.exe'; Path = "$dir\AgentMon.exe" })
        $script:facts["$dir\AgentMon.exe"] = [pscustomobject]@{ Signer = 'Kaseya Limited'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $script:facts["$dir\KASetup.exe"] = [pscustomobject]@{ Signer = 'Kaseya Limited'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        $tools.Count | Should -Be 1
        $tools[0].Id | Should -Be 'kaseya'
        $tools[0].Trusted | Should -BeTrue
    }
    It 'does not trust an unsigned file named like the Kaseya agent in Downloads' {
        $p = "$script:dl\AgentMon.exe"
        $script:files = @([pscustomobject]@{ Path = $p; Name = 'AgentMon.exe'; Length = 100; Created = [datetime]'2026-12-11'; Modified = [datetime]'2026-12-11' })
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya-lookalike'
        $t.Trusted | Should -BeFalse
        $t.Name | Should -Be 'Unknown program named like Kaseya agent'
        $t.Hits[0].Matched | Should -Match 'not installed or signed like it'
    }
    It 'trusts a Kaseya-named file outside the install folders only when validly signed by Kaseya' {
        $p = "$script:dl\AgentMon.exe"
        $script:files = @([pscustomobject]@{ Path = $p; Name = 'AgentMon.exe'; Length = 100; Created = [datetime]'2026-12-11'; Modified = [datetime]'2026-12-11' })
        $script:facts[$p] = [pscustomobject]@{ Signer = 'Kaseya Limited'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya'
        $t.Trusted | Should -BeTrue
        $script:facts[$p] = [pscustomobject]@{ Signer = 'Kaseya Limited'; SignatureStatus = 'HashMismatch'; Product = ''; OriginalName = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya-lookalike'
        $t.Trusted | Should -BeFalse
    }
    It 'never trusts a Kaseya-named file by path when its signature can be read' {
        $pd = Join-Path $env:ProgramData 'Kaseya\AgentMon.exe'
        $script:proc = @([pscustomobject]@{ Id = 9; Name = 'AgentMon.exe'; Path = $pd })
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya-lookalike'
        $t.Trusted | Should -BeFalse
        $q = Join-Path $script:pf86 'Kaseya\AgentMon.exe'
        $script:proc = @([pscustomobject]@{ Id = 9; Name = 'AgentMon.exe'; Path = $q })
        $script:facts[$q] = [pscustomobject]@{ Signer = 'Somebody Else Ltd'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya-lookalike'
    }
    It 'accepts the Kaseya install folder as proof only when the file cannot be read' {
        $q = Join-Path $script:pf86 'Kaseya\AgentMon.exe'
        $script:proc = @([pscustomobject]@{ Id = 9; Name = 'AgentMon.exe'; Path = $q })
        $script:facts[$q] = [pscustomobject]@{ Signer = ''; SignatureStatus = 'Unknown'; Product = ''; OriginalName = '' }
        @(Get-RemoteAccessTool -Catalog $script:cat)[0].Id | Should -Be 'kaseya'
        $tricky = Join-Path $script:pf86 '..\Users\Public\AgentMon.exe'
        $script:proc = @([pscustomobject]@{ Id = 9; Name = 'AgentMon.exe'; Path = $tricky })
        $script:facts[$tricky] = [pscustomobject]@{ Signer = ''; SignatureStatus = 'Unknown'; Product = ''; OriginalName = '' }
        @(Get-RemoteAccessTool -Catalog $script:cat)[0].Id | Should -Be 'kaseya-lookalike'
        (InModuleScope RemoteAccess -Parameters @{ p = $tricky; r = $script:pf86 } { param($p, $r) Test-RaUnderTrustRoot $p @($r) }) | Should -BeFalse
    }
    It 'trusts a Kaseya uninstall entry with no install folder when its uninstaller is signed' {
        $x = Join-Path $script:pf86 'Kaseya\X\KASetup.exe'
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = ''; InstallLocation = ''; UninstallString = "`"$x`" /remove"; QuietUninstallString = ''; DisplayIcon = ''; KeyPath = 'HKLM\x'; Scope = 'Machine32' })
        $script:facts[$x] = [pscustomobject]@{ Signer = 'Kaseya Limited'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya'
        $t.Trusted | Should -BeTrue
    }
    It 'lets a proven Kaseya service vouch for an unprovable entry and a process with no path' {
        $x = Join-Path $script:pf86 'Kaseya\X\AgentMon.exe'
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = ''; InstallLocation = ''; UninstallString = ''; QuietUninstallString = ''; KeyPath = 'HKLM\x'; Scope = 'Machine32' })
        $script:svc = @([pscustomobject]@{ Name = 'Kaseya Agent'; DisplayName = 'Kaseya Agent'; State = 'Running'; StartMode = 'Auto'; Path = $x })
        $script:proc = @([pscustomobject]@{ Id = 3; Name = 'AgentMon.exe'; Path = '' })
        $script:facts[$x] = [pscustomobject]@{ Signer = 'Kaseya Limited'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        $tools.Count | Should -Be 1
        $tools[0].Id | Should -Be 'kaseya'
        @($tools[0].Hits).Count | Should -Be 3
    }
    It 'does not let a per-user Kaseya entry pointing at the install folder become trusted or seed proof' {
        $dir = Join-Path $script:pf86 'Kaseya\x'
        Mock Test-Path -ModuleName RemoteAccess { $true } -ParameterFilter { $LiteralPath -eq $dir }
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = ''; InstallLocation = $dir; UninstallString = ''; QuietUninstallString = ''; DisplayIcon = ''; KeyPath = 'HKCU\x'; Scope = 'User:S-1-5-21-1-2-3-1001' })
        $script:proc = @([pscustomobject]@{ Id = 3; Name = 'AgentMon.exe'; Path = '' })
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        $tools.Count | Should -Be 1
        $tools[0].Id | Should -Be 'kaseya-lookalike'
        $tools[0].Trusted | Should -BeFalse
    }
    It 'trusts a machine-wide Kaseya entry whose install folder exists and has no uninstaller exe' {
        $dir = Join-Path $script:pf86 'Kaseya\x'
        Mock Test-Path -ModuleName RemoteAccess { $true } -ParameterFilter { $LiteralPath -eq $dir }
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = ''; InstallLocation = $dir; UninstallString = ''; QuietUninstallString = ''; DisplayIcon = ''; KeyPath = 'HKLM\x'; Scope = 'Machine' })
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya'
        $t.Trusted | Should -BeTrue
    }
    It 'lets an existing unreadable uninstaller outside the install folder decide, not the install location' {
        $dir = Join-Path $script:pf86 'Kaseya\x'
        $exe = Join-Path $TestDrive 'Downloads\KASetup.exe'
        New-Item -ItemType Directory -Path (Split-Path $exe) -Force | Out-Null
        Set-Content -LiteralPath $exe -Value 'x'
        Mock Test-Path -ModuleName RemoteAccess { $true } -ParameterFilter { $LiteralPath -eq $dir }
        $script:facts[$exe] = [pscustomobject]@{ Signer = ''; SignatureStatus = 'Unknown'; Product = ''; OriginalName = '' }
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = ''; InstallLocation = $dir; UninstallString = "`"$exe`""; QuietUninstallString = ''; DisplayIcon = ''; KeyPath = 'HKLM\x'; Scope = 'Machine' })
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya-lookalike'
    }
    It 'keeps an unprovable Kaseya entry a look-alike when nothing else proves it' {
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = ''; InstallLocation = ''; UninstallString = ''; QuietUninstallString = ''; KeyPath = 'HKLM\x'; Scope = 'Machine32' })
        @(Get-RemoteAccessTool -Catalog $script:cat)[0].Id | Should -Be 'kaseya-lookalike'
    }
    It 'finds a scheduled task and a startup entry, and ignores Microsoft tasks' {
        $script:task = @(
            [pscustomobject]@{ Name = '\Updater'; TaskPath = '\'; Exe = "$script:dl\rustdesk.exe"; Date = '2026-12-12T10:00:00'; Author = '' },
            [pscustomobject]@{ Name = '\Microsoft\Windows\X'; TaskPath = '\Microsoft\Windows\'; Exe = 'C:\Tools\AnyDesk.exe'; Date = ''; Author = '' }
        )
        $script:startup = @([pscustomobject]@{ Location = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Name = 'Help'; Command = '"C:\Tools\TeamViewer.exe" --minimize'; Exe = 'C:\Tools\TeamViewer.exe' })
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        @($tools | ForEach-Object { $_.Id }) | Should -Be @('rustdesk', 'teamviewer')
        $tools[0].Kinds | Should -Be @('Task')
        $tools[0].InstallDate | Should -Be '2026-12-12'
        $tools[1].Kinds | Should -Be @('Startup')
    }
    It 'reports nothing for ordinary software and never checks Windows binaries' {
        $script:proc = @(
            [pscustomobject]@{ Id = 1; Name = 'chrome.exe'; Path = 'C:\Program Files\Google\Chrome\Application\chrome.exe' },
            [pscustomobject]@{ Id = 2; Name = 'svchost.exe'; Path = (Join-Path $env:SystemRoot 'System32\svchost.exe') }
        )
        $script:facts['C:\Program Files\Google\Chrome\Application\chrome.exe'] = [pscustomobject]@{ Signer = 'Google LLC'; SignatureStatus = 'Valid'; Product = 'Google Chrome'; OriginalName = 'chrome.exe' }
        $script:svc = @([pscustomobject]@{ Name = 'Spooler'; DisplayName = 'Print Spooler'; State = 'Running'; StartMode = 'Auto'; Path = (Join-Path $env:SystemRoot 'System32\spoolsv.exe') })
        @(Get-RemoteAccessTool -Catalog $script:cat).Count | Should -Be 0
        Should -Invoke Get-RaCachedFacts -ModuleName RemoteAccess -Times 0 -ParameterFilter { $Path -like "$env:SystemRoot\*" }
    }
    It 'groups hits passed in with -Hits without scanning again' {
        $hit = [pscustomobject]@{ ToolId = 'aeroadmin'; ToolName = 'AeroAdmin'; Trusted = $false; Kind = 'Portable'; Source = 'File in a user folder'; Matched = "file name 'AeroAdmin.exe'"; Path = 'C:\d\AeroAdmin.exe'; InstallDate = ''; Running = $false; Signer = ''; SignatureStatus = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat -Hits @($hit))
        $t[0].Id | Should -Be 'aeroadmin'
        Should -Invoke Get-RaProcess -ModuleName RemoteAccess -Times 0
    }
    It 'formats a tool for the technician' {
        $t = [pscustomobject]@{ Name = 'AnyDesk'; Kinds = @('Installed', 'Service'); InstallDate = '2026-12-10'; Running = $true; Signer = 'AnyDesk Software GmbH' }
        Format-RemoteAccessTool -Tool $t | Should -Be 'AnyDesk (Installed, Service); since 2026-12-10; running now; signed by AnyDesk Software GmbH'
    }
}

Describe 'Get-RaPortableCandidate' {
    BeforeAll {
        $script:root = Join-Path $TestDrive 'Downloads'
        New-Item -ItemType Directory -Path (Join-Path $script:root 'sub\deeper') -Force | Out-Null
        foreach ($f in 'a.exe', 'b.txt', 'sub\c.exe', 'sub\deeper\d.exe') { Set-Content -LiteralPath (Join-Path $script:root $f) -Value 'x' }
    }
    It 'lists executables at the top level and in direct subfolders only' {
        $names = @(Get-RaPortableCandidate -Roots @($script:root) | ForEach-Object { $_.Name } | Sort-Object)
        $names | Should -Be @('a.exe', 'c.exe')
    }
    It 'skips cloud-only placeholder files' {
        $cloud = Join-Path $script:root 'cloud.exe'
        Set-Content -LiteralPath $cloud -Value 'x'
        [IO.File]::SetAttributes($cloud, [IO.File]::GetAttributes($cloud) -bor [IO.FileAttributes]::Offline)
        $names = @(Get-RaPortableCandidate -Roots @($script:root) | ForEach-Object { $_.Name })
        $names | Should -Not -Contain 'cloud.exe'
        $names | Should -Contain 'a.exe'
        [IO.File]::SetAttributes($cloud, [IO.FileAttributes]::Normal)
        Remove-Item -LiteralPath $cloud -Force
    }
    It 'skips recall-on-open and recall-on-data-access placeholders' {
        foreach ($attr in 0x40000, 0x400000) {
            Mock Get-ChildItem -ModuleName RemoteAccess -ParameterFilter { $File } {
                [pscustomobject]@{ FullName = 'C:\x\p.exe'; Name = 'p.exe'; Length = 10; Attributes = [int]$attr; CreationTime = Get-Date; LastWriteTime = Get-Date }
            }
            Mock Get-ChildItem -ModuleName RemoteAccess -ParameterFilter { $Directory } { }
            @(Get-RaPortableCandidate -Roots @('C:\x')).Count | Should -Be 0
        }
    }
    It 'stops at the total cap and skips files over the size cap' {
        @(Get-RaPortableCandidate -Roots @($script:root) -MaxTotal 1).Count | Should -Be 1
        @(Get-RaPortableCandidate -Roots @($script:root) -MaxBytes 1).Count | Should -Be 0
    }
}

Describe 'Get-RaService' {
    It 'takes the program from a quoted image path with arguments' {
        Mock Get-CimInstance -ModuleName RemoteAccess { [pscustomobject]@{ Name = 'Kaseya Agent'; DisplayName = 'Kaseya Agent'; State = 'Running'; StartMode = 'Auto'; PathName = '"C:\Program Files (x86)\Kaseya\X\AgentMon.exe" -s -d' } }
        (Get-RaService).Path | Should -Be 'C:\Program Files (x86)\Kaseya\X\AgentMon.exe'
    }
}

Describe 'Get-RaCachedFacts' {
    BeforeEach {
        Clear-RaFactsCache
        Mock Get-RaFileFacts -ModuleName RemoteAccess { [pscustomobject]@{ Signer = 'S'; SignatureStatus = 'Valid'; Product = 'P'; OriginalName = 'O' } }
        $script:file = Join-Path $TestDrive 'tool.exe'
        Set-Content -LiteralPath $script:file -Value 'one'
    }
    It 'checks a file once until it changes' {
        $null = Get-RaCachedFacts -Path $script:file
        (Get-RaCachedFacts -Path $script:file).Signer | Should -Be 'S'
        Should -Invoke Get-RaFileFacts -ModuleName RemoteAccess -Times 1 -Exactly
        Set-Content -LiteralPath $script:file -Value 'a longer content'
        $null = Get-RaCachedFacts -Path $script:file
        Should -Invoke Get-RaFileFacts -ModuleName RemoteAccess -Times 2 -Exactly
    }
    It 'returns null for a missing file' {
        Get-RaCachedFacts -Path (Join-Path $TestDrive 'missing.exe') | Should -BeNullOrEmpty
    }
}

Describe 'Get-RaUserFolder' {
    It 'returns each profile''s Downloads, Desktop and Temp folders once' {
        $script:prof = Join-Path $TestDrive 'Users\Someone'
        foreach ($d in 'Downloads', 'Desktop', 'AppData\Local\Temp') { New-Item -ItemType Directory -Path (Join-Path $script:prof $d) -Force | Out-Null }
        Mock Get-RaUserProfile -ModuleName RemoteAccess { [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Path = $script:prof } }
        Mock Get-ShellFolderValue -ModuleName RemoteAccess { $null }
        Mock Get-UserDownloadsFolder -ModuleName RemoteAccess { Join-Path $script:prof 'Downloads' }
        $f = @(Get-RaUserFolder)
        foreach ($d in 'Downloads', 'Desktop', 'AppData\Local\Temp') { $f | Should -Contain (Join-Path $script:prof $d) }
        @($f | Where-Object { $_ -eq (Join-Path $script:prof 'Downloads') }).Count | Should -Be 1
        @(Get-RaUserFolder -Kind DesktopDownloads) | Should -Not -Contain (Join-Path $script:prof 'AppData\Local\Temp')
    }
}

Describe 'Get-RaUserProfile' {
    It 'includes Entra ID (S-1-12-1) profiles and skips service accounts' {
        $d = Join-Path $TestDrive 'entra'; New-Item -ItemType Directory -Path $d | Out-Null
        Mock Get-ChildItem -ModuleName RemoteAccess { @(
            [pscustomobject]@{ PSChildName = 'S-1-12-1-1-2-3-4'; PSPath = 'k1' },
            [pscustomobject]@{ PSChildName = 'S-1-5-18'; PSPath = 'k2' }) }
        Mock Get-ItemProperty -ModuleName RemoteAccess { [pscustomobject]@{ ProfileImagePath = $d } }
        $r = @(Get-RaUserProfile)
        $r.Count | Should -Be 1
        $r[0].Sid | Should -Be 'S-1-12-1-1-2-3-4'
    }
}

Describe 'Find-RemoteToolMatch and the shop tool''s signature' {
    It 'calls a validly Kaseya-signed winvnc.exe Kaseya, not UltraVNC' {
        $f = [pscustomobject]@{ Signer = 'Kaseya Corporation'; SignatureStatus = 'Valid'; Product = 'Kaseya VNC'; OriginalName = 'winvnc.exe' }
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'winvnc.exe' -Facts $f).Tool.Id | Should -Be 'kaseya'
    }
    It 'still calls an unsigned or invalidly signed winvnc.exe UltraVNC' {
        $f = [pscustomobject]@{ Signer = 'Kaseya Corporation'; SignatureStatus = 'HashMismatch'; Product = ''; OriginalName = '' }
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'winvnc.exe' -Facts $f).Tool.Id | Should -Be 'ultravnc'
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'winvnc.exe').Tool.Id | Should -Be 'ultravnc'
    }
}
