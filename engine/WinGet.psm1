Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Extracted Microsoft.WinGet.Client per destination in this process: a loaded module's DLLs cannot be re-extracted.
$script:ClientPaths = @{}

# The winget CLI is not supported as SYSTEM (learn.microsoft.com winget troubleshooting).
function Test-RunningAsSystem {
    [CmdletBinding()]
    param()
    [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18'
}

function Find-WinGetExe {
    [CmdletBinding()]
    param()
    $cands = New-Object System.Collections.Generic.List[string]
    $cmd = Get-Command -Name 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.PSObject.Properties['Source'] -and $cmd.Source) { $cands.Add([string]$cmd.Source) }
    if ($env:LOCALAPPDATA) { $cands.Add((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe')) }
    $u = Get-InteractiveUser
    if ($u -and $u.ProfilePath) { $cands.Add((Join-Path $u.ProfilePath 'AppData\Local\Microsoft\WindowsApps\winget.exe')) }
    $pkg = @(Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction SilentlyContinue) | Where-Object { $_ -and $_.InstallLocation } |
        Sort-Object { [version][string]$_.Version } -Descending | Select-Object -First 1
    if ($pkg) { $cands.Add((Join-Path ([string]$pkg.InstallLocation) 'winget.exe')) }
    foreach ($c in @($cands | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $c -PathType Leaf)) { continue }
        $r = Invoke-Tool -FilePath $c -ArgumentList '--version' -TimeoutSec 60
        $out = ([string]$r.Output).Trim()
        if (-not $r.TimedOut -and [int]$r.ExitCode -eq 0 -and $out -match '^v?\d+\.\d+') { return [pscustomobject]@{ Path = $c; Version = $out } }
    }
    $null
}

# winget return codes: https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md
function Get-WinGetResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ExitCode)
    $hex = '{0:X8}' -f $ExitCode
    $map = @{
        '00000000' = @('Updated', $true, $false, 'updated')
        '8A150109' = @('UpdatedRestart', $true, $true, 'updated; a restart finishes the install')
        '8A15010B' = @('UpdatedRestart', $true, $true, 'updated; the installer started a restart')
        '8A15002B' = @('NotApplicable', $true, $false, 'no applicable update was found')
        '8A150061' = @('NotApplicable', $true, $false, 'already installed')
        '8A15010D' = @('NotApplicable', $true, $false, 'already installed')
        '8A15004F' = @('NotApplicable', $true, $false, 'the available version is not newer')
        '8A150101' = @('InUse', $false, $false, 'the app is in use; close it and try again')
        '8A150111' = @('InUse', $false, $false, 'the app is in use; close it and try again')
        '8A150103' = @('InUse', $false, $false, 'a file is in use; close the app and try again')
        '8A150102' = @('Busy', $false, $false, 'another installation is in progress')
        '8A15010A' = @('RestartFirst', $false, $false, 'restart the PC, then update this app again')
        '8A150068' = @('Pinned', $false, $false, 'the app is pinned to its current version')
        '8A15003A' = @('Blocked', $false, $false, 'blocked by policy')
        '8A15010F' = @('Blocked', $false, $false, 'blocked by policy')
        '8A15001B' = @('Blocked', $false, $false, 'Microsoft Store blocked by policy')
        '8A15001C' = @('Blocked', $false, $false, 'Microsoft Store app blocked by policy')
        '8A150105' = @('Failed', $false, $false, 'there is no more space on the PC')
        '8A150104' = @('Failed', $false, $false, 'a required dependency is missing')
        '8A15010C' = @('Failed', $false, $false, 'the installation was cancelled')
        '8A15010E' = @('Failed', $false, $false, 'a higher version is already installed')
        '8A150114' = @('Failed', $false, $false, 'the installer does not support upgrading an existing install')
        '8A150050' = @('Failed', $false, $false, 'the installed version is unknown, so it cannot be upgraded')
        '8A150107' = @('Failed', $false, $false, 'no network connection')
        '8A150014' = @('Failed', $false, $false, 'the app was not found in the source')
        '8A150016' = @('Failed', $false, $false, 'more than one app matched')
        '8A15001E' = @('Failed', $false, $false, 'the Microsoft Store install failed')
    }
    if ($map.ContainsKey($hex)) {
        $m = $map[$hex]
        return [pscustomobject]@{ Outcome = $m[0]; Ok = [bool]$m[1]; Reboot = [bool]$m[2]; Text = $m[3]; Hex = "0x$hex" }
    }
    [pscustomobject]@{ Outcome = 'Failed'; Ok = $false; Reboot = $false; Text = "failed (exit 0x$hex)"; Hex = "0x$hex" }
}

