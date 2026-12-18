Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'RemoteAccess.psm1')

# Ruling 35 (tightened). North American numbers need phone-like grouping: (800) 555-1234, 800-555-1234, 1-800-555-1234, +1 800 555 1234.
# International numbers start with + and have separators; a match needs at least 10 digits in total (country code included) and at least
# 2 groups after the country code (checked in Get-ScamPhoneMatch). Bare digit runs (2147483647, =+1000000000) and versions (10.0.19045.1234) never match.
$script:PhonePattern = '(?<![\w.])(?:\+?1[\s.\-]?)?(?:\([2-9]\d{2}\)\s?|[2-9]\d{2}[\s.\-])\d{3}[\s.\-]?\d{4}(?![\w])'
$script:IntlPhonePattern = '(?<![\w+])\+(\d{1,3})[\s.\-]\(?\d{1,5}\)?(?:[\s.\-]\d{2,6}){1,4}(?!\d)'
# Strong words tie a phone number to fake support; weak words (security, virus, blocked, infected, locked, error, alert, warning) never match alone.
# Whole words only: no letter may touch either end, so 'Supporting' and 'applesauce' never count (digits, '_' and '-' still separate words in file names).
$script:StrongWordPattern = '(?i)(?<![a-z])(?:tech(?:nical)?\s*support|help\s*desk|helpdesk|geek\s*squad|call\s+now|call\s+immediately|toll[\s\-]?free|support|microsoft|windows|defender|apple|norton|mcafee)(?![a-z])'

# Customer text once an action is done (spec E: plain words).
$script:DoneText = @{
    DisableAccount = 'Turned off a recently added administrator account.'
    DisableRdp = 'Turned off Remote Desktop.'
    DisableRemoteAssistance = 'Turned off Remote Assistance.'
    RemoveProxy = 'Removed a proxy setting that could redirect web traffic.'
    RemoveHostsEntry = 'Removed a redirect to a fake support website.'
    QuarantineFile = 'Removed a fake support shortcut or note.'
    RemoveFirewallRule = 'Closed a firewall opening used by a remote-control program.'
}

function Test-ScamPhone {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if (-not $Text) { return $false }
    @(Get-ScamPhoneMatch -Text $Text).Count -gt 0
}

# Phone-number matches of a text (North American and international), in text order.
function Get-ScamPhoneMatch {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if (-not $Text) { return }
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($m in [regex]::Matches($Text, $script:PhonePattern)) { $all.Add($m) }
    foreach ($m in [regex]::Matches($Text, $script:IntlPhonePattern)) {
        $digits = ($m.Value -replace '\D', '').Length
        $groups = @($m.Value.Substring(1) -split '[\s.\-]+' | Where-Object { $_ }).Count - 1
        if ($digits -ge 10 -and $groups -ge 2) { $all.Add($m) }
    }
    $all | Sort-Object { $_.Index }
}

function New-ScamSign {
    param(
        [Parameter(Mandatory)][string]$Rule, [Parameter(Mandatory)][string]$Category, [Parameter(Mandatory)][ValidateSet('Warn', 'Info')][string]$Severity,
        [Parameter(Mandatory)][string]$Title, [string]$Evidence = '', [string]$Action = '', [string]$Target = '', [string]$ReportText = ''
    )
    $done = ''
    if ($Action -and $script:DoneText.ContainsKey($Action)) { $done = $script:DoneText[$Action] }
    [pscustomobject]@{
        Key = "$Rule|$Target"; Rule = $Rule; Category = $Category; Severity = $Severity; Title = $Title; Evidence = $Evidence
        Action = $Action; Target = $Target; ReportText = $ReportText; DoneText = $done
    }
}

function ConvertTo-ScamDate {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if (-not $Text) { return $null }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($Text -match '^\d{8}$') { try { return [datetime]::ParseExact($Text, 'yyyyMMdd', $inv) } catch { return $null } }
    $d = [datetime]::MinValue
    if ([datetime]::TryParse($Text, $inv, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
    $null
}

# Cloud-only placeholders (OneDrive etc.) would be downloaded by a read: never read them (Offline, RecallOnOpen, RecallOnDataAccess).
function Test-ScamCloudOnly {
    param($Item)
    if ($null -eq $Item) { return $false }
    [bool]([int]$Item.Attributes -band (0x1000 -bor 0x40000 -bor 0x400000))
}

# ---- Data sources (read-only) ----

# A local account's ADSI path is WinNT://<COMPUTER>/<name>, or WinNT://<DOMAIN>/<COMPUTER>/<name> on a domain-joined PC.
function Test-ScamLocalAdsiPath {
    param([string]$Path, [string]$ComputerName)
    if (-not $ComputerName) { return $false }
    [bool]($Path -match ('(?i)^WinNT://(?:[^/]+/)?' + [regex]::Escape($ComputerName) + '/[^/]+$'))
}

# Fallback when Get-LocalGroupMember fails (it breaks on some PCs with orphaned or domain members): ADSI. Returns { Sid; Local }.
function Get-ScamAdsiAdminMember {
    [CmdletBinding()]
    param()
    # The group's name is localized (Administratoren, Administrateurs...): resolve it from its well-known SID.
    $name = 'Administrators'
    try {
        $acct = ([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')).Translate([System.Security.Principal.NTAccount]).Value
        if ($acct) { $name = ($acct -split '\\')[-1] }
    } catch { $name = 'Administrators' }
    $group = [ADSI]"WinNT://./$name,group"
    foreach ($m in @($group.Invoke('Members'))) {
        # One unreadable member (orphaned, or a domain account that cannot be resolved) never ends the list.
        try {
            $o = [ADSI]$m
            $sid = (New-Object Security.Principal.SecurityIdentifier(([byte[]]$o.InvokeGet('objectSid')), 0)).Value
            $path = [string]$o.Path
            $local = ([string]$o.SchemaClassName -eq 'User') -and (Test-ScamLocalAdsiPath -Path $path -ComputerName ([string]$env:COMPUTERNAME))
            [pscustomobject]@{ Sid = $sid; Local = [bool]$local }
        } catch { $null = $_ }
    }
}

function Get-ScamAdminData {
    [CmdletBinding()]
    param()
    $members = $null
    $first = ''
    try {
        $members = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object {
            [pscustomobject]@{ Sid = [string]$_.SID; Local = (([string]$_.PrincipalSource -eq 'Local') -and ([string]$_.ObjectClass -eq 'User')) }
        })
    } catch { $first = $_.Exception.Message }
    if ($null -eq $members) {
        try { $members = @(Get-ScamAdsiAdminMember) }
        catch { throw "Could not read the Administrators group (Get-LocalGroupMember: $first; ADSI: $($_.Exception.Message))" }
    }
    foreach ($m in $members) {
        if (-not $m.Local) { continue }
        $u = $null
        try { $u = Get-LocalUser -SID $m.Sid -ErrorAction Stop } catch { continue }
        [pscustomobject]@{ Name = [string]$u.Name; Sid = [string]$m.Sid; Enabled = [bool]$u.Enabled; PasswordLastSet = $u.PasswordLastSet; LastLogon = $u.LastLogon }
    }
}

# Security 4720 (user created) and 4732 (added to a local group; only Administrators is kept). Ruling 14.
function Get-ScamAccountEventData {
    [CmdletBinding()]
    param([int]$Days = 30)
    $events = @()
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4720, 4732; StartTime = (Get-Date).AddDays(-$Days) } -MaxEvents 500 -ErrorAction Stop)
    } catch {
        if ([string]$_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return [pscustomobject]@{ Readable = $true; Events = @() } }
        return [pscustomobject]@{ Readable = $false; Events = @() }
    }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($e in $events) {
        $data = @{}
        try {
            $x = [xml]$e.ToXml()
            foreach ($d in @($x.Event.EventData.Data)) { $data[[string]$d.Name] = [string]$d.'#text' }
        } catch { continue }
        $sid = ''
        if ([int]$e.Id -eq 4720) { $sid = [string]$data['TargetSid'] }
        elseif ([string]$data['TargetSid'] -eq 'S-1-5-32-544') { $sid = [string]$data['MemberSid'] }
        if ($sid) { $list.Add([pscustomobject]@{ Id = [int]$e.Id; Sid = $sid; Time = $e.TimeCreated }) }
    }
    [pscustomobject]@{ Readable = $true; Events = $list.ToArray() }
}

function Get-ScamRegistryValue {
    param([string]$Path, [string]$Name)
    $p = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($p -and $p.PSObject.Properties[$Name]) { return $p.PSObject.Properties[$Name].Value }
    $null
}

