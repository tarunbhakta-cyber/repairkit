Set-StrictMode -Version 2.0

function Get-JsonProp {
    param($Obj, [Parameter(Mandatory)][string]$Name)
    if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name]) { $Obj.$Name }
}

function ConvertTo-KitVersion {
    param([string]$Text)
    if (-not $Text) { return $null }
    $t = $Text.Trim()
    if ($t -notmatch '^\d+\.\d+\.\d+$') { return $null }
    [version]$v = $null
    if ([version]::TryParse($t, [ref]$v)) { return $v }
    $null
}

function Get-KitLayout {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)
    $r = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $kit = $r + '\kit'
    [pscustomobject]@{
        Root = $r
        Kit = $kit
        Launcher = $kit + '\launcher'
        LauncherNew = $kit + '\launcher.new'
        Versions = $kit + '\versions'
        Current = $kit + '\current.txt'
        Hold = $kit + '\hold.txt'
        Staging = $kit + '\staging'
        Config = $r + '\config'
        Cache = $r + '\cache'
        Tools = $r + '\tools'
        Output = $r + '\output'
    }
}

function Test-KitVersionFolder {
    param([Parameter(Mandatory)]$Layout, [string]$Version)
    if (-not (ConvertTo-KitVersion $Version)) { return $false }
    Test-Path -LiteralPath (Join-Path (Join-Path $Layout.Versions $Version) 'RepairKit-Console.ps1') -PathType Leaf
}

function Get-InstalledKitVersions {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    if (-not (Test-Path -LiteralPath $Layout.Versions)) { return }
    Get-ChildItem -LiteralPath $Layout.Versions -Directory |
        Where-Object { Test-KitVersionFolder -Layout $Layout -Version $_.Name } |
        Sort-Object -Property @{ Expression = { [version]$_.Name } } -Descending |
        ForEach-Object { $_.Name }
}

function Read-SmallTextFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $t = Get-Content -LiteralPath $Path -Raw
    if ($t) { return $t.Trim() }
    $null
}

function Get-CurrentKitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    foreach ($file in @($Layout.Current, ($Layout.Current + '.tmp'))) {
        $t = Read-SmallTextFile $file
        if ($t -and (Test-KitVersionFolder -Layout $Layout -Version $t)) { return $t }
    }
    $installed = @(Get-InstalledKitVersions -Layout $Layout)
    if ($installed.Count -gt 0) { return $installed[0] }
    $null
}

function Write-SmallTextFileAtomic {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $tmp = $Path + '.tmp'
    [IO.File]::WriteAllText($tmp, $Text, [Text.Encoding]::ASCII)
    if ([IO.File]::Exists($Path)) {
        $bak = $Path + '.bak'
        try {
            [IO.File]::Replace($tmp, $Path, $bak)
            Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
        } catch {
            # FAT32/exFAT sticks do not support File.Replace; the file is tiny, so copy-over is the fallback.
            [IO.File]::Copy($tmp, $Path, $true)
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    } else {
        [IO.File]::Move($tmp, $Path)
    }
}

function Set-CurrentKitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$Version)
    if (-not (Test-KitVersionFolder -Layout $Layout -Version $Version)) { throw "RepairKit version $Version is not installed." }
    Write-SmallTextFileAtomic -Path $Layout.Current -Text $Version
}

function Get-KitHold {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    $t = Read-SmallTextFile $Layout.Hold
    if ($t -and (ConvertTo-KitVersion $t)) { return $t }
    $null
}

function Set-KitHold {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$Version)
    Write-SmallTextFileAtomic -Path $Layout.Hold -Text $Version
}

function Clear-KitHold {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    Remove-Item -LiteralPath $Layout.Hold -Force -ErrorAction SilentlyContinue
}

function Test-KitWritable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    $probe = Join-Path $Path ('.rk-write-test-' + [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllText($probe, 'x')
        [IO.File]::Delete($probe)
        return $true
    } catch {
        return $false
    }
}

