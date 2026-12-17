Set-StrictMode -Version 2.0

function Get-TcProp {
    param($Obj, [Parameter(Mandatory)][string]$Name)
    if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name]) { $Obj.$Name }
}

function Test-ToolHost {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Url, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Hosts)
    $u = $null
    if (-not [uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$u)) { return $false }
    if ($u.Scheme -ne 'https') { return $false }
    $h = $u.IdnHost.ToLowerInvariant()
    foreach ($p in @($Hosts)) {
        $pat = ([string]$p).ToLowerInvariant()
        if ($pat.StartsWith('*.')) {
            $suffix = $pat.Substring(1)
            if ($h.EndsWith($suffix, [StringComparison]::Ordinal) -and $h.Length -gt $suffix.Length) { return $true }
        } elseif ([string]::Equals($h, $pat, [StringComparison]::Ordinal)) {
            return $true
        }
    }
    $false
}

function Test-ToolPublisher {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Subject, [Parameter(Mandatory)][string]$Publisher)
    if (-not $Subject) { return $false }
    foreach ($m in [regex]::Matches($Subject, '(?:^|,)\s*O=(?:"([^"]*)"|([^,]*))')) {
        $value = $m.Groups[1].Value
        if (-not $m.Groups[1].Success) { $value = $m.Groups[2].Value }
        if ([string]::Equals($value.Trim(), $Publisher.Trim(), [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    $false
}

function Read-ToolCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $bad = { param($r) throw "Tool catalog is invalid: $r" }
    try { $c = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { & $bad "cannot read ${Path}: $($_.Exception.Message)" }
    if ((Get-TcProp $c 'schema') -ne 1) { & $bad 'unsupported schema' }
    $seen = @{}
    foreach ($t in @(Get-TcProp $c 'tools')) {
        $id = [string](Get-TcProp $t 'id')
        if ($id -notmatch '^[a-z0-9]+(\.[a-z0-9-]+)+$') { & $bad "bad id '$id'" }
        if ($seen.ContainsKey($id)) { & $bad "duplicate id '$id'" }
        $seen[$id] = $true
        if (-not [string](Get-TcProp $t 'title')) { & $bad "$id has no title" }
        $url = [string](Get-TcProp $t 'url')
        $hosts = @(Get-TcProp $t 'hosts' | Where-Object { $_ })
        if ($hosts.Count -eq 0) { & $bad "$id has no hosts" }
        if (-not (Test-ToolHost -Url $url -Hosts $hosts)) { & $bad "$id url is not https or its host is not in hosts" }
        if ([string](Get-TcProp $t 'fileName') -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { & $bad "$id has a bad fileName" }
        $v = Get-TcProp $t 'verify'
        $type = [string](Get-TcProp $v 'type')
        if ($type -eq 'authenticode') {
            if (-not [string](Get-TcProp $v 'publisher')) { & $bad "$id has no publisher" }
        } elseif ($type -eq 'sha256') {
            if ([string](Get-TcProp $v 'sha256') -notmatch '\A[0-9a-fA-F]{64}\z') { & $bad "$id has a bad sha256" }
        } else {
            & $bad "$id has an unknown verify type '$type'"
        }
        $age = Get-TcProp $t 'maxAgeHours'
        if (-not ($age -is [int] -or $age -is [long]) -or $age -lt 1 -or $age -gt 720) { & $bad "$id has a bad maxAgeHours" }
    }
    $c
}

function Get-ToolEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$Id)
    $e = @(Get-TcProp $Catalog 'tools') | Where-Object { [string](Get-TcProp $_ 'id') -eq $Id } | Select-Object -First 1
    if (-not $e) { throw "Unknown tool '$Id'" }
    $e
}

function Send-ToolHttpRequest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$OutFile, [int]$TimeoutSec = 600)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $req = [Net.HttpWebRequest]::Create($Url)
    $req.Method = 'GET'
    $req.AllowAutoRedirect = $false
    $req.UserAgent = 'RepairKit-ToolCache'
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $resp = $null
    try {
        try {
            $resp = $req.GetResponse()
        } catch [Net.WebException] {
            if ($_.Exception.Response) { $resp = $_.Exception.Response } else { throw }
        }
        $code = [int]$resp.StatusCode
        $location = $resp.Headers['Location']
        if ($code -ge 200 -and $code -lt 300) {
            $in = $resp.GetResponseStream()
            $fs = [IO.File]::Create($OutFile)
            try { $in.CopyTo($fs) } finally { $fs.Dispose(); $in.Dispose() }
        }
        [pscustomobject]@{ StatusCode = $code; Location = $location }
    } finally {
        if ($resp) { $resp.Close() }
    }
}

