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

Export-ModuleMember -Function Get-JsonProp, ConvertTo-KitVersion, Get-KitLayout, Get-InstalledKitVersions, Get-CurrentKitVersion, Set-CurrentKitVersion, Get-KitHold, Set-KitHold, Clear-KitHold, Test-KitWritable, Get-PendingSessionVersion, Resolve-RunVersion, Remove-OldKitVersions, Clear-KitStaging, Get-FileSha256, Test-ManifestSignature, Read-ReleaseManifest, Test-ReleaseManifest