function Get-ScamRemoteSettingData {
    [CmdletBinding()]
    param()
    $toInt = { param($v) if ($null -eq $v) { $null } else { [int]$v } }
    $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
    [pscustomobject]@{
        DenyTs = & $toInt (Get-ScamRegistryValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' 'fDenyTSConnections')
        DenyTsPolicy = & $toInt (Get-ScamRegistryValue $pol 'fDenyTSConnections')
        AllowHelp = & $toInt (Get-ScamRegistryValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance' 'fAllowToGetHelp')
        AllowHelpPolicy = & $toInt (Get-ScamRegistryValue $pol 'fAllowToGetHelp')
        EditionId = [string](Get-ScamRegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'EditionID')
    }
}

function Get-ScamFirewallData {
    [CmdletBinding()]
    param()
    $rules = @(Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True -ErrorAction SilentlyContinue)
    if ($rules.Count -eq 0) { return }
    $apps = @{}
    foreach ($a in @(Get-NetFirewallApplicationFilter -All -ErrorAction SilentlyContinue)) { $apps[[string]$a.InstanceID] = [string]$a.Program }
    $ports = @{}
    foreach ($p in @(Get-NetFirewallPortFilter -All -ErrorAction SilentlyContinue)) { $ports[[string]$p.InstanceID] = @(@($p.LocalPort) | ForEach-Object { [string]$_ }) }
    foreach ($r in $rules) {
        $id = [string]$r.Name
        $prog = ''
        if ($apps.ContainsKey($id) -and $apps[$id] -and $apps[$id] -ne 'Any') { $prog = [Environment]::ExpandEnvironmentVariables($apps[$id]) }
        $lp = @()
        if ($ports.ContainsKey($id)) { $lp = @($ports[$id]) }
        [pscustomobject]@{ Name = $id; DisplayName = [string]$r.DisplayName; Group = [string]$r.Group; Program = $prog; LocalPorts = $lp }
    }
}

# Status and event time only: keys and protectors are never read (Ruling 13).
function Get-ScamBitLockerData {
    [CmdletBinding()]
    param([int]$Days = 30)
    $on = @()
    try {
        foreach ($v in @(Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -ErrorAction Stop)) {
            if ([int]$v.ProtectionStatus -eq 1) { $on += [string]$v.DriveLetter }
        }
    } catch { $on = @() }
    $evt = $null
    try {
        $first = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-BitLocker/BitLocker Management'; StartTime = (Get-Date).AddDays(-$Days) } -Oldest -MaxEvents 1 -ErrorAction Stop)
        if ($first.Count -gt 0) { $evt = [pscustomobject]@{ Id = [int]$first[0].Id; Time = $first[0].TimeCreated } }
    } catch { $evt = $null }
    [pscustomobject]@{ ProtectedDrives = $on; FirstEvent = $evt }
}

function Get-ScamLegalNoticeData {
    [CmdletBinding()]
    param()
    foreach ($loc in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System', 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon')) {
        foreach ($n in 'LegalNoticeCaption', 'LegalNoticeText') {
            $v = Get-ScamRegistryValue $loc $n
            if ($v) { [pscustomobject]@{ Location = $loc; Name = $n; Text = [string]$v } }
        }
    }
}

# Top level of each Desktop and Downloads folder; first 64 KB, read as ASCII and as UTF-16.
function Get-ScamSupportFileData {
    [CmdletBinding()]
    param([int]$MaxPerFolder = 500, [long]$MaxBytes = 1048576)
    foreach ($d in @(Get-RaUserFolder -Kind DesktopDownloads)) {
        $files = @(Get-ChildItem -LiteralPath $d -File -Force -ErrorAction SilentlyContinue |
            Where-Object { @('.url', '.lnk', '.txt', '.html', '.htm') -contains $_.Extension.ToLowerInvariant() } |
            Select-Object -First $MaxPerFolder)
        foreach ($f in $files) {
            $cloud = Test-ScamCloudOnly $f
            $text = ''
            if ($f.Length -le $MaxBytes -and -not $cloud) {
                try {
                    $bytes = [IO.File]::ReadAllBytes($f.FullName)
                    $n = [math]::Min($bytes.Length, 65536)
                    $text = [Text.Encoding]::ASCII.GetString($bytes, 0, $n) + ' ' + [Text.Encoding]::Unicode.GetString($bytes, 0, $n - ($n % 2))
                } catch { $text = '' }
            }
            [pscustomobject]@{ Path = $f.FullName; Name = $f.Name; Text = $text }
        }
    }
}

function Get-ScamBrowserPolicyData {
    [CmdletBinding()]
    param()
    $hives = @(@{ Root = 'HKLM:\SOFTWARE\Policies'; Scope = 'Machine' })
    foreach ($sid in @(Get-LoadedUserSid)) { $hives += @{ Root = "Registry::HKEY_USERS\$sid\Software\Policies"; Scope = "User:$sid" } }
    foreach ($h in $hives) {
        foreach ($b in @(@{ Key = 'Google\Chrome'; Name = 'Chrome' }, @{ Key = 'Microsoft\Edge'; Name = 'Edge' })) {
            $base = "$($h.Root)\$($b.Key)"
            $item = Get-Item -LiteralPath $base -ErrorAction SilentlyContinue
            if ($item) {
                foreach ($n in 'HomepageLocation', 'NewTabPageLocation', 'DefaultSearchProviderSearchURL') {
                    $v = $item.GetValue($n)
                    if ($v) { [pscustomobject]@{ Scope = $h.Scope; Browser = $b.Name; Name = $n; Value = [string]$v; Path = $base } }
                }
            }
            foreach ($sub in 'RestoreOnStartupURLs', 'ExtensionInstallForcelist') {
                $si = Get-Item -LiteralPath "$base\$sub" -ErrorAction SilentlyContinue
                if (-not $si) { continue }
                foreach ($vn in @($si.GetValueNames())) {
                    $v = $si.GetValue($vn)
                    if ($v) { [pscustomobject]@{ Scope = $h.Scope; Browser = $b.Name; Name = $sub; Value = [string]$v; Path = "$base\$sub" } }
                }
            }
        }
    }
}

function Get-ScamHostsPath {
    [CmdletBinding()]
    param()
    Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
}

function Get-ScamHostsData {
    [CmdletBinding()]
    param([long]$MaxBytes = 2097152)
    $p = Get-ScamHostsPath
    $f = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $f -or $f.Length -gt $MaxBytes -or (Test-ScamCloudOnly $f)) { return }
    [IO.File]::ReadAllLines($p, [Text.Encoding]::Default)
}