function Save-ToolDownload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string[]]$Hosts,
        [Parameter(Mandatory)][string]$OutFile,
        [int]$TimeoutSec = 600,
        [int]$MaxRedirects = 5
    )
    $current = $Url
    try {
        for ($hop = 0; $hop -le $MaxRedirects; $hop++) {
            if (-not (Test-ToolHost -Url $current -Hosts $Hosts)) { throw "Download refused: $current is not https or its host is not allowed for this tool." }
            $r = Send-ToolHttpRequest -Url $current -OutFile $OutFile -TimeoutSec $TimeoutSec
            $code = [int]$r.StatusCode
            if ($code -ge 200 -and $code -lt 300) { return $current }
            if (@(301, 302, 303, 307, 308) -contains $code) {
                if (-not $r.Location) { throw "Download refused: redirect from $current has no Location." }
                $current = ([uri]::new([uri]$current, [string]$r.Location)).AbsoluteUri
                continue
            }
            throw "Download refused: HTTP $code from $current."
        }
        throw "Download refused: too many redirects (more than $MaxRedirects)."
    } catch {
        if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Test-ToolFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Path)
    $res = [pscustomobject]@{ Ok = $false; Signer = $null; Sha256 = $null; Reason = '' }
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { $res.Reason = "The file is missing: $Path"; return $res }
        $res.Sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
        $v = Get-TcProp $Entry 'verify'
        if ([string](Get-TcProp $v 'type') -eq 'sha256') {
            if ($res.Sha256 -ne ([string](Get-TcProp $v 'sha256')).ToLowerInvariant()) { $res.Reason = 'The file does not match the pinned SHA-256.'; return $res }
            $res.Ok = $true
            return $res
        }
        $publisher = [string](Get-TcProp $v 'publisher')
        $sig = Get-AuthenticodeSignature -FilePath $Path
        $status = [string](Get-TcProp $sig 'Status')
        $cert = Get-TcProp $sig 'SignerCertificate'
        $subject = [string](Get-TcProp $cert 'Subject')
        $res.Signer = $subject
        if ($status -ne 'Valid') { $res.Reason = "The signature is not valid ($status)."; return $res }
        if (-not (Test-ToolPublisher -Subject $subject -Publisher $publisher)) { $res.Reason = "The file is not signed by $publisher (signer: $subject)."; return $res }
        $res.Ok = $true
        $res
    } catch {
        $res.Reason = "Could not verify the file: $($_.Exception.Message)"
        $res
    }
}

function Get-ToolSidecar {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $p = "$Path.json"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    try { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } catch { $null }
}

function ConvertTo-ToolVersion {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if (-not $Text) { return $null }
    $m = [regex]::Match($Text, '^\s*(\d+(?:\.\d+){0,3})')
    if (-not $m.Success) { return $null }
    $t = $m.Groups[1].Value
    if ($t -notmatch '\.') { $t = "$t.0" }
    $v = $null
    if ([version]::TryParse($t, [ref]$v)) { $v } else { $null }
}

function Get-ToolFileVersion {
    param([Parameter(Mandatory)][string]$Path)
    $vi = (Get-Item -LiteralPath $Path).VersionInfo
    $v = [string]$vi.FileVersion
    if (-not $v -or -not $v.Trim()) { $v = [string]$vi.ProductVersion }
    if ($v) { $v.Trim() } else { $null }
}

