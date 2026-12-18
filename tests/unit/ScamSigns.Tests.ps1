BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
}

Describe 'Scam sign rules' {
    BeforeEach {
        # Every data source starts empty: no rule touches this PC.
        Mock Get-ScamAdminData -ModuleName ScamSigns { }
        Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $true; Events = @() } }
        Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 1; DenyTsPolicy = $null; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'Professional' } }
        Mock Get-ScamFirewallData -ModuleName ScamSigns { }
        Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @(); FirstEvent = $null } }
        Mock Get-ScamLegalNoticeData -ModuleName ScamSigns { }
        Mock Get-ScamSupportFileData -ModuleName ScamSigns { }
        Mock Get-ScamBrowserPolicyData -ModuleName ScamSigns { }
        Mock Get-ScamHostsData -ModuleName ScamSigns { }
        Mock Get-ScamProxyData -ModuleName ScamSigns { }
        Mock Get-ScamQuickAssistData -ModuleName ScamSigns { }
        Mock Get-ScamMakerName -ModuleName ScamSigns { 'Dell' }
        Mock Get-ArpEntry -ModuleName ScamSigns { }
        Mock Get-RaService -ModuleName ScamSigns { }
        Mock Get-RaScheduledTask -ModuleName ScamSigns { }
        Mock Get-RaCachedFacts -ModuleName ScamSigns { $null }
        Mock Get-InteractiveUser -ModuleName ScamSigns { [pscustomobject]@{ UserName = 'PC\Owner'; Sid = 'S-1-5-21-9-9-9-1001'; ProfilePath = 'C:\Users\Owner' } }
    }

    It 'returns nothing on a clean PC' {
        @(Get-ScamSign -Catalog $script:cat).Count | Should -Be 0
    }

    Context 'accounts and access' {
        It 'flags an administrator created in the last 30 days and offers to disable it' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date).AddYears(-1); LastLogon = (Get-Date) },
                [pscustomobject]@{ Name = 'helpdesk'; Sid = 'S-1-5-21-9-9-9-1005'; Enabled = $true; PasswordLastSet = (Get-Date).AddDays(-3); LastLogon = $null }) }
            Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $true; Events = @([pscustomobject]@{ Id = 4720; Sid = 'S-1-5-21-9-9-9-1005'; Time = (Get-Date).AddDays(-3) }) } }
            $s = @(Get-ScamRecentAdmin)
            $s.Count | Should -Be 1
            $s[0].Rule | Should -Be 'recent-admin'
            $s[0].Action | Should -Be 'DisableAccount'
            $s[0].Target | Should -Be 'S-1-5-21-9-9-9-1005'
            $s[0].Evidence | Should -Match 'created'
            $s[0].DoneText | Should -Be 'Turned off a recently added administrator account.'
        }
        It 'shows but never offers the signed-in user or the only enabled administrator' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @([pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date); LastLogon = (Get-Date) }) }
            Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $true; Events = @([pscustomobject]@{ Id = 4732; Sid = 'S-1-5-21-9-9-9-1001'; Time = (Get-Date).AddDays(-1) }) } }
            $s = @(Get-ScamRecentAdmin)
            $s[0].Action | Should -Be ''
            $s[0].Evidence | Should -Match 'Not offered for disabling: the signed-in user'
        }
        It 'falls back to a new password and no sign-in when the Security log cannot be read' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date).AddYears(-1); LastLogon = (Get-Date) },
                [pscustomobject]@{ Name = 'support'; Sid = 'S-1-5-21-9-9-9-1006'; Enabled = $true; PasswordLastSet = (Get-Date).AddDays(-2); LastLogon = $null }) }
            Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $false; Events = @() } }
            @(Get-ScamRecentAdmin | ForEach-Object { $_.Target }) | Should -Be @('S-1-5-21-9-9-9-1006')
        }
        It 'does not flag administrators with no recent creation event' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @([pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date).AddDays(-2); LastLogon = (Get-Date) }) }
            @(Get-ScamRecentAdmin).Count | Should -Be 0
        }
        It 'offers to turn off Remote Desktop (Warn) and Remote Assistance (Info)' {
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = $null; AllowHelp = 1; AllowHelpPolicy = $null; EditionId = 'Professional' } }
            $s = @(Get-ScamRemoteSetting)
            @($s | ForEach-Object { "$($_.Rule)/$($_.Severity)/$($_.Action)" }) | Should -Be @('rdp/Warn/DisableRdp', 'remote-assistance/Info/DisableRemoteAssistance')
        }
        It 'reports a policy-forced Remote Desktop without an action, and ignores RDP on Home' {
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = 0; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'Professional' } }
            $s = @(Get-ScamRemoteSetting)
            $s[0].Rule | Should -Be 'rdp-policy'
            $s[0].Action | Should -Be ''
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = $null; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'Core' } }
            @(Get-ScamRemoteSetting).Count | Should -Be 0
        }
        It 'flags firewall rules for catalog programs and remote-control ports, and skips built-in and shop rules' {
            Mock Get-ScamFirewallData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Name = 'R1'; DisplayName = 'AnyDesk'; Group = ''; Program = 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'; LocalPorts = @('Any') },
                [pscustomobject]@{ Name = 'R2'; DisplayName = 'VNC'; Group = ''; Program = ''; LocalPorts = @('5900') },
                [pscustomobject]@{ Name = 'R3'; DisplayName = 'Remote Desktop'; Group = '@FirewallAPI.dll,-28752'; Program = 'C:\x\AnyDesk.exe'; LocalPorts = @('3389') },
                [pscustomobject]@{ Name = 'R4'; DisplayName = 'Kaseya'; Group = ''; Program = (Join-Path $env:ProgramFiles 'Kaseya\AgentMon.exe'); LocalPorts = @('Any') },
                [pscustomobject]@{ Name = 'R6'; DisplayName = 'Kaseya lookalike'; Group = ''; Program = 'C:\k\AgentMon.exe'; LocalPorts = @('Any') },
                [pscustomobject]@{ Name = 'R5'; DisplayName = 'Game'; Group = ''; Program = 'C:\g\game.exe'; LocalPorts = @('27015') }) }
            $s = @(Get-ScamFirewallRule -Catalog $script:cat)
            @($s | ForEach-Object { "$($_.Rule)/$($_.Target)/$($_.Action)" }) | Should -Be @('firewall-rule/R1/RemoveFirewallRule', 'firewall-port/R2/', 'firewall-rule/R6/RemoveFirewallRule')
        }
    }

    Context 'lock-out tricks' {
        It 'reports BitLocker turned on recently, without an action and with customer text' {
            Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @('C:'); FirstEvent = [pscustomobject]@{ Id = 775; Time = (Get-Date).AddDays(-4) } } }
            $s = @(Get-ScamBitLocker)
            $s.Count | Should -Be 1
            $s[0].Severity | Should -Be 'Warn'
            $s[0].Action | Should -Be ''
            $s[0].Evidence | Should -Match 'id 775'
            $s[0].Evidence | Should -Match 'Keys were not read'
            $s[0].ReportText | Should -Match 'recovery key'
        }
        It 'does not report BitLocker without a recent event or without protection' {
            Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @('C:'); FirstEvent = $null } }
            @(Get-ScamBitLocker).Count | Should -Be 0
            Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @(); FirstEvent = [pscustomobject]@{ Id = 775; Time = (Get-Date) } } }
            @(Get-ScamBitLocker).Count | Should -Be 0
        }
        It 'reports a sign-in notice with a phone number, and ignores one without' {
            Mock Get-ScamLegalNoticeData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Location = 'HKLM:\x'; Name = 'LegalNoticeText'; Text = 'Your PC is locked. Call Microsoft Support at 1-888-555-0123.' },
                [pscustomobject]@{ Location = 'HKLM:\x'; Name = 'LegalNoticeCaption'; Text = 'Company policy' }) }
            $s = @(Get-ScamLegalNotice)
            $s.Count | Should -Be 1
            $s[0].ReportText | Should -Match 'phone number'
        }
    }

    Context 'fake-support traces' {
        It 'flags a support shortcut with a phone number and offers quarantine' {
            Mock Get-ScamSupportFileData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Path = 'C:\Users\Owner\Desktop\Microsoft Support.url'; Name = 'Microsoft Support.url'; Text = "[InternetShortcut]`r`nURL=https://help.example/ Call (844) 555-0199" },
                [pscustomobject]@{ Path = 'C:\Users\Owner\Desktop\notes.txt'; Name = 'notes.txt'; Text = 'Windows update notes, build 10.0.19045.1234' },
                [pscustomobject]@{ Path = 'C:\Users\Owner\Desktop\pizza.txt'; Name = 'pizza.txt'; Text = 'Pizza 212-555-0100' }) }
            $s = @(Get-ScamSupportFile)
            $s.Count | Should -Be 1
            $s[0].Action | Should -Be 'QuarantineFile'
            $s[0].Target | Should -Be 'C:\Users\Owner\Desktop\Microsoft Support.url'
        }
        It 'warns for hosts lines that block security or update names or redirect bank names, and grades the rest Info' {
            Mock Get-ScamHostsData -ModuleName ScamSigns { @('# 1.2.3.4 microsoft.com', '127.0.0.1 localhost', '0.0.0.0 www.malwarebytes.com', '10.1.1.1 login.chase.com  # x', '0.0.0.0 vortex.data.microsoft.com', '0.0.0.0 windowsupdate.microsoft.com', '0.0.0.0 adservice.google.com', '10.1.1.1 www.foodbank.com', '0.0.0.0 login.chase.com', '192.168.1.5 nas.home') }
            $s = @(Get-ScamHostsEntry)
            @($s | ForEach-Object { "$($_.Severity)/$($_.Target)" }) | Should -Be @(
                'Warn/0.0.0.0 www.malwarebytes.com', 'Warn/10.1.1.1 login.chase.com  # x', 'Warn/0.0.0.0 windowsupdate.microsoft.com',
                'Info/0.0.0.0 vortex.data.microsoft.com', 'Info/0.0.0.0 adservice.google.com', 'Info/10.1.1.1 www.foodbank.com', 'Info/0.0.0.0 login.chase.com')
            $s[0].Action | Should -Be 'RemoveHostsEntry'
            $s[0].DoneText | Should -Be 'Removed a redirect to a fake support website.'
            @($s | Where-Object { $_.Severity -eq 'Info' } | ForEach-Object { $_.Action + $_.ReportText }) | Should -Be @('', '', '', '')
        }
        It 'caps hosts signs at 20 and adds one summary note' {
            Mock Get-ScamHostsData -ModuleName ScamSigns { 1..30 | ForEach-Object { "0.0.0.0 ads$_.example.com" } }
            $s = @(Get-ScamHostsEntry)
            $s.Count | Should -Be 21
            $s[20].Title | Should -Be '10 more hosts entries not listed'
            $s[20].Severity | Should -Be 'Info'
        }
        It 'flags a manual proxy or proxy script per user hive' {
            Mock Get-ScamProxyData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1001'; KeyPath = 'Registry::HKEY_USERS\S-1-5-21-9-9-9-1001\Software\Microsoft\Windows\CurrentVersion\Internet Settings'; ProxyEnable = 1; ProxyServer = '10.9.9.9:8080'; AutoConfigURL = '' },
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1002'; KeyPath = 'k2'; ProxyEnable = 0; ProxyServer = 'old:1'; AutoConfigURL = '' }) }
            $s = @(Get-ScamProxy)
            $s.Count | Should -Be 1
            $s[0].Action | Should -Be 'RemoveProxy'
            $s[0].Evidence | Should -Match '10.9.9.9:8080'
        }
        It 'grades browser policy values: support-like is Warn, others Info' {
            Mock Get-ScamBrowserPolicyData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Chrome'; Name = 'HomepageLocation'; Value = 'http://windows-help-desk.example'; Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome' },
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Edge'; Name = 'ExtensionInstallForcelist'; Value = 'abcdefghijklmnopabcdefghijklmnop;https://edge.example/update'; Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist' }) }
            $s = @(Get-ScamBrowserPolicy)
            @($s | ForEach-Object { $_.Severity }) | Should -Be @('Warn', 'Info')
            @($s | ForEach-Object { $_.Action }) | Should -Be @('', '')
            $s[0].ReportText | Should -Not -BeNullOrEmpty
            $s[1].ReportText | Should -Be ''
        }
        It 'reports recent Quick Assist evidence only' {
            Mock Get-ScamQuickAssistData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1001'; Path = 'C:\Users\Owner\AppData\Local\Temp\QuickAssist\EBWebView\Default\History'; LastWrite = (Get-Date).AddDays(-2) },
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1002'; Path = 'C:\Users\Other\AppData\Local\Temp\QuickAssist\EBWebView\Default\History'; LastWrite = (Get-Date).AddDays(-90) }) }
            $s = @(Get-ScamQuickAssist)
            $s.Count | Should -Be 1
            $s[0].Rule | Should -Be 'quick-assist'
            $s[0].Action | Should -Be ''
        }
    }

    Context 'recent installs' {
        It 'flags recent unsigned or unknown programs, services and tasks, and skips known publishers, old items and remote tools' {
            $recent = (Get-Date).AddDays(-5).ToString('yyyyMMdd')
            Mock Get-ArpEntry -ModuleName ScamSigns { @(
                [pscustomobject]@{ DisplayName = 'PC Speed Booster'; Publisher = 'Unknown Ltd'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\a' },
                [pscustomobject]@{ DisplayName = 'Microsoft Edge'; Publisher = 'Microsoft Corporation'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\b' },
                [pscustomobject]@{ DisplayName = 'Old App'; Publisher = 'Unknown Ltd'; InstallDate = '20200101'; DisplayIcon = ''; KeyPath = 'HKLM\c' },
                [pscustomobject]@{ DisplayName = 'AnyDesk'; Publisher = 'AnyDesk Software GmbH'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\d' },
                [pscustomobject]@{ DisplayName = 'Dell SupportAssist'; Publisher = 'Dell Inc.'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\e' }) }
            Mock Get-RaScheduledTask -ModuleName ScamSigns { @([pscustomobject]@{ Name = '\Cleaner'; TaskPath = '\'; Exe = ''; Date = (Get-Date).AddDays(-2).ToString('s'); Author = '' }) }
            $s = @(Get-ScamRecentInstall -Catalog $script:cat)
            @($s | ForEach-Object { $_.Title }) | Should -Be @('Recently installed: PC Speed Booster', 'Recently added scheduled task: \Cleaner')
            $s[0].Category | Should -Be 'RecentInstall'
            $s[0].ReportText | Should -Be ''
        }
        It 'treats the shop tool''s signer (Kaseya) as a known publisher' {
            $icon = Join-Path $TestDrive 'kahelper.exe'
            Set-Content -LiteralPath $icon -Value 'x'
            Mock Get-RaService -ModuleName ScamSigns { @([pscustomobject]@{ Name = 'ShopHelper'; DisplayName = 'Shop Helper'; State = 'Running'; StartMode = 'Auto'; Path = $icon }) }
            Mock Get-RaCachedFacts -ModuleName ScamSigns { [pscustomobject]@{ Signer = 'Kaseya Corporation'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' } }
            @(Get-ScamRecentInstall -Catalog $script:cat).Count | Should -Be 0
            Mock Get-RaCachedFacts -ModuleName ScamSigns { [pscustomobject]@{ Signer = 'Shady Ltd'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' } }
            @(Get-ScamRecentInstall -Catalog $script:cat).Count | Should -Be 1
        }
        It 'uses the program file signature when there is one' {
            $recent = (Get-Date).AddDays(-5).ToString('yyyyMMdd')
            $icon = Join-Path $TestDrive 'tool.exe'
            Set-Content -LiteralPath $icon -Value 'x'
            Mock Get-ArpEntry -ModuleName ScamSigns { @([pscustomobject]@{ DisplayName = 'Signed Tool'; Publisher = 'Microsoft Corporation'; InstallDate = $recent; DisplayIcon = "$icon,0"; KeyPath = 'HKLM\f' }) }
            Mock Get-RaCachedFacts -ModuleName ScamSigns { [pscustomobject]@{ Signer = 'Shady Ltd'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' } }
            (@(Get-ScamRecentInstall -Catalog $script:cat))[0].Evidence | Should -Match "signed by 'Shady Ltd'"
        }
    }

    It 'turns a failing rule into one check-error note' {
        Mock Get-ScamHostsData -ModuleName ScamSigns { throw 'access denied' }
        $s = @(Get-ScamSign -Catalog $script:cat)
        $s.Count | Should -Be 1
        $s[0].Rule | Should -Be 'check-error'
        $s[0].Severity | Should -Be 'Info'
    }

    Context 'fix round 1' {
        BeforeEach {
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 1; DenyTsPolicy = $null; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'Professional' } }
        }
        It 'reads administrators through ADSI when Get-LocalGroupMember fails' {
            Mock Get-LocalGroupMember -ModuleName ScamSigns { throw 'orphaned member' }
            Mock Get-ScamAdsiAdminMember -ModuleName ScamSigns { @([pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1005'; Local = $true }, [pscustomobject]@{ Sid = 'S-1-5-21-8-8-8-1'; Local = $false }) }
            Mock Get-LocalUser -ModuleName ScamSigns { [pscustomobject]@{ Name = 'helpdesk'; Enabled = $true; PasswordLastSet = (Get-Date); LastLogon = $null } }
            $a = @(Get-ScamAdminData)
            $a.Count | Should -Be 1
            $a[0].Sid | Should -Be 'S-1-5-21-9-9-9-1005'
            $a[0].Name | Should -Be 'helpdesk'
        }
        It 'finds the Administrators group by its SID in the ADSI fallback and reads each member on its own' {
            $src = & (Get-Module ScamSigns) { ${function:Get-ScamAdsiAdminMember}.ToString() }
            $src | Should -Match "SecurityIdentifier\]::new\('S-1-5-32-544'\)\)\.Translate"
            $src | Should -Not -Match 'WinNT://\./Administrators,group'
            $src | Should -Match '(?s)foreach \(\$m in .*?\{\s*(#[^\n]*\s*)?try \{'
        }
        It 'throws when both administrator lookups fail, so the scan records a check-error' {
            Mock Get-LocalGroupMember -ModuleName ScamSigns { throw 'first failure' }
            Mock Get-ScamAdsiAdminMember -ModuleName ScamSigns { throw 'second failure' }
            { Get-ScamAdminData } | Should -Throw '*first failure*second failure*'
            Mock Get-ScamAdminData -ModuleName ScamSigns { throw 'cannot read group' }
            $s = @(Get-ScamSign -Catalog $script:cat)
            $s.Count | Should -Be 1
            $s[0].Rule | Should -Be 'check-error'
        }
        It 'treats a policy value as authoritative for Remote Desktop and Remote Assistance' {
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = 1; AllowHelp = 1; AllowHelpPolicy = 0; EditionId = 'Professional' } }
            @(Get-ScamRemoteSetting).Count | Should -Be 0
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 1; DenyTsPolicy = 0; AllowHelp = 0; AllowHelpPolicy = 1; EditionId = 'Professional' } }
            @(Get-ScamRemoteSetting | ForEach-Object { "$($_.Rule)/$($_.Action)" }) | Should -Be @('rdp-policy/', 'remote-assistance-policy/')
        }
        It 'does not report a Remote Desktop policy on Home' {
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = 0; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'CoreSingleLanguage' } }
            @(Get-ScamRemoteSetting).Count | Should -Be 0
        }
        It 'uses a plain BitLocker title and customer text' {
            Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @('C:'); FirstEvent = [pscustomobject]@{ Id = 775; Time = (Get-Date).AddDays(-4) } } }
            $s = @(Get-ScamBitLocker)
            $s[0].Title | Should -Be 'BitLocker activity was logged recently'
            $s[0].ReportText | Should -Match '^If drive encryption was turned on without you knowing'
        }
        It 'reads the oldest BitLocker event, not the newest 200' {
            Mock Get-CimInstance -ModuleName ScamSigns { }
            Mock Get-WinEvent -ModuleName ScamSigns { [pscustomobject]@{ Id = 770; TimeCreated = (Get-Date).AddDays(-20) } }
            $null = Get-ScamBitLockerData
            Should -Invoke Get-WinEvent -ModuleName ScamSigns -ParameterFilter { $Oldest -and $MaxEvents -eq 1 }
        }
        It 'grades browser policy by host: official store hosts and first-party sites are Info, support-looking hosts are Warn' {
            Mock Get-ScamBrowserPolicyData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Edge'; Name = 'ExtensionInstallForcelist'; Value = 'abcdefghijklmnopabcdefghijklmnop;https://edge.microsoft.com/extensionwebstorebase/v1/crx'; Path = 'p' },
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Chrome'; Name = 'ExtensionInstallForcelist'; Value = 'abcdefghijklmnopabcdefghijklmnop;https://clients2.google.com/service/update2/crx'; Path = 'p' },
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Chrome'; Name = 'ExtensionInstallForcelist'; Value = 'abcdefghijklmnopabcdefghijklmnop;https://pc-support.example/update.xml'; Path = 'p' },
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Edge'; Name = 'HomepageLocation'; Value = 'https://www.bing.com/search?q=windows+support'; Path = 'p' },
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Edge'; Name = 'HomepageLocation'; Value = 'https://intranet.contoso-tech.example/start'; Path = 'p' },
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Edge'; Name = 'HomepageLocation'; Value = 'https://example.org/page'; Path = 'p' }) }
            $s = @(Get-ScamBrowserPolicy)
            @($s | ForEach-Object { $_.Severity }) | Should -Be @('Info', 'Info', 'Warn', 'Info', 'Info', 'Info')
            @($s | Where-Object { $_.Severity -eq 'Info' } | ForEach-Object { $_.ReportText }) | Should -Be @('', '', '', '', '')
        }
        It 'keeps a proxy offered for removal on a plain PC and makes it report-only when managed' {
            $base = @{ Sid = 'S-1-5-21-9-9-9-1001'; KeyPath = 'k'; ProxyEnable = 1; ProxyServer = '10.9.9.9:8080'; AutoConfigURL = '' }
            Mock Get-ScamProxyData -ModuleName ScamSigns { [pscustomobject]($base + @{ PolicyPresent = $false; PerUserPolicy = $false; PartOfDomain = $false }) }
            $s = @(Get-ScamProxy)
            $s[0].Severity | Should -Be 'Warn'
            $s[0].Action | Should -Be 'RemoveProxy'
            foreach ($f in 'PolicyPresent', 'PerUserPolicy', 'PartOfDomain') {
                $script:flag = $f
                Mock Get-ScamProxyData -ModuleName ScamSigns { $h = $base + @{ PolicyPresent = $false; PerUserPolicy = $false; PartOfDomain = $false }; $h[$script:flag] = $true; [pscustomobject]$h }
                $m = @(Get-ScamProxy)
                $m[0].Severity | Should -Be 'Info'
                $m[0].Action | Should -Be ''
                $m[0].Evidence | Should -Match 'policy or work network'
            }
        }
        It 'needs the support word and the phone number close together, and ignores script blocks' {
            Mock Get-ScamSupportFileData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Path = 'C:\a\ok.txt'; Name = 'ok.txt'; Text = 'Microsoft Support call 1-888-555-0199 now' },
                [pscustomobject]@{ Path = 'C:\a\far.txt'; Name = 'far.txt'; Text = ('Windows ' + ('lorem ipsum ' * 30) + 'call 1-888-555-0199') },
                [pscustomobject]@{ Path = 'C:\a\page.html'; Name = 'page.html'; Text = '<html><script>var windows = "support"; var n = "800-555-1234";</script><body>Hello</body></html>' },
                [pscustomobject]@{ Path = 'C:\a\num.txt'; Name = 'num.txt'; Text = 'Windows support id=+1000000000 and 2147483647' }) }
            $s = @(Get-ScamSupportFile)
            @($s | ForEach-Object { $_.Target }) | Should -Be @('C:\a\ok.txt')
            $s[0].Evidence | Should -Match 'Microsoft Support call 1-888-555-0199'
        }
        It 'finds a scam page whose markup sits between the words and the number, and many early Windows words' {
            $page = '<html><head><style>.a{color:red}</style></head><body><h1 class="title">Windows Defender Security Center</h1><div class="box" id="x1"><p class="cta-line">Call now: <a href="tel:18885550199">1-888-555-0199</a></p></div></body></html>'
            $many = '<p>' + (('Windows ') * 40) + '</p>' + ('<div class="filler-block-of-markup-to-pad-the-distance">lorem ipsum dolor sit amet</div>' * 6) + '<p>Your PC is infected. Microsoft Support: call 1-888-555-0123</p>'
            Mock Get-ScamSupportFileData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Path = 'C:\a\scam.html'; Name = 'scam.html'; Text = $script:page },
                [pscustomobject]@{ Path = 'C:\a\many.html'; Name = 'many.html'; Text = $script:many },
                [pscustomobject]@{ Path = 'C:\a\tel.html'; Name = 'tel.html'; Text = '<h1>Windows security alert</h1><a href="tel:+1-888-555-0199">Tap here</a>' },
                [pscustomobject]@{ Path = 'C:\a\tel2.html'; Name = 'tel2.html'; Text = '<p>Microsoft help <a href="tel:8885550199">x</a></p>' }) }
            $script:page = $page; $script:many = $many
            @(Get-ScamSupportFile | ForEach-Object { $_.Target }) | Should -Be @('C:\a\scam.html', 'C:\a\many.html', 'C:\a\tel.html', 'C:\a\tel2.html')
        }
        It 'treats a proxy policy key without proxy values as unmanaged, and one with a proxy value as managed' {
            Mock Get-LoadedUserSid -ModuleName ScamSigns { 'S-1-5-21-9-9-9-1001' }
            Mock Get-CimInstance -ModuleName ScamSigns { [pscustomobject]@{ PartOfDomain = $false } }
            Mock Get-ItemProperty -ModuleName ScamSigns { [pscustomobject]@{ ProxyEnable = 1; ProxyServer = '10.9.9.9:8080' } }
            $script:polValues = @{}
            Mock Get-ScamRegistryValue -ModuleName ScamSigns { if ($script:polValues.ContainsKey("$Path|$Name")) { $script:polValues["$Path|$Name"] } else { $null } }
            $script:polValues = @{ 'HKLM:\Software\Policies\Microsoft\Windows\CurrentVersion\Internet Settings|CallLegacyWCMPolicies' = 0 }
            $d = @(Get-ScamProxyData)
            $d[0].PolicyPresent | Should -BeFalse
            $script:polValues = @{ 'HKLM:\Software\Policies\Microsoft\Windows\CurrentVersion\Internet Settings|ProxyServer' = 'x:1' }
            @(Get-ScamProxyData)[0].PolicyPresent | Should -BeTrue
            $script:polValues = @{ 'Registry::HKEY_USERS\S-1-5-21-9-9-9-1001\Software\Policies\Microsoft\Internet Explorer\Control Panel|Proxy' = 1 }
            @(Get-ScamProxyData)[0].PolicyPresent | Should -BeTrue
        }
        It 'warns for redirects of Microsoft and brand names and for blocked Defender and update names' {
            Mock Get-ScamHostsData -ModuleName ScamSigns { @('203.0.113.5 support.microsoft.com', '203.0.113.5 login.microsoftonline.com', '0.0.0.0 vortex.data.microsoft.com', '0.0.0.0 definitionupdates.microsoft.com', '0.0.0.0 login.microsoftonline.com') }
            @(Get-ScamHostsEntry | ForEach-Object { "$($_.Severity)/$($_.Target)" }) | Should -Be @(
                'Warn/203.0.113.5 support.microsoft.com', 'Warn/203.0.113.5 login.microsoftonline.com', 'Warn/0.0.0.0 definitionupdates.microsoft.com',
                'Info/0.0.0.0 vortex.data.microsoft.com', 'Info/0.0.0.0 login.microsoftonline.com')
        }
        It 'recognises local ADSI paths with and without a domain prefix' {
            Test-ScamLocalAdsiPath -Path 'WinNT://MYPC/helpdesk' -ComputerName 'mypc' | Should -BeTrue
            Test-ScamLocalAdsiPath -Path 'WinNT://CORP/MYPC/helpdesk' -ComputerName 'MYPC' | Should -BeTrue
            Test-ScamLocalAdsiPath -Path 'WinNT://CORP/bob' -ComputerName 'MYPC' | Should -BeFalse
        }
        It 'does not match weak words alone, and matches a strong word at the edge of the window' {
            Mock Get-ScamSupportFileData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Path = 'C:\a\readme.txt'; Name = 'readme.txt'; Text = 'Security notes: keep your password safe. Contact 800-555-1234' },
                [pscustomobject]@{ Path = 'C:\a\dentist.txt'; Name = 'dentist.txt'; Text = 'Office 212-555-0188. Parking is blocked on Tuesdays.' },
                [pscustomobject]@{ Path = 'C:\a\bank.txt'; Name = 'bank.txt'; Text = 'Your account was locked. Call your bank at 1-800-935-9935' },
                [pscustomobject]@{ Path = 'C:\a\edge.txt'; Name = 'edge.txt'; Text = ('support ' + ('x' * 95) + ' 1-888-555-0199') },
                [pscustomobject]@{ Path = 'C:\a\over.txt'; Name = 'over.txt'; Text = ('support ' + ('x' * 103) + ' 1-888-555-0199') }) }
            $s = @(Get-ScamSupportFile)
            @($s | ForEach-Object { $_.Target }) | Should -Be @('C:\a\edge.txt')
        }
        It 'counts strong words only as whole words' {
            Find-ScamSupportSnippet -Text 'Supporting documents: call 1-888-555-0199' | Should -BeNullOrEmpty
            Find-ScamSupportSnippet -Text 'Grandma''s applesauce recipe, call 1-888-555-0199' | Should -BeNullOrEmpty
            Find-ScamSupportSnippet -Text 'Unsupported? call 1-888-555-0199' | Should -BeNullOrEmpty
            (Find-ScamSupportSnippet -Text 'Microsoft Support call 1-888-555-0199').Keyword | Should -Be 'Microsoft'
            (Find-ScamSupportSnippet -Text 'Your PC is blocked. Call support_line 1-888-555-0199').Keyword | Should -Be 'support'
            Find-ScamSupportSnippet -Text 'Notes 1-888-555-0199' -Name 'Supporting.txt' | Should -BeNullOrEmpty
            (Find-ScamSupportSnippet -Text 'Notes 1-888-555-0199' -Name 'Microsoft_Help.txt').Keyword | Should -Be 'Microsoft'
            $page = '<html><body><h1 class="title">Windows Defender Security Center</h1><p>Call now: <a href="tel:18885550199">1-888-555-0199</a></p></body></html>'
            Find-ScamSupportSnippet -Text (& (Get-Module ScamSigns) { param($t) ConvertTo-ScamFileText -Name 'scam.html' -Text $t } $page) | Should -Not -BeNullOrEmpty
        }
        It 'says which strong word was near which number' {
            Mock Get-ScamSupportFileData -ModuleName ScamSigns { @([pscustomobject]@{ Path = 'C:\a\n.txt'; Name = 'n.txt'; Text = 'Windows Defender Security Center. Call now: 1-888-555-0199' }) }
            (@(Get-ScamSupportFile))[0].Evidence | Should -Match "mentions 'Windows' near the phone number 1-888-555-0199"
        }
        It 'removes duplicate signs by key' {
            Mock Get-ScamProxyData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1001'; KeyPath = 'k'; ProxyEnable = 1; ProxyServer = 'a:1'; AutoConfigURL = '' },
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1001'; KeyPath = 'k'; ProxyEnable = 1; ProxyServer = 'a:1'; AutoConfigURL = '' }) }
            @(Get-ScamSign -Catalog $script:cat).Count | Should -Be 1
        }
    }
}