function Get-ScamProxyData {
    [CmdletBinding()]
    param()
    $domain = $false
    try { $domain = [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch { $domain = $false }
    $polSub = 'Software\Policies\Microsoft\Windows\CurrentVersion\Internet Settings'
    $ieSub = 'Software\Policies\Microsoft\Internet Explorer\Control Panel'
    # Only proxy-related policy VALUES count: stock Windows creates the Policies keys without them.
    $hasPolicy = {
        param([string]$Root)
        foreach ($n in 'ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL', 'AutoDetect', 'ProxySettingsPerUser') {
            if ($null -ne (Get-ScamRegistryValue "$Root\$polSub" $n)) { return $true }
        }
        foreach ($n in 'Proxy', 'Autoconfig') {
            if ((Get-ScamRegistryValue "$Root\$ieSub" $n) -eq 1) { return $true }
        }
        $false
    }
    $machinePolicy = [bool](& $hasPolicy 'HKLM:')
    $perUser = $null -ne (Get-ScamRegistryValue "HKLM:\$polSub" 'ProxySettingsPerUser')
    foreach ($sid in @(Get-LoadedUserSid)) {
        $k = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        $p = Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { $x.Value } else { $null } }
        $userPolicy = [bool](& $hasPolicy "Registry::HKEY_USERS\$sid")
        [pscustomobject]@{
            Sid = $sid; KeyPath = $k; ProxyEnable = (& $get 'ProxyEnable'); ProxyServer = [string](& $get 'ProxyServer'); AutoConfigURL = [string](& $get 'AutoConfigURL')
            PolicyPresent = ($machinePolicy -or $userPolicy); PerUserPolicy = $perUser; PartOfDomain = $domain
        }
    }
}

# Ruling 11: the embedded browser history Quick Assist leaves in each profile's Temp folder.
function Get-ScamQuickAssistData {
    [CmdletBinding()]
    param()
    foreach ($pr in @(Get-RaUserProfile)) {
        $p = Join-Path $pr.Path 'AppData\Local\Temp\QuickAssist\EBWebView\Default\History'
        $f = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if ($f) { [pscustomobject]@{ Sid = $pr.Sid; Path = $p; LastWrite = $f.LastWriteTime } }
    }
}

function Get-ScamMakerName {
    [CmdletBinding()]
    param()
    $m = ''
    try { $m = [string](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).Manufacturer } catch { $m = '' }
    $first = (($m.Trim()) -split '\s+')[0]
    if ($first.Length -ge 3) { return $first }
    ''
}

# ---- Rules ----

function Get-ScamRecentAdmin {
    [CmdletBinding()]
    param([int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    $enabled = @(@(Get-ScamAdminData) | Where-Object { $_ -and $_.Enabled })
    if ($enabled.Count -eq 0) { return }
    $ev = Get-ScamAccountEventData -Days $Days
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $interactive = ''
    $iu = Get-InteractiveUser
    if ($iu -and $iu.PSObject.Properties['Sid'] -and $iu.Sid) { $interactive = [string]$iu.Sid }
    foreach ($a in $enabled) {
        $why = @()
        foreach ($e in @(@($ev.Events) | Where-Object { $_ -and $_.Sid -eq $a.Sid })) {
            if ($e.Id -eq 4720) { $why += "created $($e.Time.ToString('yyyy-MM-dd HH:mm'))" }
            else { $why += "added to Administrators $($e.Time.ToString('yyyy-MM-dd HH:mm'))" }
        }
        if ($why.Count -eq 0 -and -not $ev.Readable -and $a.PasswordLastSet -is [datetime] -and $a.PasswordLastSet -ge $since -and $null -eq $a.LastLogon) {
            $why += "password set $($a.PasswordLastSet.ToString('yyyy-MM-dd')) and never signed in (the Security log could not be read)"
        }
        if ($why.Count -eq 0) { continue }
        # Ruling 32: accounts that are never offered.
        $notOffered = ''
        if ($a.Sid -match '-500$') { $notOffered = 'built-in Administrator' }
        elseif ($a.Sid -eq $me) { $notOffered = 'the account running this check' }
        elseif ($a.Sid -eq $interactive) { $notOffered = 'the signed-in user' }
        elseif ($enabled.Count -le 1) { $notOffered = 'the only enabled administrator' }
        $evidence = "Local administrator '$($a.Name)' ($($a.Sid)): $($why -join '; ')."
        $action = 'DisableAccount'
        if ($notOffered) { $action = ''; $evidence = "$evidence Not offered for disabling: $notOffered." }
        New-ScamSign -Rule 'recent-admin' -Category 'Accounts' -Severity 'Warn' -Title "Recently added administrator '$($a.Name)'" -Evidence $evidence -Action $action -Target $a.Sid
    }
}

function Get-ScamProp {
    param($Object, [string]$Name)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.PSObject.Properties[$Name].Value }
    $null
}

function Get-ScamRemoteSetting {
    [CmdletBinding()]
    param()
    $d = Get-ScamRemoteSettingData
    $isHome = [string]$d.EditionId -like 'Core*'
    # A policy value, when present, is authoritative over the plain setting.
    if (-not $isHome) {
        if ($null -ne $d.DenyTsPolicy) {
            if ($d.DenyTsPolicy -eq 0) {
                New-ScamSign -Rule 'rdp-policy' -Category 'Accounts' -Severity 'Warn' -Title 'Remote Desktop is turned on by a policy' -Evidence 'Policies\...\Terminal Services fDenyTSConnections = 0. Review the policy by hand.' -Target 'policy'
            }
        } elseif ($d.DenyTs -eq 0) {
            New-ScamSign -Rule 'rdp' -Category 'Accounts' -Severity 'Warn' -Title 'Remote Desktop is turned on' -Evidence 'Control\Terminal Server fDenyTSConnections = 0.' -Action 'DisableRdp' -Target 'rdp'
        }
    }
    if ($null -ne $d.AllowHelpPolicy) {
        if ($d.AllowHelpPolicy -eq 1) {
            New-ScamSign -Rule 'remote-assistance-policy' -Category 'Accounts' -Severity 'Info' -Title 'Remote Assistance is turned on by a policy' -Evidence 'Policies\...\Terminal Services fAllowToGetHelp = 1.' -Target 'policy'
        }
    } elseif ($d.AllowHelp -eq 1) {
        New-ScamSign -Rule 'remote-assistance' -Category 'Accounts' -Severity 'Info' -Title 'Remote Assistance is turned on' -Evidence 'Control\Remote Assistance fAllowToGetHelp = 1 (the Windows default on many PCs).' -Action 'DisableRemoteAssistance' -Target 'ra'
    }
}

function Get-ScamFirewallRule {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog)
    foreach ($r in @(Get-ScamFirewallData)) {
        if (-not $r -or [string]$r.Group -like '@*') { continue }
        $m = $null
        if ($r.Program) { $m = Find-RemoteToolMatch -Catalog $Catalog -FileName (Split-Path -Leaf ([string]$r.Program)) }
        # The shop tool is skipped only when its program is proven (Program Files\Kaseya, or a valid Kaseya signature); a look-alike is a remote tool.
        if ($m -and $m.Tool.Trusted) {
            $prog = [string]$r.Program
            $facts = Get-RaCachedFacts -Path $prog
            if ((Get-RaTrustVerdict -Tool $m.Tool -Facts $facts -Path $prog -TrustRoots @(Get-RaTrustRoot)) -eq 'Proven') { continue }
        }
        if ($m) {
            New-ScamSign -Rule 'firewall-rule' -Category 'Accounts' -Severity 'Warn' -Title "Firewall opening for $($m.Tool.Name)" -Evidence "Inbound allow rule '$($r.DisplayName)' ($($r.Name)) for $($r.Program)." -Action 'RemoveFirewallRule' -Target ([string]$r.Name)
            continue
        }
        $hit = @(@($r.LocalPorts) | Where-Object { [string]$_ -match '^\d+$' -and @($Catalog.Ports) -contains [int]$_ })
        if ($hit.Count -gt 0) {
            New-ScamSign -Rule 'firewall-port' -Category 'Accounts' -Severity 'Warn' -Title 'Firewall opening on a remote-control port' -Evidence "Inbound allow rule '$($r.DisplayName)' ($($r.Name)) on port(s) $($hit -join ', '). Report only." -Target ([string]$r.Name)
        }
    }
}

function Get-ScamBitLocker {
    [CmdletBinding()]
    param([int]$Days = 30)
    $d = Get-ScamBitLockerData -Days $Days
    if (@($d.ProtectedDrives).Count -eq 0 -or $null -eq $d.FirstEvent) { return }
    $evidence = ('BitLocker protection is on for {0}. Earliest BitLocker Management event in the last {1} days: id {2} at {3}. Ask the customer whether they turned it on, and with them confirm the recovery key is in their Microsoft account (aka.ms/myrecoverykey) before any restart into recovery or reset. Keys were not read.' -f (@($d.ProtectedDrives) -join ', '), $Days, $d.FirstEvent.Id, $d.FirstEvent.Time.ToString('yyyy-MM-dd HH:mm'))
    New-ScamSign -Rule 'bitlocker-recent' -Category 'LockOut' -Severity 'Warn' -Title 'BitLocker activity was logged recently' -Evidence $evidence -Target 'bitlocker' -ReportText 'If drive encryption was turned on without you knowing, someone may have tried to lock you out of your files. Keep your recovery key safe and ask us before restarting if you are unsure.'
}

function Get-ScamLegalNotice {
    [CmdletBinding()]
    param()
    foreach ($n in @(Get-ScamLegalNoticeData)) {
        if (-not $n -or -not (Test-ScamPhone ([string]$n.Text))) { continue }
        New-ScamSign -Rule 'legal-notice' -Category 'LockOut' -Severity 'Warn' -Title 'Sign-in message with a phone number' -Evidence "$($n.Location) $($n.Name): $($n.Text)" -Target "$($n.Location)\$($n.Name)" -ReportText 'The sign-in screen shows a message with a phone number. Do not call that number unless you know who added the message.'
    }
}

# Text of a support file ready to judge. Web pages: script and style blocks are removed, tags become spaces (a tel: link keeps its number as 1-xxx-xxx-xxxx), entities are decoded and whitespace is collapsed, so markup never counts as distance.
function ConvertTo-ScamFileText {
    param([string]$Name, [string]$Text)
    if ($Name -match '(?i)\.html?$') {
        $Text = [regex]::Replace($Text, '(?is)<(script|style)\b.*?</\1\s*>', ' ')
        $Text = [regex]::Replace($Text, '(?s)<[^>]*>', {
            param($m)
            $t = [regex]::Match($m.Value, '(?i)href\s*=\s*["'']?tel:\+?1?[\-. ]?(\d{3})[\-. ]?(\d{3})[\-. ]?(\d{4})(?!\d)')
            if ($t.Success) { return " 1-$($t.Groups[1].Value)-$($t.Groups[2].Value)-$($t.Groups[3].Value) " }
            ' '
        })
        $Text = [System.Net.WebUtility]::HtmlDecode($Text)
    }
    ([regex]::Replace($Text, '[\s\x00]+', ' ')).Trim()
}

# A STRONG support word within 100 characters either side of a phone number, or in the file name. Returns { Keyword; Phone; Snippet } or $null.
function Find-ScamSupportSnippet {
    param([AllowEmptyString()][string]$Text, [string]$Name = '', [int]$MaxGap = 100)
    if (-not $Text) { return $null }
    $reach = 20   # longer than the longest strong word, so a word at the window edge is seen whole
    $nameWord = [regex]::Match($Name, $script:StrongWordPattern)
    foreach ($p in @(Get-ScamPhoneMatch -Text $Text | Select-Object -First 200)) {
        if ($nameWord.Success) {
            $snip = $Text.Substring([math]::Max(0, $p.Index - 50), [math]::Min($Text.Length - [math]::Max(0, $p.Index - 50), 120)).Trim()
            return [pscustomobject]@{ Keyword = $nameWord.Value; Phone = $p.Value; Snippet = "$Name $snip" }
        }
        $ws = [math]::Max(0, $p.Index - $MaxGap - $reach)
        $we = [math]::Min($Text.Length, $p.Index + $p.Length + $MaxGap + $reach)
        $best = $null
        foreach ($k in [regex]::Matches($Text.Substring($ws, $we - $ws), $script:StrongWordPattern)) {
            $ki = $ws + $k.Index
            if ($ki -ge ($p.Index + $p.Length)) { $g = $ki - ($p.Index + $p.Length) }
            elseif (($ki + $k.Length) -le $p.Index) { $g = $p.Index - ($ki + $k.Length) }
            else { $g = 0 }
            if ($g -le $MaxGap -and ($null -eq $best -or $ki -lt $best.Index)) { $best = @{ Index = $ki; Length = $k.Length; Value = $k.Value } }
        }
        if ($null -eq $best) { continue }
        $start = [math]::Min($best.Index, $p.Index)
        $end = [math]::Max($best.Index + $best.Length, $p.Index + $p.Length)
        if (($end - $start) -gt 120) { $start = $end - 120 }
        return [pscustomobject]@{ Keyword = $best.Value; Phone = $p.Value; Snippet = $Text.Substring($start, $end - $start).Trim() }
    }
    $null
}

function Get-ScamSupportFile {
    [CmdletBinding()]
    param()
    foreach ($f in @(Get-ScamSupportFileData)) {
        if (-not $f) { continue }
        $hit = Find-ScamSupportSnippet -Text (ConvertTo-ScamFileText -Name ([string]$f.Name) -Text ([string]$f.Text)) -Name ([string]$f.Name)
        if (-not $hit) { continue }
        New-ScamSign -Rule 'support-file' -Category 'FakeSupport' -Severity 'Warn' -Title "Possible fake support file '$($f.Name)'" -Evidence "$($f.Path) mentions '$($hit.Keyword)' near the phone number $($hit.Phone): '$($hit.Snippet)'" -Action 'QuarantineFile' -Target ([string]$f.Path)
    }
}

# Host name and path tokens of a URL (or of plain text when it is not a URL).
function Get-ScamUrlParts {
    param([string]$Value)
    $u = $null
    $v = $Value.Trim()
    if ($v -notmatch '^[a-z][a-z0-9+.\-]*://') { $v = "http://$v" }
    try { $u = [Uri]$v } catch { $u = $null }
    if ($null -eq $u -or -not $u.Host) { return [pscustomobject]@{ Host = ''; Tokens = @(($Value.ToLowerInvariant() -split '[^a-z0-9]+') | Where-Object { $_ }) } }
    $h = $u.Host.ToLowerInvariant()
    $tokens = @((($h + ' ' + $u.AbsolutePath.ToLowerInvariant()) -split '[^a-z0-9]+') | Where-Object { $_ })
    [pscustomobject]@{ Host = $h; Tokens = $tokens }
}

function Test-ScamFirstParty {
    param([string]$HostName)
    foreach ($d in 'microsoft.com', 'google.com', 'bing.com', 'msn.com') {
        if ($HostName -eq $d -or $HostName.EndsWith(".$d")) { return $true }
    }
    $false
}

# True when whole words of a host and path look like fake tech support. 'help' needs a companion word; 'tech' alone is not enough.
function Test-ScamSupportTokens {
    param([string[]]$Tokens)
    $t = @($Tokens)
    foreach ($w in 'support', 'helpdesk', 'techsupport', 'alert', 'virus', 'warning') { if ($t -contains $w) { return $true } }
    if (($t -contains 'help') -and ($t -contains 'desk')) { return $true }
    if (($t -contains 'tech') -and ($t -contains 'support')) { return $true }
    if (($t -contains 'help') -and (@($t | Where-Object { $_ -in 'windows', 'microsoft', 'pc', 'computer', 'fix' }).Count -gt 0)) { return $true }
    $false
}

function Get-ScamBrowserPolicy {
    [CmdletBinding()]
    param()
    $official = 'edge.microsoft.com', 'clients2.google.com'
    foreach ($p in @(Get-ScamBrowserPolicyData)) {
        if (-not $p) { continue }
        $value = [string]$p.Value
        $warn = $false
        if ([string]$p.Name -eq 'ExtensionInstallForcelist') {
            # id;update-url. The official store hosts are ignored; any other host is graded.
            $url = ''
            if ($value -match ';(.+)$') { $url = $Matches[1].Trim() }
            if ($url) {
                $parts = Get-ScamUrlParts $url
                if ($official -notcontains $parts.Host -and -not (Test-ScamFirstParty $parts.Host)) {
                    $warn = (Test-ScamSupportTokens $parts.Tokens) -or (Test-ScamPhone $url)
                }
            }
        } else {
            $parts = Get-ScamUrlParts $value
            if ($parts.Host -and (Test-ScamFirstParty $parts.Host)) { $warn = $false }
            else { $warn = (Test-ScamSupportTokens $parts.Tokens) -or (Test-ScamPhone $value) }
        }
        $sev = 'Info'
        $text = ''
        if ($warn) {
            $sev = 'Warn'
            $text = 'Your web browser has a start page, search setting or add-on that was forced by a setting. Have it reviewed if you did not set it up.'
        }
        New-ScamSign -Rule 'browser-policy' -Category 'FakeSupport' -Severity $sev -Title "$($p.Browser) policy $($p.Name)" -Evidence "$($p.Path) ($($p.Scope)): $($p.Name) = $value. Report only." -Target "$($p.Path)|$($p.Name)|$value" -ReportText $text
    }
}

# Security and update names (whole labels, or a known suffix). Bank names: known bank labels only, never a substring.
$script:SecurityLabels = 'windowsupdate', 'defender', 'windowsdefender', 'smartscreen', 'mcafee', 'norton', 'symantec', 'avast', 'avg', 'kaspersky', 'eset', 'bitdefender', 'malwarebytes', 'sophos', 'trendmicro', 'webroot'
$script:SecuritySuffixes = 'update.microsoft.com', 'download.microsoft.com', 'windowsupdate.com', 'delivery.mp.microsoft.com', 'definitionupdates.microsoft.com', 'wdcp.microsoft.com', 'wd.microsoft.com', 'smartscreen.microsoft.com'
$script:BankLabels = 'chase', 'wellsfargo', 'bankofamerica', 'citibank', 'capitalone', 'usbank', 'pnc', 'hsbc', 'barclays', 'lloyds', 'natwest', 'paypal'
$script:BrandLabels = 'microsoft', 'windows', 'windowsupdate', 'live', 'office', 'office365', 'outlook', 'msn', 'bing', 'apple', 'icloud', 'google', 'gmail', 'amazon', 'paypal'

function Test-ScamHostName {
    param([string]$Name, [string[]]$Labels, [string[]]$Suffixes = @())
    $n = $Name.ToLowerInvariant().TrimEnd('.')
    foreach ($s in $Suffixes) { if ($n -eq $s -or $n.EndsWith(".$s")) { return $true } }
    foreach ($l in ($n -split '\.')) { if ($Labels -contains $l) { return $true } }
    $false
}

function Get-ScamHostsEntry {
    [CmdletBinding()]
    param([int]$MaxSigns = 20)
    $skipNames = 'localhost', 'localhost.localdomain', 'broadcasthost', 'local', 'ip6-localhost', 'ip6-loopback'
    $signs = New-Object System.Collections.Generic.List[object]
    foreach ($line in @(Get-ScamHostsData)) {
        $t = ([string]$line).Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $parts = @((($t -split '#', 2)[0]).Trim() -split '\s+' | Where-Object { $_ })
        if ($parts.Count -lt 2) { continue }
        $ip = $parts[0]
        $names = @($parts[1..($parts.Count - 1)] | Where-Object { $skipNames -notcontains $_.ToLowerInvariant() -and $_ -match '\.' -and $_ -notmatch '(?i)\.(local|home|lan|localdomain|internal|localhost|test|corp)$' })
        if ($names.Count -eq 0) { continue }
        $blocking = ($ip -match '^(0\.0\.0\.0|127\.\d+\.\d+\.\d+|::1?)$')
        $sec = @($names | Where-Object { Test-ScamHostName -Name $_ -Labels $script:SecurityLabels -Suffixes $script:SecuritySuffixes })
        $bank = @($names | Where-Object { (Test-ScamHostName -Name $_ -Labels (@($script:BankLabels) + @($script:BrandLabels))) -or ($_.ToLowerInvariant().TrimEnd('.').EndsWith('microsoftonline.com')) })
        $warn = ($sec.Count -gt 0) -or ((-not $blocking) -and ($bank.Count -gt 0))
        if ($warn) {
            $kind = 'redirects'
            if ($blocking) { $kind = 'blocks' }
            $signs.Add((New-ScamSign -Rule 'hosts' -Category 'FakeSupport' -Severity 'Warn' -Title "Hosts file $kind $(@($sec + $bank) -join ', ')" -Evidence "hosts line: $t" -Action 'RemoveHostsEntry' -Target $t))
        } else {
            $kind = 'redirects'
            if ($blocking) { $kind = 'blocks' }
            $signs.Add((New-ScamSign -Rule 'hosts' -Category 'FakeSupport' -Severity 'Info' -Title "Hosts file $kind $($names -join ', ')" -Evidence "hosts line: $t. Report only." -Target $t))
        }
    }
    $ordered = @(@($signs | Where-Object { $_.Severity -eq 'Warn' }) + @($signs | Where-Object { $_.Severity -eq 'Info' }))
    $ordered | Select-Object -First $MaxSigns
    if ($ordered.Count -gt $MaxSigns) {
        $more = $ordered.Count - $MaxSigns
        New-ScamSign -Rule 'hosts' -Category 'FakeSupport' -Severity 'Info' -Title "$more more hosts entries not listed" -Evidence "$more more hosts entries were found; open the hosts file to see them." -Target 'more'
    }
}

function Get-ScamProxy {
    [CmdletBinding()]
    param()
    foreach ($p in @(Get-ScamProxyData)) {
        if (-not $p) { continue }
        $parts = @()
        if ($p.ProxyEnable -eq 1 -and $p.ProxyServer) { $parts += "manual proxy $($p.ProxyServer)" }
        if ($p.AutoConfigURL) { $parts += "proxy script $($p.AutoConfigURL)" }
        if ($parts.Count -eq 0) { continue }
        # Policy, per-machine proxy or a domain: usually a work network, so never offered for removal.
        $managed = @()
        if (Get-ScamProp $p 'PolicyPresent') { $managed += 'a proxy policy is set' }
        if (Get-ScamProp $p 'PerUserPolicy') { $managed += 'ProxySettingsPerUser is set' }
        if (Get-ScamProp $p 'PartOfDomain') { $managed += 'the PC is joined to a domain' }
        if ($managed.Count -gt 0) {
            New-ScamSign -Rule 'proxy' -Category 'FakeSupport' -Severity 'Info' -Title 'Web proxy is set' -Evidence "User $($p.Sid): $($parts -join '; '). Probably set by policy or work network ($($managed -join '; ')). Report only." -Target ([string]$p.KeyPath)
            continue
        }
        New-ScamSign -Rule 'proxy' -Category 'FakeSupport' -Severity 'Warn' -Title 'Web proxy is set' -Evidence "User $($p.Sid): $($parts -join '; ')." -Action 'RemoveProxy' -Target ([string]$p.KeyPath)
    }
}

function Get-ScamRecentInstall {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    $good = @($Catalog.KnownGoodSigners)
    # The shop tool's signer (Kaseya*) is known good here, so its helpers are not 'recent-install'.
    foreach ($t in @($Catalog.Tools | Where-Object { $_ -and $_.Trusted })) { $good += @($t.Signers) }
    $maker = Get-ScamMakerName
    if ($maker) { $good += "$maker*" }
    # '' when the program looks fine, else the reason it is flagged.
    $check = { param([string]$Exe, [string]$Publisher)
        $f = $null
        if ($Exe) { $f = Get-RaCachedFacts -Path $Exe }
        if ($f) {
            if ([string]$f.SignatureStatus -ne 'Valid') { return "not validly signed ($($f.SignatureStatus))" }
            if (-not (Test-RaLike ([string]$f.Signer) $good)) { return "signed by '$($f.Signer)', not a known publisher" }
            return ''
        }
        if ($Publisher -and (Test-RaLike $Publisher $good)) { return '' }
        if ($Publisher) { return "publisher '$Publisher' is not a known publisher (no program file to check)" }
        'no publisher and no program file to check'
    }
    foreach ($e in @(Get-ArpEntry -AllUsers)) {
        if (-not $e) { continue }
        $d = ConvertTo-ScamDate ([string]$e.InstallDate)
        if ($null -eq $d -or $d -lt $since) { continue }
        if (Find-RemoteToolMatch -Catalog $Catalog -DisplayName ([string]$e.DisplayName) -Publisher ([string]$e.Publisher)) { continue }
        $exe = ''
        $icon = (([string]$e.DisplayIcon) -replace ',\s*-?\d+\s*$', '').Trim().Trim('"')
        if ($icon -like '*.exe' -and (Test-Path -LiteralPath $icon -PathType Leaf)) { $exe = $icon }
        $why = & $check $exe ([string]$e.Publisher)
        if ($why) { New-ScamSign -Rule 'recent-install' -Category 'RecentInstall' -Severity 'Warn' -Title "Recently installed: $($e.DisplayName)" -Evidence "Installed $($d.ToString('yyyy-MM-dd')); $why." -Target "arp|$($e.KeyPath)" }
    }
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    foreach ($s in @(Get-RaService)) {
        if (-not $s) { continue }
        $p = [string]$s.Path
        if (-not $p -or $p.StartsWith($sysRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
        $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if (-not $item -or $item.CreationTime -lt $since) { continue }
        if (Find-RemoteToolMatch -Catalog $Catalog -ServiceName ([string]$s.Name) -ServiceDisplayName ([string]$s.DisplayName) -FileName $item.Name) { continue }
        $why = & $check $p ''
        if ($why) { New-ScamSign -Rule 'recent-install' -Category 'RecentInstall' -Severity 'Warn' -Title "Recently added service: $($s.DisplayName) ($($s.Name))" -Evidence "$p created $($item.CreationTime.ToString('yyyy-MM-dd')); $why." -Target "svc|$($s.Name)" }
    }
    foreach ($t in @(Get-RaScheduledTask)) {
        if (-not $t -or [string]$t.TaskPath -like '\Microsoft\*') { continue }
        $d = ConvertTo-ScamDate ([string]$t.Date)
        if ($null -eq $d -or $d -lt $since) { continue }
        $exe = [string]$t.Exe
        if ($exe -and (Find-RemoteToolMatch -Catalog $Catalog -FileName (Split-Path -Leaf $exe))) { continue }
        $why = & $check $exe ''
        if ($why) { New-ScamSign -Rule 'recent-install' -Category 'RecentInstall' -Severity 'Warn' -Title "Recently added scheduled task: $($t.Name)" -Evidence "Registered $($d.ToString('yyyy-MM-dd')), runs '$exe'; $why." -Target "task|$($t.Name)" }
    }
}

function Get-ScamQuickAssist {
    [CmdletBinding()]
    param([int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    foreach ($q in @(Get-ScamQuickAssistData)) {
        if (-not $q -or -not ($q.LastWrite -is [datetime]) -or $q.LastWrite -lt $since) { continue }
        New-ScamSign -Rule 'quick-assist' -Category 'FakeSupport' -Severity 'Warn' -Title 'Quick Assist was used recently' -Evidence "Quick Assist session evidence for user $($q.Sid), last at $($q.LastWrite.ToString('yyyy-MM-dd HH:mm')) ($($q.Path)). A missing file would not prove it was unused." -Target ([string]$q.Path) -ReportText 'Quick Assist, the remote help tool built into Windows, was used on this computer recently. If you did not expect this, someone may have been able to see or control this computer.'
    }
}

function Get-ScamSign {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [int]$Days = 30)
    $rules = @(
        @{ Name = 'recent-admin'; Run = { Get-ScamRecentAdmin -Days $Days } },
        @{ Name = 'remote-settings'; Run = { Get-ScamRemoteSetting } },
        @{ Name = 'firewall'; Run = { Get-ScamFirewallRule -Catalog $Catalog } },
        @{ Name = 'bitlocker'; Run = { Get-ScamBitLocker -Days $Days } },
        @{ Name = 'legal-notice'; Run = { Get-ScamLegalNotice } },
        @{ Name = 'support-file'; Run = { Get-ScamSupportFile } },
        @{ Name = 'browser-policy'; Run = { Get-ScamBrowserPolicy } },
        @{ Name = 'hosts'; Run = { Get-ScamHostsEntry } },
        @{ Name = 'proxy'; Run = { Get-ScamProxy } },
        @{ Name = 'recent-install'; Run = { Get-ScamRecentInstall -Catalog $Catalog -Days $Days } },
        @{ Name = 'quick-assist'; Run = { Get-ScamQuickAssist -Days $Days } }
    )
    $seen = @{}
    foreach ($r in $rules) {
        $out = @()
        try { $out = @(& $r.Run) }
        catch { $out = @(New-ScamSign -Rule 'check-error' -Category 'Info' -Severity 'Info' -Title "Check '$($r.Name)' could not run" -Evidence $_.Exception.Message -Target $r.Name) }
        foreach ($s in $out) {
            if (-not $s -or $seen.ContainsKey([string]$s.Key)) { continue }
            $seen[[string]$s.Key] = $true
            $s
        }
    }
}

# Recently installed programs are a weak sign: they never raise the red banner on their own.
function Format-ScamBanner {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Tools = @(), [AllowEmptyCollection()][object[]]$Signs = @())
    $flagged = @(@($Tools) | Where-Object { $_ -and -not $_.Trusted })
    $warn = @(@($Signs) | Where-Object { $_ -and $_.Severity -eq 'Warn' -and $_.Rule -ne 'recent-install' })
    $recent = @(@($Signs) | Where-Object { $_ -and $_.Severity -eq 'Warn' -and $_.Rule -eq 'recent-install' })
    $recentLines = {
        if ($recent.Count -gt 0) {
            '  Recently installed programs to look at:'
            foreach ($s in $recent) { "      $($s.Title)" }
        }
    }
    if (($flagged.Count + $warn.Count) -eq 0) {
        & $recentLines
        return
    }
    $bar = '=' * 72
    $bar
    '  POSSIBLE SCAM / REMOTE ACCESS'
    $bar
    foreach ($t in $flagged) {
        "  Remote-control program: $(Format-RemoteAccessTool -Tool $t)"
        foreach ($e in @(@($t.Evidence) | Select-Object -First 3)) { "      $e" }
    }
    foreach ($s in $warn) {
        "  Check this: $($s.Title)"
        "      $($s.Evidence)"
    }
    & $recentLines
    foreach ($s in @(@($Signs) | Where-Object { $_ -and $_.Severity -eq 'Info' })) { "  Note: $($s.Title)" }
    foreach ($t in @(@($Tools) | Where-Object { $_ -and $_.Trusted })) { "  Shop tool (left in place): $($t.Name)" }
    if ($flagged.Count -gt 0) { '  Recommended: Security.RemoteAccess (remove the programs you tick, one at a time).' }
    if ($warn.Count -gt 0) { '  Recommended: Security.ScamCheck (undo the changes you tick, one at a time).' }
    $bar
}

# Log record for the session action log: rule ids and counts only. Sign keys and evidence carry paths, SIDs and settings, so they never go in it.
function New-ScamScanLogRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Scan)
    $signs = @(@($Scan.Signs) | Where-Object { $_ })
    @{
        type = 'scam-scan'
        alert = [bool]$Scan.Alert
        tools = @(@($Scan.Tools) | Where-Object { $_ } | ForEach-Object { [string]$_.Id })
        signs = @($signs | ForEach-Object { [string]$_.Rule })
        signCount = $signs.Count
        warnCount = @($signs | Where-Object { $_.Severity -eq 'Warn' }).Count
    }
}

function Invoke-ScamScan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, $Catalog = $null, [int]$Days = 30)
    if ($null -eq $Catalog) { $Catalog = Read-RemoteToolCatalog }
    $toolError = $null
    $tools = @()
    try { $tools = @(Get-RemoteAccessTool -Catalog $Catalog) }
    catch { $toolError = New-ScamSign -Rule 'check-error' -Category 'Info' -Severity 'Info' -Title "Check 'remote-tools' could not run" -Evidence $_.Exception.Message -Target 'remote-tools' }
    $signs = @(Get-ScamSign -Catalog $Catalog -Days $Days)
    if ($toolError) { $signs = @($toolError) + $signs }
    $flagged = @($tools | Where-Object { -not $_.Trusted })
    $warn = @($signs | Where-Object { $_.Severity -eq 'Warn' })
    $alertWarn = @($warn | Where-Object { $_.Rule -ne 'recent-install' })
    $keys = @()
    foreach ($k in @(@($flagged | ForEach-Object { "scam-remote-$($_.Id)" }) + @($warn | ForEach-Object { "scam-sign-$($_.Rule)" }))) { if ($keys -notcontains $k) { $keys += $k } }
    $doc = [ordered]@{
        at = (Get-Date).ToString('o')
        tools = @($tools | ForEach-Object { [ordered]@{ id = $_.Id; name = $_.Name; trusted = [bool]$_.Trusted; kinds = @($_.Kinds); installDate = $_.InstallDate; running = [bool]$_.Running; signer = $_.Signer; evidence = @($_.Evidence) } })
        signs = @($signs | ForEach-Object { [ordered]@{ key = $_.Key; rule = $_.Rule; category = $_.Category; severity = $_.Severity; title = $_.Title; evidence = $_.Evidence; action = $_.Action; reportText = $_.ReportText; doneText = $_.DoneText } })
    }
    $utf8 = New-Object Text.UTF8Encoding $false
    [IO.File]::WriteAllText((Join-Path $SessionDirectory 'scam-scan.json'), (ConvertTo-Json -InputObject $doc -Depth 6), $utf8)
    # Technician report (Ruling 36).
    $md = New-Object System.Collections.Generic.List[string]
    $md.Add('# Remote access and scam check')
    $md.Add('')
    $md.Add("Scanned: $($doc.at)")
    $md.Add('')
    $md.Add('## Remote-control programs')
    if ($tools.Count -eq 0) { $md.Add('- None found.') }
    foreach ($t in $tools) {
        $tag = ''
        if ($t.Trusted) { $tag = ' [shop tool, not offered for removal]' }
        $md.Add("- $(Format-RemoteAccessTool -Tool $t)$tag")
        foreach ($e in @($t.Evidence)) { $md.Add("  - $e") }
    }
    $md.Add('')
    $md.Add('## Signs to check (none of these is proof on its own)')
    if ($signs.Count -eq 0) { $md.Add('- None found.') }
    foreach ($s in $signs) {
        $act = 'Report only'
        if ($s.Action) { $act = "Offered: $($s.Action)" }
        $md.Add("- [$($s.Severity)] $($s.Title) ($act)")
        $md.Add("  - $($s.Evidence)")
    }
    [IO.File]::WriteAllText((Join-Path $SessionDirectory 'scam-check.md'), (($md.ToArray()) -join "`n"), $utf8)
    [pscustomobject]@{
        Tools = $tools; Signs = $signs; Alert = (($flagged.Count + $alertWarn.Count) -gt 0)
        FindingKeys = $keys; Banner = @(Format-ScamBanner -Tools $tools -Signs $signs)
    }
}

