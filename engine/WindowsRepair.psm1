Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Reasons a restart is pending, one per registry marker. Emits nothing when none is set; callers wrap in @().
function Get-PendingRebootReason {
    [CmdletBinding()]
    param()
    if (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') {
        'Windows servicing is waiting for a restart (RebootPending).'
    }
    if (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
        'Windows Update is waiting for a restart (RebootRequired).'
    }
    $sm = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name 'PendingFileRenameOperations' -ErrorAction SilentlyContinue
    if ($sm -and $sm.PSObject.Properties['PendingFileRenameOperations']) {
        $ops = @(@($sm.PendingFileRenameOperations) | Where-Object { $_ })
        if ($ops.Count -gt 0) { 'Files are waiting to be replaced at the next restart (PendingFileRenameOperations).' }
    }
}

# The last non-empty lines of a tool's output, joined, for error messages.
function Get-ToolTail {
    param([AllowEmptyString()][string]$Text, [int]$Lines = 3)
    $l = @(([string]$Text) -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($l.Count -eq 0) { return '' }
    ($l | Select-Object -Last $Lines) -join ' '
}

function ConvertFrom-DismHealthText {
    [CmdletBinding()]
    param([Parameter(Position = 0)][AllowEmptyString()][string]$Text)
    if ($Text -match '(?i)component store cannot be repaired') { return 'NotRepairable' }
    if ($Text -match '(?i)component store is repairable') { return 'Repairable' }
    if ($Text -match '(?i)No component store corruption detected') { return 'Healthy' }
    'Unknown'
}

# Read-only: CheckHealth reports the corruption flag a previous scan or repair left. /English keeps the parse language-independent.
function Get-DismHealth {
    [CmdletBinding()]
    param([int]$TimeoutSec = 900)
    $r = Invoke-Tool -FilePath (Join-Path $env:SystemRoot 'System32\dism.exe') -ArgumentList '/English', '/Online', '/Cleanup-Image', '/CheckHealth' -TimeoutSec $TimeoutSec
    $state = 'Unknown'
    if (-not $r.TimedOut) { $state = ConvertFrom-DismHealthText ([string]$r.Output) }
    $detail = switch ($state) {
        'Healthy' { 'The component store is healthy.' }
        'Repairable' { 'The component store is damaged and can be repaired.' }
        'NotRepairable' { 'The component store is damaged and cannot be repaired by DISM.' }
        default {
            if ($r.TimedOut) { 'DISM /CheckHealth did not finish.' }
            else { "DISM /CheckHealth gave no verdict (exit $([int]$r.ExitCode)): $(Get-ToolTail ([string]$r.Output))" }
        }
    }
    [pscustomobject]@{ State = $state; ExitCode = [int]$r.ExitCode; Detail = $detail }
}

function Invoke-DismRestoreHealth {
    [CmdletBinding()]
    param([string]$Source, [int]$TimeoutSec = 7200)
    $argList = @('/English', '/Online', '/Cleanup-Image', '/RestoreHealth')
    if ($Source) { $argList += @("/Source:$Source", '/LimitAccess') }
    $r = Invoke-Tool -FilePath (Join-Path $env:SystemRoot 'System32\dism.exe') -ArgumentList $argList -TimeoutSec $TimeoutSec
    if ($r.TimedOut) { throw "DISM RestoreHealth did not finish within $([int]($TimeoutSec / 60)) minutes." }
    if ([int]$r.ExitCode -eq 3010) { return @{ NeedsReboot = $true } }
    if ([int]$r.ExitCode -ne 0) { throw ('DISM RestoreHealth failed (exit 0x{0:X8}): {1}' -f [int]$r.ExitCode, (Get-ToolTail ([string]$r.Output))) }
    @{ NeedsReboot = $false }
}

function Get-OsImageInfo {
    [CmdletBinding()]
    param()
    $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    $read = { param([string]$Name) $p = $cv.PSObject.Properties[$Name]; if ($p -and $null -ne $p.Value) { [string]$p.Value } else { '' } }
    $build = 0; [void][int]::TryParse((& $read 'CurrentBuildNumber'), [ref]$build)
    $ubr = 0; [void][int]::TryParse((& $read 'UBR'), [ref]$ubr)
    # A 32-bit process on 64-bit Windows sees x86 in PROCESSOR_ARCHITECTURE and the real value in PROCESSOR_ARCHITEW6432.
    $raw = [string]$env:PROCESSOR_ARCHITEW6432
    if (-not $raw) { $raw = [string]$env:PROCESSOR_ARCHITECTURE }
    $arch = switch ($raw.ToUpperInvariant()) { 'AMD64' { 'x64' } 'ARM64' { 'arm64' } 'X86' { 'x86' } default { $raw.ToLowerInvariant() } }
    [pscustomobject]@{
        Build = $build; Ubr = $ubr; Version = [version]('10.0.{0}.{1}' -f $build, $ubr)
        EditionId = (& $read 'EditionID'); Architecture = $arch; Language = [Globalization.CultureInfo]::InstalledUICulture.Name
        ProductName = (& $read 'ProductName'); DisplayVersion = (& $read 'DisplayVersion')
    }
}

# Versions of the payloads CBS reported as corrupt, from the tail of CBS.log. Each version once.
function Get-CbsCorruptPayloadVersion {
    [CmdletBinding()]
    param([string]$Path = (Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'), [long]$TailBytes = 8MB)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    # TrustedInstaller keeps CBS.log open for writing: share ReadWrite and Delete.
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    $text = ''
    try {
        $start = [Math]::Max([long]0, $fs.Length - $TailBytes)
        [void]$fs.Seek($start, [IO.SeekOrigin]::Begin)
        $buf = New-Object byte[] ([int]($fs.Length - $start))
        $got = 0
        while ($got -lt $buf.Length) {
            $n = $fs.Read($buf, $got, $buf.Length - $got)
            if ($n -le 0) { break }
            $got += $n
        }
        $text = [Text.Encoding]::UTF8.GetString($buf, 0, $got)
    } finally { $fs.Dispose() }
    $seen = @{}
    foreach ($line in ($text -split "`n")) {
        if ($line -notmatch '(?i)CSI Payload Corrupt|Corrupt Payload|Cannot repair member file') { continue }
        $hits = @([regex]::Matches($line, '(?i)_31bf3856ad364e35_(\d+\.\d+\.\d+\.\d+)_')) + @([regex]::Matches($line, '(?i)\bversion (\d+\.\d+\.\d+\.\d+)'))
        foreach ($m in $hits) {
            $v = $m.Groups[1].Value
            if (-not $seen.ContainsKey($v)) { $seen[$v] = $true; [version]$v }
        }
    }
}

# The base-spec CBS rule: an ISO source only helps when the damaged payload is not newer than the ISO.
# Only payloads versioned like the OS image (same Major.Minor) are compared: legacy components such as
# Internet Explorer carry their own numbering (11.0.<build>.x) and would always look newer than 10.0.<build>.x.
function Test-CbsPayloadNewer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][version]$ImageVersion, [string]$Path = (Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'))
    foreach ($v in @(Get-CbsCorruptPayloadVersion -Path $Path)) {
        if ($v.Major -ne $ImageVersion.Major -or $v.Minor -ne $ImageVersion.Minor) { continue }
        if ($v -gt $ImageVersion) { return $true }
    }
    $false
}

function ConvertTo-ImageArchitecture {
    param($Value)
    $t = [string]$Value
    switch ($t) { '0' { 'x86' } '5' { 'arm' } '9' { 'x64' } '12' { 'arm64' } default { $t.ToLowerInvariant() } }
}

# The base-spec ISO checks for one install image: edition index, architecture, language, build not older.
function Test-RepairImage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ImagePath, [Parameter(Mandatory)]$Os)
    $res = [pscustomobject]@{ Ok = $false; Index = 0; Version = ''; Reasons = @() }
    $reasons = @()
    $editionSeen = $false
    foreach ($i in @(Get-WindowsImage -ImagePath $ImagePath -ErrorAction Stop)) {
        if ($null -eq $i) { continue }
        $d = Get-WindowsImage -ImagePath $ImagePath -Index ([int]$i.ImageIndex) -ErrorAction Stop
        if ([string]$d.EditionId -ne [string]$Os.EditionId) { continue }
        $editionSeen = $true
        $why = @()
        $arch = ConvertTo-ImageArchitecture $d.Architecture
        if ($arch -ne [string]$Os.Architecture) { $why += "architecture is $arch, this PC is $($Os.Architecture)" }
        $langs = @(@($d.Languages) | ForEach-Object { ([string]$_ -replace '\s*\(Default\)\s*$', '').Trim() } | Where-Object { $_ })
        if ($langs -notcontains [string]$Os.Language) { $why += "language is $($langs -join ', '), this PC is $($Os.Language)" }
        $v = $null
        if (-not [version]::TryParse([string]$d.Version, [ref]$v)) {
            $why += "image version '$($d.Version)' is not readable"
        } else {
            $sp = $d.PSObject.Properties['SPBuild']
            if ($v.Revision -lt 0 -and $sp -and $null -ne $sp.Value) { $v = [version]('{0}.{1}.{2}.{3}' -f $v.Major, $v.Minor, $v.Build, [int]$sp.Value) }
            if ($v.Build -lt [int]$Os.Build) { $why += "build $($v.Build) is older than this PC's build $($Os.Build)" }
        }
        if ($why.Count -eq 0) {
            $res.Ok = $true; $res.Index = [int]$d.ImageIndex; $res.Version = $v.ToString(); $res.Reasons = @()
            return $res
        }
        $reasons += "index $($d.ImageIndex): $($why -join '; ')"
    }
    if (-not $editionSeen) { $reasons += "no image for edition $($Os.EditionId)" }
    $res.Reasons = $reasons
    $res
}