function Test-ToolFresh {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Entry, [AllowNull()]$Sidecar, [datetime]$Now = (Get-Date).ToUniversalTime())
    if ($null -eq $Sidecar) { return $false }
    $want = [string](Get-TcProp $Entry 'version')
    if ($want) {
        if ([string](Get-TcProp (Get-TcProp $Entry 'verify') 'type') -eq 'authenticode') {
            # The catalog version is a minimum for signed tools.
            $have = ConvertTo-ToolVersion ([string](Get-TcProp $Sidecar 'version'))
            $min = ConvertTo-ToolVersion $want
            return ($null -ne $have -and $null -ne $min -and $have -ge $min)
        }
        return ([string](Get-TcProp $Sidecar 'version') -eq $want)
    }
    $at = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal
    if (-not [datetime]::TryParse([string](Get-TcProp $Sidecar 'downloadedAt'), [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$at)) { return $false }
    $age = $Now.ToUniversalTime() - $at
    ($age.TotalHours -ge 0 -and $age.TotalHours -lt [double](Get-TcProp $Entry 'maxAgeHours'))
}

function Get-KitTool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$CacheRoot,
        [string]$CatalogPath = (Join-Path $PSScriptRoot 'tool-catalog.json'),
        [switch]$Offline,
        [switch]$Force,
        [int]$TimeoutSec = 600
    )
    $entry = Get-ToolEntry -Catalog (Read-ToolCatalog -Path $CatalogPath) -Id $Id
    $dir = Join-Path $CacheRoot $Id
    $path = Join-Path $dir ([string]$entry.fileName)
    $res = [pscustomobject]@{ Id = $Id; Available = $false; Path = $null; Version = $null; Signer = $null; Sha256 = $null; Source = 'none'; Reason = '' }
    $cachedOk = $false
    $cachedSha = $null
    $sidecar = $null
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $check = Test-ToolFile -Entry $entry -Path $path
        if ($check.Ok) { $cachedOk = $true; $cachedSha = $check.Sha256; $sidecar = Get-ToolSidecar -Path $path } else { $res.Reason = "Cached copy rejected: $($check.Reason)" }
    }
    $useCache = {
        param([string]$Why)
        $res.Available = $true; $res.Path = $path; $res.Source = 'cache'; $res.Reason = $Why; $res.Sha256 = $cachedSha
        $res.Version = [string](Get-TcProp $sidecar 'version'); $res.Signer = [string](Get-TcProp $sidecar 'signer')
        $res
    }
    if ($cachedOk -and -not $Force -and (Test-ToolFresh -Entry $entry -Sidecar $sidecar)) { return (& $useCache '') }
    if ($Offline) {
        if ($cachedOk) { return (& $useCache 'Offline: using the cached copy, which may be out of date.') }
        $res.Reason = (@($res.Reason, 'The tool is not available offline.') | Where-Object { $_ }) -join ' '
        return $res
    }
    $stage = Join-Path $dir ('download-' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        $tmp = Join-Path $stage ([string]$entry.fileName)
        $finalUrl = Save-ToolDownload -Url ([string]$entry.url) -Hosts @($entry.hosts) -OutFile $tmp -TimeoutSec $TimeoutSec
        $check = Test-ToolFile -Entry $entry -Path $tmp
        if (-not $check.Ok) { throw "The download was rejected: $($check.Reason)" }
        $version = [string](Get-TcProp $entry 'version')
        if ([string]$entry.verify.type -eq 'authenticode') {
            $fileVersion = [string](Get-ToolFileVersion -Path $tmp)
            if ($version) {
                $min = ConvertTo-ToolVersion $version
                $got = ConvertTo-ToolVersion $fileVersion
                if ($null -eq $min) { throw "The download was rejected: the catalog version '$version' is not a valid version." }
                if ($null -eq $got) { throw "The download was rejected: its version '$fileVersion' could not be read, and version $version or newer is required." }
                if ($got -lt $min) { throw "The download was rejected: its version is $fileVersion, older than the required $version." }
            }
            if ($fileVersion) { $version = $fileVersion }
        }
        $sc = [ordered]@{
            id = $Id; version = $(if ($version) { $version } else { $null }); sha256 = $check.Sha256; signer = $check.Signer
            downloadedAt = (Get-Date).ToUniversalTime().ToString('o'); url = [string]$entry.url; finalUrl = $finalUrl
        }
        [IO.File]::WriteAllText("$tmp.json", (ConvertTo-Json -InputObject $sc), [Text.Encoding]::ASCII)
        Move-Item -LiteralPath $tmp -Destination $path -Force
        try {
            Move-Item -LiteralPath "$tmp.json" -Destination "$path.json" -Force
        } catch {
            # The new file is verified, but its sidecar did not land: remove the old sidecar so it is never taken as this file's.
            Remove-Item -LiteralPath "$path.json" -Force -ErrorAction SilentlyContinue
        }
        $res.Available = $true; $res.Path = $path; $res.Source = 'download'; $res.Reason = ''
        $res.Version = $sc.version; $res.Signer = $check.Signer; $res.Sha256 = $check.Sha256
        return $res
    } catch {
        $why = $_.Exception.Message
        if ($cachedOk) { return (& $useCache "Refresh failed, using the cached copy: $why") }
        $res.Reason = $why
        return $res
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Copy-KitToolForUse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Tool,
        [Parameter(Mandatory)][string]$Destination,
        [string]$CatalogPath = (Join-Path $PSScriptRoot 'tool-catalog.json')
    )
    if (-not (Get-TcProp $Tool 'Available') -or -not (Get-TcProp $Tool 'Path')) { throw "Tool $(Get-TcProp $Tool 'Id') is not available: $(Get-TcProp $Tool 'Reason')" }
    $entry = Get-ToolEntry -Catalog (Read-ToolCatalog -Path $CatalogPath) -Id ([string]$Tool.Id)
    # Hash the bytes we are about to write, so a file swapped after verification is never run.
    $bytes = [IO.File]::ReadAllBytes([string]$Tool.Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
    if ($hash -ne ([string](Get-TcProp $Tool 'Sha256')).ToLowerInvariant()) { throw "The file for $($Tool.Id) changed since it was verified." }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    $copy = Join-Path $Destination (Split-Path -Leaf ([string]$Tool.Path))
    try {
        [IO.File]::WriteAllBytes($copy, $bytes)
        $check = Test-ToolFile -Entry $entry -Path $copy
        if (-not $check.Ok) { throw "The copy of $($Tool.Id) failed verification: $($check.Reason)" }
        if ($check.Sha256 -ne $hash) { throw "The copy of $($Tool.Id) changed since it was verified." }
    } catch {
        if (Test-Path -LiteralPath $copy) { Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue }
        throw
    }
    $copy
}