# ---- ScamCheck actions (change the PC; each one ticked on its own) ----

function Get-ScamSnapshotItem {
    [CmdletBinding()]
    param()
    $items = @(
        @{ Type = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'; Value = 'fDenyTSConnections' },
        @{ Type = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance'; Value = 'fAllowToGetHelp' }
    )
    foreach ($sid in @(Get-LoadedUserSid)) {
        $k = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        $items += @{ Type = 'Registry'; Path = $k; Value = 'ProxyEnable' }
        $items += @{ Type = 'Registry'; Path = $k; Value = 'AutoConfigURL' }
    }
    $items += @{ Type = 'File'; Path = (Get-ScamHostsPath) }
    $items
}

function Read-ScamCheckState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    $st = @{ asked = $false; unattended = $false; items = @{} }
    $p = Join-Path $SessionDirectory 'scam-check.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $st.asked = [bool](Get-ScamProp $doc 'asked')
    $st.unattended = [bool](Get-ScamProp $doc 'unattended')
    $items = Get-ScamProp $doc 'items'
    if ($items) {
        foreach ($q in $items.PSObject.Properties) {
            $rec = @{}
            foreach ($f in 'rule', 'title', 'action', 'decision', 'outcome', 'runOutcome', 'text', 'doneText', 'reportText') { $rec[$f] = [string](Get-ScamProp $q.Value $f) }
            $st.items[$q.Name] = $rec
        }
    }
    $st
}

function Save-ScamCheckState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $doc = [ordered]@{ asked = [bool]$State.asked; unattended = [bool]$State.unattended; items = $State.items }
    $p = Join-Path $SessionDirectory 'scam-check.json'
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
    try { Move-Item -LiteralPath "$p.tmp" -Destination $p -Force -ErrorAction Stop }
    catch {
        try { [IO.File]::Delete("$p.tmp") } catch { $null = $_ }
        throw
    }
}

