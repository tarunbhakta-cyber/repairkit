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
    $h = $u.Host.ToLowerInvariant()
    foreach ($p in @($Hosts)) {
        $pat = ([string]$p).ToLowerInvariant()
        if ($pat.StartsWith('*.')) {
            $suffix = $pat.Substring(1)
            if ($h.EndsWith($suffix) -and $h.Length -gt $suffix.Length) { return $true }
        } elseif ($h -eq $pat) {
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

Export-ModuleMember -Function Read-ToolCatalog, Get-ToolEntry, Test-ToolHost, Test-ToolPublisher