function Get-PendingSessionVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputRoot)
    if (-not (Test-Path -LiteralPath $OutputRoot -PathType Container)) { return $null }
    $best = $null
    foreach ($d in Get-ChildItem -LiteralPath $OutputRoot -Directory -ErrorAction SilentlyContinue) {
        $p = Join-Path $d.FullName 'session.json'
        if (-not (Test-Path -LiteralPath $p)) {
            $p = $p + '.tmp'
            if (-not (Test-Path -LiteralPath $p)) { continue }
        }
        try { $s = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } catch { continue }
        $state = [string](Get-JsonProp $s 'State')
        if ($state -ne 'Running' -and $state -ne 'PendingReboot') { continue }
        $started = [string](Get-JsonProp $s 'StartedAt')
        $kv = Get-JsonProp $s 'KitVersion'
        $kvText = if ($null -eq $kv) { '' } else { [string]$kv }
        if ($null -eq $best -or [string]::CompareOrdinal($started, $best.StartedAt) -gt 0) {
            $best = [pscustomobject]@{ KitVersion = $kvText; Directory = $d.FullName; StartedAt = $started }
        }
    }
    $best
}

function Resolve-RunVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$OutputRoot)
    $pending = Get-PendingSessionVersion -OutputRoot $OutputRoot
    if ($pending -and $pending.KitVersion -and (Test-KitVersionFolder -Layout $Layout -Version $pending.KitVersion)) {
        return [pscustomobject]@{
            Version = $pending.KitVersion
            Path = Join-Path $Layout.Versions $pending.KitVersion
            Reason = "Using RepairKit $($pending.KitVersion), the version the unfinished session started with."
        }
    }
    $cur = Get-CurrentKitVersion -Layout $Layout
    if (-not $cur) { return [pscustomobject]@{ Version = $null; Path = $null; Reason = 'No RepairKit version is installed.' } }
    [pscustomobject]@{ Version = $cur; Path = Join-Path $Layout.Versions $cur; Reason = '' }
}

function Remove-OldKitVersions {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [string[]]$Keep = @())
    if (-not (Test-Path -LiteralPath $Layout.Versions)) { return }
    $cur = Get-CurrentKitVersion -Layout $Layout
    foreach ($d in Get-ChildItem -LiteralPath $Layout.Versions -Directory) {
        if ($d.Name -eq $cur -or @($Keep) -contains $d.Name) { continue }
        Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Clear-KitStaging {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    if (Test-Path -LiteralPath $Layout.Staging) { Remove-Item -LiteralPath $Layout.Staging -Recurse -Force }
    New-Item -ItemType Directory -Path $Layout.Staging -Force | Out-Null
}

function Get-FileSha256 {
    param([Parameter(Mandatory)][string]$Path)
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-SignatureBytes {
    param([byte[]]$Data, [byte[]]$Signature, [string]$PublicKeyXml)
    try {
        $p = New-Object System.Security.Cryptography.CspParameters(24)
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider -ArgumentList $p
        try {
            $rsa.PersistKeyInCsp = $false
            $rsa.FromXmlString($PublicKeyXml)
            if ($rsa.KeySize -lt 2048) { return $false }
            return [bool]$rsa.VerifyData($Data, 'SHA256', $Signature)
        } finally { $rsa.Clear() }
    } catch {
        return $false
    }
}

function Test-ManifestSignature {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ManifestPath, [Parameter(Mandatory)][string]$SignaturePath, [Parameter(Mandatory)][string]$PublicKeyXml)
    try {
        $data = [IO.File]::ReadAllBytes($ManifestPath)
        $sig = [IO.File]::ReadAllBytes($SignaturePath)
    } catch {
        return $false
    }
    Test-SignatureBytes -Data $data -Signature $sig -PublicKeyXml $PublicKeyXml
}

function Test-Sha256Text { param($Text) ([string]$Text) -match '\A[0-9a-fA-F]{64}\z' }

function Test-RelativeKitPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    foreach ($seg in $Path.Split('/')) {
        if ($seg -notmatch '\A[A-Za-z0-9_][A-Za-z0-9._ -]*\z') { return $false }
        if ($seg.EndsWith('.') -or $seg.EndsWith(' ')) { return $false }
        if ($seg -match '\A(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|\z)') { return $false }
    }
    $true
}

function Assert-FileEntries {
    param($Entries, [string]$What, [switch]$ProtectUserFolders)
    $list = @($Entries)
    if ($list.Count -eq 0) { throw "$What has no files" }
    $seen = @{}
    foreach ($f in $list) {
        $path = [string](Get-JsonProp $f 'path')
        if (-not (Test-RelativeKitPath $path)) { throw "$What has an unsafe path '$path'" }
        if ($ProtectUserFolders -and ($path.Split('/')[0] -match '\A(config|tools|output)\z')) { throw "$What has an unsafe path '$path' (updates never write that folder)" }
        $key = $path.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { throw "$What has a duplicate path '$path'" }
        $seen[$key] = $true
        if (-not (Test-Sha256Text (Get-JsonProp $f 'sha256'))) { throw "$What has a bad sha256 for '$path'" }
    }
}