function Get-ScamActionQuestion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Sign)
    $what = switch ([string]$Sign.Action) {
        'DisableAccount' { 'Disable this account (it is not deleted and can be turned back on)' }
        'DisableRdp' { 'Turn off Remote Desktop' }
        'DisableRemoteAssistance' { 'Turn off Remote Assistance' }
        'RemoveProxy' { 'Turn off this proxy setting' }
        'RemoveHostsEntry' { 'Comment out this hosts-file line' }
        'QuarantineFile' { 'Move this file to quarantine (it is not deleted)' }
        'RemoveFirewallRule' { 'Remove this firewall rule (its settings are saved first)' }
        default { "Apply $($Sign.Action)" }
    }
    "$($Sign.Title). $($Sign.Evidence) ${what}?"
}

# Read-only: the SID of the account running the kit (separate so tests never read the real one).
function Get-ScamCurrentSid {
    [CmdletBinding()]
    param()
    [string][Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

# Ruling 32, enforced again right before acting (the live Administrators group is re-read): throws when the account must not be disabled.
function Assert-ScamAccountDisableSafe {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Sid)
    if ($Sid -match '-500$') { throw 'Not disabled: this is the built-in Administrator account.' }
    if ($Sid -eq (Get-ScamCurrentSid)) { throw 'Not disabled: this is the account running this check.' }
    $iu = Get-InteractiveUser
    if ($iu -and $iu.PSObject.Properties['Sid'] -and $iu.Sid -and [string]$iu.Sid -eq $Sid) { throw 'Not disabled: this is the signed-in user.' }
    $enabled = $null
    try { $enabled = @(@(Get-ScamAdminData) | Where-Object { $_ -and $_.Enabled }) }
    catch { throw "Not disabled: the Administrators group could not be checked ($($_.Exception.Message))." }
    if (@($enabled | Where-Object { [string]$_.Sid -eq $Sid }).Count -eq 0) { throw 'Not disabled: the account is not an enabled administrator any more.' }
    if ($enabled.Count -le 1) { throw 'Not disabled: this is the only enabled administrator.' }
}

# Ruling 30: every exact occurrence of the line is kept, commented out, in the file's own encoding and line endings.
# The file is backed up to the session quarantine first and replaced atomically (tmp + move).
function Disable-ScamHostsLine {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Line, [string]$SessionDirectory = '')
    $fi = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($fi.Length -gt 2097152) { throw 'The hosts file is too large to edit safely.' }
    $sr = New-Object IO.StreamReader($Path, [Text.Encoding]::Default, $true)
    $text = ''
    $enc = $null
    try { $text = $sr.ReadToEnd(); $enc = $sr.CurrentEncoding } finally { $sr.Dispose() }
    $stamp = (Get-Date).ToString('yyyy-MM-dd')
    $changed = 0
    $sb = New-Object Text.StringBuilder
    foreach ($seg in [regex]::Split($text, '(\r\n|\n|\r)')) {
        if ($seg -match '^(\r\n|\n|\r)$') { [void]$sb.Append($seg); continue }
        if ($seg.Trim() -eq $Line) { $changed++; [void]$sb.Append("# Disabled $stamp (possible scam redirect): $($seg.Trim())") }
        else { [void]$sb.Append($seg) }
    }
    if ($changed -eq 0) { throw "The hosts entry was not found (it may have changed): $Line" }
    if ($SessionDirectory) {
        $q = Join-Path $SessionDirectory 'quarantine'
        New-Item -ItemType Directory -Path $q -Force | Out-Null
        Copy-Item -LiteralPath $Path -Destination (Join-Path $q ('hosts-{0}.bak' -f (Get-Date).ToString('yyyyMMddHHmmssfff'))) -ErrorAction Stop
    }
    $bytes = @($enc.GetPreamble()) + @($enc.GetBytes($sb.ToString()))
    $tmp = "$Path.tmp"
    $attrs = $fi.Attributes
    [IO.File]::WriteAllBytes($tmp, [byte[]]$bytes)
    try {
        # A read-only hosts file blocks the replace: clear the flag for the move, then put the original attributes back.
        if ([int]($attrs -band [IO.FileAttributes]::ReadOnly) -ne 0) { [IO.File]::SetAttributes($Path, ($attrs -band (-bnot [IO.FileAttributes]::ReadOnly))) }
        Move-Item -LiteralPath $tmp -Destination $Path -Force -ErrorAction Stop
        [IO.File]::SetAttributes($Path, $attrs)
    } catch {
        try { [IO.File]::Delete($tmp) } catch { $null = $_ }
        try { if (Test-Path -LiteralPath $Path -PathType Leaf) { [IO.File]::SetAttributes($Path, $attrs) } } catch { $null = $_ }
        throw
    }
}

