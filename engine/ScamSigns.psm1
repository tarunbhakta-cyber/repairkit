Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'RemoteAccess.psm1')

# Ruling 35: North American numbers, and international numbers that start with +.
$script:PhonePattern = '(?<!\d)(?:\+?1[\s.\-]?)?\(?[2-9]\d{2}\)?[\s.\-]?\d{3}[\s.\-]?\d{4}(?!\d)|(?<![\w+])\+\d{1,3}[\s.\-]?\(?\d{1,4}\)?(?:[\s.\-]?\d{2,4}){2,4}(?!\d)'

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
    [bool]($Text -match $script:PhonePattern)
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

function Get-ScamAdminData {
    [CmdletBinding()]
    param()
    $members = @()
    try { $members = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop) } catch { $members = @() }
    foreach ($m in $members) {
        if ([string]$m.PrincipalSource -ne 'Local' -or [string]$m.ObjectClass -ne 'User') { continue }
        $sid = [string]$m.SID
        $u = $null
        try { $u = Get-LocalUser -SID $sid -ErrorAction Stop } catch { continue }
        [pscustomobject]@{ Name = [string]$u.Name; Sid = $sid; Enabled = [bool]$u.Enabled; PasswordLastSet = $u.PasswordLastSet; LastLogon = $u.LastLogon }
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
        $first = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-BitLocker/BitLocker Management'; StartTime = (Get-Date).AddDays(-$Days) } -MaxEvents 200 -ErrorAction Stop | Sort-Object TimeCreated | Select-Object -First 1)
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
    foreach ($sid in @(Get-LoadedUserSid)) {
        $k = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        $p = Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { $x.Value } else { $null } }
        [pscustomobject]@{ Sid = $sid; KeyPath = $k; ProxyEnable = (& $get 'ProxyEnable'); ProxyServer = [string](& $get 'ProxyServer'); AutoConfigURL = [string](& $get 'AutoConfigURL') }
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

function Get-ScamRemoteSetting {
    [CmdletBinding()]
    param()
    $d = Get-ScamRemoteSettingData
    if ($d.DenyTsPolicy -eq 0) {
        New-ScamSign -Rule 'rdp-policy' -Category 'Accounts' -Severity 'Warn' -Title 'Remote Desktop is turned on by a policy' -Evidence 'Policies\...\Terminal Services fDenyTSConnections = 0. Review the policy by hand.' -Target 'policy'
    } elseif ($d.DenyTs -eq 0 -and [string]$d.EditionId -notlike 'Core*') {
        New-ScamSign -Rule 'rdp' -Category 'Accounts' -Severity 'Warn' -Title 'Remote Desktop is turned on' -Evidence 'Control\Terminal Server fDenyTSConnections = 0.' -Action 'DisableRdp' -Target 'rdp'
    }
    if ($d.AllowHelpPolicy -eq 1) {
        New-ScamSign -Rule 'remote-assistance-policy' -Category 'Accounts' -Severity 'Info' -Title 'Remote Assistance is turned on by a policy' -Evidence 'Policies\...\Terminal Services fAllowToGetHelp = 1.' -Target 'policy'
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
        if ($m -and $m.Tool.Trusted) { continue }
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
    New-ScamSign -Rule 'bitlocker-recent' -Category 'LockOut' -Severity 'Warn' -Title 'Drive encryption was turned on recently' -Evidence $evidence -Target 'bitlocker' -ReportText 'Drive encryption (BitLocker) was turned on recently. If you did not turn it on yourself, make sure your recovery key is saved in your Microsoft account before the computer is reset or repaired again.'
}

function Get-ScamLegalNotice {
    [CmdletBinding()]
    param()
    foreach ($n in @(Get-ScamLegalNoticeData)) {
        if (-not $n -or -not (Test-ScamPhone ([string]$n.Text))) { continue }
        New-ScamSign -Rule 'legal-notice' -Category 'LockOut' -Severity 'Warn' -Title 'Sign-in message with a phone number' -Evidence "$($n.Location) $($n.Name): $($n.Text)" -Target "$($n.Location)\$($n.Name)" -ReportText 'The sign-in screen shows a message with a phone number. Do not call that number unless you know who added the message.'
    }
}

function Get-ScamSupportFile {
    [CmdletBinding()]
    param()
    foreach ($f in @(Get-ScamSupportFileData)) {
        if (-not $f) { continue }
        $all = "$($f.Name) $($f.Text)"
        if ($all -notmatch '(?i)support|help\s*desk|microsoft|windows' -or -not (Test-ScamPhone $all)) { continue }
        New-ScamSign -Rule 'support-file' -Category 'FakeSupport' -Severity 'Warn' -Title "Possible fake support file '$($f.Name)'" -Evidence "$($f.Path) mentions support, Microsoft or Windows together with a phone number." -Action 'QuarantineFile' -Target ([string]$f.Path)
    }
}

function Get-ScamBrowserPolicy {
    [CmdletBinding()]
    param()
    foreach ($p in @(Get-ScamBrowserPolicyData)) {
        if (-not $p) { continue }
        $warn = ([string]$p.Value -match '(?i)support|help|tech|fix|microsoft|windows|secur') -or (Test-ScamPhone ([string]$p.Value))
        $sev = 'Info'
        $text = ''
        if ($warn) {
            $sev = 'Warn'
            $text = 'Your web browser has a start page, search setting or add-on that was forced by a setting. Have it reviewed if you did not set it up.'
        }
        New-ScamSign -Rule 'browser-policy' -Category 'FakeSupport' -Severity $sev -Title "$($p.Browser) policy $($p.Name)" -Evidence "$($p.Path) ($($p.Scope)): $($p.Name) = $($p.Value). Report only." -Target "$($p.Path)|$($p.Name)|$($p.Value)" -ReportText $text
    }
}

function Get-ScamHostsEntry {
    [CmdletBinding()]
    param()
    $domains = '(?i)(^|\.)(microsoft|windows|windowsupdate|live|office|office365|msn|bing|outlook|google|gmail|apple|icloud|paypal|amazon|[a-z0-9-]*bank[a-z0-9-]*|chase|wellsfargo|citi|capitalone|norton|mcafee|avast|avg|kaspersky|eset|bitdefender|malwarebytes|sophos|trendmicro|avira|webroot)\.'
    foreach ($line in @(Get-ScamHostsData)) {
        $t = ([string]$line).Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $parts = @((($t -split '#', 2)[0]).Trim() -split '\s+' | Where-Object { $_ })
        if ($parts.Count -lt 2) { continue }
        $names = @($parts[1..($parts.Count - 1)] | Where-Object { $_ -match $domains })
        if ($names.Count -eq 0) { continue }
        New-ScamSign -Rule 'hosts' -Category 'FakeSupport' -Severity 'Warn' -Title "Hosts file redirects $($names -join ', ')" -Evidence "hosts line: $t" -Action 'RemoveHostsEntry' -Target $t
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
        New-ScamSign -Rule 'proxy' -Category 'FakeSupport' -Severity 'Warn' -Title 'Web proxy is set' -Evidence "User $($p.Sid): $($parts -join '; ')." -Action 'RemoveProxy' -Target ([string]$p.KeyPath)
    }
}

function Get-ScamRecentInstall {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    $good = @($Catalog.KnownGoodSigners)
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
    foreach ($r in $rules) {
        try { & $r.Run }
        catch { New-ScamSign -Rule 'check-error' -Category 'Info' -Severity 'Info' -Title "Check '$($r.Name)' could not run" -Evidence $_.Exception.Message -Target $r.Name }
    }
}

function Format-ScamBanner {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Tools = @(), [AllowEmptyCollection()][object[]]$Signs = @())
    $flagged = @(@($Tools) | Where-Object { $_ -and -not $_.Trusted })
    $warn = @(@($Signs) | Where-Object { $_ -and $_.Severity -eq 'Warn' })
    if (($flagged.Count + $warn.Count) -eq 0) { return }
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
    foreach ($s in @(@($Signs) | Where-Object { $_ -and $_.Severity -eq 'Info' })) { "  Note: $($s.Title)" }
    foreach ($t in @(@($Tools) | Where-Object { $_ -and $_.Trusted })) { "  Shop tool (left in place): $($t.Name)" }
    if ($flagged.Count -gt 0) { '  Recommended: Security.RemoteAccess (remove the programs you tick, one at a time).' }
    if ($warn.Count -gt 0) { '  Recommended: Security.ScamCheck (undo the changes you tick, one at a time).' }
    $bar
}

function Invoke-ScamScan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, $Catalog = $null, [int]$Days = 30)
    if ($null -eq $Catalog) { $Catalog = Read-RemoteToolCatalog }
    $tools = @(Get-RemoteAccessTool -Catalog $Catalog)
    $signs = @(Get-ScamSign -Catalog $Catalog -Days $Days)
    $flagged = @($tools | Where-Object { -not $_.Trusted })
    $warn = @($signs | Where-Object { $_.Severity -eq 'Warn' })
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
        Tools = $tools; Signs = $signs; Alert = (($flagged.Count + $warn.Count) -gt 0)
        FindingKeys = $keys; Banner = @(Format-ScamBanner -Tools $tools -Signs $signs)
    }
}

Export-ModuleMember -Function Test-ScamPhone, Get-ScamAdminData, Get-ScamAccountEventData, Get-ScamRemoteSettingData, Get-ScamFirewallData, Get-ScamBitLockerData, Get-ScamLegalNoticeData, Get-ScamSupportFileData, Get-ScamBrowserPolicyData, Get-ScamHostsPath, Get-ScamHostsData, Get-ScamProxyData, Get-ScamQuickAssistData, Get-ScamMakerName, Get-ScamRecentAdmin, Get-ScamRemoteSetting, Get-ScamFirewallRule, Get-ScamBitLocker, Get-ScamLegalNotice, Get-ScamSupportFile, Get-ScamBrowserPolicy, Get-ScamHostsEntry, Get-ScamProxy, Get-ScamRecentInstall, Get-ScamQuickAssist, Get-ScamSign, Format-ScamBanner, Invoke-ScamScan