# Callers must wrap the result in @(): a single record or empty data is unrolled by the pipeline.
function Invoke-WinGetWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('List', 'Repair')][string]$Action,
        [Parameter(Mandatory)][string]$ModulePath,
        [int]$TimeoutSec = 600,
        [string]$WorkerPath = (Join-Path $PSScriptRoot 'WinGetWorker.ps1')
    )
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('rk-winget-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $out = Join-Path $dir 'out.json'
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $WorkerPath, '-Action', $Action, '-ModulePath', $ModulePath, '-OutFile', $out)
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $r = Invoke-Tool -FilePath $ps -ArgumentList $argList -TimeoutSec $TimeoutSec
        if ($r.TimedOut) { throw "winget did not answer within $([int][Math]::Ceiling($TimeoutSec / 60)) minute(s) ($Action)." }
        if (-not (Test-Path -LiteralPath $out -PathType Leaf)) { throw "The winget worker failed ($Action, exit $($r.ExitCode)): $(([string]$r.Output).Trim())" }
        $doc = [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if (-not $doc.ok) { throw "winget error ($Action): $($doc.error)" }
        $doc.data
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-WinGetUpgradable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ModulePath, [int]$TimeoutSec = 600)
    foreach ($p in @(Invoke-WinGetWorker -Action List -ModulePath $ModulePath -TimeoutSec $TimeoutSec)) {
        if ($null -eq $p -or -not $p.PSObject.Properties['Id'] -or -not [string]$p.Id) { continue }
        $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { [string]$x.Value } else { '' } }
        [pscustomobject]@{ Id = [string]$p.Id; Name = (& $get 'Name'); InstalledVersion = (& $get 'InstalledVersion'); AvailableVersion = (& $get 'AvailableVersion'); Source = (& $get 'Source') }
    }
}

function Get-WinGetClientModulePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$GetTool, [Parameter(Mandatory)][string]$Destination)
    $psd1 = Join-Path $Destination 'Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1'
    if ($script:ClientPaths.ContainsKey($Destination)) { return $psd1 }
    $t = & $GetTool 'ms.winget-client'
    if (-not $t -or -not $t.Available) {
        $why = ''
        if ($t -and $t.PSObject.Properties['Reason']) { $why = [string]$t.Reason }
        throw "The Microsoft.WinGet.Client module is not available: $why"
    }
    # Import-KitToolModule hashes and extracts the same bytes, so a swapped package is never loaded.
    $null = Import-KitToolModule -Tool $t -ModuleName 'Microsoft.WinGet.Client' -Destination $Destination
    $script:ClientPaths[$Destination] = $true
    $psd1
}

function Repair-WinGet {
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$GetTool, [Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$CatalogPath)
    $errors = @()
    try {
        $psd1 = Get-WinGetClientModulePath -GetTool $GetTool -Destination (Join-Path $SessionDirectory 'modules')
        $null = Invoke-WinGetWorker -Action Repair -ModulePath $psd1 -TimeoutSec 1800
        $w = Find-WinGetExe
        if ($w) { return [pscustomobject]@{ Path = $w.Path; Version = $w.Version; Method = 'Repair-WinGetPackageManager' } }
        $errors += 'Repair-WinGetPackageManager finished, but winget still does not run.'
    } catch { $errors += "Repair-WinGetPackageManager: $($_.Exception.Message)" }
    try {
        $t = & $GetTool 'ms.appinstaller'
        if (-not $t -or -not $t.Available) {
            $why = ''
            if ($t -and $t.PSObject.Properties['Reason']) { $why = [string]$t.Reason }
            throw "the App Installer package is not available: $why"
        }
        $copy = Copy-KitToolForUse -Tool $t -Destination (Join-Path $SessionDirectory 'tools') -CatalogPath $CatalogPath
        Add-AppxPackage -Path $copy -ForceApplicationShutdown -ErrorAction Stop
        $w = Find-WinGetExe
        if ($w) { return [pscustomobject]@{ Path = $w.Path; Version = $w.Version; Method = 'App Installer package' } }
        $errors += 'App Installer was installed, but winget still does not run.'
    } catch { $errors += "App Installer: $($_.Exception.Message)" }
    throw "winget could not be repaired. $($errors -join ' ')"
}

