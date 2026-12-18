<#
.SYNOPSIS
    Child-process entry point for the Microsoft.WinGet.Client module, so a hung COM call is bounded by the caller's timeout.
    List: upgradable installed packages. Repair: Repair-WinGetPackageManager -Force -Latest (needs internet).
    Writes UTF-8 JSON (no BOM): { ok:true, data } or { ok:false, error }.
#>
param(
    [Parameter(Mandatory)][ValidateSet('List', 'Repair')][string]$Action,
    [Parameter(Mandatory)][string]$ModulePath,
    [Parameter(Mandatory)][string]$OutFile
)
$ErrorActionPreference = 'Stop'
$enc = New-Object Text.UTF8Encoding $false
try {
    Import-Module $ModulePath -Force
    $data = @()
    if ($Action -eq 'List') {
        $data = @(Get-WinGetPackage | Where-Object { $_.IsUpdateAvailable } | ForEach-Object {
            $avail = @($_.AvailableVersions)
            $latest = ''
            if ($avail.Count -gt 0) { $latest = [string]$avail[0] }
            [ordered]@{ Id = [string]$_.Id; Name = [string]$_.Name; InstalledVersion = [string]$_.InstalledVersion; AvailableVersion = $latest; Source = [string]$_.Source }
        })
    } else {
        Repair-WinGetPackageManager -Force -Latest | Out-Null
    }
    [IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $true; data = $data } -Depth 4), $enc)
} catch {
    [IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $false; error = $_.Exception.Message } -Depth 3), $enc)
}