# Read-only: the rule's settings, as saved before removal. Separate so tests never need the CIM-typed filter cmdlets.
function Get-ScamFirewallRuleDetail {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)
    $rule = Get-NetFirewallRule -Name $Name -ErrorAction Stop
    $prog = ''
    try { $prog = [string](@($rule | Get-NetFirewallApplicationFilter -ErrorAction Stop)[0].Program) } catch { $prog = '' }
    $ports = ''
    $remPorts = ''
    $proto = ''
    $remAddr = ''
    try {
        $pf = @($rule | Get-NetFirewallPortFilter -ErrorAction Stop)[0]
        $ports = (@($pf.LocalPort) -join ','); $remPorts = (@($pf.RemotePort) -join ','); $proto = [string]$pf.Protocol
    } catch { $null = $_ }
    try { $remAddr = (@(@($rule | Get-NetFirewallAddressFilter -ErrorAction Stop)[0].RemoteAddress) -join ',') } catch { $remAddr = '' }
    [pscustomobject]@{
        Name = [string](Get-ScamProp $rule 'Name'); DisplayName = [string]$rule.DisplayName; Direction = [string]$rule.Direction; Action = [string]$rule.Action; Profile = [string]$rule.Profile
        Enabled = [string](Get-ScamProp $rule 'Enabled'); Group = [string](Get-ScamProp $rule 'Group'); Description = [string](Get-ScamProp $rule 'Description')
        Program = $prog; Protocol = $proto; LocalPorts = $ports; RemotePorts = $remPorts; RemoteAddress = $remAddr
    }
}