function ConvertFrom-ReleaseManifestJson {
    param([string]$Json)
    $m = $Json | ConvertFrom-Json
    if ((Get-JsonProp $m 'schema') -ne 1) { throw 'unsupported schema' }
    $version = [string](Get-JsonProp $m 'version')
    if (-not (ConvertTo-KitVersion $version)) { throw "bad version '$version'" }
    if (-not (ConvertTo-KitVersion ([string](Get-JsonProp $m 'minLauncher')))) { throw 'bad minLauncher' }
    $zip = Get-JsonProp $m 'zip'
    if ([string](Get-JsonProp $zip 'name') -ne "repairkit-$version.zip") { throw 'zip name does not match the version' }
    if (-not (Test-Sha256Text (Get-JsonProp $zip 'sha256'))) { throw 'bad zip sha256' }
    Assert-FileEntries (Get-JsonProp $m 'files') 'files' -ProtectUserFolders
    $launcher = Get-JsonProp $m 'launcher'
    if (-not (ConvertTo-KitVersion ([string](Get-JsonProp $launcher 'version')))) { throw 'bad launcher version' }
    Assert-FileEntries (Get-JsonProp $launcher 'files') 'launcher'
    $m
}

function Read-ReleaseManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    ConvertFrom-ReleaseManifestJson -Json (Get-Content -LiteralPath $Path -Raw)
}

function Test-ReleaseManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [Parameter(Mandatory)][string]$SignaturePath,
        [Parameter(Mandatory)][string]$PublicKeyXml,
        [string]$InstalledVersion,
        [Parameter(Mandatory)][string]$LauncherVersion
    )
    $fail = { param($r) [pscustomobject]@{ Valid = $false; Reason = $r; Manifest = $null; LauncherTooOld = $false } }
    # Read the bytes once: verify the signature over them, then parse these same bytes.
    try {
        $data = [IO.File]::ReadAllBytes($ManifestPath)
        $sig = [IO.File]::ReadAllBytes($SignaturePath)
    } catch {
        return & $fail 'The release signature does not match the RepairKit release key.'
    }
    if (-not (Test-SignatureBytes -Data $data -Signature $sig -PublicKeyXml $PublicKeyXml)) {
        return & $fail 'The release signature does not match the RepairKit release key.'
    }
    try {
        $json = (New-Object System.Text.UTF8Encoding($false)).GetString($data).TrimStart([char]0xFEFF)
        $m = ConvertFrom-ReleaseManifestJson -Json $json
    } catch { return & $fail "The release manifest is invalid: $($_.Exception.Message)" }
    $installed = [version]'0.0.0'
    if ($InstalledVersion) { $installed = [version]$InstalledVersion }
    if ([version][string]$m.version -le $installed) { return & $fail "Release $($m.version) is not newer than the installed $InstalledVersion." }
    [pscustomobject]@{ Valid = $true; Reason = ''; Manifest = $m; LauncherTooOld = ([version][string]$m.minLauncher -gt [version]$LauncherVersion) }
}

$script:UserAgent = 'RepairKit-Updater'

function Enable-Tls12 {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}

function Get-ReleaseSource {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Source)
    if ($Source -match '^github:([A-Za-z0-9-]+)/([A-Za-z0-9._-]+)$') {
        return [pscustomobject]@{ Kind = 'GitHub'; Owner = $Matches[1]; Repo = $Matches[2]; Path = $null }
    }
    if ($Source -notmatch '^github:' -and (Test-Path -LiteralPath $Source -PathType Container)) {
        return [pscustomobject]@{ Kind = 'Folder'; Owner = $null; Repo = $null; Path = (Resolve-Path -LiteralPath $Source).Path }
    }
    throw "Update source '$Source' is neither github:owner/repo nor an existing folder."
}

