Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Null-safe property read for hashtables and objects.
function Get-RaProp {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [hashtable]) {
        if ($Object.ContainsKey($Name)) { return $Object[$Name] }
        return $null
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    $null
}

function Get-RemoteToolCatalogPath {
    [CmdletBinding()]
    param()
    Join-Path $PSScriptRoot 'remote-tools.json'
}

function Read-RemoteToolCatalog {
    [CmdletBinding()]
    param([string]$Path = (Join-Path $PSScriptRoot 'remote-tools.json'))
    $bad = { param($Reason) throw "Remote tool catalog is invalid: $Reason" }
    $c = $null
    try { $c = [IO.File]::ReadAllText($Path) | ConvertFrom-Json } catch { & $bad "cannot read ${Path}: $($_.Exception.Message)" }
    if ($null -eq $c) { & $bad 'the file is empty' }
    if ((Get-RaProp $c 'schema') -ne 1) { & $bad 'unsupported schema' }
    # Emits the patterns of one field; a pattern needs 3 or more literal characters so it cannot match everything.
    $readList = { param($Entry, [string]$Field, [string]$Id)
        foreach ($x in @(Get-RaProp $Entry $Field | Where-Object { $null -ne $_ })) {
            if (-not ($x -is [string]) -or -not $x.Trim()) { & $bad "$Id has an empty or non-text entry in $Field" }
            $lit = $x -replace '[*?]', ''
            if ($Field -in 'processes', 'files') { $lit = $lit -replace '(?i)\.exe$', '' }
            if ($lit.Trim().Length -lt 3) { & $bad "$Id pattern '$x' in $Field is too broad" }
            $x
        }
    }
    $known = @()
    foreach ($k in @(Get-RaProp $c 'knownGoodSigners' | Where-Object { $null -ne $_ })) {
        if (-not ($k -is [string]) -or -not $k.Trim()) { & $bad 'knownGoodSigners has an empty entry' }
        $known += $k
    }
    $ports = @()
    foreach ($p in @(Get-RaProp $c 'ports' | Where-Object { $null -ne $_ })) {
        if (-not (($p -is [int]) -or ($p -is [long])) -or $p -lt 1 -or $p -gt 65535) { & $bad "bad port '$p'" }
        $ports += [int]$p
    }
    $tools = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($t in @(Get-RaProp $c 'tools' | Where-Object { $null -ne $_ })) {
        $id = [string](Get-RaProp $t 'id')
        if ($id -cnotmatch '^[a-z0-9]+(-[a-z0-9]+)*$') { & $bad "bad id '$id'" }
        if ($seen.ContainsKey($id)) { & $bad "duplicate id '$id'" }
        $seen[$id] = $true
        $name = [string](Get-RaProp $t 'name')
        if (-not $name.Trim()) { & $bad "$id has no name" }
        $trusted = Get-RaProp $t 'trusted'
        if (-not ($trusted -is [bool])) { & $bad "${id}: trusted must be true or false" }
        # Shop decision: Kaseya is the only trusted remote tool.
        if ($trusted -and $id -ne 'kaseya') { & $bad "${id}: only the shop tool (Kaseya) may be trusted" }
        $displayNames = @(& $readList $t 'displayNames' $id)
        $signers = @(& $readList $t 'signers' $id)
        $products = @(& $readList $t 'products' $id)
        $services = @(& $readList $t 'services' $id)
        $processes = @(& $readList $t 'processes' $id)
        $files = @(& $readList $t 'files' $id)
        foreach ($x in @($processes + $files)) { if ($x -notlike '*.exe') { & $bad "$id exe pattern '$x' must end in .exe" } }
        if (($displayNames.Count + $signers.Count + $products.Count + $processes.Count + $files.Count) -eq 0) { & $bad "$id has nothing to match on" }
        $silent = Get-RaProp $t 'silentArgs'
        if ($null -ne $silent -and -not ($silent -is [string])) { & $bad "${id}: silentArgs must be text" }
        $exes = @()
        foreach ($x in @($processes + $files)) { if ($exes -notcontains $x) { $exes += $x } }
        $tools.Add([pscustomobject]@{
            Id = $id; Name = $name; Trusted = [bool]$trusted
            DisplayNames = $displayNames; Signers = $signers; Products = $products; Services = $services; Exes = $exes
            SilentArgs = [string]$silent
        })
    }
    if ($tools.Count -eq 0) { & $bad 'no tools' }
    [pscustomobject]@{ KnownGoodSigners = $known; Ports = $ports; Tools = $tools.ToArray() }
}

function Test-RaLike {
    param([AllowEmptyString()][AllowNull()][string]$Value, [AllowEmptyCollection()][AllowNull()][string[]]$Patterns)
    if (-not $Value) { return $false }
    foreach ($p in @($Patterns)) { if ($p -and $Value -like $p) { return $true } }
    $false
}

# The signer's organisation (O=), else its common name (CN=). Quoted values may contain commas.
function Get-RaSignerName {
    param([AllowEmptyString()][AllowNull()][string]$Subject)
    if (-not $Subject) { return '' }
    foreach ($attr in 'O', 'CN') {
        $m = [regex]::Match($Subject, ('(?:^|,\s*){0}=(?:"(?<v>[^"]*)"|(?<v>[^,]*))' -f $attr))
        if ($m.Success -and $m.Groups['v'].Value.Trim()) { return $m.Groups['v'].Value.Trim() }
    }
    ''
}

# First catalog tool that matches any of the given facts, with a technician-readable reason.
function Find-RemoteToolMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Catalog,
        [string]$DisplayName = '',
        [string]$Publisher = '',
        [string]$ServiceName = '',
        [string]$ServiceDisplayName = '',
        [string]$FileName = '',
        $Facts = $null
    )
    $signer = [string](Get-RaProp $Facts 'Signer')
    $product = [string](Get-RaProp $Facts 'Product')
    $original = [string](Get-RaProp $Facts 'OriginalName')
    # A valid signature from the trusted (shop) tool's signer decides before any name: a Kaseya-signed
    # winvnc.exe is part of Kaseya, not UltraVNC.
    if ($signer -and [string](Get-RaProp $Facts 'SignatureStatus') -eq 'Valid') {
        foreach ($t in @($Catalog.Tools | Where-Object { $_.Trusted })) {
            if (Test-RaLike $signer $t.Signers) { return [pscustomobject]@{ Tool = $t; Matched = "signed by '$signer'" } }
        }
    }
    foreach ($t in @($Catalog.Tools)) {
        $why = ''
        if (Test-RaLike $DisplayName $t.DisplayNames) { $why = "display name '$DisplayName'" }
        elseif (Test-RaLike $Publisher $t.Signers) { $why = "publisher '$Publisher'" }
        elseif ((Test-RaLike $ServiceName $t.Services) -or (Test-RaLike $ServiceDisplayName $t.Services)) { $why = "service '$ServiceName'" }
        elseif (Test-RaLike $FileName $t.Exes) { $why = "file name '$FileName'" }
        elseif (Test-RaLike $signer $t.Signers) { $why = "signed by '$signer'" }
        elseif (Test-RaLike $product $t.Products) { $why = "product name '$product'" }
        elseif (Test-RaLike $original $t.Exes) { $why = "original file name '$original'" }
        if ($why) { return [pscustomobject]@{ Tool = $t; Matched = $why } }
    }
    $null
}

# Splits a command line into the program and the rest; the program path is environment-expanded.
function Split-RaCommandLine {
    param([AllowEmptyString()][AllowNull()][string]$CommandLine)
    $t = ([string]$CommandLine).Trim()
    $exe = ''
    $rest = ''
    if ($t.StartsWith('"')) {
        $end = $t.IndexOf('"', 1)
        if ($end -gt 0) { $exe = $t.Substring(1, $end - 1); $rest = $t.Substring($end + 1) } else { $exe = $t.Trim('"') }
    } else {
        $m = [regex]::Match($t, '(?i)^(.+?\.exe)(?=\s|$)')
        if ($m.Success) {
            $exe = $m.Groups[1].Value
            $rest = $t.Substring($m.Groups[1].Length)
        } else {
            $parts = $t -split '\s+', 2
            $exe = $parts[0]
            if ($parts.Count -gt 1) { $rest = $parts[1] }
        }
    }
    [pscustomobject]@{ Exe = [Environment]::ExpandEnvironmentVariables($exe); Rest = $rest.Trim() }
}

# ---- Detection (read-only) ----

# Signature checks are slow: facts are cached by path, size and last write for the life of the module.
$script:FactsCache = @{}

function Clear-RaFactsCache {
    [CmdletBinding()]
    param()
    $script:FactsCache = @{}
}