# Thin wrappers over the Storage cmdlets (checked on a real PC, see "After the plan").
function Mount-RepairIso {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $img = Get-DiskImage -ImagePath $Path -ErrorAction Stop
    $mounted = $false
    if (-not $img.Attached) {
        $img = Mount-DiskImage -ImagePath $Path -StorageType ISO -Access ReadOnly -PassThru -ErrorAction Stop
        $mounted = $true
    }
    $letter = $null
    for ($i = 0; $i -lt 20 -and -not $letter; $i++) {
        $vol = @(Get-Volume -DiskImage $img -ErrorAction SilentlyContinue) | Select-Object -First 1
        if ($vol -and $vol.DriveLetter) { $letter = [string]$vol.DriveLetter } else { Start-Sleep -Milliseconds 250 }
    }
    if (-not $letter) {
        if ($mounted) { Dismount-DiskImage -ImagePath $Path -ErrorAction SilentlyContinue | Out-Null }
        throw "The ISO $Path has no drive letter after mounting."
    }
    [pscustomobject]@{ Root = "${letter}:\"; MountedByKit = $mounted }
}

function Dismount-RepairIso {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    Dismount-DiskImage -ImagePath $Path -ErrorAction SilentlyContinue | Out-Null
}

function Find-RepairMedia {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$ToolsDir = '', [Parameter(Mandatory)]$Os)
    $needed = 'Needed: an official Windows ISO for {0}, language {1}, edition {2}, build {3} or newer, in the tools folder.' -f $Os.Architecture, $Os.Language, $Os.EditionId, $Os.Build
    $res = [ordered]@{ Found = $false; Path = ''; ImageRelative = ''; Index = 0; ImageVersion = ''; Reasons = @(); Needed = $needed }
    $isos = @()
    if ($ToolsDir -and (Test-Path -LiteralPath $ToolsDir -PathType Container)) {
        $isos = @(Get-ChildItem -LiteralPath $ToolsDir -Filter '*.iso' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    }
    if ($isos.Count -eq 0) { $res.Reasons = @('No Windows ISO in the tools folder.'); return [pscustomobject]$res }
    $reasons = @()
    foreach ($f in $isos) {
        $iso = $null
        try {
            $iso = Mount-RepairIso -Path $f.FullName
            $rel = ''
            foreach ($c in 'sources\install.wim', 'sources\install.esd') {
                if (Test-Path -LiteralPath (Join-Path $iso.Root $c) -PathType Leaf) { $rel = $c; break }
            }
            if (-not $rel) { $reasons += "$($f.Name): no sources\install.wim or install.esd."; continue }
            $t = Test-RepairImage -ImagePath (Join-Path $iso.Root $rel) -Os $Os
            if ($t.Ok) {
                $res.Found = $true; $res.Path = $f.FullName; $res.ImageRelative = $rel; $res.Index = [int]$t.Index
                $res.ImageVersion = [string]$t.Version; $res.Reasons = $reasons
                return [pscustomobject]$res
            }
            $reasons += "$($f.Name): $(@($t.Reasons) -join '; ')."
        } catch {
            $reasons += "$($f.Name): $($_.Exception.Message)"
        } finally {
            if ($iso -and $iso.MountedByKit) { Dismount-RepairIso -Path $f.FullName }
        }
    }
    $res.Reasons = $reasons
    [pscustomobject]$res
}

function Read-WuRepairState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    $st = @{ media = $null; cbsNewer = $false }
    $p = Join-Path $SessionDirectory 'wu-repair.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $m = $doc.PSObject.Properties['media']
    if ($m -and $null -ne $m.Value) { $st.media = $m.Value }
    $c = $doc.PSObject.Properties['cbsNewer']
    if ($c) { $st.cbsNewer = [bool]$c.Value }
    $st
}