function Get-LatestRelease {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Source, [int]$TimeoutSec = 10)
    if ($Source.Kind -eq 'Folder') {
        $mp = Join-Path $Source.Path 'manifest.json'
        if (-not (Test-Path -LiteralPath $mp -PathType Leaf)) { throw "No manifest.json in $($Source.Path)." }
        $m = Get-Content -LiteralPath $mp -Raw | ConvertFrom-Json
        $ver = [string](Get-JsonProp $m 'version')
        $zipName = [string](Get-JsonProp (Get-JsonProp $m 'zip') 'name')
        if (-not (ConvertTo-KitVersion $ver) -or -not $zipName) { throw "The manifest in $($Source.Path) has no valid version or zip name." }
        if ($zipName -ne "repairkit-$ver.zip") { throw "The manifest zip name '$zipName' is not repairkit-$ver.zip." }
        return [pscustomobject]@{ Version = $ver; Manifest = $mp; Signature = (Join-Path $Source.Path 'manifest.sig'); Zip = (Join-Path $Source.Path $zipName) }
    }
    Enable-Tls12
    $headers = @{ 'User-Agent' = $script:UserAgent; 'Accept' = 'application/vnd.github+json' }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$($Source.Owner)/$($Source.Repo)/releases/latest" -Headers $headers -TimeoutSec $TimeoutSec -UseBasicParsing
    $tag = [string](Get-JsonProp $rel 'tag_name')
    $ver = $tag.TrimStart('v', 'V')
    if (-not (ConvertTo-KitVersion $ver)) { throw "The latest release tag '$tag' is not a version." }
    $urls = @{}
    foreach ($name in @('manifest.json', 'manifest.sig', "repairkit-$ver.zip")) {
        $asset = @(Get-JsonProp $rel 'assets') | Where-Object { [string](Get-JsonProp $_ 'name') -eq $name } | Select-Object -First 1
        if (-not $asset) { throw "Release $tag has no $name." }
        $u = [string](Get-JsonProp $asset 'browser_download_url')
        if ($u -notmatch '^https://') { throw "Release asset $name is not an https URL." }
        $urls[$name] = $u
    }
    [pscustomobject]@{ Version = $ver; Manifest = $urls['manifest.json']; Signature = $urls['manifest.sig']; Zip = $urls["repairkit-$ver.zip"] }
}

function Save-ReleaseAsset {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To, [int]$TimeoutSec = 300)
    if ($From -match '^https://') {
        Enable-Tls12
        Invoke-WebRequest -Uri $From -OutFile $To -UseBasicParsing -TimeoutSec $TimeoutSec -Headers @{ 'User-Agent' = $script:UserAgent }
        return
    }
    if ($From -match '^[a-zA-Z][a-zA-Z0-9+.-]*://') { throw "Only https downloads are allowed: $From" }
    Copy-Item -LiteralPath $From -Destination $To -Force
}

function Install-KitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$ZipPath, [Parameter(Mandatory)]$Manifest)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if ((Get-FileSha256 $ZipPath) -ne ([string]$Manifest.zip.sha256).ToLowerInvariant()) {
        throw 'The download is damaged: the zip checksum does not match the signed manifest.'
    }
    $version = [string]$Manifest.version
    if (-not (ConvertTo-KitVersion $version)) { throw "The manifest has a bad version: $version" }
    New-Item -ItemType Directory -Path $Layout.Versions -Force | Out-Null
    $final = Join-Path $Layout.Versions $version
    $tmp = [IO.Path]::GetFullPath("$final.tmp")
    foreach ($p in @($tmp, $final)) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force } }
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $allowed = @{}
        foreach ($mf in @($Manifest.files)) { $allowed[[string]$mf.path] = $true }
        $zf = [IO.Compression.ZipFile]::OpenRead($ZipPath)
        try {
            foreach ($entry in $zf.Entries) {
                $en = $entry.FullName -replace '\\', '/'
                if ($en.EndsWith('/')) { continue }
                if (-not $allowed.ContainsKey($en)) { throw "Unexpected file: $en" }
            }
        } finally { $zf.Dispose() }
        [IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $tmp)
        $expected = @{}
        foreach ($f in @($Manifest.files)) { $expected[[string]$f.path] = ([string]$f.sha256).ToLowerInvariant() }
        $problems = New-Object System.Collections.Generic.List[string]
        $seen = @{}
        foreach ($a in Get-ChildItem -LiteralPath $tmp -Recurse -File -Force) {
            $rel = $a.FullName.Substring($tmp.Length + 1) -replace '\\', '/'
            $seen[$rel] = $true
            if (-not $expected.ContainsKey($rel)) { $problems.Add("Unexpected file: $rel"); continue }
            if ((Get-FileSha256 $a.FullName) -ne $expected[$rel]) { $problems.Add("Changed file: $rel") }
        }
        foreach ($k in $expected.Keys) { if (-not $seen.ContainsKey($k)) { $problems.Add("Missing file: $k") } }
        if ($problems.Count -gt 0) {
            throw ('The release files do not match the signed manifest. ' + (@($problems | Select-Object -First 3) -join '; '))
        }
        Rename-Item -LiteralPath $tmp -NewName (Split-Path -Leaf $final)
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    }
    $final
}