Describe 'Test-ScamPhone' {
    It 'recognises <Text> as <Expected>' -ForEach @(
        @{ Text = 'Call 1-888-555-0123 now'; Expected = $true }
        @{ Text = '(844) 555 0199'; Expected = $true }
        @{ Text = 'UK +44 20 7946 0958'; Expected = $true }
        @{ Text = 'Version 10.0.19045.1234'; Expected = $false }
        @{ Text = 'KB5034441'; Expected = $false }
        @{ Text = 'no number here'; Expected = $false }
        @{ Text = '(800) 555-1234'; Expected = $true }
        @{ Text = '800-555-1234'; Expected = $true }
        @{ Text = '+1 800 555 1234'; Expected = $true }
        @{ Text = 'id=+1000000000'; Expected = $false }
        @{ Text = 'max 2147483647'; Expected = $false }
        @{ Text = '8005551234'; Expected = $false }
        @{ Text = 'v +1.5.10'; Expected = $false }
        @{ Text = 'build +2.10.100'; Expected = $false }
        @{ Text = 'score +1 2 34'; Expected = $false }
        @{ Text = '+3 100 200'; Expected = $false }
        @{ Text = 'offset +05 30 00'; Expected = $false }
        @{ Text = 'Berlin +49 30 123456'; Expected = $true }
        @{ Text = 'Paris +33 1 23 45 67 89'; Expected = $true }
        @{ Text = 'call +44 7911 123456'; Expected = $true }
        @{ Text = '+91 98765 43210'; Expected = $true }
    ) {
        Test-ScamPhone -Text $Text | Should -Be $Expected
    }
}