function Get-RaFileFacts {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $product = ''; $original = ''; $signer = ''; $status = 'Unknown'
    try {
        $vi = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        if ($vi.ProductName) { $product = ([string]$vi.ProductName).Trim() }
        if ($vi.OriginalFilename) { $original = ([string]$vi.OriginalFilename).Trim() }
    } catch { }
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        $status = [string]$sig.Status
        if ($sig.SignerCertificate) { $signer = Get-RaSignerName -Subject ([string]$sig.SignerCertificate.Subject) }
    } catch { }
    [pscustomobject]@{ Product = $product; OriginalName = $original; Signer = $signer; SignatureStatus = $status }
}

function Get-RaCachedFacts {
    [CmdletBinding()]
    param([AllowEmptyString()][AllowNull()][string]$Path)
    if (-not $Path) { return $null }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item -or $item.PSIsContainer) { return $null }
    $key = '{0}|{1}|{2}' -f $item.FullName.ToLowerInvariant(), $item.Length, $item.LastWriteTimeUtc.Ticks
    if (-not $script:FactsCache.ContainsKey($key)) { $script:FactsCache[$key] = Get-RaFileFacts -Path $item.FullName }
    $script:FactsCache[$key]
}

function Test-RaUnder {
    param([AllowEmptyString()][AllowNull()][string]$Path, [AllowEmptyCollection()][string[]]$Roots)
    if (-not $Path) { return $false }
    foreach ($r in @($Roots | Where-Object { $_ })) {
        if ($Path.StartsWith(([string]$r).TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    $false
}

# Where installed programs live (used only to tell an installed program from a portable one).
function Get-RaInstallRoot {
    @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData) | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') } | Select-Object -Unique)
}

# Folders where the trusted shop tool (Kaseya, the only trusted catalog id) installs. ProgramData is not one.
function Get-RaTrustRoot {
    @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432) | Where-Object { $_ } |
        ForEach-Object { (([string]$_).TrimEnd('\')) + '\Kaseya' } | Select-Object -Unique)
}

# True when the path, after resolving '..' and '.', is inside one of the roots.
function Test-RaUnderTrustRoot {
    param([AllowEmptyString()][AllowNull()][string]$Path, [AllowEmptyCollection()][string[]]$Roots)
    if (-not $Path) { return $false }
    $full = ''
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return $false }
    Test-RaUnder $full $Roots
}

# Authenticode decides whenever the file could be read; a path is proof only when it could not.
# Returns 'Proven', 'Lookalike' or 'Unproven' (nothing to judge by: no path and no readable file).
function Get-RaTrustVerdict {
    param($Tool, $Facts, [AllowEmptyString()][string]$Path, [AllowEmptyCollection()][string[]]$TrustRoots)
    $status = [string](Get-RaProp $Facts 'SignatureStatus')
    if ($null -ne $Facts -and $status -and $status -ne 'Unknown') {
        if ($status -eq 'Valid' -and (Test-RaLike ([string](Get-RaProp $Facts 'Signer')) $Tool.Signers)) { return 'Proven' }
        return 'Lookalike'
    }
    if (-not $Path) { return 'Unproven' }
    if (Test-RaUnderTrustRoot $Path $TrustRoots) { return 'Proven' }
    'Lookalike'
}

function ConvertTo-RaDate {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if (-not $Text) { return '' }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($Text -match '^\d{8}$') {
        try { return [datetime]::ParseExact($Text, 'yyyyMMdd', $inv).ToString('yyyy-MM-dd') } catch { return '' }
    }
    $d = [datetime]::MinValue
    if ([datetime]::TryParse($Text, $inv, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d.ToString('yyyy-MM-dd') }
    ''
}

function Get-RaService {
    [CmdletBinding()]
    param()
    foreach ($s in @(Get-CimInstance -ClassName Win32_Service -ErrorAction SilentlyContinue)) {
        [pscustomobject]@{
            Name = [string]$s.Name; DisplayName = [string]$s.DisplayName; State = [string]$s.State; StartMode = [string]$s.StartMode
            Path = (Split-RaCommandLine -CommandLine ([string]$s.PathName)).Exe
        }
    }
}

function Get-RaProcess {
    [CmdletBinding()]
    param()
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        $path = ''
        try { $path = [string]$p.Path } catch { $path = '' }
        $name = "$($p.ProcessName).exe"
        if ($path) { $name = Split-Path -Leaf $path }
        $start = ''
        try { $start = $p.StartTime.ToUniversalTime().ToString('o') } catch { $start = '' }
        [pscustomobject]@{ Id = [int]$p.Id; Name = $name; Path = $path; StartTime = $start }
    }
}

function Get-RaScheduledTask {
    [CmdletBinding()]
    param()
    foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue)) {
        $exe = ''
        foreach ($a in @($t.Actions)) {
            if ($a -and $a.PSObject.Properties['Execute'] -and $a.Execute) { $exe = [Environment]::ExpandEnvironmentVariables(([string]$a.Execute).Trim().Trim('"')); break }
        }
        $date = ''; $author = ''
        if ($t.PSObject.Properties['Date'] -and $t.Date) { $date = [string]$t.Date }
        if ($t.PSObject.Properties['Author'] -and $t.Author) { $author = [string]$t.Author }
        [pscustomobject]@{ Name = "$($t.TaskPath)$($t.TaskName)"; TaskPath = [string]$t.TaskPath; Exe = $exe; Date = $date; Author = $author }
    }
}

# Run keys (machine and every loaded user hive) and .exe files in Startup folders. Shortcuts are not resolved.
function Get-RaStartupEntry {
    [CmdletBinding()]
    param()
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')
    foreach ($sid in @(Get-LoadedUserSid)) { $keys += "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Run" }
    foreach ($k in $keys) {
        $item = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $item) { continue }
        foreach ($n in @($item.GetValueNames())) {
            if (-not $n) { continue }
            $cmd = [string]$item.GetValue($n)
            [pscustomobject]@{ Location = $k; Name = $n; Command = $cmd; Exe = (Split-RaCommandLine -CommandLine $cmd).Exe }
        }
    }
    $folders = @()
    if ($env:ProgramData) { $folders += Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\StartUp' }
    foreach ($pr in @(Get-RaUserProfile)) { $folders += Join-Path $pr.Path 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup' }
    foreach ($f in $folders) {
        foreach ($file in @(Get-ChildItem -LiteralPath $f -File -Filter '*.exe' -Force -ErrorAction SilentlyContinue)) {
            [pscustomobject]@{ Location = $f; Name = $file.Name; Command = $file.FullName; Exe = $file.FullName }
        }
    }
}

function Get-RaUserProfile {
    [CmdletBinding()]
    param()
    foreach ($k in @(Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue)) {
        $sid = [string]$k.PSChildName
        if ($sid -notmatch '^S-1-(5-21|12-1)-[\d-]+$') { continue }
        $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
        $x = $null
        if ($p) { $x = $p.PSObject.Properties['ProfileImagePath'] }
        if (-not $x -or -not $x.Value) { continue }
        $path = [Environment]::ExpandEnvironmentVariables([string]$x.Value)
        if (Test-Path -LiteralPath $path -PathType Container) { [pscustomobject]@{ Sid = $sid; Path = $path } }
    }
}

# Downloads and Desktop of every profile (and Temp with -Kind All), plus the Public Desktop and Downloads.
function Get-RaUserFolder {
    [CmdletBinding()]
    param([ValidateSet('All', 'DesktopDownloads')][string]$Kind = 'All')
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($pr in @(Get-RaUserProfile)) {
        $dl = Get-UserDownloadsFolder -User ([pscustomobject]@{ Sid = $pr.Sid; ProfilePath = $pr.Path })
        if ($dl) { $out.Add([string]$dl) }
        $desk = $null
        $raw = Get-ShellFolderValue -Sid $pr.Sid -Name 'Desktop'
        if ($raw) { $desk = [Environment]::ExpandEnvironmentVariables(([string]$raw -replace '%USERPROFILE%', ([string]$pr.Path).Replace('$', '$$'))) }
        if (-not $desk -or -not (Test-Path -LiteralPath $desk -PathType Container)) { $desk = Join-Path $pr.Path 'Desktop' }
        $out.Add($desk)
        if ($Kind -eq 'All') { $out.Add((Join-Path $pr.Path 'AppData\Local\Temp')) }
    }
    if ($env:PUBLIC) {
        $out.Add((Join-Path $env:PUBLIC 'Desktop'))
        $out.Add((Join-Path $env:PUBLIC 'Downloads'))
    }
    $seen = @{}
    foreach ($d in $out) {
        if (-not $d) { continue }
        $norm = $d.TrimEnd('\')
        $k = $norm.ToLowerInvariant()
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        if (Test-Path -LiteralPath $norm -PathType Container) { $norm }
    }
}

# Executables in each root and its direct subfolders (no deeper), with hard caps.
function Get-RaPortableCandidate {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][string[]]$Roots = @(),
        [int]$MaxSubfolders = 200,
        [int]$MaxPerFolder = 300,
        [int]$MaxTotal = 1000,
        [long]$MaxBytes = 209715200
    )
    $total = 0
    foreach ($r in @($Roots | Where-Object { $_ })) {
        $dirs = @($r)
        $dirs += @(Get-ChildItem -LiteralPath $r -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
            Select-Object -First $MaxSubfolders | ForEach-Object { $_.FullName })
        foreach ($d in $dirs) {
            foreach ($f in @(Get-ChildItem -LiteralPath $d -File -Filter '*.exe' -Force -ErrorAction SilentlyContinue | Select-Object -First $MaxPerFolder)) {
                if ($total -ge $MaxTotal) { return }
                if ($f.Length -gt $MaxBytes) { continue }
                # Cloud-only placeholders (OneDrive etc.) would be downloaded by a signature check: skip them.
                if ([int]$f.Attributes -band (0x1000 -bor 0x40000 -bor 0x400000)) { continue }
                $total++
                [pscustomobject]@{ Path = $f.FullName; Name = $f.Name; Length = [long]$f.Length; Created = $f.CreationTime; Modified = $f.LastWriteTime }
            }
        }
    }
}

# One evidence record. A trusted tool's hit that is not proven (see Get-RaTrustVerdict) is a look-alike: never trusted.
function New-RaHit {
    param(
        $Match, [string]$Kind, [string]$Source, [string]$Path = '', [string]$InstallDate = '', [bool]$Running = $false,
        $Facts = $null, [hashtable]$Extra = @{}, [string]$Verdict = 'Proven'
    )
    $tool = $Match.Tool
    $signer = [string](Get-RaProp $Facts 'Signer')
    $status = [string](Get-RaProp $Facts 'SignatureStatus')
    $id = [string]$tool.Id; $name = [string]$tool.Name; $trusted = [bool]$tool.Trusted
    $matched = [string]$Match.Matched
    if ($trusted -and $Verdict -ne 'Proven') {
        $id = "$($tool.Id)-lookalike"
        $name = "Unknown program named like $($tool.Name)"
        $trusted = $false
        $matched = "$matched (named like the shop tool, but not installed or signed like it)"
    }
    $h = [ordered]@{
        ToolId = $id; ToolName = $name; Trusted = $trusted; Kind = $Kind; Source = $Source; Matched = $matched
        Path = $Path; InstallDate = $InstallDate; Running = $Running; Signer = $signer; SignatureStatus = $status
    }
    foreach ($k in @($Extra.Keys)) { $h[$k] = $Extra[$k] }
    [pscustomobject]$h
}

function Find-RemoteAccessHit {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog)
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    $installRoots = @(Get-RaInstallRoot)
    $trustRoots = @(Get-RaTrustRoot)
    $hits = New-Object System.Collections.Generic.List[object]
    $procs = @(Get-RaProcess)
    $running = @{}
    foreach ($p in $procs) { if ($p.Path) { $running[([string]$p.Path).ToLowerInvariant()] = $true } }
    # Windows binaries are matched by name only (no signature check).
    $factsFor = { param([string]$Path)
        if (-not $Path -or (Test-RaUnder $Path @($sysRoot))) { return $null }
        Get-RaCachedFacts -Path $Path
    }
    $leaf = { param([string]$Path) if ($Path) { Split-Path -Leaf $Path } else { '' } }
    # Hits are recorded with a verdict and built at the end, so an unproven Installed/Service/Process hit
    # can borrow proof from another proven hit of the same tool.
    $recs = New-Object System.Collections.Generic.List[object]
    $add = { param($Match, [string]$Kind, [string]$Source, [string]$Path, [string]$InstallDate, [bool]$IsRunning, $Facts, [hashtable]$Extra, [string]$ProofPath, [bool]$machineEntry = $true)
        $verdict = 'Proven'
        if ([bool]$Match.Tool.Trusted) {
            if (-not $PSBoundParameters.ContainsKey('ProofPath')) { $ProofPath = $Path }
            $verdict = Get-RaTrustVerdict -Tool $Match.Tool -Facts $Facts -Path $ProofPath -TrustRoots $trustRoots
            if ($ProofPath -eq '*deny*' -and $verdict -ne 'Proven') { $verdict = 'Lookalike' }
        }
        $seeds = ($Kind -ne 'Installed') -or $machineEntry
        $recs.Add([pscustomobject]@{ Match = $Match; Kind = $Kind; Source = $Source; Path = $Path; Date = $InstallDate; Running = $IsRunning; Facts = $Facts; Extra = $Extra; Verdict = $verdict; Seeds = $seeds })
    }

    foreach ($e in @(Get-ArpEntry -AllUsers)) {
        $m = Find-RemoteToolMatch -Catalog $Catalog -DisplayName ([string]$e.DisplayName) -Publisher ([string](Get-RaProp $e 'Publisher'))
        if (-not $m) { continue }
        $loc = ([string](Get-RaProp $e 'InstallLocation')).Trim().Trim('"').TrimEnd('\')
        $isRunning = $false
        if ($loc.Length -gt 3) {
            foreach ($rp in @($running.Keys)) { if ($rp.StartsWith($loc.ToLowerInvariant() + '\')) { $isRunning = $true; break } }
        }
        # Judge the entry by its uninstaller or icon program. If such a program exists its own path decides.
        # The install folder is a fallback only for a machine-wide entry (a per-user entry is writable without admin)
        # and only when that folder exists.
        $machine = ([string](Get-RaProp $e 'Scope')) -in @('Machine', 'Machine32')
        $proof = ''; $efacts = $null; $cand = ''
        foreach ($cmd in @([string](Get-RaProp $e 'UninstallString'), [string](Get-RaProp $e 'QuietUninstallString'), [string](Get-RaProp $e 'DisplayIcon'))) {
            $ex = (Split-RaCommandLine -CommandLine ($cmd -replace ',\s*-?\d+\s*$', '')).Exe
            if (-not $ex -or $ex -notmatch '(?i)\.exe$' -or $ex -match '(?i)\\msiexec\.exe$') { continue }
            $f = & $factsFor $ex
            if ($f -and [string]$f.SignatureStatus -and [string]$f.SignatureStatus -ne 'Unknown') { $efacts = $f; $cand = $ex; break }
            if (-not $cand -and (Test-Path -LiteralPath $ex -PathType Leaf)) { $cand = $ex }
        }
        if ($efacts) { $proof = $cand }
        elseif ($cand) { $proof = $cand }
        elseif ($loc -and (Test-Path -LiteralPath $loc -PathType Container)) { $proof = $loc + '\x' }
        if (-not $efacts -and -not $machine -and $proof) { $proof = '*deny*' }
        & $add $m 'Installed' 'Uninstall entry' ([string](Get-RaProp $e 'KeyPath')) (ConvertTo-RaDate ([string](Get-RaProp $e 'InstallDate'))) $isRunning $efacts @{
            DisplayName = [string]$e.DisplayName; UninstallString = [string](Get-RaProp $e 'UninstallString')
            QuietUninstallString = [string](Get-RaProp $e 'QuietUninstallString'); Scope = [string](Get-RaProp $e 'Scope'); InstallLocation = $loc
        } $proof $machine
    }
    foreach ($s in @(Get-RaService)) {
        $facts = & $factsFor ([string]$s.Path)
        $m = Find-RemoteToolMatch -Catalog $Catalog -ServiceName ([string]$s.Name) -ServiceDisplayName ([string]$s.DisplayName) -FileName (& $leaf ([string]$s.Path)) -Facts $facts
        if (-not $m) { continue }
        & $add $m 'Service' 'Service' ([string]$s.Path) '' ([string]$s.State -eq 'Running') $facts @{ ServiceName = [string]$s.Name; StartMode = [string]$s.StartMode }
    }
    foreach ($p in $procs) {
        $path = [string]$p.Path
        $facts = & $factsFor $path
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName ([string]$p.Name) -Facts $facts
        if (-not $m) { continue }
        $kind = 'Process'
        if ($path -and -not (Test-RaUnder $path (@($installRoots) + @($sysRoot)))) { $kind = 'Portable' }
        & $add $m $kind 'Running process' $path '' $true $facts @{ ProcessId = [int]$p.Id; ProcessStart = [string](Get-RaProp $p 'StartTime') }
    }
    foreach ($t in @(Get-RaScheduledTask)) {
        if ([string]$t.TaskPath -like '\Microsoft\*') { continue }
        $facts = & $factsFor ([string]$t.Exe)
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName (& $leaf ([string]$t.Exe)) -Facts $facts
        if (-not $m) { continue }
        & $add $m 'Task' 'Scheduled task' ([string]$t.Exe) (ConvertTo-RaDate ([string]$t.Date)) $false $facts @{ TaskName = [string]$t.Name }
    }
    foreach ($s in @(Get-RaStartupEntry)) {
        $facts = & $factsFor ([string]$s.Exe)
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName (& $leaf ([string]$s.Exe)) -Facts $facts
        if (-not $m) { continue }
        & $add $m 'Startup' 'Startup entry' ([string]$s.Exe) '' $false $facts @{ StartupName = [string]$s.Name; StartupLocation = [string]$s.Location }
    }
    foreach ($f in @(Get-RaPortableCandidate -Roots @(Get-RaUserFolder))) {
        $facts = Get-RaCachedFacts -Path ([string]$f.Path)
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName ([string]$f.Name) -Facts $facts
        if (-not $m) { continue }
        $created = ''
        if ($f.Created -is [datetime]) { $created = $f.Created.ToString('yyyy-MM-dd') }
        & $add $m 'Portable' 'File in a user folder' ([string]$f.Path) $created ($running.ContainsKey(([string]$f.Path).ToLowerInvariant())) $facts @{ Size = [long]$f.Length }
    }
    $provenTools = @{}
    foreach ($r in $recs) { if ($r.Verdict -eq 'Proven' -and $r.Seeds -and [bool]$r.Match.Tool.Trusted) { $provenTools[[string]$r.Match.Tool.Id] = $true } }
    foreach ($r in $recs) {
        $verdict = $r.Verdict
        if ($verdict -eq 'Unproven') {
            $verdict = 'Lookalike'
            if ($provenTools.ContainsKey([string]$r.Match.Tool.Id) -and @('Installed', 'Service', 'Process') -contains $r.Kind) { $verdict = 'Proven' }
        }
        $hits.Add((New-RaHit -Match $r.Match -Kind $r.Kind -Source $r.Source -Path $r.Path -InstallDate $r.Date -Running $r.Running -Facts $r.Facts -Extra $r.Extra -Verdict $verdict))
    }
    $hits.ToArray()
}

function Get-RemoteAccessTool {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [AllowEmptyCollection()][object[]]$Hits = @())
    if (-not $PSBoundParameters.ContainsKey('Hits')) { $Hits = @(Find-RemoteAccessHit -Catalog $Catalog) }
    $order = New-Object System.Collections.Generic.List[string]
    $groups = @{}
    foreach ($h in @($Hits | Where-Object { $_ })) {
        $id = [string]$h.ToolId
        if (-not $groups.ContainsKey($id)) { $groups[$id] = New-Object System.Collections.Generic.List[object]; $order.Add($id) }
        $groups[$id].Add($h)
    }
    foreach ($id in $order) {
        $g = @($groups[$id].ToArray())
        $kinds = @()
        foreach ($x in $g) { if ($kinds -notcontains [string]$x.Kind) { $kinds += [string]$x.Kind } }
        $dates = @($g | ForEach-Object { [string]$_.InstallDate } | Where-Object { $_ } | Sort-Object)
        $evidence = @($g | ForEach-Object {
            $where = 'no path'
            if ($_.Path) { $where = [string]$_.Path }
            '{0}: {1} ({2})' -f $_.Source, $_.Matched, $where
        })
        [pscustomobject]@{
            Id = $id; Name = [string]$g[0].ToolName; Trusted = [bool]$g[0].Trusted
            Kinds = $kinds
            InstallDate = [string](@($dates) | Select-Object -First 1)
            Running = (@($g | Where-Object { $_.Running }).Count -gt 0)
            Signer = [string](@($g | ForEach-Object { [string]$_.Signer } | Where-Object { $_ }) | Select-Object -First 1)
            Entries = @($g | Where-Object { $_.Kind -eq 'Installed' })
            Services = @(@($g | Where-Object { $_.Kind -eq 'Service' } | ForEach-Object { [string]$_.ServiceName }) | Select-Object -Unique)
            ProcessIds = @(@($g | Where-Object { $_.PSObject.Properties['ProcessId'] } | ForEach-Object { [int]$_.ProcessId }) | Select-Object -Unique)
            ProcessInfo = @($g | Where-Object { $_.PSObject.Properties['ProcessId'] } | ForEach-Object { @{ Id = [int]$_.ProcessId; Path = [string]$_.Path; Start = [string]$_.ProcessStart } })
            PortableFiles = @(@($g | Where-Object { $_.Kind -eq 'Portable' -and $_.Path } | ForEach-Object { [string]$_.Path }) | Select-Object -Unique)
            Evidence = $evidence
            Hits = $g
        }
    }
}

function Format-RemoteAccessTool {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Tool)
    $parts = @("$($Tool.Name) ($(@($Tool.Kinds) -join ', '))")
    if ($Tool.InstallDate) { $parts += "since $($Tool.InstallDate)" }
    if ($Tool.Running) { $parts += 'running now' } else { $parts += 'not running' }
    if ($Tool.Signer) { $parts += "signed by $($Tool.Signer)" }
    $parts -join '; '
}

# ---- Removal (changes the PC; only tools the technician ticked) ----

function Read-RemoteAccessState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    $st = @{ asked = $false; unattended = $false; tools = @{} }
    $p = Join-Path $SessionDirectory 'remote-access.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $st.asked = [bool](Get-RaProp $doc 'asked')
    $st.unattended = [bool](Get-RaProp $doc 'unattended')
    $tools = Get-RaProp $doc 'tools'
    if ($tools) {
        foreach ($q in $tools.PSObject.Properties) {
            $v = $q.Value
            $st.tools[$q.Name] = @{
                name = [string](Get-RaProp $v 'name')
                kinds = @(@(Get-RaProp $v 'kinds') | Where-Object { $_ } | ForEach-Object { [string]$_ })
                installDate = [string](Get-RaProp $v 'installDate'); running = [bool](Get-RaProp $v 'running')
                decision = [string](Get-RaProp $v 'decision'); outcome = [string](Get-RaProp $v 'outcome'); text = [string](Get-RaProp $v 'text')
            }
        }
    }
    $st
}

function Save-RemoteAccessState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $doc = [ordered]@{ asked = [bool]$State.asked; unattended = [bool]$State.unattended; tools = $State.tools }
    $p = Join-Path $SessionDirectory 'remote-access.json'
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
    try { Move-Item -LiteralPath "$p.tmp" -Destination $p -Force -ErrorAction Stop }
    catch {
        try { [IO.File]::Delete("$p.tmp") } catch { $null = $_ }
        throw
    }
}