function Invoke-ChildProcess {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList = @(), [int]$TimeoutSec = 120)
    $quoted = foreach ($a in @($ArgumentList)) {
        if ($a -eq '' -or $a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (@($quoted) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    $done = $p.WaitForExit($TimeoutSec * 1000)
    if (-not $done) {
        try { $p.Kill() } catch { }
        [void]$p.WaitForExit(5000)
    } else {
        $p.WaitForExit()
    }
    $text = ''
    if ($out.Wait(5000)) { $text += $out.Result }
    if ($err.Wait(5000)) { $text += $err.Result }
    $code = -1
    if ($done) { $code = $p.ExitCode }
    [pscustomobject]@{ ExitCode = $code; Output = $text; TimedOut = (-not $done) }
}

function Test-KitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$VersionPath, [int]$TimeoutSec = 120)
    $fail = { param($d) [pscustomobject]@{ Passed = $false; Detail = $d } }
    $console = Join-Path $VersionPath 'RepairKit-Console.ps1'
    if (-not (Test-Path -LiteralPath $console -PathType Leaf)) { return & $fail 'RepairKit-Console.ps1 is missing.' }
    $root = [IO.Path]::GetFullPath($VersionPath).TrimEnd('\')
    foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -File | Where-Object { $_.Extension -eq '.ps1' -or $_.Extension -eq '.psm1' }) {
        $tokens = $null; $errs = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
        if ($errs -and @($errs).Count -gt 0) {
            return & $fail ("Does not parse: {0}: {1}" -f $f.FullName.Substring($root.Length + 1), @($errs)[0].Message)
        }
    }
    $r = Invoke-ChildProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $console, '-ListFixes') -TimeoutSec $TimeoutSec
    if ($r.TimedOut) { return & $fail "Listing fixes timed out after $TimeoutSec s." }
    if ($r.ExitCode -ne 0) { return & $fail "Listing fixes exited with code $($r.ExitCode)." }
    if ($r.Output -notmatch '(?m)^[A-Za-z]+\.[A-Za-z]+\s') { return & $fail 'The console listed no fixes.' }
    [pscustomobject]@{ Passed = $true; Detail = 'Self-test passed.' }
}