Describe 'Invoke-ScamScan' {
    BeforeEach {
        $script:dir = New-Dir
        $script:anydesk = [pscustomobject]@{ Id = 'anydesk'; Name = 'AnyDesk'; Trusted = $false; Kinds = @('Portable'); InstallDate = '2026-12-11'; Running = $true; Signer = 'AnyDesk Software GmbH'
            Entries = @(); Services = @(); ProcessIds = @(1); PortableFiles = @('C:\Users\Owner\Downloads\AnyDesk.exe'); Evidence = @("File in a user folder: file name 'AnyDesk.exe' (C:\Users\Owner\Downloads\AnyDesk.exe)"); Hits = @() }
        $script:kaseya = [pscustomobject]@{ Id = 'kaseya'; Name = 'Kaseya agent'; Trusted = $true; Kinds = @('Service'); InstallDate = ''; Running = $true; Signer = ''
            Entries = @(); Services = @('Kaseya Agent'); ProcessIds = @(); PortableFiles = @(); Evidence = @('Service: x'); Hits = @() }
        $script:signs = @()
        Mock Get-RemoteAccessTool -ModuleName ScamSigns { @($script:kaseya, $script:anydesk) }
        Mock Get-ScamSign -ModuleName ScamSigns { @($script:signs) }
    }
    It 'writes the scan file and the technician report, raises the alert and returns finding keys and a banner' {
        $script:signs = @([pscustomobject]@{ Key = 'rdp|rdp'; Rule = 'rdp'; Category = 'Accounts'; Severity = 'Warn'; Title = 'Remote Desktop is turned on'; Evidence = 'fDenyTSConnections = 0.'; Action = 'DisableRdp'; Target = 'rdp'; ReportText = ''; DoneText = 'Turned off Remote Desktop.' })
        $r = Invoke-ScamScan -SessionDirectory $script:dir -Catalog $script:cat
        $r.Alert | Should -BeTrue
        $r.FindingKeys | Should -Be @('scam-remote-anydesk', 'scam-sign-rdp')
        ($r.Banner -join "`n") | Should -Match 'POSSIBLE SCAM / REMOTE ACCESS'
        ($r.Banner -join "`n") | Should -Match 'Remote-control program: AnyDesk \(Portable\)'
        ($r.Banner -join "`n") | Should -Match 'Shop tool \(left in place\): Kaseya agent'
        $doc = [IO.File]::ReadAllText((Join-Path $script:dir 'scam-scan.json')) | ConvertFrom-Json
        @($doc.tools | ForEach-Object { "$($_.id)=$($_.trusted)" }) | Should -Be @('kaseya=True', 'anydesk=False')
        @($doc.signs)[0].doneText | Should -Be 'Turned off Remote Desktop.'
        Get-Content -LiteralPath (Join-Path $script:dir 'scam-check.md') -Raw | Should -Match 'AnyDesk'
    }
    It 'stays quiet with only the shop tool and Info notes' {
        Mock Get-RemoteAccessTool -ModuleName ScamSigns { @($script:kaseya) }
        $script:signs = @([pscustomobject]@{ Key = 'remote-assistance|ra'; Rule = 'remote-assistance'; Category = 'Accounts'; Severity = 'Info'; Title = 'Remote Assistance is turned on'; Evidence = 'x'; Action = 'DisableRemoteAssistance'; Target = 'ra'; ReportText = ''; DoneText = 'Turned off Remote Assistance.' })
        $r = Invoke-ScamScan -SessionDirectory $script:dir -Catalog $script:cat
        $r.Alert | Should -BeFalse
        @($r.Banner).Count | Should -Be 0
        @($r.FindingKeys).Count | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:dir 'scam-scan.json') | Should -BeTrue
    }
}