# Never deletes: the file is moved (renamed so it cannot be started) and recorded with its hash.
# A manifest problem never undoes the move: the result carries manifestError instead.
function Move-ItemToQuarantine {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$Path, [string]$Reason = '')
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "File not found: $Path" }
    $dir = Join-Path $SessionDirectory 'quarantine'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $item = Get-Item -LiteralPath $Path -Force
    $hash = ''
    try { $hash = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant() } catch { $hash = '' }
    $dest = Join-Path $dir ('{0}-{1}.quarantine' -f [guid]::NewGuid().ToString('N').Substring(0, 8), $item.Name)
    Move-Item -LiteralPath $item.FullName -Destination $dest -ErrorAction Stop
    $entry = [pscustomobject]([ordered]@{ original = $item.FullName; quarantined = $dest; sha256 = $hash; size = [long]$item.Length; reason = $Reason; movedAt = (Get-Date).ToString('o') })
    $manifest = Join-Path $dir 'manifest.json'
    $err = ''
    try {
        $list = @()
        if (Test-Path -LiteralPath $manifest -PathType Leaf) {
            try { $list = @([IO.File]::ReadAllText($manifest, [Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ }) }
            catch {
                # Keep the unreadable manifest for the technician instead of discarding it.
                Move-Item -LiteralPath $manifest -Destination (Join-Path $dir ('manifest.corrupt-{0}.json' -f (Get-Date).ToString('yyyyMMddHHmmss'))) -Force -ErrorAction Stop
                $list = @()
            }
        }
        $list += $entry
        [IO.File]::WriteAllText("$manifest.tmp", (ConvertTo-Json -InputObject @($list) -Depth 4), (New-Object Text.UTF8Encoding $false))
        Move-Item -LiteralPath "$manifest.tmp" -Destination $manifest -Force -ErrorAction Stop
    } catch { $err = [string]$_.Exception.Message }
    Add-Member -InputObject $entry -NotePropertyName manifestError -NotePropertyValue $err
    $entry
}