# Ruling 31: the rule's settings are saved before it is removed, so it can be re-created by hand. Only the exact named rule.
function Remove-ScamFirewallRule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$SessionDirectory)
    if ($Name -match '[\*\?\[\]]') { throw "Not removed: the rule name contains a wildcard character ($Name)." }
    $rule = Get-ScamFirewallRuleDetail -Name $Name
    if ([string]$rule.Name -ne $Name) { throw "Not removed: the rule found is not the one named $Name." }
    $dir = Join-Path $SessionDirectory 'quarantine'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $file = Join-Path $dir 'firewall-rules.json'
    $list = @()
    if (Test-Path -LiteralPath $file -PathType Leaf) {
        try { $list = @([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ }) }
        catch {
            # Keep the unreadable file for the technician instead of overwriting it.
            Move-Item -LiteralPath $file -Destination (Join-Path $dir ('firewall-rules.corrupt-{0}.json' -f (Get-Date).ToString('yyyyMMddHHmmss'))) -Force -ErrorAction Stop
            $list = @()
        }
    }
    $rec = [ordered]@{ name = $Name; removedAt = (Get-Date).ToString('o') }
    foreach ($pr in $rule.PSObject.Properties) {
        if ($pr.Name -eq 'Name') { continue }
        $rec[($pr.Name.Substring(0, 1).ToLowerInvariant() + $pr.Name.Substring(1))] = $pr.Value
    }
    $list += [pscustomobject]$rec
    [IO.File]::WriteAllText("$file.tmp", (ConvertTo-Json -InputObject @($list) -Depth 4), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath "$file.tmp" -Destination $file -Force -ErrorAction Stop
    Remove-NetFirewallRule -Name $Name -ErrorAction Stop
}

