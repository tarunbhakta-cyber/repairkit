Set-StrictMode -Version 2.0

function Get-DefenderState {
    [CmdletBinding()]
    param()
    try {
        $s = Get-MpComputerStatus -ErrorAction Stop
    } catch {
        return [pscustomobject]@{ Available = $false; Reason = "Microsoft Defender status is not available: $($_.Exception.Message)"; SignatureAgeHours = $null; SignatureVersion = ''; QuickScanEnd = $null; FullScanEnd = $null }
    }
    $avail = [bool]$s.AMServiceEnabled -and [bool]$s.AntivirusEnabled
    $mode = $s.PSObject.Properties['AMRunningMode']
    if ($avail -and $null -ne $mode -and $null -ne $mode.Value -and [string]$mode.Value -match 'Passive') { $avail = $false }
    $reason = ''
    if (-not $avail) { $reason = 'Microsoft Defender is not the active antivirus on this PC. RepairKit does not change antivirus settings.' }
    $age = $null
    if ($s.AntivirusSignatureLastUpdated) { $age = ((Get-Date) - [datetime]$s.AntivirusSignatureLastUpdated).TotalHours }
    [pscustomobject]@{
        Available = $avail; Reason = $reason; SignatureAgeHours = $age; SignatureVersion = [string]$s.AntivirusSignatureVersion
        QuickScanEnd = $s.QuickScanEndTime; FullScanEnd = $s.FullScanEndTime
    }
}

function Get-DefenderActiveThreats {
    [CmdletBinding()]
    param()
    @(Get-MpThreat -ErrorAction Stop) | Where-Object { $null -ne $_ -and [bool]$_.IsActive }
}

function Get-MpCmdRunPath {
    [CmdletBinding()]
    param()
    $plat = Join-Path $env:ProgramData 'Microsoft\Windows Defender\Platform'
    $dirs = @(Get-ChildItem -LiteralPath $plat -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'MpCmdRun.exe') -PathType Leaf } |
        Sort-Object -Descending -Property @{ Expression = { $v = [version]'0.0'; [void][version]::TryParse(($_.Name -split '-')[0], [ref]$v); $v } })
    if ($dirs.Count -gt 0) { return (Join-Path $dirs[0].FullName 'MpCmdRun.exe') }
    $p = Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'
    if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    throw 'MpCmdRun.exe was not found.'
}

function Update-DefenderSignatures {
    [CmdletBinding()]
    param([Parameter(Mandatory)][bool]$Online, [Parameter(Mandatory)][scriptblock]$GetPackage, [int]$TimeoutSec = 900)
    $errs = @()
    if ($Online) {
        $r = Invoke-Tool -FilePath (Get-MpCmdRunPath) -ArgumentList @('-SignatureUpdate') -TimeoutSec $TimeoutSec
        if (-not $r.TimedOut -and $r.ExitCode -eq 0) { return [pscustomobject]@{ Source = 'online' } }
        $errs += "online update failed (exit $($r.ExitCode)): $(([string]$r.Output).Trim())"
    }
    try {
        $pkg = & $GetPackage
    } catch {
        $errs += $_.Exception.Message
        throw "Could not update Defender definitions: $($errs -join '; ')"
    }
    $r = Invoke-Tool -FilePath ([string]$pkg) -ArgumentList @() -TimeoutSec $TimeoutSec
    if (-not $r.TimedOut -and $r.ExitCode -eq 0) { return [pscustomobject]@{ Source = 'offline package' } }
    $errs += "offline package failed (exit $($r.ExitCode)): $(([string]$r.Output).Trim())"
    throw "Could not update Defender definitions: $($errs -join '; ')"
}

function Start-DefenderScan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('Quick', 'Full')][string]$Type, [int]$TimeoutSec = 3600)
    $scanType = '1'
    if ($Type -eq 'Full') { $scanType = '2' }
    $r = Invoke-Tool -FilePath (Get-MpCmdRunPath) -ArgumentList @('-Scan', '-ScanType', $scanType) -TimeoutSec $TimeoutSec
    if ($r.TimedOut) { throw "The $Type scan did not finish within $([int][Math]::Ceiling($TimeoutSec / 60)) minute(s)." }
    if (@(0, 2) -contains [int]$r.ExitCode) { return [pscustomobject]@{ ExitCode = [int]$r.ExitCode } }
    throw "The $Type scan failed (exit $($r.ExitCode)): $(([string]$r.Output).Trim())"
}

Export-ModuleMember -Function Get-DefenderState, Get-DefenderActiveThreats, Get-MpCmdRunPath, Update-DefenderSignatures, Start-DefenderScan