function ConvertTo-RaArgumentList {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    foreach ($m in [regex]::Matches([string]$Text, '"([^"]*)"|(\S+)')) {
        if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
    }
}

# Uninstall strings come from the registry, which a standard user can write: never run interpreters.
$script:RaBlockedUninstallers = @('cmd', 'powershell', 'powershell_ise', 'pwsh', 'wscript', 'cscript', 'mshta', 'rundll32', 'regsvr32', 'forfiles', 'explorer', 'conhost',
    'bash', 'wsl', 'schtasks', 'sc', 'reg', 'certutil', 'bitsadmin', 'msiexec', 'wmic', 'msbuild', 'installutil', 'regasm', 'regsvcs', 'curl')

# Read-only Windows Installer lookup of the product name behind a product code ('' when unknown).
function Get-RaMsiProductName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ProductCode)
    $inst = $null
    try {
        $inst = New-Object -ComObject WindowsInstaller.Installer
        foreach ($prop in @('InstalledProductName', 'ProductName')) {
            $n = ''
            try { $n = [string]$inst.ProductInfo($ProductCode, $prop) } catch { $n = '' }
            if ($n.Trim()) { return $n.Trim() }
        }
    } catch { $null = $_ }
    finally { if ($null -ne $inst) { try { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($inst) } catch { $null = $_ } } }
    ''
}