function Invoke-ScamAction {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Sign, [Parameter(Mandatory)][string]$SessionDirectory)
    $target = [string]$Sign.Target
    switch ([string]$Sign.Action) {
        'DisableAccount' {
            Assert-ScamAccountDisableSafe -Sid $target
            Disable-LocalUser -SID $target -ErrorAction Stop
        }
        'DisableRdp' {
            $d = Get-ScamRemoteSettingData
            if ($null -ne $d.DenyTsPolicy) { throw 'Not changed: a policy controls Remote Desktop. Review the policy by hand.' }
            New-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -Value 1 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
        }
        'DisableRemoteAssistance' {
            $d = Get-ScamRemoteSettingData
            if ($null -ne $d.AllowHelpPolicy) { throw 'Not changed: a policy controls Remote Assistance. Review the policy by hand.' }
            New-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance' -Name 'fAllowToGetHelp' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
        }
        'RemoveProxy' {
            if ($target -notmatch '(?i)^Registry::HKEY_USERS\\S-1-(5-21|12-1)-[\d-]+\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings$') { throw "Not changed: not a user Internet Settings key ($target)." }
            New-ItemProperty -LiteralPath $target -Name 'ProxyEnable' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
            $p = Get-ItemProperty -LiteralPath $target -Name 'AutoConfigURL' -ErrorAction SilentlyContinue
            if ($p -and $p.PSObject.Properties['AutoConfigURL']) { Remove-ItemProperty -LiteralPath $target -Name 'AutoConfigURL' -ErrorAction Stop }
        }
        'RemoveHostsEntry' { Disable-ScamHostsLine -Path (Get-ScamHostsPath) -Line $target -SessionDirectory $SessionDirectory }
        'QuarantineFile' { $null = Move-ItemToQuarantine -SessionDirectory $SessionDirectory -Path $target -Reason 'Possible fake support file' }
        'RemoveFirewallRule' { Remove-ScamFirewallRule -Name $target -SessionDirectory $SessionDirectory }
        default { throw "Unknown action '$($Sign.Action)'" }
    }
}

function Invoke-ScamSignAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][scriptblock]$Confirm,
        [switch]$Unattended, [int]$Days = 30
    )
    $state = Read-ScamCheckState -SessionDirectory $SessionDirectory
    $state.asked = $true
    $state.unattended = [bool]$Unattended
    # Changes approved in an earlier round stay on record (Verify checks them again).
    $kept = @{}
    foreach ($k in $state.items.Keys) { if ($state.items[$k].decision -eq 'approved') { $kept[$k] = $state.items[$k] } }
    $state.items = $kept
    $actionable = 0
    $approved = 0
    foreach ($s in @(Get-ScamSign -Catalog $Catalog -Days $Days)) {
        $action = [string](Get-ScamProp $s 'Action')
        $rec = @{ rule = [string]$s.Rule; title = [string]$s.Title; action = $action; decision = 'report'; outcome = 'ReportOnly'; runOutcome = ''; text = ''; doneText = [string]$s.DoneText; reportText = [string]$s.ReportText }
        # Report-only signs (no action) are never offered.
        if ($action) {
            $actionable++
            if ($Unattended) {
                $rec.decision = 'not-asked'; $rec.outcome = 'Kept'
            } else {
                $ok = $false
                try { $ok = [bool](& $Confirm (Get-ScamActionQuestion -Sign $s)) } catch { $ok = $false }
                if ($ok) {
                    $approved++
                    $rec.decision = 'approved'
                    try { Invoke-ScamAction -Sign $s -SessionDirectory $SessionDirectory; $rec.outcome = 'Done'; $rec.runOutcome = 'Done' }
                    catch { $rec.outcome = 'Failed'; $rec.runOutcome = 'Failed'; $rec.text = $_.Exception.Message }
                } else {
                    $rec.decision = 'declined'; $rec.outcome = 'Kept'
                }
            }
        }
        $state.items[[string]$s.Key] = $rec
        # A state-file problem must never stop the round half way (the engine would roll back a part-done fix): note it and go on.
        try { Save-ScamCheckState -SessionDirectory $SessionDirectory -State $state }
        catch { $rec.text = (($rec.text + ' State not saved: ' + $_.Exception.Message).Trim()) }
    }
    try { Save-ScamCheckState -SessionDirectory $SessionDirectory -State $state } catch { $null = $_ }
    if ($actionable -gt 0 -and $approved -eq 0) { return @{ Declined = $true; Detail = 'No change was chosen.' } }
    @{ Done = $approved }
}

function Test-ScamSignsResolved {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory, [int]$Days = 30)
    $state = Read-ScamCheckState -SessionDirectory $SessionDirectory
    if (-not $state.asked) { return @{ Passed = $false; Detail = 'Scam signs have not been reviewed yet.'; Report = '' } }
    $now = @{}
    $checkErrors = @{}
    foreach ($s in @(Get-ScamSign -Catalog $Catalog -Days $Days)) {
        $now[[string]$s.Key] = $true
        if ([string]$s.Rule -eq 'check-error') { $checkErrors[[string]$s.Target] = $true }
    }
    $keys = @($state.items.Keys | Sort-Object)
    $approved = @($keys | Where-Object { $state.items[$_].decision -eq 'approved' })
    $failed = @()
    # Which scan rule reports each kind of sign; a rule that threw in this re-scan leaves a check-error sign named after it.
    $checkOf = @{ rdp = 'remote-settings'; 'remote-assistance' = 'remote-settings'; 'firewall-rule' = 'firewall' }
    foreach ($k in $approved) {
        $it = $state.items[$k]
        $check = [string]$it.rule
        if ($checkOf.ContainsKey($check)) { $check = $checkOf[$check] }
        if ($it.runOutcome -eq 'Failed') {
            # The change itself failed: a missing sign afterwards never turns that into success.
            $failed += $k
            $it.outcome = 'Failed'
            if (-not $it.text) { $it.text = 'the change did not succeed' }
        } elseif ($now.ContainsKey($k)) {
            $failed += $k
            $it.outcome = 'Failed'
            if (-not $it.text) { $it.text = 'still present after the change' }
        } elseif ($checkErrors.ContainsKey($check)) {
            $failed += $k
            $it.outcome = 'Failed'
            $it.text = 'could not be checked afterwards'
        } else {
            $it.outcome = 'Done'
        }
    }
    Save-ScamCheckState -SessionDirectory $SessionDirectory -State $state
    $actionable = @($keys | Where-Object { $state.items[$_].action })
    $left = @($actionable | Where-Object { @('declined', 'not-asked') -contains $state.items[$_].decision })
    $review = @($keys | Where-Object { -not $state.items[$_].action })
    # Detail goes to the action log: counts and rule ids only. Titles and reasons (names, paths, hosts lines) stay in scam-check.json and scam-check.md.
    $ruleList = { param($Keys) (@(@($Keys) | ForEach-Object { [string]$state.items[$_].rule } | Select-Object -Unique) -join ', ') }
    $parts = @()
    if ($approved.Count -gt 0) { $parts += "Undid $($approved.Count - $failed.Count) of $($approved.Count) chosen change(s)." }
    elseif ($actionable.Count -eq 0) { $parts += 'Nothing to change.' }
    if ($failed.Count -gt 0) { $parts += "Not undone: $($failed.Count) ($(& $ruleList $failed))." }
    if ($left.Count -gt 0) { $parts += "Left as is: $($left.Count) ($(& $ruleList $left))." }
    if ($review.Count -gt 0) { $parts += "To review: $($review.Count) ($(& $ruleList $review))." }
    $report = ''
    if ($failed.Count -gt 0) { $report = 'Some settings left by the scam could not be undone. Further service is recommended.' }
    @{ Passed = ($failed.Count -eq 0) -and ($approved.Count -gt 0 -or $actionable.Count -eq 0); Detail = ($parts -join ' '); Report = $report }
}

Export-ModuleMember -Function Test-ScamPhone, Test-ScamLocalAdsiPath, Find-ScamSupportSnippet, Get-ScamAdminData, Get-ScamAccountEventData, Get-ScamRemoteSettingData, Get-ScamFirewallData, Get-ScamBitLockerData, Get-ScamLegalNoticeData, Get-ScamSupportFileData, Get-ScamBrowserPolicyData, Get-ScamHostsPath, Get-ScamHostsData, Get-ScamProxyData, Get-ScamQuickAssistData, Get-ScamMakerName, Get-ScamRecentAdmin, Get-ScamRemoteSetting, Get-ScamFirewallRule, Get-ScamBitLocker, Get-ScamLegalNotice, Get-ScamSupportFile, Get-ScamBrowserPolicy, Get-ScamHostsEntry, Get-ScamProxy, Get-ScamRecentInstall, Get-ScamQuickAssist, Get-ScamSign, Format-ScamBanner, New-ScamScanLogRecord, Invoke-ScamScan, Get-ScamSnapshotItem, Read-ScamCheckState, Save-ScamCheckState, Get-ScamActionQuestion, Get-ScamCurrentSid, Assert-ScamAccountDisableSafe, Disable-ScamHostsLine, Get-ScamFirewallRuleDetail, Remove-ScamFirewallRule, Invoke-ScamAction, Invoke-ScamSignAction, Test-ScamSignsResolved
