<#
.SYNOPSIS
    Runs one Windows Update Agent action in its own process, so a hung COM call can be killed by the caller's timeout.
    Writes { ok, data } or { ok, error } as UTF-8 JSON to -OutFile.
#>
param(
    [Parameter(Mandatory)][ValidateSet('Search', 'Install', 'History')][string]$Action,
    [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
    [string]$InFile,
    [Parameter(Mandatory)][string]$OutFile,
    [int]$HistoryCount = 300
)
$ErrorActionPreference = 'Stop'
$res = $null
try {
    Import-Module (Join-Path $PSScriptRoot 'WindowsUpdate.psm1')
    $s = New-Object -ComObject Microsoft.Update.Session
    $s.ClientApplicationID = 'RepairKit'
    $ids = @()
    if ($InFile -and (Test-Path -LiteralPath $InFile -PathType Leaf)) {
        $ids = @((Get-Content -LiteralPath $InFile -Raw | ConvertFrom-Json).ids | Where-Object { $_ })
    }
    $data = $null
    if ($Action -eq 'Search') { $data = @(Find-WuUpdates -WuSession $s -Type $Type) }
    elseif ($Action -eq 'Install') { $data = Install-WuUpdates -WuSession $s -Type $Type -Ids $ids }
    else { $data = @(Get-WuHistory -WuSession $s -Count $HistoryCount) }
    $res = [ordered]@{ ok = $true; data = $data }
} catch {
    $res = [ordered]@{ ok = $false; error = ('{0} (0x{1:X8})' -f $_.Exception.Message, $_.Exception.HResult) }
}
[IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject $res -Depth 6), (New-Object Text.UTF8Encoding $false))
