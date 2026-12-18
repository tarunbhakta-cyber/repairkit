BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function New-Sign { param([string]$Rule, [string]$Action = '', [string]$Target = 't', [string]$Severity = 'Warn', [string]$Done = '', [string]$Report = '')
        [pscustomobject]@{ Key = "$Rule|$Target"; Rule = $Rule; Category = 'Accounts'; Severity = $Severity; Title = "Title $Rule"; Evidence = "Evidence $Rule."
            Action = $Action; Target = $Target; ReportText = $Report; DoneText = $Done }
    }
}

Describe 'Invoke-ScamAction' {
    BeforeEach {
        $script:dir = New-Dir
        Mock New-ItemProperty -ModuleName ScamSigns { }
        Mock Remove-ItemProperty -ModuleName ScamSigns { }
        Mock Disable-LocalUser -ModuleName ScamSigns { }
        Mock Remove-LocalUser -ModuleName ScamSigns { throw 'accounts are never deleted' }
        Mock Get-ScamCurrentSid -ModuleName ScamSigns { 'S-1-5-21-9-9-9-1001' }
        Mock Get-InteractiveUser -ModuleName ScamSigns { [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1001' } }
        Mock Get-ScamAdminData -ModuleName ScamSigns {
            @([pscustomobject]@{ Name = 'Admin'; Sid = 'S-1-5-21-9-9-9-500'; Enabled = $false }, [pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true },
              [pscustomobject]@{ Name = 'Helper'; Sid = 'S-1-5-21-9-9-9-1005'; Enabled = $true })
        }
        Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = $null; AllowHelp = 1; AllowHelpPolicy = $null; EditionId = 'Professional' } }
    }
    It 'disables (never deletes) an account' {
        Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1005') -SessionDirectory $script:dir
        Should -Invoke Disable-LocalUser -ModuleName ScamSigns -Times 1 -ParameterFilter { "$SID" -eq 'S-1-5-21-9-9-9-1005' }
    }
    It 'turns off Remote Desktop and Remote Assistance with the documented values' {
        Invoke-ScamAction -Sign (New-Sign 'rdp' 'DisableRdp' 'rdp') -SessionDirectory $script:dir
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'fDenyTSConnections' -and $Value -eq 1 }
        Invoke-ScamAction -Sign (New-Sign 'remote-assistance' 'DisableRemoteAssistance' 'ra') -SessionDirectory $script:dir
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'fAllowToGetHelp' -and $Value -eq 0 }
    }
    It 'turns the proxy off and removes the proxy script for that user only' {
        Mock Get-ItemProperty -ModuleName ScamSigns { [pscustomobject]@{ AutoConfigURL = 'http://wpad.example/p.pac' } }
        Invoke-ScamAction -Sign (New-Sign 'proxy' 'RemoveProxy' 'Registry::HKEY_USERS\S-1-5-21-9-9-9-1001\Software\Microsoft\Windows\CurrentVersion\Internet Settings') -SessionDirectory $script:dir
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'ProxyEnable' -and $Value -eq 0 -and $LiteralPath -like '*S-1-5-21-9-9-9-1001*' }
        Should -Invoke Remove-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'AutoConfigURL' }
    }
    It 'comments out the hosts line and keeps every other line' {
        $script:h = Join-Path $script:dir 'hosts'
        $h = $script:h
        [IO.File]::WriteAllLines($h, [string[]]@('# header', '127.0.0.1 localhost', '0.0.0.0 www.malwarebytes.com'), [Text.Encoding]::Default)
        Mock Get-ScamHostsPath -ModuleName ScamSigns { $script:h }
        Invoke-ScamAction -Sign (New-Sign 'hosts' 'RemoveHostsEntry' '0.0.0.0 www.malwarebytes.com') -SessionDirectory $script:dir
        $lines = [IO.File]::ReadAllLines($h, [Text.Encoding]::Default)
        $lines[0] | Should -Be '# header'
        $lines[1] | Should -Be '127.0.0.1 localhost'
        $lines[2] | Should -Match '^# Disabled \d{4}-\d{2}-\d{2} \(possible scam redirect\): 0\.0\.0\.0 www\.malwarebytes\.com$'
        { Invoke-ScamAction -Sign (New-Sign 'hosts' 'RemoveHostsEntry' '9.9.9.9 gone.example') -SessionDirectory $script:dir } | Should -Throw '*not found*'
    }
    It 'moves a fake support file to quarantine' {
        $f = Join-Path (New-Dir) 'Microsoft Support.url'
        Set-Content -LiteralPath $f -Value '[InternetShortcut]'
        Invoke-ScamAction -Sign (New-Sign 'support-file' 'QuarantineFile' $f) -SessionDirectory $script:dir
        Test-Path -LiteralPath $f | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Join-Path $script:dir 'quarantine') -Filter '*.quarantine').Count | Should -Be 1
    }
    It 'saves a firewall rule before removing it' {
        Mock Get-ScamFirewallRuleDetail -ModuleName ScamSigns { [pscustomobject]@{ Name = 'R1'; DisplayName = 'AnyDesk'; Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any'; Program = 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'; LocalPorts = 'Any' } }
        Mock Remove-NetFirewallRule -ModuleName ScamSigns { }
        Invoke-ScamAction -Sign (New-Sign 'firewall-rule' 'RemoveFirewallRule' 'R1') -SessionDirectory $script:dir
        $saved = @([IO.File]::ReadAllText((Join-Path $script:dir 'quarantine\firewall-rules.json')) | ConvertFrom-Json | ForEach-Object { $_ })
        $saved[0].name | Should -Be 'R1'
        $saved[0].program | Should -Match 'AnyDesk.exe'
        Should -Invoke Remove-NetFirewallRule -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'R1' }
    }
    It 'refuses to disable RID 500, the kit account, the signed-in user, an unknown account or the last enabled administrator' {
        { Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-500') -SessionDirectory $script:dir } | Should -Throw '*built-in Administrator*'
        { Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1001') -SessionDirectory $script:dir } | Should -Throw '*account running*'
        Mock Get-ScamCurrentSid -ModuleName ScamSigns { 'S-1-5-21-9-9-9-7' }
        { Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1001') -SessionDirectory $script:dir } | Should -Throw '*signed-in user*'
        { Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-4242') -SessionDirectory $script:dir } | Should -Throw '*not an enabled administrator*'
        Mock Get-ScamAdminData -ModuleName ScamSigns { @([pscustomobject]@{ Name = 'Helper'; Sid = 'S-1-5-21-9-9-9-1005'; Enabled = $true }) }
        { Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1005') -SessionDirectory $script:dir } | Should -Throw '*only enabled administrator*'
        Should -Invoke Disable-LocalUser -ModuleName ScamSigns -Times 0
    }
    It 'refuses to disable an account when the live administrator list cannot be read' {
        Mock Get-ScamAdminData -ModuleName ScamSigns { throw 'cannot read' }
        { Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1005') -SessionDirectory $script:dir } | Should -Throw '*could not be checked*'
        Should -Invoke Disable-LocalUser -ModuleName ScamSigns -Times 0
    }
    It 'does not change Remote Desktop or Remote Assistance when a policy forces the value' {
        Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = 0; AllowHelp = 1; AllowHelpPolicy = 1; EditionId = 'Professional' } }
        { Invoke-ScamAction -Sign (New-Sign 'rdp' 'DisableRdp' 'rdp') -SessionDirectory $script:dir } | Should -Throw '*policy*'
        { Invoke-ScamAction -Sign (New-Sign 'remote-assistance' 'DisableRemoteAssistance' 'ra') -SessionDirectory $script:dir } | Should -Throw '*policy*'
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 0
    }
    It 'only changes the Internet Settings key of a user hive, never a policy key' {
        foreach ($bad in 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CurrentVersion\Internet Settings', 'Registry::HKEY_USERS\S-1-5-21-9-9-9-1001\Software\Policies\Microsoft\Windows\CurrentVersion\Internet Settings', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings') {
            { Invoke-ScamAction -Sign (New-Sign 'proxy' 'RemoveProxy' $bad) -SessionDirectory $script:dir } | Should -Throw '*not a user Internet Settings key*'
        }
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 0
    }
    It 'comments out every duplicate, keeps a backup, CRLF endings and the file encoding' {
        $h = Join-Path $script:dir 'hosts'
        $script:h = $h
        $enc = New-Object Text.UTF8Encoding $true
        [IO.File]::WriteAllText($h, "# header`r`n0.0.0.0 www.malwarebytes.com`r`n127.0.0.1 localhost`r`n  0.0.0.0 www.malwarebytes.com  `r`n", $enc)
        Mock Get-ScamHostsPath -ModuleName ScamSigns { $script:h }
        Invoke-ScamAction -Sign (New-Sign 'hosts' 'RemoveHostsEntry' '0.0.0.0 www.malwarebytes.com') -SessionDirectory $script:dir
        $bytes = [IO.File]::ReadAllBytes($h)
        $bytes[0] | Should -Be 0xEF
        $text = [IO.File]::ReadAllText($h)
        ([regex]::Matches($text, '# Disabled \d{4}-\d{2}-\d{2} \(possible scam redirect\): 0\.0\.0\.0 www\.malwarebytes\.com')).Count | Should -Be 2
        ([regex]::Matches($text, "`r`n")).Count | Should -Be 4
        ([regex]::Matches($text, "(?<!`r)`n")).Count | Should -Be 0
        @(Get-ChildItem -LiteralPath (Join-Path $script:dir 'quarantine') -Filter 'hosts-*.bak').Count | Should -Be 1
        Test-Path -LiteralPath "$h.tmp" | Should -BeFalse
    }
    It 'refuses a firewall rule name with wildcards and only removes the exact rule' {
        Mock Remove-NetFirewallRule -ModuleName ScamSigns { }
        { Invoke-ScamAction -Sign (New-Sign 'firewall-rule' 'RemoveFirewallRule' '*') -SessionDirectory $script:dir } | Should -Throw '*wildcard*'
        Should -Invoke Remove-NetFirewallRule -ModuleName ScamSigns -Times 0
    }
    It 'keeps a read-only hosts file read-only after the change' {
        $h = Join-Path $script:dir 'hosts'
        $script:h = $h
        [IO.File]::WriteAllLines($h, [string[]]@('127.0.0.1 localhost', '0.0.0.0 www.malwarebytes.com'), [Text.Encoding]::Default)
        [IO.File]::SetAttributes($h, [IO.FileAttributes]::ReadOnly)
        Mock Get-ScamHostsPath -ModuleName ScamSigns { $script:h }
        try {
            Invoke-ScamAction -Sign (New-Sign 'hosts' 'RemoveHostsEntry' '0.0.0.0 www.malwarebytes.com') -SessionDirectory $script:dir
            ([int]([IO.File]::GetAttributes($h) -band [IO.FileAttributes]::ReadOnly)) | Should -Not -Be 0
            [IO.File]::ReadAllText($h) | Should -Match '# Disabled'
        } finally { [IO.File]::SetAttributes($h, [IO.FileAttributes]::Normal) }
    }
    It 'keeps an unreadable firewall-rules.json instead of overwriting it' {
        Mock Get-ScamFirewallRuleDetail -ModuleName ScamSigns { [pscustomobject]@{ Name = 'R1'; DisplayName = 'AnyDesk'; Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any'; Program = 'x.exe'; LocalPorts = 'Any' } }
        Mock Remove-NetFirewallRule -ModuleName ScamSigns { }
        $q = Join-Path $script:dir 'quarantine'
        New-Item -ItemType Directory -Path $q | Out-Null
        [IO.File]::WriteAllText((Join-Path $q 'firewall-rules.json'), '{ not json')
        Invoke-ScamAction -Sign (New-Sign 'firewall-rule' 'RemoveFirewallRule' 'R1') -SessionDirectory $script:dir
        @(Get-ChildItem -LiteralPath $q -Filter 'firewall-rules.corrupt-*.json').Count | Should -Be 1
        @([IO.File]::ReadAllText((Join-Path $q 'firewall-rules.json')) | ConvertFrom-Json | ForEach-Object { $_ })[0].name | Should -Be 'R1'
    }
    It 'refuses when the rule found is not the one named' {
        Mock Get-ScamFirewallRuleDetail -ModuleName ScamSigns { [pscustomobject]@{ Name = 'Other'; DisplayName = 'x'; Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any'; Program = ''; LocalPorts = '' } }
        Mock Remove-NetFirewallRule -ModuleName ScamSigns { }
        { Invoke-ScamAction -Sign (New-Sign 'firewall-rule' 'RemoveFirewallRule' 'R1') -SessionDirectory $script:dir } | Should -Throw '*not the one named*'
        Should -Invoke Remove-NetFirewallRule -ModuleName ScamSigns -Times 0
    }
    It 'takes the rule name from the rule that was found' {
        Mock Get-NetFirewallRule -ModuleName ScamSigns { [pscustomobject]@{ Name = 'Real-Name'; DisplayName = 'x'; Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any' } }
        (Get-ScamFirewallRuleDetail -Name 'R1').Name | Should -Be 'Real-Name'
    }
    It 'refuses an unknown action' {
        { Invoke-ScamAction -Sign (New-Sign 'x' 'FormatDisk' 'c') -SessionDirectory $script:dir } | Should -Throw '*Unknown action*'
    }
}

Describe 'Invoke-ScamSignAction and Test-ScamSignsResolved' {
    BeforeEach {
        $script:dir = New-Dir
        $script:signs = @(
            (New-Sign 'rdp' 'DisableRdp' 'rdp' -Done 'Turned off Remote Desktop.'),
            (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1005' -Done 'Turned off a recently added administrator account.'),
            (New-Sign 'bitlocker-recent' '' 'bitlocker' -Report 'Drive encryption (BitLocker) was turned on recently.')
        )
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = { param($m) $m -like 'Title rdp*' }
        $script:confirm = { param($m) $script:asked.Add($m); [bool](& $script:answer $m) }
        $script:done = New-Object System.Collections.Generic.List[string]
        Mock Get-ScamSign -ModuleName ScamSigns { @($script:signs) }
        Mock Invoke-ScamAction -ModuleName ScamSigns { $script:done.Add([string]$Sign.Action) }
    }
    It 'asks once per action, runs only the approved ones and records every item' {
        $r = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Done | Should -Be 1
        $script:asked.Count | Should -Be 2
        $script:asked[0] | Should -Match 'Evidence rdp\. Turn off Remote Desktop\?$'
        @($script:done) | Should -Be @('DisableRdp')
        $s = Read-ScamCheckState -SessionDirectory $script:dir
        $s.items['rdp|rdp'].outcome | Should -Be 'Done'
        $s.items['recent-admin|S-1-5-21-9-9-9-1005'].decision | Should -Be 'declined'
        $s.items['bitlocker-recent|bitlocker'].decision | Should -Be 'report'
    }
    It 'returns Declined when every action is declined' {
        $script:answer = { param($m) $false }
        (Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm).Declined | Should -BeTrue
        $script:done.Count | Should -Be 0
    }
    It 'asks nothing when unattended' {
        $r = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm -Unattended
        $r.Declined | Should -BeTrue
        $script:asked.Count | Should -Be 0
        (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp'].decision | Should -Be 'not-asked'
    }
    It 'records a failing action' {
        Mock Invoke-ScamAction -ModuleName ScamSigns { throw 'access denied' }
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $i = (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp']
        $i.outcome | Should -Be 'Failed'
        $i.text | Should -Be 'access denied'
    }
    It 'passes Verify when the approved sign is gone, and lists report-only items for the technician' {
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $script:signs = @($script:signs | Where-Object { $_.Rule -ne 'rdp' })
        $v = Test-ScamSignsResolved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Detail | Should -Match 'Undid 1 of 1'
        $v.Detail | Should -Match 'To review: 1 \(bitlocker-recent\)'
        $v.Detail | Should -Not -Match 'Title'
        $v.Report | Should -Be ''
    }
    It 'fails Verify when the action failed even though the sign is gone afterwards' {
        Mock Invoke-ScamAction -ModuleName ScamSigns { throw 'access denied' }
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $script:signs = @($script:signs | Where-Object { $_.Rule -ne 'rdp' })
        $v = Test-ScamSignsResolved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Report | Should -Be 'Some settings left by the scam could not be undone. Further service is recommended.'
        (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp'].outcome | Should -Be 'Failed'
    }
    It 'does not pass Verify when the rule that finds the sign could not run' {
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $script:signs = @((New-Sign 'check-error' '' 'remote-settings' -Severity 'Info'))
        $v = Test-ScamSignsResolved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'Not undone: 1 \(rdp\)'
        (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp'].text | Should -Be 'could not be checked afterwards'
        $v.Report | Should -Be 'Some settings left by the scam could not be undone. Further service is recommended.'
    }
    It 'does not stop the round when the state file cannot be saved' {
        Mock Save-ScamCheckState -ModuleName ScamSigns { throw 'disk full' }
        $r = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Done | Should -Be 1
        @($script:done) | Should -Be @('DisableRdp')
    }
    It 'fails Verify when the approved sign is still there' {
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $v = Test-ScamSignsResolved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Report | Should -Be 'Some settings left by the scam could not be undone. Further service is recommended.'
    }
}

Describe 'Get-ScamSnapshotItem' {
    It 'writes the state atomically and reads a damaged file as empty' {
        $d = New-Dir
        Save-ScamCheckState -SessionDirectory $d -State @{ asked = $true; unattended = $false; items = @{ 'a|b' = @{ rule = 'a'; outcome = 'Done' } } }
        Test-Path -LiteralPath (Join-Path $d 'scam-check.json.tmp') | Should -BeFalse
        (Read-ScamCheckState -SessionDirectory $d).items['a|b'].outcome | Should -Be 'Done'
        [IO.File]::WriteAllText((Join-Path $d 'scam-check.json'), '{ broken')
        (Read-ScamCheckState -SessionDirectory $d).asked | Should -BeFalse
    }
    It 'covers RDP, Remote Assistance, each user proxy and the hosts file' {
        Mock Get-LoadedUserSid -ModuleName ScamSigns { 'S-1-5-21-9-9-9-1001' }
        $i = @(Get-ScamSnapshotItem)
        @($i | Where-Object { $_.Type -eq 'Registry' } | ForEach-Object { $_.Value }) | Should -Be @('fDenyTSConnections', 'fAllowToGetHelp', 'ProxyEnable', 'AutoConfigURL')
        @($i | Where-Object { $_.Type -eq 'File' }).Count | Should -Be 1
    }
}