# winget fits its table to the console width and may shorten a long Id with an ellipsis (mojibake once decoded),
# so each id is queried alone and a long token that is a strict prefix of the id also counts.
# returnCodes.md: 0x8A150063 (no pin for the package) and 0x8A150014 (no packages found) mean "not pinned".
function Get-WinGetPinnedIds {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ids)
    foreach ($id in @($Ids | Where-Object { $_ } | Select-Object -Unique)) {
        $r = Invoke-Tool -FilePath $Exe -ArgumentList 'pin', 'list', '--id', $id, '--exact', '--accept-source-agreements', '--disable-interactivity' -TimeoutSec 120
        $code = [int]$r.ExitCode
        if ($r.TimedOut) { throw 'winget pin list failed (timed out).' }
        if ($code -ne 0) {
            if ($code -eq -1978335133 -or $code -eq -1978335212) { continue }
            throw "winget pin list failed (exit $code)."
        }
        $hit = $false
        foreach ($line in ([string]$r.Output -split '\r?\n')) {
            foreach ($tok in @($line -split '\s+' | Where-Object { $_ })) {
                if ($tok -eq $id) { $hit = $true; break }
                $t = $tok -replace '[^A-Za-z0-9._-]+$', ''
                if ($t.Length -ge 8 -and $t.Length -lt $id.Length -and $id.StartsWith($t, [StringComparison]::OrdinalIgnoreCase)) { $hit = $true; break }
            }
            if ($hit) { break }
        }
        if ($hit) { $id }
    }
}

function Get-ArpEntry {
    [CmdletBinding()]
    param()
    foreach ($root in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
        foreach ($k in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p) { continue }
            $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { [string]$x.Value } else { '' } }
            $dn = & $get 'DisplayName'
            if (-not $dn) { continue }
            [pscustomobject]@{ DisplayName = $dn; InstallLocation = (& $get 'InstallLocation'); DisplayIcon = (& $get 'DisplayIcon') }
        }
    }
}