function Get-RaProgramFilesRoot {
    @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432) | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') } | Select-Object -Unique)
}

# True when any folder from the root down to the exe's folder is a reparse point (junction/symlink),
# or cannot be read: such a folder may point somewhere else.
function Test-RaReparseInChain {
    param([Parameter(Mandatory)][string]$Root, [AllowEmptyCollection()][string[]]$Folders = @())
    $cur = $Root
    foreach ($f in @($Folders)) {
        $cur = Join-Path $cur $f
        try {
            $it = Get-Item -LiteralPath $cur -Force -ErrorAction Stop
            if (($it.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
        } catch { return $true }
    }
    $false
}

# Allowlist (the gate). Returns @{ Path; Rule } for an uninstaller that may be run, or $null.
# Never under the Windows folder; runs only when
#  (i)  validly signed by the tool's catalog signer and under Program Files with no junction/symlink on the way, or
#  (ii) machine-wide entries only: a conventionally named uninstaller inside the entry's own folder under
#       Program Files, in a folder named like the tool, with no junction/symlink on the way.
function Resolve-RaUninstallerExe {
    param([AllowEmptyString()][AllowNull()][string]$Exe, $Tool = $null, [AllowEmptyString()][AllowNull()][string]$InstallLocation = '', [bool]$Machine = $false)
    if (-not $Exe -or $Exe -notmatch '^[A-Za-z]:\\' -or $Exe -notmatch '(?i)\.exe$') { return $null }
    $full = ''
    try { $full = [IO.Path]::GetFullPath($Exe) } catch { return $null }
    if ($script:RaBlockedUninstallers -contains ([IO.Path]::GetFileNameWithoutExtension($full)).ToLowerInvariant()) { return $null }
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    if ($sysRoot -and (Test-RaUnder $full @($sysRoot))) { return $null }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $null }
    # Both rules need the program under Program Files: a signed exe elsewhere (Downloads, AppData) may sit
    # next to a planted DLL that it would load elevated.
    $pf = @(Get-RaProgramFilesRoot)
    $root = ''
    foreach ($r in $pf) { if (Test-RaUnder $full @($r)) { $root = $r; break } }
    if (-not $root) { return $null }
    $dir = Split-Path -Parent $full
    $folders = @(($dir.Substring($root.Length).Trim('\') -split '\\') | Where-Object { $_ })
    $signers = @(@(Get-RaProp $Tool 'Signers') | Where-Object { $_ })
    if ($signers.Count -gt 0) {
        $f = Get-RaFileFacts -Path $full
        if ([string](Get-RaProp $f 'SignatureStatus') -eq 'Valid' -and (Test-RaLike ([string](Get-RaProp $f 'Signer')) $signers)) {
            if (Test-RaReparseInChain -Root $root -Folders $folders) { return $null }
            return [pscustomobject]@{ Path = $full; Rule = 'signed' }
        }
    }
    if (-not $Machine) { return $null }
    $leaf = Split-Path -Leaf $full
    $nameOk = ($leaf -like 'unins*.exe') -or ($leaf -like 'uninst*.exe') -or ($leaf -like '*uninstall*.exe')
    if (-not $nameOk) {
        $exes = @(@(Get-RaProp $Tool 'Exes') | Where-Object { $_ })
        if ($exes.Count -gt 0 -and (Test-RaLike $leaf $exes)) { $nameOk = $true }
    }
    if (-not $nameOk) { return $null }
    $loc = ''
    if ($InstallLocation -and $InstallLocation.Trim().Trim('"') -match '^[A-Za-z]:\\') {
        try { $loc = [IO.Path]::GetFullPath($InstallLocation.Trim().Trim('"')).TrimEnd('\') } catch { return $null }
    }
    if ($loc) {
        if (-not ((Test-RaUnder $loc $pf) -and (Test-RaUnder $full @($loc)))) { return $null }
    } else {
        $parent = Split-Path -Parent $dir
        if (-not ($parent -and $parent.TrimEnd('\') -ieq $root)) { return $null }
    }
    $names = @(@(@(Get-RaProp $Tool 'DisplayNames') + @(Get-RaProp $Tool 'Products')) | Where-Object { $_ })
    $named = $false
    foreach ($fo in $folders) { if ($names.Count -gt 0 -and (Test-RaLike $fo $names)) { $named = $true } }
    if (-not $named) { return $null }
    if (Test-RaReparseInChain -Root $root -Folders $folders) { return $null }
    [pscustomobject]@{ Path = $full; Rule = 'location' }
}

function Test-RaUninstallerName {
    param([string]$Path)
    $leaf = Split-Path -Leaf $Path
    ($leaf -like 'unins*.exe') -or ($leaf -like 'uninst*.exe') -or ($leaf -like '*uninstall*.exe')
}

# Ruling 6 (allowlist): MSI product code equal to the entry key AND resolving to a product of this tool,
# then the entry's quiet string, then the catalog switch; the program must pass Resolve-RaUninstallerExe.
# A per-user entry (which a standard user can write) never supplies its own arguments.
function Get-RaUninstallCommand {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Entry, $Tool = $null)
    $quiet = [string](Get-RaProp $Entry 'QuietUninstallString')
    $plain = [string](Get-RaProp $Entry 'UninstallString')
    $loc = [string](Get-RaProp $Entry 'InstallLocation')
    $machine = ([string](Get-RaProp $Entry 'Scope')) -in @('Machine', 'Machine32')
    $silent = [string](Get-RaProp $Tool 'SilentArgs')
    $key = [string](Get-RaProp $Entry 'KeyName')
    if (-not $key) {
        $kp = [string](Get-RaProp $Entry 'Path')
        if (-not $kp) { $kp = [string](Get-RaProp $Entry 'KeyPath') }
        $key = ($kp.TrimEnd('\') -split '\\')[-1]
    }
    # Windows Installer is used for machine-wide entries only: a per-user key can name any product code.
    foreach ($s in @($plain, $quiet)) {
        if (-not $machine) { break }
        $msi = [regex]::Match($s, '(?i)^\s*"?(?:[^"\s]*\\)?msiexec(?:\.exe)?"?\s+.*?/[xi]\s*"?(\{[0-9A-F-]{36}\})')
        if ($msi.Success -and $key -and ($msi.Groups[1].Value -ieq $key)) {
            $names = @(@(@(Get-RaProp $Tool 'DisplayNames') + @(Get-RaProp $Tool 'Products')) | Where-Object { $_ })
            $pname = Get-RaMsiProductName -ProductCode $msi.Groups[1].Value
            if ($pname -and $names.Count -gt 0 -and (Test-RaLike $pname $names)) {
                return [pscustomobject]@{ FilePath = (Join-Path ([string]$env:SystemRoot) 'System32\msiexec.exe'); Arguments = @('/x', $msi.Groups[1].Value, '/qn', '/norestart'); Source = 'msi'
                    ProductName = $pname; ProductCode = $msi.Groups[1].Value }
            }
        }
    }
    if ($quiet.Trim()) {
        $s = Split-RaCommandLine -CommandLine $quiet
        $r = Resolve-RaUninstallerExe -Exe $s.Exe -Tool $Tool -InstallLocation $loc -Machine $machine
        if ($r) {
            if (-not $machine) {
                if ($silent.Trim()) { return [pscustomobject]@{ FilePath = $r.Path; Arguments = @(ConvertTo-RaArgumentList $silent); Source = 'catalog' } }
            } elseif ($r.Rule -eq 'location' -or (Test-RaUninstallerName $r.Path) -or $silent.Trim()) {
                return [pscustomobject]@{ FilePath = $r.Path; Arguments = @(ConvertTo-RaArgumentList $s.Rest); Source = 'quiet' }
            }
        }
    }
    if ($plain.Trim() -and $silent.Trim()) {
        $s = Split-RaCommandLine -CommandLine $plain
        $r = Resolve-RaUninstallerExe -Exe $s.Exe -Tool $Tool -InstallLocation $loc -Machine $machine
        if ($r) { return [pscustomobject]@{ FilePath = $r.Path; Arguments = @(ConvertTo-RaArgumentList $silent); Source = 'catalog' } }
    }
    $null
}

# The program must still be the one that was detected: a reused process id is never stopped.
function Test-RaProcessMatches {
    param($Process, $Expected)
    $expPath = [string](Get-RaProp $Expected 'Path')
    $expStart = [string](Get-RaProp $Expected 'Start')
    if (-not $expPath -and -not $expStart) { return $false }
    if ($expPath) {
        $path = ''
        try { $path = [string](Get-RaProp $Process 'Path') } catch { $path = '' }
        if ($path) { if ($path -ine $expPath) { return $false } }
        else {
            $name = ''
            try { $name = [string](Get-RaProp $Process 'ProcessName') } catch { $name = '' }
            $want = [IO.Path]::GetFileNameWithoutExtension($expPath)
            if (-not $name -or $name -ine $want) { return $false }
        }
    }
    if ($expStart) {
        $cur = $null
        try { $cur = Get-RaProp $Process 'StartTime' } catch { $cur = $null }
        if (-not ($cur -is [datetime]) -and -not $expPath) { return $false }
        $exp = [datetime]::MinValue
        if ($cur -is [datetime] -and [datetime]::TryParse($expStart, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$exp)) {
            if ([math]::Abs(($cur.ToUniversalTime() - $exp.ToUniversalTime()).TotalSeconds) -gt 2) { return $false }
        }
    }
    $true
}

# -Expected maps process id -> @{ Path; Start } from detection. An id without a record is not stopped.
# Skipped ids and the reason are added to -Skipped (a List[string]) when given.
function Stop-RaToolProcess {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][int[]]$ProcessIds = @(), [hashtable]$Expected = @{}, $Skipped = $null,
        [int]$WaitMs = 10000, [int]$PollMs = 250
    )
    $stopped = @()
    foreach ($id in @($ProcessIds)) {
        $p = Get-Process -Id $id -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        if (-not $Expected.ContainsKey($id) -or -not (Test-RaProcessMatches -Process $p -Expected $Expected[$id])) {
            if ($null -ne $Skipped) { $Skipped.Add("Process id $id is no longer the detected program and was left running.") }
            continue
        }
        Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
        $stopped += $id
    }
    $deadline = (Get-Date).AddMilliseconds($WaitMs)
    while ($true) {
        $left = @(@($stopped) | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
        if ($left.Count -eq 0 -or (Get-Date) -ge $deadline) { return $left }
        Start-Sleep -Milliseconds $PollMs
    }
}

# sc.exe returns at once; the bounded poll decides. Disabled in every case, so a failed uninstall
# does not leave the tool starting again at the next boot.
function Stop-RaToolService {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [int]$WaitMs = 30000, [int]$PollMs = 500)
    $pattern = [Management.Automation.WildcardPattern]::Escape($Name)
    if (-not (Get-Service -Name $pattern -ErrorAction SilentlyContinue)) { return $true }
    $null = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'stop', $Name -TimeoutSec 60
    $deadline = (Get-Date).AddMilliseconds($WaitMs)
    $stopped = $false
    while ($true) {
        $s = Get-Service -Name $pattern -ErrorAction SilentlyContinue
        if (-not $s -or [string]$s.Status -eq 'Stopped') { $stopped = $true; break }
        if ((Get-Date) -ge $deadline) { break }
        Start-Sleep -Milliseconds $PollMs
    }
    $null = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'config', $Name, 'start=', 'disabled' -TimeoutSec 60
    $stopped
}

# Program files of a tool that has no trusted uninstaller. Only files that look like the tool
# (catalog exe names, or validly signed by the catalog signer) are offered; never under the Windows folder.
function Get-RaFallbackFile {
    param($Entry, $CatTool)
    $found = New-Object System.Collections.Generic.List[string]
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    $patterns = @(@(Get-RaProp $CatTool 'Exes') | Where-Object { $_ })
    $signers = @(@(Get-RaProp $CatTool 'Signers') | Where-Object { $_ })
    $machine = ([string](Get-RaProp $Entry 'Scope')) -in @('Machine', 'Machine32')
    $pfRoots = @(Get-RaProgramFilesRoot)
    $looksLikeTool = {
        param($Full)
        $leaf = Split-Path -Leaf $Full
        $signerOnly = (-not $machine) -and (Test-RaUnder $Full $pfRoots)
        if (-not $signerOnly -and $patterns.Count -gt 0 -and (Test-RaLike $leaf $patterns)) { return $true }
        if ($signers.Count -gt 0) {
            $f = Get-RaFileFacts -Path $Full
            if ([string](Get-RaProp $f 'SignatureStatus') -eq 'Valid' -and (Test-RaLike ([string](Get-RaProp $f 'Signer')) $signers)) { return $true }
        }
        $false
    }
    foreach ($c in @([string](Get-RaProp $Entry 'QuietUninstallString'), [string](Get-RaProp $Entry 'UninstallString'))) {
        if (-not $c.Trim()) { continue }
        $x = (Split-RaCommandLine -CommandLine $c).Exe
        if (-not ($x -and $x -match '^[A-Za-z]:\\' -and $x -match '(?i)\.exe$')) { continue }
        $full = ''
        try { $full = [IO.Path]::GetFullPath($x) } catch { continue }
        if ($script:RaBlockedUninstallers -contains ([IO.Path]::GetFileNameWithoutExtension($full)).ToLowerInvariant()) { continue }
        if ($sysRoot -and (Test-RaUnder $full @($sysRoot))) { continue }
        if ((Test-Path -LiteralPath $full -PathType Leaf) -and (& $looksLikeTool $full) -and -not $found.Contains($full)) { $found.Add($full) }
    }
    $loc = ([string](Get-RaProp $Entry 'InstallLocation')).Trim().Trim('"')
    if ($loc -notmatch '^[A-Za-z]:\\') { $loc = '' }
    if ($loc -and (Test-Path -LiteralPath $loc -PathType Container) -and $loc -notmatch '^[A-Za-z]:\\?$' -and -not ($sysRoot -and (Test-RaUnder ($loc.TrimEnd('\') + '\x') @($sysRoot)))) {
        foreach ($f in @(Get-ChildItem -LiteralPath $loc -Filter '*.exe' -File -ErrorAction SilentlyContinue | Select-Object -First 50)) {
            if ((& $looksLikeTool $f.FullName) -and -not $found.Contains($f.FullName)) { $found.Add($f.FullName) }
        }
    }
    $found.ToArray()
}

# What removal will do, decided once: shown in the Confirm text and executed by Remove-RemoteTool.
function Get-RaRemovalPlan {
    param([Parameter(Mandatory)]$Tool, [Parameter(Mandatory)]$Catalog)
    $baseId = ([string]$Tool.Id) -replace '-lookalike$', ''
    $catTool = @($Catalog.Tools | Where-Object { $_.Id -eq $baseId }) | Select-Object -First 1
    $steps = New-Object System.Collections.Generic.List[object]
    $files = New-Object System.Collections.Generic.List[string]
    if ($catTool -and [bool]$catTool.Trusted) {
        # A program named like the shop tool: nothing is ever uninstalled (no program, no Windows Installer),
        # because any uninstaller found could be the real shop tool's. Only files that are not proven to be
        # the shop tool are moved; its entries are left for the technician.
        $cands = New-Object System.Collections.Generic.List[string]
        foreach ($e in @($Tool.Entries)) {
            $steps.Add([pscustomobject]@{ Label = [string](Get-RaProp $e 'DisplayName'); Command = $null; Leftover = $true })
            foreach ($f in @(Get-RaFallbackFile -Entry $e -CatTool $catTool)) { if (-not $cands.Contains($f)) { $cands.Add($f) } }
        }
        foreach ($p in @($Tool.PortableFiles)) { if ($p -and -not $cands.Contains([string]$p)) { $cands.Add([string]$p) } }
        foreach ($f in $cands) { if (-not (Test-RaShopFile -Path $f -CatTool $catTool)) { $files.Add($f) } }
        return [pscustomobject]@{ Steps = $steps.ToArray(); Files = $files.ToArray(); ShopLookalike = $true }
    }
    foreach ($e in @($Tool.Entries)) {
        $cmd = Get-RaUninstallCommand -Entry $e -Tool $catTool
        $steps.Add([pscustomobject]@{ Label = [string](Get-RaProp $e 'DisplayName'); Command = $cmd })
        if (-not $cmd) { foreach ($f in @(Get-RaFallbackFile -Entry $e -CatTool $catTool)) { if (-not $files.Contains($f)) { $files.Add($f) } } }
    }
    foreach ($p in @($Tool.PortableFiles)) { if ($p -and -not $files.Contains([string]$p)) { $files.Add([string]$p) } }
    [pscustomobject]@{ Steps = $steps.ToArray(); Files = $files.ToArray(); ShopLookalike = $false }
}

# True when a file may be the real shop tool: under its install folder, or proven by its signature.
# An unreadable path counts as the shop tool (never moved).
function Test-RaShopFile {
    param([AllowEmptyString()][AllowNull()][string]$Path, $CatTool)
    if (-not $Path) { return $true }
    $roots = @(Get-RaTrustRoot)
    if (Test-RaUnderTrustRoot $Path $roots) { return $true }
    $full = ''
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return $true }
    $facts = $null
    if (Test-Path -LiteralPath $full -PathType Leaf) { $facts = Get-RaFileFacts -Path $full }
    (Get-RaTrustVerdict -Tool $CatTool -Facts $facts -Path $full -TrustRoots $roots) -eq 'Proven'
}

function Format-RaRemovalPlan {
    param([Parameter(Mandatory)]$Plan)
    $parts = @()
    foreach ($s in @($Plan.Steps)) {
        if ($s.Command) {
            $argText = (@($s.Command.Arguments) | ForEach-Object { if ([string]$_ -match '\s') { '"' + $_ + '"' } else { [string]$_ } }) -join ' '
            $line = ('Will run: ' + ([string]$s.Command.FilePath + ' ' + $argText).Trim() + '.')
            if ([string](Get-RaProp $s.Command 'Source') -eq 'msi') { $line = "Windows Installer will remove '$($s.Command.ProductName)' ($($s.Command.ProductCode)). $line" }
            $parts += $line
        }
        elseif ([bool](Get-RaProp $s 'Leftover')) { $parts += "'$($s.Label)' is named like the shop tool: no uninstaller is run and the entry is left for the technician." }
        else { $parts += "'$($s.Label)' has no trusted silent uninstaller." }
    }
    if (@($Plan.Files).Count -gt 0) { $parts += "Files will be moved to quarantine: $(@($Plan.Files) -join '; ')." }
    $parts -join ' '
}

# A leftover uninstall entry: its non-MSI uninstaller is gone, and no program file of the tool remains.
function Test-RaLeftoverEntry {
    param($Hit, $CatTool)
    $cands = @()
    foreach ($c in @([string](Get-RaProp $Hit 'QuietUninstallString'), [string](Get-RaProp $Hit 'UninstallString'))) {
        if (-not $c.Trim()) { continue }
        if ($c -match '(?i)msiexec') { return $false }
        $x = (Split-RaCommandLine -CommandLine $c).Exe
        if ($x -and $x -match '^[A-Za-z]:\\' -and $x -match '(?i)\.exe$') { $cands += $x }
    }
    if ($cands.Count -eq 0) { return $false }
    foreach ($x in $cands) { if (Test-Path -LiteralPath $x -PathType Leaf) { return $false } }
    $loc = ([string](Get-RaProp $Hit 'InstallLocation')).Trim().Trim('"')
    if ($loc -notmatch '^[A-Za-z]:\\') { $loc = '' }
    $patterns = @(@(Get-RaProp $CatTool 'Exes') | Where-Object { $_ })
    if ($loc -and $patterns.Count -gt 0 -and (Test-Path -LiteralPath $loc -PathType Container)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $loc -Filter '*.exe' -File -ErrorAction SilentlyContinue | Select-Object -First 50)) {
            if (Test-RaLike ([string]$f.Name) $patterns) { return $false }
        }
    }
    $true
}

# Shared by removal and Verify: what is still active for a tool, and which entries are only leftovers.
function Get-RaToolStatus {
    param($Summary, [Parameter(Mandatory)]$Catalog)
    $baseId = ([string]$Summary.Id) -replace '-lookalike$', ''
    $catTool = @($Catalog.Tools | Where-Object { $_.Id -eq $baseId }) | Select-Object -First 1
    $hits = @($Summary.Hits | Where-Object { @('Installed', 'Service', 'Process', 'Portable') -contains [string]$_.Kind })
    $other = @($hits | Where-Object { [string]$_.Kind -ne 'Installed' })
    $active = New-Object System.Collections.Generic.List[object]
    $left = New-Object System.Collections.Generic.List[object]
    foreach ($h in $hits) {
        if ([string]$h.Kind -ne 'Installed') { $active.Add($h); continue }
        if ($other.Count -eq 0 -and (Test-RaLeftoverEntry -Hit $h -CatTool $catTool)) { $left.Add($h) } else { $active.Add($h) }
    }
    [pscustomobject]@{ Active = $active.ToArray(); Leftover = $left.ToArray() }
}

function Remove-RemoteTool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Tool, [Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory,
        [int]$TimeoutSec = 600, [int]$WaitMs = 30000, [int]$PollMs = 500
    )
    # Shop (trusted) tools are never removed, whoever calls this.
    if ([bool](Get-RaProp $Tool 'Trusted')) { return [pscustomobject]@{ Outcome = 'Failed'; Text = 'This is the shop tool and is never removed.'; Reboot = $false } }
    $notes = New-Object System.Collections.Generic.List[string]
    $reboot = $false
    $plan = Get-RaRemovalPlan -Tool $Tool -Catalog $Catalog
    $shopLike = [bool](Get-RaProp $plan 'ShopLookalike')
    $baseId = ([string]$Tool.Id) -replace '-lookalike$', ''
    $catTool = @($Catalog.Tools | Where-Object { $_.Id -eq $baseId }) | Select-Object -First 1
    $expected = @{}
    foreach ($pi in @(Get-RaProp $Tool 'ProcessInfo')) {
        if (-not $pi) { continue }
        $pPath = [string](Get-RaProp $pi 'Path')
        # Named like the shop tool: a process that may be the real shop tool (no path, its folder, its signature) is never stopped.
        if ($shopLike -and (Test-RaShopFile -Path $pPath -CatTool $catTool)) { continue }
        $expected[[int](Get-RaProp $pi 'Id')] = @{ Path = $pPath; Start = [string](Get-RaProp $pi 'Start') }
    }
    $skipped = New-Object System.Collections.Generic.List[string]
    $pids = @($Tool.ProcessIds)
    if ($shopLike) { $pids = @($pids | Where-Object { $expected.ContainsKey([int]$_) }) }
    $left = @(Stop-RaToolProcess -ProcessIds $pids -Expected $expected -Skipped $skipped -WaitMs ([math]::Min($WaitMs, 10000)) -PollMs ([math]::Min($PollMs, 250)))
    foreach ($sk in $skipped) { $notes.Add($sk) }
    if ($left.Count -gt 0) { $notes.Add("Still running after stop: process id(s) $($left -join ', ').") }
    foreach ($s in @($Tool.Services)) {
        if ($shopLike) { $notes.Add("Service '$s' is named like the shop tool and was left for the technician to review."); continue }
        if (-not (Stop-RaToolService -Name $s -WaitMs $WaitMs -PollMs $PollMs)) { $notes.Add("Service '$s' did not stop; it was set to disabled.") }
    }
    $ranCommand = $false
    foreach ($st in @($plan.Steps)) {
        $label = [string]$st.Label
        $cmd = $st.Command
        if ([bool](Get-RaProp $st 'Leftover')) {
            $notes.Add("'$label' is named like the shop tool; no uninstaller was run. Review the entry by hand.")
            continue
        }
        if (-not $cmd) {
            if (@($plan.Files).Count -eq 0) { $notes.Add("'$label' has no trusted silent uninstaller; remove it in Settings > Apps.") }
            else { $notes.Add("'$label' has no trusted silent uninstaller; its program files are moved to quarantine instead.") }
            continue
        }
        $ranCommand = $true
        $r = Invoke-Tool -FilePath $cmd.FilePath -ArgumentList @($cmd.Arguments) -TimeoutSec $TimeoutSec
        if ($r.TimedOut) { $notes.Add("The uninstaller for '$label' did not finish within $TimeoutSec seconds."); continue }
        $code = [int]$r.ExitCode
        if (@(3010, 1641) -contains $code) { $reboot = $true }
        elseif (@(0, 1605) -notcontains $code) { $notes.Add("The uninstaller for '$label' ended with exit code $code.") }
    }
    $quarantined = 0
    foreach ($p in @($plan.Files)) {
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        $q = $null
        try { $q = Move-ItemToQuarantine -SessionDirectory $SessionDirectory -Path $p -Reason "Remote-control program: $($Tool.Name)" }
        catch { $notes.Add("Could not move '$p' to quarantine: $($_.Exception.Message)"); continue }
        $quarantined++
        $me = [string](Get-RaProp $q 'manifestError')
        if ($me) { $notes.Add("Moved '$p' to $($q.quarantined) but the quarantine manifest was not updated: $me") }
    }
    # Ruling 24: entries, services, processes and portable files count; leftover tasks and Run entries are listed.
    $still = @(Get-RemoteAccessTool -Catalog $Catalog | Where-Object { $_.Id -eq $Tool.Id })
    $active = @()
    if ($still.Count -gt 0) {
        $status = Get-RaToolStatus -Summary $still[0] -Catalog $Catalog
        $active = @($status.Active)
        foreach ($lh in @($status.Leftover)) {
            $kn = (([string](Get-RaProp $lh 'Path')).TrimEnd('\') -split '\\') | Select-Object -Last 1
            $notes.Add("Leftover uninstall entry ${kn}: the program files are gone; Settings > Apps may still list it.")
        }
        foreach ($l in @($still[0].Hits | Where-Object { @('Task', 'Startup') -contains [string]$_.Kind })) { $notes.Add("Leftover $(([string]$l.Source).ToLower()): $($l.Path).") }
    }
    $outcome = 'Removed'
    if ($active.Count -gt 0) {
        # Still active until the restart: never recorded as removed (Verify after the restart decides).
        if ($reboot) { $outcome = 'PendingRestart'; $notes.Add('A restart finishes the removal.') }
        else {
            $outcome = 'Failed'
            $notes.Add("Still present: $(@($active | Select-Object -First 3 | ForEach-Object { "$($_.Source) $($_.Path)" }) -join '; ').")
        }
    } elseif ($quarantined -gt 0 -and -not $ranCommand) { $notes.Add('Removed by quarantine.') }
    [pscustomobject]@{ Outcome = $outcome; Text = ($notes -join ' '); Reboot = $reboot }
}

function Invoke-RemoteToolRemoval {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][scriptblock]$Confirm,
        [switch]$Unattended, [int]$TimeoutSec = 600, [int]$WaitMs = 30000, [int]$PollMs = 500
    )
    $state = Read-RemoteAccessState -SessionDirectory $SessionDirectory
    $state.asked = $true
    $state.unattended = [bool]$Unattended
    # Trusted (shop) tools are never offered.
    $tools = @(Get-RemoteAccessTool -Catalog $Catalog | Where-Object { -not $_.Trusted })
    $chosen = @()
    foreach ($t in $tools) {
        $rec = @{ name = [string]$t.Name; kinds = @($t.Kinds); installDate = [string]$t.InstallDate; running = [bool]$t.Running; decision = 'declined'; outcome = 'Kept'; text = '' }
        if ($Unattended) {
            $rec.decision = 'not-asked'
            $rec.outcome = 'NotRemoved'
        } else {
            $planText = ''
            try { $planText = Format-RaRemovalPlan -Plan (Get-RaRemovalPlan -Tool $t -Catalog $Catalog) } catch { $planText = '' }
            $q = ('Remove remote-control program: {0}? {1} Uninstalling cannot be undone; portable copies are moved to quarantine.' -f (Format-RemoteAccessTool -Tool $t), $planText).Replace('?  ', '? ')
            $ok = $false
            try { $ok = [bool](& $Confirm $q) } catch { $ok = $false }
            if ($ok) { $rec.decision = 'approved'; $rec.outcome = ''; $chosen += $t }
        }
        $state.tools[[string]$t.Id] = $rec
    }
    Save-RemoteAccessState -SessionDirectory $SessionDirectory -State $state
    if ($chosen.Count -eq 0) {
        if ($tools.Count -eq 0) { return @{ Removed = 0 } }
        return @{ Declined = $true; Detail = 'No remote-control program was chosen for removal.' }
    }
    $reboot = $false
    $removed = 0
    foreach ($t in $chosen) {
        $r = $null
        try { $r = Remove-RemoteTool -Tool $t -Catalog $Catalog -SessionDirectory $SessionDirectory -TimeoutSec $TimeoutSec -WaitMs $WaitMs -PollMs $PollMs }
        catch { $r = [pscustomobject]@{ Outcome = 'Failed'; Text = "Removal error: $($_.Exception.Message)"; Reboot = $false } }
        $state.tools[[string]$t.Id].outcome = [string]$r.Outcome
        $state.tools[[string]$t.Id].text = [string]$r.Text
        if ($r.Reboot) { $reboot = $true }
        if ($r.Outcome -eq 'Removed') { $removed++ }
        Save-RemoteAccessState -SessionDirectory $SessionDirectory -State $state
    }
    @{ NeedsReboot = $reboot; Removed = $removed }
}

function Test-RemoteToolsRemoved {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory)
    $state = Read-RemoteAccessState -SessionDirectory $SessionDirectory
    if (-not $state.asked) { return @{ Passed = $false; Detail = 'Remote-control programs have not been reviewed yet.'; Report = '' } }
    $ids = @($state.tools.Keys | Sort-Object)
    if ($ids.Count -eq 0) { return @{ Passed = $true; Detail = 'No remote-control program was found.'; Report = '' } }
    $now = @(Get-RemoteAccessTool -Catalog $Catalog)
    $approved = @($ids | Where-Object { $state.tools[$_].decision -eq 'approved' })
    $left = @()
    foreach ($id in $approved) {
        $t = @($now | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
        $active = @()
        if ($t) { $active = @((Get-RaToolStatus -Summary $t -Catalog $Catalog).Active) }
        if ($active.Count -gt 0) { $left += $id; $state.tools[$id].outcome = 'Failed' } else { $state.tools[$id].outcome = 'Removed' }
    }
    Save-RemoteAccessState -SessionDirectory $SessionDirectory -State $state
    $nameOf = { param($Id) [string]$state.tools[$Id].name }
    $kept = @($ids | Where-Object { $state.tools[$_].decision -eq 'declined' })
    $notAsked = @($ids | Where-Object { $state.tools[$_].decision -eq 'not-asked' })
    $shop = @($now | Where-Object { $_.Trusted } | ForEach-Object { [string]$_.Name })
    $parts = @()
    if ($approved.Count -eq 0) { $parts += 'No remote-control program was chosen for removal.' }
    else { $parts += "Removed $($approved.Count - $left.Count) of $($approved.Count) chosen program(s)." }
    # Detail goes to the action log: catalog tool names and counts only (the notes, with paths, stay in remote-access.json).
    if ($left.Count -gt 0) { $parts += "Still present: $(@($left | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    if ($kept.Count -gt 0) { $parts += "Kept at the technician's choice: $(@($kept | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    if ($notAsked.Count -gt 0) { $parts += "Not reviewed (unattended run): $(@($notAsked | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    if ($shop.Count -gt 0) { $parts += "Shop tool left in place: $($shop -join ', ')." }
    $report = ''
    if ($left.Count -gt 0) { $report = "Remote-control software that could not be removed: $(@($left | ForEach-Object { & $nameOf $_ }) -join ', '). Further service is recommended." }
    @{ Passed = ($approved.Count -gt 0 -and $left.Count -eq 0); Detail = ($parts -join ' '); Report = $report }
}

Export-ModuleMember -Function Get-RemoteToolCatalogPath, Read-RemoteToolCatalog, Test-RaLike, Get-RaSignerName, Find-RemoteToolMatch, Split-RaCommandLine, Clear-RaFactsCache, Get-RaFileFacts, Get-RaCachedFacts, Get-RaService, Get-RaProcess, Get-RaScheduledTask, Get-RaStartupEntry, Get-RaUserProfile, Get-RaUserFolder, Get-RaPortableCandidate, Find-RemoteAccessHit, Get-RemoteAccessTool, Format-RemoteAccessTool, Read-RemoteAccessState, Save-RemoteAccessState, Move-ItemToQuarantine, ConvertTo-RaArgumentList, Get-RaUninstallCommand, Stop-RaToolProcess, Stop-RaToolService, Remove-RemoteTool, Invoke-RemoteToolRemoval, Test-RemoteToolsRemoved, Get-RaMsiProductName, Get-RaTrustVerdict, Get-RaTrustRoot