function Save-WuRepairState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $p = Join-Path $SessionDirectory 'wu-repair.json'
    $doc = [ordered]@{ media = $State.media; cbsNewer = [bool]$State.cbsNewer }
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath "$p.tmp" -Destination $p -Force
}

# The media verdict is computed once per session (mounting is slow) and read back from the session file.
function Resolve-RepairMedia {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [AllowEmptyString()][string]$ToolsDir = '')
    $s = Read-WuRepairState -SessionDirectory $SessionDirectory
    if ($null -ne $s.media) { return $s.media }
    $s.media = Find-RepairMedia -ToolsDir $ToolsDir -Os (Get-OsImageInfo)
    Save-WuRepairState -SessionDirectory $SessionDirectory -State $s
    (Read-WuRepairState -SessionDirectory $SessionDirectory).media
}

# "Fix problems using Windows Update": Windows 11 22H2/23H2 with the February 2024 optional update (UBR 3235) or later, and 24H2+.
function Test-ReinstallViaWuSupported {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Os)
    $b = [int]$Os.Build
    $u = [int]$Os.Ubr
    if ($b -ge 26100) { return $true }
    if (($b -eq 22621 -or $b -eq 22631) -and $u -ge 3235) { return $true }
    $false
}

# Status only, never the key. $null when the status cannot be read: callers then ask the technician anyway.
function Test-BitLockerOn {
    [CmdletBinding()]
    param([string]$Drive = $env:SystemDrive)
    $v = $null
    try {
        $v = @(Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName 'Win32_EncryptableVolume' -Filter "DriveLetter='$Drive'" -ErrorAction Stop) | Where-Object { $null -ne $_ } | Select-Object -First 1
    } catch { return $null }
    # No volume answered for the system drive: the status is unknown, so the technician is asked.
    if (-not $v) { return $null }
    $ps = $v.PSObject.Properties['ProtectionStatus']
    $cs = $v.PSObject.Properties['ConversionStatus']
    if (-not $ps -or -not $cs -or $null -eq $ps.Value -or $null -eq $cs.Value) { return $null }
    ([int]$ps.Value -eq 1) -or ([int]$cs.Value -ne 0)
}