Describe 'Invoke-ScamScan and banner, fix round 1' {
    BeforeEach {
        $script:dir = New-Dir
        $script:recentSign = [pscustomobject]@{ Key = 'recent-install|arp|x'; Rule = 'recent-install'; Category = 'RecentInstall'; Severity = 'Warn'; Title = 'Recently installed: PC Speed Booster'; Evidence = 'e'; Action = ''; Target = 'arp|x'; ReportText = ''; DoneText = '' }
    }
    It 'does not raise the red banner when recent installs are the only Warn signs' {
        $b = @(Format-ScamBanner -Tools @() -Signs @($script:recentSign))
        ($b -join "`n") | Should -Not -Match 'POSSIBLE SCAM'
        ($b -join "`n") | Should -Match 'Recently installed programs to look at'
        ($b -join "`n") | Should -Match 'PC Speed Booster'
        Mock Get-RemoteAccessTool -ModuleName ScamSigns { @() }
        Mock Get-ScamSign -ModuleName ScamSigns { @($script:recentSign) }
        $r = Invoke-ScamScan -SessionDirectory $script:dir -Catalog $script:cat
        $r.Alert | Should -BeFalse
        $r.FindingKeys | Should -Be @('scam-sign-recent-install')
    }
    It 'still writes the scan files when tool detection throws' {
        Mock Get-RemoteAccessTool -ModuleName ScamSigns { throw 'boom' }
        Mock Get-ScamSign -ModuleName ScamSigns { }
        $r = Invoke-ScamScan -SessionDirectory $script:dir -Catalog $script:cat
        @($r.Signs)[0].Rule | Should -Be 'check-error'
        Test-Path -LiteralPath (Join-Path $script:dir 'scam-scan.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:dir 'scam-check.md') | Should -BeTrue
    }
}

Describe 'Support-file reader skips cloud-only placeholders' {
    It 'does not read an Offline file but still lists it' {
        $d = New-Dir
        $ok = Join-Path $d 'a.txt'; $cloud = Join-Path $d 'b.txt'
        Set-Content -LiteralPath $ok -Value 'Microsoft Support 1-888-555-0123'
        Set-Content -LiteralPath $cloud -Value 'Microsoft Support 1-888-555-0123'
        (Get-Item -LiteralPath $cloud -Force).Attributes = [IO.FileAttributes]::Archive -bor [IO.FileAttributes]::Offline
        Mock Get-RaUserFolder -ModuleName ScamSigns { $script:d2 }
        $script:d2 = $d
        $r = @(Get-ScamSupportFileData)
        $r.Count | Should -Be 2
        (@($r | Where-Object { $_.Name -eq 'a.txt' })[0]).Text | Should -Match '888'
        (@($r | Where-Object { $_.Name -eq 'b.txt' })[0]).Text | Should -Be ''
    }
}