function Save-LauncherUpdate {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$VersionPath, [Parameter(Mandatory)]$Manifest, [Parameter(Mandatory)][string]$Destination)
    $srcRoot = Join-Path $VersionPath 'launcher'
    $tmp = "$Destination.tmp"
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        foreach ($f in @($Manifest.launcher.files)) {
            $rel = ([string]$f.path) -replace '/', '\'
            $src = Join-Path $srcRoot $rel
            if (-not (Test-Path -LiteralPath $src -PathType Leaf) -or (Get-FileSha256 $src) -ne ([string]$f.sha256).ToLowerInvariant()) {
                throw "A launcher file does not match the signed manifest: $($f.path)"
            }
            $dst = Join-Path $tmp $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst
        }
        if ($Destination -eq $Layout.LauncherNew) {
            [IO.File]::WriteAllText((Join-Path $tmp 'verified'), [string]$Manifest.launcher.version, [Text.Encoding]::ASCII)
        }
        $old = "$Destination.old"
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }
        $hadOld = Test-Path -LiteralPath $Destination
        if ($hadOld) { Rename-Item -LiteralPath $Destination -NewName (Split-Path -Leaf $old) }
        try {
            Rename-Item -LiteralPath $tmp -NewName (Split-Path -Leaf $Destination)
        } catch {
            if ($hadOld -and -not (Test-Path -LiteralPath $Destination)) { Rename-Item -LiteralPath $old -NewName (Split-Path -Leaf $Destination) }
            throw
        }
        if ($hadOld) { Remove-Item -LiteralPath $old -Recurse -Force -ErrorAction SilentlyContinue }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Invoke-KitUpdate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Layout,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$PublicKeyXml,
        [Parameter(Mandatory)][string]$LauncherVersion,
        [switch]$InstallLauncher,
        [int]$TimeoutSec = 10,
        [int]$DownloadTimeoutSec = 300
    )
    $current = $null
    $res = [pscustomobject]@{ Updated = $false; Version = $null; Reason = ''; LauncherStaged = $false }
    $installedPath = $null
    $switched = $false
    $keepInstalled = $false
    try {
        $current = Get-CurrentKitVersion -Layout $Layout
        $res.Version = $current
        $verifiedFile = Join-Path $Layout.LauncherNew 'verified'
        if (Test-Path -LiteralPath $verifiedFile -PathType Leaf) {
            $stagedV = $null
            try { $stagedV = ConvertTo-KitVersion ([string][IO.File]::ReadAllText($verifiedFile)).Trim() } catch { $stagedV = $null }
            if (-not $stagedV -or [version]$stagedV -le [version]$LauncherVersion) {
                Remove-Item -LiteralPath $Layout.LauncherNew -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        $src = Get-ReleaseSource -Source $Source
        $latest = Get-LatestRelease -Source $src -TimeoutSec $TimeoutSec
        $installedV = [version]'0.0.0'
        if ($current) { $installedV = [version]$current }
        if ([version]$latest.Version -le $installedV) { $res.Reason = "RepairKit $current is up to date."; return $res }
        $hold = Get-KitHold -Layout $Layout
        if ($hold -and [version]$latest.Version -le [version]$hold) {
            $res.Reason = "Release $($latest.Version) is on hold after a rollback; waiting for a newer release."
            return $res
        }
        Clear-KitStaging -Layout $Layout
        $mp = Join-Path $Layout.Staging 'manifest.json'
        $sp = Join-Path $Layout.Staging 'manifest.sig'
        Save-ReleaseAsset -From $latest.Manifest -To $mp -TimeoutSec $DownloadTimeoutSec
        Save-ReleaseAsset -From $latest.Signature -To $sp -TimeoutSec $DownloadTimeoutSec
        $checkLauncher = $LauncherVersion
        if ($InstallLauncher) { $checkLauncher = '999.999.999' }
        $check = Test-ReleaseManifest -ManifestPath $mp -SignaturePath $sp -PublicKeyXml $PublicKeyXml -InstalledVersion $current -LauncherVersion $checkLauncher
        if (-not $check.Valid) { $res.Reason = "Update $($latest.Version) rejected: $($check.Reason)"; return $res }
        $m = $check.Manifest
        $newVersion = [string]$m.version
        if ($newVersion -ne $latest.Version) { $res.Reason = "Update $($latest.Version) rejected: the signed manifest is for version $newVersion."; return $res }
        $zp = Join-Path $Layout.Staging ([string]$m.zip.name)
        Save-ReleaseAsset -From $latest.Zip -To $zp -TimeoutSec $DownloadTimeoutSec
        $installedPath = Install-KitVersion -Layout $Layout -ZipPath $zp -Manifest $m
        $test = Test-KitVersion -VersionPath $installedPath
        if (-not $test.Passed) { $res.Reason = "Update $newVersion failed its self-test: $($test.Detail)"; return $res }
        if ($InstallLauncher) {
            Save-LauncherUpdate -Layout $Layout -VersionPath $installedPath -Manifest $m -Destination $Layout.Launcher
        } elseif ([version][string]$m.launcher.version -gt [version]$LauncherVersion) {
            Save-LauncherUpdate -Layout $Layout -VersionPath $installedPath -Manifest $m -Destination $Layout.LauncherNew
            $res.LauncherStaged = $true
        }
        if ($check.LauncherTooOld) {
            $keepInstalled = $true
            if ($res.LauncherStaged) {
                $res.Reason = "RepairKit $newVersion needs a newer launcher. The launcher update is staged; restart RepairKit to finish updating."
            } else {
                $res.Reason = "RepairKit $newVersion needs launcher $([string]$m.minLauncher) or newer, but this release does not include one. Not updating."
                $keepInstalled = $false
            }
            return $res
        }
        Set-CurrentKitVersion -Layout $Layout -Version $newVersion
        $switched = $true
        $res.Updated = $true
        $res.Version = $newVersion
        if ($current) { $res.Reason = "Updated RepairKit $current -> $newVersion." } else { $res.Reason = "Installed RepairKit $newVersion." }
        try {
            Clear-KitHold -Layout $Layout
            $keep = @($newVersion)
            if ($current) { $keep += $current }
            Remove-OldKitVersions -Layout $Layout -Keep $keep
            if ($InstallLauncher -and (Test-Path -LiteralPath $Layout.LauncherNew)) {
                Remove-Item -LiteralPath $Layout.LauncherNew -Recurse -Force
            }
        } catch {
            $res.Reason += " (cleanup warning: $($_.Exception.Message))"
        }
        return $res
    } catch {
        $res.Reason = "Update check failed: $($_.Exception.Message)"
        return $res
    } finally {
        if ($installedPath -and -not $switched -and -not $keepInstalled -and (Test-Path -LiteralPath $installedPath)) {
            Remove-Item -LiteralPath $installedPath -Recurse -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $Layout.Staging) { Remove-Item -LiteralPath $Layout.Staging -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-KitRollback {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    $cur = Get-CurrentKitVersion -Layout $Layout
    $prev = $null
    if ($cur) { $prev = @(Get-InstalledKitVersions -Layout $Layout) | Where-Object { [version]$_ -lt [version]$cur } | Select-Object -First 1 }
    if (-not $prev) {
        return [pscustomobject]@{ RolledBack = $false; From = $cur; To = $null; Reason = 'No earlier RepairKit version is kept on this stick.' }
    }
    Set-KitHold -Layout $Layout -Version $cur
    Set-CurrentKitVersion -Layout $Layout -Version $prev
    [pscustomobject]@{ RolledBack = $true; From = $cur; To = $prev; Reason = "Rolled back RepairKit $cur -> $prev. Version $cur will not be installed again; the next newer release will be." }
}

function Read-KitSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    $source = $null
    $p = Join-Path $Layout.Config 'settings.json'
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        try {
            $s = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
            $v = [string](Get-JsonProp $s 'updateSource')
            if ($v) { $source = $v }
        } catch { $source = $null }
    }
    [pscustomobject]@{ UpdateSource = $source }
}

function New-KitFolderSecurity {
    $sec = New-Object System.Security.AccessControl.DirectorySecurity
    $sec.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-32-544', 'S-1-5-18')) {
        $id = New-Object System.Security.Principal.SecurityIdentifier($sid)
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($id, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
        $sec.AddAccessRule($rule)
    }
    $sec
}

function Test-KitElevated {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Test mode loosens trust, so it is never honored in an elevated process (unelevated malware can set RK_TEST for the user).
function Test-KitTestMode { ($env:RK_TEST -eq '1') -and -not (Test-KitElevated) }

function Get-KitTrustedOwners {
    $t = @('S-1-5-32-544', 'S-1-5-18', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    if (Test-KitTestMode) { $t += [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value }
    $t
}

function Test-KitLocalRootTrusted {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [switch]$CheckAcl)
    if (-not (Test-Path -LiteralPath $Path)) { return $true }
    try {
        $trusted = @(Get-KitTrustedOwners)
        $sidType = [System.Security.Principal.SecurityIdentifier]
        $rootItem = Get-Item -LiteralPath $Path -Force
        if ($CheckAcl) {
            $rootAcl = Get-Acl -LiteralPath $rootItem.FullName
            if (-not $rootAcl.AreAccessRulesProtected) { return $false }
            $allowed = @('S-1-5-32-544', 'S-1-5-18')
            if (Test-KitTestMode) { $allowed += [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value }
            foreach ($rule in $rootAcl.GetAccessRules($true, $true, $sidType)) {
                if ($rule.AccessControlType -eq 'Allow' -and $allowed -notcontains $rule.IdentityReference.Value) { return $false }
            }
        }
        $stack = New-Object System.Collections.Stack
        $stack.Push($rootItem)
        while ($stack.Count -gt 0) {
            $item = $stack.Pop()
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
            if ($trusted -notcontains (Get-Acl -LiteralPath $item.FullName).GetOwner($sidType).Value) { return $false }
            if ($item.PSIsContainer) {
                foreach ($child in @(Get-ChildItem -LiteralPath $item.FullName -Force)) { $stack.Push($child) }
            }
        }
        return $true
    } catch { return $false }
}

function New-KitRootAtomic {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, $Security)
    $tmp = "$Path.new-" + [guid]::NewGuid().ToString('N')
    try {
        if ($Security) { [void][IO.Directory]::CreateDirectory($tmp, $Security) } else { [void][IO.Directory]::CreateDirectory($tmp) }
        # Move throws when $Path exists, so a folder planted in the gap is never reused.
        [IO.Directory]::Move($tmp, $Path)
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Initialize-KitLocalRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$LocalRoot, [switch]$NoAcl)
    if ($NoAcl -and -not (Test-KitTestMode)) { throw 'Skipping the local folder permissions is only allowed in test mode.' }
    $checkAcl = -not $NoAcl
    if (-not (Test-KitLocalRootTrusted -Path $LocalRoot -CheckAcl:$checkAcl)) {
        $aside = "$LocalRoot.untrusted-" + (Get-Date -Format 'yyyyMMddHHmmss')
        [IO.Directory]::Move($LocalRoot, $aside)
        Write-Host "The existing folder $LocalRoot was not created by an administrator. It was renamed to $aside and a fresh one is used." -ForegroundColor Yellow
    }
    if (Test-Path -LiteralPath $LocalRoot) { return }
    try {
        $parent = Split-Path -Parent $LocalRoot
        if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        $security = $null
        if (-not $NoAcl) {
            $security = New-KitFolderSecurity
            if (-not (Test-KitTestMode)) { $security.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544'))) }
        }
        New-KitRootAtomic -Path $LocalRoot -Security $security
    } catch {
        throw "Could not create the RepairKit folder $LocalRoot on this PC: $($_.Exception.Message) Run RepairKit as administrator."
    }
    if (-not (Test-KitLocalRootTrusted -Path $LocalRoot -CheckAcl:$checkAcl)) {
        throw "The new RepairKit folder $LocalRoot did not pass the safety check. Run RepairKit as administrator."
    }
}

function Copy-KitToLocal {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$LocalRoot, [switch]$NoAcl)
    if ($NoAcl -and -not (Test-KitTestMode)) { throw 'Skipping the local folder permissions is only allowed in test mode.' }
    $run = Get-CurrentKitVersion -Layout $Layout
    if (-not $run) { throw 'There is no RepairKit version on the media to copy.' }
    Initialize-KitLocalRoot -LocalRoot $LocalRoot -NoAcl:$NoAcl
    $local = Get-KitLayout -Root $LocalRoot
    foreach ($d in @($local.Kit, $local.Versions, $local.Config, $local.Output)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    if (Test-Path -LiteralPath $local.Launcher) { Remove-Item -LiteralPath $local.Launcher -Recurse -Force }
    Copy-Item -LiteralPath $Layout.Launcher -Destination $local.Launcher -Recurse
    # Always re-copy the running version: never trust an existing local version folder.
    $destVersion = Join-Path $local.Versions $run
    $tmpVersion = $destVersion + '.tmp'
    if (Test-Path -LiteralPath $tmpVersion) { Remove-Item -LiteralPath $tmpVersion -Recurse -Force }
    Copy-Item -LiteralPath (Join-Path $Layout.Versions $run) -Destination $tmpVersion -Recurse
    if (Test-Path -LiteralPath $destVersion) { Remove-Item -LiteralPath $destVersion -Recurse -Force }
    Move-Item -LiteralPath $tmpVersion -Destination $destVersion
    $localCurrent = Get-CurrentKitVersion -Layout $local
    if (-not $localCurrent -or [version]$localCurrent -lt [version]$run) { Set-CurrentKitVersion -Layout $local -Version $run }
    if (Test-Path -LiteralPath $Layout.Config) {
        foreach ($f in Get-ChildItem -LiteralPath $Layout.Config -File) {
            $dest = Join-Path $local.Config $f.Name
            if (-not (Test-Path -LiteralPath $dest)) { Copy-Item -LiteralPath $f.FullName -Destination $dest }
        }
    }
    $local
}

Export-ModuleMember -Function Get-JsonProp, ConvertTo-KitVersion, Get-KitLayout, Get-InstalledKitVersions, Get-CurrentKitVersion, Set-CurrentKitVersion, Get-KitHold, Set-KitHold, Clear-KitHold, Test-KitWritable, Get-PendingSessionVersion, Resolve-RunVersion, Remove-OldKitVersions, Clear-KitStaging, Get-FileSha256, Test-ManifestSignature, Read-ReleaseManifest, Test-ReleaseManifest, Get-ReleaseSource, Get-LatestRelease, Save-ReleaseAsset, Install-KitVersion, Invoke-ChildProcess, Test-KitVersion, Save-LauncherUpdate, Invoke-KitUpdate, Invoke-KitRollback, Read-KitSettings, New-KitFolderSecurity, Copy-KitToLocal, Test-KitLocalRootTrusted, Initialize-KitLocalRoot, Test-KitTestMode, Test-KitElevated, New-KitRootAtomic