function Copy-KitToolCache {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To)
    $copied = 0
    if (-not (Test-Path -LiteralPath $From -PathType Container)) { return $copied }
    $plain = { param($i) -not ($i.Attributes -band [IO.FileAttributes]::ReparsePoint) }
    $when = {
        param($sc)
        $at = [datetime]::MinValue
        $styles = [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal
        if ($sc -and [datetime]::TryParse([string](Get-TcProp $sc 'downloadedAt'), [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$at)) { $at } else { [datetime]::MinValue }
    }
    foreach ($d in @(Get-ChildItem -LiteralPath $From -Directory -ErrorAction SilentlyContinue)) {
        if (-not (& $plain $d) -or $d.Name -notmatch '^[a-z0-9]+(\.[a-z0-9-]+)+$') { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $d.FullName -File -ErrorAction SilentlyContinue)) {
            if ($f.Extension -eq '.json' -or -not (& $plain $f)) { continue }
            try {
                $destDir = Join-Path $To $d.Name
                $dest = Join-Path $destDir $f.Name
                $srcSide = "$($f.FullName).json"
                $srcSideOk = (Test-Path -LiteralPath $srcSide -PathType Leaf) -and (& $plain (Get-Item -LiteralPath $srcSide -Force))
                $need = -not (Test-Path -LiteralPath $dest -PathType Leaf)
                if (-not $need) {
                    $stickAt = & $when $(if ($srcSideOk) { Get-ToolSidecar -Path $f.FullName })
                    $localAt = & $when (Get-ToolSidecar -Path $dest)
                    $need = ($localAt -lt $stickAt)
                }
                if (-not $need) { continue }
                New-Item -ItemType Directory -Path $destDir -Force | Out-Null
                $tag = '.seed-' + [guid]::NewGuid().ToString('N')
                Copy-Item -LiteralPath $f.FullName -Destination "$dest$tag" -Force
                if ($srcSideOk) { Copy-Item -LiteralPath $srcSide -Destination "$dest.json$tag" -Force }
                Move-Item -LiteralPath "$dest$tag" -Destination $dest -Force
                if ($srcSideOk) { Move-Item -LiteralPath "$dest.json$tag" -Destination "$dest.json" -Force }
                elseif (Test-Path -LiteralPath "$dest.json") { Remove-Item -LiteralPath "$dest.json" -Force }
                $copied++
            } catch {
                Write-Warning "Could not copy cached tool $($d.Name)\$($f.Name): $($_.Exception.Message)"
            }
        }
    }
    $copied
}