# Folders too broad to name one app: the program and data roots, the profiles folder, every profile and its
# AppData roots (per-user installs go to AppData\Local\Programs\<app>). Read-only; no user name is hard-coded.
function Get-RunningAppDenyRoot {
    [CmdletBinding()]
    param()
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($e in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData, $env:LOCALAPPDATA, $env:APPDATA, $env:SystemRoot, $env:PUBLIC, $env:USERPROFILE)) {
        if ($e) { $roots.Add([string]$e) }
    }
    if ($env:LOCALAPPDATA) { $roots.Add((Join-Path $env:LOCALAPPDATA 'Programs')) }
    $profilesDir = ''
    $profiles = @()
    try {
        $pl = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction Stop
        $x = $pl.PSObject.Properties['ProfilesDirectory']
        if ($x -and $x.Value) { $profilesDir = [Environment]::ExpandEnvironmentVariables([string]$x.Value) }
        foreach ($k in @(Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p) { continue }
            $y = $p.PSObject.Properties['ProfileImagePath']
            if ($y -and $y.Value) { $profiles += [Environment]::ExpandEnvironmentVariables([string]$y.Value) }
        }
    } catch { }
    if (-not $profilesDir -and $env:PUBLIC) { $profilesDir = Split-Path -Parent $env:PUBLIC }
    if ($profilesDir) {
        $roots.Add($profilesDir)
        $profiles += @(Get-ChildItem -LiteralPath $profilesDir -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    }
    if ($env:USERPROFILE) { $profiles += [string]$env:USERPROFILE }
    foreach ($pr in @($profiles | Where-Object { $_ })) {
        $roots.Add($pr)
        foreach ($sub in 'AppData', 'AppData\Local', 'AppData\Roaming', 'AppData\LocalLow', 'AppData\Local\Programs') { $roots.Add((Join-Path $pr $sub)) }
    }
    @($roots | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') } | Sort-Object -Unique)
}

# Heuristic: an app is running when a process runs from the folder its uninstall entry names.
function Get-RunningAppIds {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Packages)
    if (@($Packages).Count -eq 0) { return }
    $arp = @(Get-ArpEntry)
    $procs = @(foreach ($pr in @(Get-Process -ErrorAction SilentlyContinue)) {
        $x = $null
        try { $x = [string]$pr.Path } catch { $x = $null }
        if ($x) { $x }
    })
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    $deny = @(Get-RunningAppDenyRoot)
    # Shared folders: anything under them belongs to many apps (Office ClickToRun keeps a service running there).
    $shared = @(@($sysRoot, $env:CommonProgramFiles, ${env:CommonProgramFiles(x86)}, $env:CommonProgramW6432) | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') } | Select-Object -Unique)
    foreach ($pkg in @($Packages)) {
        if ($null -eq $pkg) { continue }
        $dirs = @()
        foreach ($a in $arp) {
            if ([string]$a.DisplayName -ne [string]$pkg.Name) { continue }
            if ($a.InstallLocation) { $dirs += ([string]$a.InstallLocation).Trim().Trim('"').TrimEnd('\') }
            if ($a.DisplayIcon) {
                $icon = (([string]$a.DisplayIcon) -replace ',\s*-?\d+\s*$', '').Trim().Trim('"')
                $parent = Split-Path -Parent $icon
                if ($parent) { $dirs += $parent.TrimEnd('\') }
            }
        }
        $hit = $false
        foreach ($d in @($dirs | Where-Object { $_ -and $_.Length -gt 3 } | Select-Object -Unique)) {
            # -contains is case-insensitive for strings.
            if ($deny -contains $d) { continue }
            $under = $false
            foreach ($s in $shared) { if ($d -eq $s -or $d.StartsWith($s + '\', [StringComparison]::OrdinalIgnoreCase)) { $under = $true; break } }
            if ($under) { continue }
            foreach ($p in $procs) { if ($p.StartsWith($d + '\', [StringComparison]::OrdinalIgnoreCase)) { $hit = $true; break } }
            if ($hit) { break }
        }
        if ($hit) { [string]$pkg.Id }
    }
}

function Update-WinGetApp {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Id, [string]$Source, [int]$TimeoutSec = 1800)
    $argList = @('upgrade', '--id', $Id, '--exact', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($Source) { $argList += @('--source', $Source) }
    $r = Invoke-Tool -FilePath $Exe -ArgumentList $argList -TimeoutSec $TimeoutSec
    if ($r.TimedOut) {
        return [pscustomobject]@{ Id = $Id; ExitCode = -1; Outcome = 'Failed'; Ok = $false; Reboot = $false; Text = "did not finish within $([int]($TimeoutSec / 60)) minutes" }
    }
    $m = Get-WinGetResult -ExitCode ([int]$r.ExitCode)
    $text = $m.Text
    if ([int]$r.ExitCode -eq -1 -and ([string]$r.Output).Trim()) { $text = "$text - $(([string]$r.Output).Trim())" }
    [pscustomobject]@{ Id = $Id; ExitCode = [int]$r.ExitCode; Outcome = $m.Outcome; Ok = $m.Ok; Reboot = $m.Reboot; Text = $text }
}

function Read-AppsState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    # seen: the installed version listed when each app was offered (absent in older session files).
    $st = @{ asked = $false; approved = @(); titles = @{}; results = @{}; excluded = @{}; notes = @(); seen = @{} }
    $p = Join-Path $SessionDirectory 'apps-Update.Apps.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $o = $doc.PSObject.Properties['asked']
    if ($o) { $st.asked = [bool]$o.Value }
    foreach ($k in 'approved', 'notes') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { $st[$k] = @($o.Value | ForEach-Object { [string]$_ }) }
    }
    foreach ($k in 'titles', 'results', 'excluded', 'seen') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { foreach ($q in $o.Value.PSObject.Properties) { $st[$k][$q.Name] = $q.Value } }
    }
    $st
}

function Save-AppsState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $p = Join-Path $SessionDirectory 'apps-Update.Apps.json'
    $doc = [ordered]@{
        asked = [bool]$State.asked; approved = @($State.approved); titles = $State.titles
        results = $State.results; excluded = $State.excluded; notes = @($State.notes)
    }
    $seen = @{}
    if ($State.ContainsKey('seen') -and $State['seen'] -is [hashtable]) { $seen = $State['seen'] }
    $doc['seen'] = $seen
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath "$p.tmp" -Destination $p -Force
}

# One pass: list, drop pinned apps, ask per app, update each approved app separately.
function Invoke-WinGetAppRound {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string]$ModulePath,
        [Parameter(Mandatory)][string]$SessionDirectory,
        [Parameter(Mandatory)][scriptblock]$Confirm,
        [int]$TimeoutSec = 1800
    )
    $state = Read-AppsState -SessionDirectory $SessionDirectory
    $list = @(Get-WinGetUpgradable -ModulePath $ModulePath)
    $pinned = @()
    $state.excluded = @{}
    try { $pinned = @(Get-WinGetPinnedIds -Exe $Exe -Ids @($list | ForEach-Object { [string]$_.Id })) } catch {
        $note = "Pins could not be read: $($_.Exception.Message)"
        if (@($state.notes) -notcontains $note) { $state.notes = @(@($state.notes) + $note) }
    }
    $running = @(Get-RunningAppIds -Packages $list)
    $state.asked = $true
    $chosen = @()
    foreach ($p in $list) {
        $id = [string]$p.Id
        $state.titles[$id] = [string]$p.Name
        $state.seen[$id] = [string]$p.InstalledVersion
        if ($pinned -contains $id) { $state.excluded[$id] = 'pinned'; continue }
        $q = 'Update app: {0} {1} -> {2} ({3})?' -f $p.Name, $p.InstalledVersion, $p.AvailableVersion, $id
        if ($running -contains $id) { $q = "$q It is open now: close it first, then answer yes." }
        $ok = $false
        try { $ok = [bool](& $Confirm $q) } catch { $ok = $false }
        if (-not $ok) { $state.excluded[$id] = 'not chosen'; continue }
        if ($running -contains $id -and @(Get-RunningAppIds -Packages @($p)).Count -gt 0) { $state.excluded[$id] = 'still running'; continue }
        $chosen += $p
    }
    $state.approved = @(@(@($state.approved) + @($chosen | ForEach-Object { [string]$_.Id })) | Where-Object { $_ } | Select-Object -Unique)
    Save-AppsState -SessionDirectory $SessionDirectory -State $state
    $offered = @($list | Where-Object { $state.excluded[[string]$_.Id] -ne 'pinned' })
    if ($chosen.Count -eq 0 -and $offered.Count -gt 0) {
        # Approved apps that were still open are not a refusal: return normally so Verify reports them as in use.
        if (@($offered | Where-Object { $state.excluded[[string]$_.Id] -eq 'still running' }).Count -gt 0) { return @{ NeedsReboot = $false; Updated = 0 } }
        return @{ Declined = $true; Detail = 'No app was chosen for update.' }
    }
    $reboot = $false
    $updated = 0
    foreach ($p in $chosen) {
        $r = Update-WinGetApp -Exe $Exe -Id ([string]$p.Id) -Source ([string]$p.Source) -TimeoutSec $TimeoutSec
        $state.results[[string]$p.Id] = @{ outcome = [string]$r.Outcome; text = [string]$r.Text; code = [int]$r.ExitCode }
        if ($r.Reboot) { $reboot = $true }
        if (@('Updated', 'UpdatedRestart') -contains [string]$r.Outcome) { $updated++ }
        Save-AppsState -SessionDirectory $SessionDirectory -State $state
        # 0x8A15010B: the installer has started a restart; installing more apps now could be cut off.
        if ([int]$r.ExitCode -eq -1978334965) { break }
    }
    @{ NeedsReboot = $reboot; Updated = $updated }
}

function Test-WinGetAppsDone {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ModulePath, [Parameter(Mandatory)][string]$SessionDirectory)
    $state = Read-AppsState -SessionDirectory $SessionDirectory
    if (-not $state.asked) { return @{ Passed = $false; Detail = 'App updates have not been reviewed yet.'; Report = '' } }
    $nameOf = { param($id) if ($state.titles.ContainsKey($id) -and [string]$state.titles[$id]) { [string]$state.titles[$id] } else { $id } }
    # A result is a hashtable in this process and a JSON object once read back from the session file.
    $resultField = { param($id, $name)
        $v = ''
        if ($state.results.ContainsKey($id) -and $null -ne $state.results[$id]) {
            $res = $state.results[$id]
            if ($res -is [hashtable]) { if ($res.ContainsKey($name)) { $v = [string]$res[$name] } }
            elseif ($res.PSObject.Properties[$name]) { $v = [string]$res.PSObject.Properties[$name].Value }
        }
        $v
    }
    $listed = @{}
    foreach ($u in @(Get-WinGetUpgradable -ModulePath $ModulePath)) { if ($u -and [string]$u.Id) { $listed[[string]$u.Id] = $u } }
    $approved = @($state.approved | Where-Object { $_ })
    $left = @()
    $stillListed = @()
    foreach ($id in $approved) {
        if (-not $listed.ContainsKey($id)) { continue }
        # Some apps stay listed after a good update (their version never matches the source): a reported success
        # with a changed installed version counts as done.
        $outcome = & $resultField $id 'outcome'
        $before = ''
        if ($state.seen.ContainsKey($id) -and $null -ne $state.seen[$id]) { $before = [string]$state.seen[$id] }
        $now = ''
        if ($listed[$id].PSObject.Properties['InstalledVersion'] -and $null -ne $listed[$id].InstalledVersion) { $now = [string]$listed[$id].InstalledVersion }
        if (@('Updated', 'UpdatedRestart') -contains $outcome -and $before -and $now -and $now -ne $before) { $stillListed += $id; continue }
        $left += $id
    }
    $inUse = @($state.excluded.Keys | Where-Object { $state.excluded[$_] -eq 'still running' } | Sort-Object)
    $pins = @($state.excluded.Keys | Where-Object { $state.excluded[$_] -eq 'pinned' } | Sort-Object)
    $parts = @()
    if ($approved.Count -eq 0) {
        if ($inUse.Count -gt 0) { $parts += 'No app was updated.' } else { $parts += 'No app was offered for update.' }
    } else {
        $parts += "Updated $($approved.Count - $left.Count) of $($approved.Count) chosen app(s)."
    }
    if ($stillListed.Count -gt 0) { $parts += "Updated, but a newer version is still listed: $(@($stillListed | ForEach-Object { & $nameOf $_ }) -join '; ')." }
    if ($left.Count -gt 0) {
        $why = @($left | ForEach-Object {
            $t = & $resultField $_ 'text'
            if ($t) { "$(& $nameOf $_) ($t)" } else { & $nameOf $_ }
        })
        $parts += "Still outdated: $($why -join '; ')."
    }
    if ($inUse.Count -gt 0) { $parts += "Left because they were open: $(@($inUse | ForEach-Object { & $nameOf $_ }) -join '; ')." }
    if ($pins.Count -gt 0) { $parts += "Pinned, not offered: $(@($pins | ForEach-Object { & $nameOf $_ }) -join '; ')." }
    $parts += @($state.notes)
    $report = @()
    if ($left.Count -gt 0) { $report += "App updates that could not be installed: $(@($left | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    if ($inUse.Count -gt 0) { $report += "Apps not updated because they were in use: $(@($inUse | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    # Nothing was updated because every chosen app was still open: that is not a completed update.
    $passed = ($left.Count -eq 0) -and -not ($approved.Count -eq 0 -and $inUse.Count -gt 0)
    @{ Passed = $passed; Detail = (@($parts | Where-Object { $_ }) -join ' '); Report = ($report -join ' ') }
}

Export-ModuleMember -Function Test-RunningAsSystem, Find-WinGetExe, Get-WinGetResult, Invoke-WinGetWorker, Get-WinGetUpgradable, Get-WinGetClientModulePath, Repair-WinGet, Get-WinGetPinnedIds, Get-ArpEntry, Get-RunningAppIds, Update-WinGetApp, Read-AppsState, Save-AppsState, Invoke-WinGetAppRound, Test-WinGetAppsDone
