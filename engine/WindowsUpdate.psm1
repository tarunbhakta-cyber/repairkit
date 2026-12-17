Set-StrictMode -Version 2.0

function ConvertTo-WuUpdateRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Update)
    $kbs = @(); foreach ($k in @($Update.KBArticleIDs)) { if ($null -ne $k) { $kbs += [string]$k } }
    $cats = @(); foreach ($c in @($Update.Categories)) { if ($null -ne $c) { $cats += [string]$c.Name } }
    $driverClass = ''
    try { $driverClass = [string]$Update.DriverClass } catch { $driverClass = '' }
    $reboot = 0
    try { $reboot = [int]$Update.InstallationBehavior.RebootBehavior } catch { $reboot = 0 }
    [pscustomobject]@{
        Id = [string]$Update.Identity.UpdateID; Title = [string]$Update.Title; KBs = $kbs; Categories = $cats
        BrowseOnly = [bool]$Update.BrowseOnly; IsDownloaded = [bool]$Update.IsDownloaded; RebootBehavior = $reboot; DriverClass = $driverClass
    }
}

function Find-WuUpdates {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$WuSession, [ValidateSet('Software', 'Driver')][string]$Type = 'Software')
    $searcher = $WuSession.CreateUpdateSearcher()
    $result = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='$Type'")
    foreach ($u in @($result.Updates)) { if ($null -ne $u) { ConvertTo-WuUpdateRecord -Update $u } }
}

function Install-WuUpdates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$WuSession,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ids,
        [scriptblock]$NewCollection = { New-Object -ComObject Microsoft.Update.UpdateColl }
    )
    $want = @{}
    foreach ($i in $Ids) { if ($i) { $want[$i] = $true } }
    $searcher = $WuSession.CreateUpdateSearcher()
    $found = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='$Type'")
    $coll = & $NewCollection
    $picked = New-Object System.Collections.Generic.List[object]
    foreach ($u in @($found.Updates)) {
        if ($null -eq $u) { continue }
        if ($want.ContainsKey([string]$u.Identity.UpdateID)) {
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
            [void]$coll.Add($u)
            $picked.Add($u)
        }
    }
    if ($picked.Count -eq 0) { return [pscustomobject]@{ RebootRequired = $false; Results = @() } }
    if (@($picked | Where-Object { -not $_.IsDownloaded }).Count -gt 0) {
        $d = $WuSession.CreateUpdateDownloader()
        $d.Updates = $coll
        [void]$d.Download()
    }
    $inst = $WuSession.CreateUpdateInstaller()
    $inst.Updates = $coll
    $r = $inst.Install()
    $results = for ($i = 0; $i -lt $picked.Count; $i++) {
        $ur = $r.GetUpdateResult($i)
        [pscustomobject]@{ Id = [string]$picked[$i].Identity.UpdateID; Title = [string]$picked[$i].Title; ResultCode = [int]$ur.ResultCode; HResult = [int]$ur.HResult }
    }
    [pscustomobject]@{ RebootRequired = [bool]$r.RebootRequired; Results = @($results) }
}

function Get-WuHistory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$WuSession, [int]$Count = 300)
    $searcher = $WuSession.CreateUpdateSearcher()
    $n = [Math]::Min($Count, [int]$searcher.GetTotalHistoryCount())
    if ($n -le 0) { return }
    foreach ($h in @($searcher.QueryHistory(0, $n))) {
        if ($null -eq $h) { continue }
        $date = ''
        try { $date = ([datetime]$h.Date).ToUniversalTime().ToString('o') } catch { $date = '' }
        [pscustomobject]@{ Id = [string]$h.UpdateIdentity.UpdateID; Title = [string]$h.Title; ResultCode = [int]$h.ResultCode; HResult = [int]$h.HResult; Operation = [int]$h.Operation; Date = $date }
    }
}

function Invoke-WuaWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Search', 'Install', 'History')][string]$Action,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [string[]]$Ids = @(),
        [int]$TimeoutSec = 1200,
        [string]$WorkerPath = (Join-Path $PSScriptRoot 'WuaWorker.ps1')
    )
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('rk-wua-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $in = Join-Path $dir 'in.json'
        $out = Join-Path $dir 'out.json'
        [IO.File]::WriteAllText($in, (ConvertTo-Json -InputObject @{ ids = @($Ids) } -Compress), [Text.Encoding]::ASCII)
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $WorkerPath, '-Action', $Action, '-Type', $Type, '-InFile', $in, '-OutFile', $out)
        $r = Invoke-Tool -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argList -TimeoutSec $TimeoutSec
        if ($r.TimedOut) { throw "Windows Update did not answer within $([int][Math]::Ceiling($TimeoutSec / 60)) minute(s) ($Action)." }
        if (-not (Test-Path -LiteralPath $out -PathType Leaf)) { throw "The Windows Update worker failed ($Action, exit $($r.ExitCode)): $(([string]$r.Output).Trim())" }
        $doc = [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if (-not $doc.ok) { throw "Windows Update error ($Action): $($doc.error)" }
        $doc.data
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Export-ModuleMember -Function ConvertTo-WuUpdateRecord, Find-WuUpdates, Install-WuUpdates, Get-WuHistory, Invoke-WuaWorker
