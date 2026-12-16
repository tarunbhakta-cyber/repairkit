Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Service restore waits at most this long for a state change. Tests shorten both.
$script:ServiceWaitMs = 30000
$script:ServicePollMs = 500

function Wait-SnapshotServiceStatus {
    param([string]$Name, [string]$Status)
    $deadline = (Get-Date).AddMilliseconds($script:ServiceWaitMs)
    while ($true) {
        $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
        if ($svc -and [string]$svc.Status -eq $Status) { return $true }
        if ((Get-Date) -ge $deadline) { return $false }
        Start-Sleep -Milliseconds $script:ServicePollMs
    }
}

function Get-ServiceStartMode {
    param([int]$Start, [int]$Delayed)
    switch ($Start) {
        0 { 'boot' }
        1 { 'system' }
        2 { if ($Delayed -eq 1) { 'delayed-auto' } else { 'auto' } }
        3 { 'demand' }
        4 { 'disabled' }
        default { throw "Unknown service start value $Start" }
    }
}

function New-Snapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][string]$Name,
        [hashtable[]]$Items = @()
    )
    $dir = Join-Path $Directory ("snapshots\{0}-{1}" -f ($Name -replace '[^\w\.\-]', '_'), (Get-Date -Format 'yyyyMMddHHmmssfff'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $entries = @(foreach ($item in $Items) {
        switch ($item.Type) {
            'Registry' {
                $exists = $false; $kind = $null; $data = $null
                if (Test-Path -LiteralPath $item.Path) {
                    $key = Get-Item -LiteralPath $item.Path
                    if ($key.GetValueNames() -contains $item.Value) {
                        $exists = $true
                        $kind = [string]$key.GetValueKind($item.Value)
                        $data = $key.GetValue($item.Value, $null, 'DoNotExpandEnvironmentNames')
                    }
                }
                [pscustomobject]@{ Type = 'Registry'; Path = $item.Path; Value = $item.Value; Exists = $exists; Kind = $kind; Data = $data }
            }
            'Service' {
                $props = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($item.Name)" -ErrorAction SilentlyContinue
                $svc = Get-Service -Name $item.Name -ErrorAction SilentlyContinue
                $start = $null; $delayed = 0; $status = $null
                if ($props) {
                    $start = [int]$props.Start
                    if ($props.PSObject.Properties['DelayedAutostart']) { $delayed = [int]$props.DelayedAutostart }
                }
                if ($svc) { $status = [string]$svc.Status }
                [pscustomobject]@{ Type = 'Service'; Name = $item.Name; Exists = [bool]($props -and $svc); Start = $start; Delayed = $delayed; Status = $status }
            }
            'File' {
                $exists = Test-Path -LiteralPath $item.Path -PathType Leaf
                $copy = $null
                if ($exists) {
                    $copy = Join-Path $dir ([guid]::NewGuid().ToString('N') + '.bak')
                    Copy-Item -LiteralPath $item.Path -Destination $copy -Force -ErrorAction Stop
                }
                [pscustomobject]@{ Type = 'File'; Path = $item.Path; Exists = $exists; Copy = $copy }
            }
            default { throw "Unknown snapshot item type '$($item.Type)'" }
        }
    })
    $manifest = Join-Path $dir 'snapshot.json'
    ConvertTo-Json -InputObject $entries -Depth 5 | Set-Content -LiteralPath $manifest -Encoding UTF8
    $manifest
}

function Restore-Snapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ManifestPath)
    $parsed = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
    $entries = @($parsed | ForEach-Object { $_ })
    [array]::Reverse($entries)
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($e in $entries) {
        try {
            switch ($e.Type) {
                'Registry' {
                    if ($e.Exists) {
                        if (-not (Test-Path -LiteralPath $e.Path)) { New-Item -Path $e.Path -Force | Out-Null }
                        $data = $e.Data
                        switch ($e.Kind) {
                            'Binary' { $data = [byte[]]@($e.Data) }
                            'MultiString' { $data = [string[]]@($e.Data) }
                            'DWord' { $data = [int]$e.Data }
                            'QWord' { $data = [long]$e.Data }
                        }
                        New-ItemProperty -LiteralPath $e.Path -Name $e.Value -Value $data -PropertyType $e.Kind -Force | Out-Null
                    } elseif (Test-Path -LiteralPath $e.Path) {
                        $key = Get-Item -LiteralPath $e.Path
                        if ($key.GetValueNames() -contains $e.Value) {
                            Remove-ItemProperty -LiteralPath $e.Path -Name $e.Value -ErrorAction Stop
                        }
                    }
                }
                'Service' {
                    if ($e.Exists) {
                        $mode = Get-ServiceStartMode -Start $e.Start -Delayed $e.Delayed
                        $r = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'config', $e.Name, 'start=', $mode -TimeoutSec 60
                        if ($r.ExitCode -ne 0) { throw "sc config $($e.Name) failed ($($r.ExitCode)): $($r.Output.Trim())" }
                        if ($e.Status -eq 'Running' -or $e.Status -eq 'Stopped') {
                            $now = Get-Service -Name $e.Name -ErrorAction SilentlyContinue
                            if (-not $now -or [string]$now.Status -ne $e.Status) {
                                # sc.exe returns at once; the bounded poll decides. No forced kill during rollback.
                                $verb = 'start'
                                if ($e.Status -eq 'Stopped') { $verb = 'stop' }
                                $sc = Invoke-Tool -FilePath 'sc.exe' -ArgumentList $verb, $e.Name -TimeoutSec 60
                                if (-not (Wait-SnapshotServiceStatus -Name $e.Name -Status $e.Status)) {
                                    $secs = [math]::Round($script:ServiceWaitMs / 1000, 1)
                                    throw "$($e.Name) did not reach $($e.Status) within $secs s (sc $verb exit $($sc.ExitCode): $(([string]$sc.Output).Trim()))"
                                }
                            }
                        }
                    }
                }
                'File' {
                    if ($e.Exists) { Copy-Item -LiteralPath $e.Copy -Destination $e.Path -Force -ErrorAction Stop }
                    elseif (Test-Path -LiteralPath $e.Path -PathType Leaf) { Remove-Item -LiteralPath $e.Path -Force -ErrorAction Stop }
                }
            }
        } catch {
            $target = switch ($e.Type) { 'Service' { $e.Name } 'Registry' { "$($e.Path) $($e.Value)" } default { $e.Path } }
            $errors.Add("$($e.Type) ${target}: $($_.Exception.Message)")
        }
    }
    [pscustomobject]@{ Success = ($errors.Count -eq 0); Errors = $errors.ToArray() }
}

Export-ModuleMember -Function New-Snapshot, Restore-Snapshot