function Invoke-RepairUpgrade {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SetupPath, [Parameter(Mandatory)][string]$LogDir, [int]$TimeoutSec = 10800)
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    # /noreboot: the kit never restarts by itself; the engine restarts after this step returns NeedsReboot.
    $argList = @('/auto', 'upgrade', '/eula', 'accept', '/quiet', '/noreboot', '/dynamicupdate', 'disable', '/compat', 'ignorewarning', '/copylogs', $LogDir)
    $r = Invoke-Tool -FilePath $SetupPath -ArgumentList $argList -TimeoutSec $TimeoutSec
    if ($r.TimedOut) { throw "Windows Setup did not finish within $([int]($TimeoutSec / 60)) minutes." }
    if (@(0, 3010) -notcontains [int]$r.ExitCode) {
        $hex = '{0:X8}' -f [int]$r.ExitCode
        $known = @{
            'C1900101' = 'a driver stopped the upgrade'
            'C190010E' = 'the license terms were not accepted'
            'C1900208' = 'an app or device blocks the upgrade'
            'C1900200' = 'the PC does not meet the requirements'
            'C190020E' = 'not enough free disk space'
            'C1900204' = 'keeping apps and files is not possible with this ISO (edition or language)'
        }
        $why = ''
        if ($known.ContainsKey($hex)) { $why = ": $($known[$hex])" }
        throw "Windows Setup failed (exit 0x$hex$why). Logs: $LogDir"
    }
    [pscustomobject]@{ ExitCode = [int]$r.ExitCode }
}

Export-ModuleMember -Function Get-PendingRebootReason, ConvertFrom-DismHealthText, Get-DismHealth, Invoke-DismRestoreHealth, Get-OsImageInfo, Get-CbsCorruptPayloadVersion, Test-CbsPayloadNewer, Test-RepairImage, Mount-RepairIso, Dismount-RepairIso, Find-RepairMedia, Read-WuRepairState, Save-WuRepairState, Resolve-RepairMedia, Test-ReinstallViaWuSupported, Test-BitLockerOn, Invoke-RepairUpgrade
