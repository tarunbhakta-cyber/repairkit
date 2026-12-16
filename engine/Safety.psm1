Set-StrictMode -Version 2.0

function Test-SafetyGate {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Flags, [string]$OverrideReason, [Parameter(Mandatory)][hashtable[]]$Plan)
    $backup = @($Flags.BackupNow | Where-Object { $_ })
    $bench = @($Flags.Bench | Where-Object { $_ })
    if ($backup.Count -eq 0 -and $bench.Count -eq 0) {
        return [pscustomobject]@{ Allowed = $true; Reason = ''; LockedIds = [string[]]@() }
    }
    $reason = (@($backup) + @($bench)) -join ' '
    if ([string]::IsNullOrWhiteSpace($OverrideReason)) {
        return [pscustomobject]@{ Allowed = $false; Reason = "Hardware problem detected: $reason"; LockedIds = [string[]]@($Plan | ForEach-Object { $_.Id }) }
    }
    $locked = @()
    if ($backup.Count -gt 0) { $locked = @($Plan | Where-Object { $_.DiskHeavy } | ForEach-Object { $_.Id }) }
    [pscustomobject]@{ Allowed = $true; Reason = "Override: $OverrideReason"; LockedIds = [string[]]@($locked) }
}

function New-SafetyRestorePoint {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Description)
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    $name = 'SystemRestorePointCreationFrequency'
    $old = $null
    $item = Get-ItemProperty -LiteralPath $key -Name $name -ErrorAction SilentlyContinue
    if ($item) { $old = $item.$name }
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
        New-ItemProperty -LiteralPath $key -Name $name -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
        $rpOut = @(Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop 3>&1)
        $rpWarn = @($rpOut | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        if ($rpWarn.Count -gt 0) {
            return [pscustomobject]@{ Created = $false; Message = (@($rpWarn | ForEach-Object { $_.Message }) -join " ") }
        }
        [pscustomobject]@{ Created = $true; Message = "Restore point created: $Description" }
    } catch {
        [pscustomobject]@{ Created = $false; Message = $_.Exception.Message }
    } finally {
        if ($null -eq $old) {
            Remove-ItemProperty -LiteralPath $key -Name $name -ErrorAction SilentlyContinue
        } else {
            New-ItemProperty -LiteralPath $key -Name $name -Value $old -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
        }
    }
}

Export-ModuleMember -Function Test-SafetyGate, New-SafetyRestorePoint
