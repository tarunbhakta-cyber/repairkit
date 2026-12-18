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

Export-ModuleMember -Function Get-RemoteToolCatalogPath, Read-RemoteToolCatalog, Test-RaLike, Get-RaSignerName, Find-RemoteToolMatch, Split-RaCommandLine
