<#
.SYNOPSIS
    Publisher helper: downloads a tool with the same checks the kit uses, then adds or updates its
    entry in engine\tool-catalog.json. Use -Publisher for Authenticode-signed tools, -PinSha256 for
    unsigned items (pins the hash of what was downloaded now). Commit the catalog and publish a release.
#>
[CmdletBinding(DefaultParameterSetName = 'Signed')]
param(
    [Parameter(Mandatory)][string]$Id,
    [Parameter(Mandatory)][string]$Title,
    [Parameter(Mandatory)][string]$Url,
    [Parameter(Mandatory)][string]$FileName,
    [Parameter(Mandatory)][string[]]$Hosts,
    [Parameter(Mandatory, ParameterSetName = 'Signed')][string]$Publisher,
    [Parameter(Mandatory, ParameterSetName = 'Pinned')][switch]$PinSha256,
    [string]$Version,
    [int]$MaxAgeHours = 24,
    [string]$CatalogPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'engine\tool-catalog.json'),
    [int]$TimeoutSec = 600
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'engine\ToolCache.psm1')
$temp = Join-Path ([IO.Path]::GetTempPath()) ('rk-tool-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $file = Join-Path $temp $FileName
    # Invoked inside the module so the download runs in ToolCache scope (same hop checks; also lets tests mock it).
    $final = (Get-Module ToolCache).Invoke({ param($u, $h, $o, $t) Save-ToolDownload -Url $u -Hosts $h -OutFile $o -TimeoutSec $t }, @($Url, $Hosts, $file, $TimeoutSec))
    Write-Host "Downloaded from $final"
    if ($PSCmdlet.ParameterSetName -eq 'Signed') {
        $verify = [ordered]@{ type = 'authenticode'; publisher = $Publisher }
    } else {
        $verify = [ordered]@{ type = 'sha256'; sha256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
    $entry = [ordered]@{
        id = $Id; title = $Title; url = $Url; fileName = $FileName; hosts = @($Hosts); verify = $verify
        version = $(if ($Version) { $Version } else { $null }); maxAgeHours = $MaxAgeHours
    }
    $check = Test-ToolFile -Entry ([pscustomobject]@{ verify = [pscustomobject]$verify }) -Path $file
    if (-not $check.Ok) { throw "Refusing to add ${Id}: $($check.Reason)" }
    Write-Host "SHA-256: $($check.Sha256)"
    if ($check.Signer) { Write-Host "Signer:  $($check.Signer)" }

    $doc = Get-Content -LiteralPath $CatalogPath -Raw | ConvertFrom-Json
    $tools = @(@($doc.tools) | Where-Object { [string]$_.id -ne $Id }) + @([pscustomobject]$entry)
    $out = [ordered]@{ schema = 1; tools = @($tools | Sort-Object { [string]$_.id }) }
    $tmp = "$CatalogPath.tmp"
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $out -Depth 6), [Text.Encoding]::ASCII)
    try { Read-ToolCatalog -Path $tmp | Out-Null } catch { Remove-Item -LiteralPath $tmp -Force; throw }
    Move-Item -LiteralPath $tmp -Destination $CatalogPath -Force
    Write-Host "Catalog updated: $CatalogPath" -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