function Update-KitToolCache {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CacheRoot, [string]$CatalogPath = (Join-Path $PSScriptRoot 'tool-catalog.json'), [switch]$Offline)
    $catalog = Read-ToolCatalog -Path $CatalogPath
    foreach ($t in @($catalog.tools)) {
        Get-KitTool -Id ([string]$t.id) -CacheRoot $CacheRoot -CatalogPath $CatalogPath -Offline:$Offline
    }
}

function Import-KitToolModule {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Tool, [Parameter(Mandatory)][string]$ModuleName, [Parameter(Mandatory)][string]$Destination)
    if (-not (Get-TcProp $Tool 'Available') -or -not (Get-TcProp $Tool 'Path')) { throw "Tool $(Get-TcProp $Tool 'Id') is not available: $(Get-TcProp $Tool 'Reason')" }
    if ($ModuleName -notmatch '^[A-Za-z0-9._-]+$' -or $ModuleName -notmatch '[A-Za-z0-9]') { throw "Bad module name '$ModuleName'." }
    # Hash and extract the same bytes, so a file swapped after verification is never loaded.
    $bytes = [IO.File]::ReadAllBytes([string]$Tool.Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
    if ($hash -ne ([string](Get-TcProp $Tool 'Sha256')).ToLowerInvariant()) { throw "The package for $($Tool.Id) changed since it was verified." }
    $target = Join-Path $Destination $ModuleName
    # Never delete outside Destination: '.' and '..' resolve to Destination or its parent.
    $destFull = [IO.Path]::GetFullPath($Destination).TrimEnd('\') + '\'
    $targetFull = [IO.Path]::GetFullPath($target).TrimEnd('\')
    if (-not $targetFull.StartsWith($destFull, [StringComparison]::OrdinalIgnoreCase)) { throw "Bad module name '$ModuleName'." }
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    $root = [IO.Path]::GetFullPath($target).TrimEnd('\') + '\'
    Add-Type -AssemblyName System.IO.Compression
    $ms = New-Object IO.MemoryStream(, $bytes)
    $zip = New-Object IO.Compression.ZipArchive($ms, [IO.Compression.ZipArchiveMode]::Read)
    try {
        foreach ($e in $zip.Entries) {
            if (-not $e.Name) { continue }
            $name = [Uri]::UnescapeDataString($e.FullName).Replace('/', '\')
            if ($name -match '^(_rels|package)\\' -or $name -eq '[Content_Types].xml' -or ($name -like '*.nuspec' -and $name -notmatch '\\')) { continue }
            $dest = [IO.Path]::GetFullPath((Join-Path $target $name))
            if (-not $dest.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw "Unsafe path in package: $($e.FullName)" }
            New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
            $in = $e.Open()
            try {
                $out = [IO.File]::Create($dest)
                try { $in.CopyTo($out) } finally { $out.Dispose() }
            } finally { $in.Dispose() }
        }
    } catch {
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
        throw
    } finally {
        $zip.Dispose(); $ms.Dispose()
    }
    $psd1 = Join-Path $target "$ModuleName.psd1"
    if (-not (Test-Path -LiteralPath $psd1)) { throw "The package has no $ModuleName.psd1." }
    Import-Module $psd1 -Force -Global -PassThru
}

Export-ModuleMember -Function Read-ToolCatalog, Get-ToolEntry, Test-ToolHost, Test-ToolPublisher, Send-ToolHttpRequest, Save-ToolDownload, Test-ToolFile, Get-ToolSidecar, Test-ToolFresh, Get-KitTool, Update-KitToolCache, Import-KitToolModule, Copy-KitToolForUse, Copy-KitToolCache
