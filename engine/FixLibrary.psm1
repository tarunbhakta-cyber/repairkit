Set-StrictMode -Version 2.0
# Fix scriptblocks loaded here run in this module's scope, so they find Invoke-Tool without a global import.
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

function Test-FixDefinition {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][hashtable]$Fix)
    $id = [string]$Fix['Id']
    if ($id -cnotmatch '^[A-Za-z]+\.[A-Za-z]+\z') { throw "Fix Id '$id' must look like Area.Name" }
    foreach ($k in 'Title', 'Summary', 'Area') {
        if (-not ($Fix[$k] -is [string]) -or -not $Fix[$k]) { throw "Fix ${id}: '$k' must be a non-empty string" }
    }
    if ($Fix['Risk'] -cnotin 'Low', 'Medium', 'High') { throw "Fix ${id}: Risk must be Low, Medium or High" }
    foreach ($k in 'Detect', 'Verify') {
        if (-not ($Fix[$k] -is [scriptblock])) { throw "Fix ${id}: '$k' must be a scriptblock" }
    }
    foreach ($k in 'Precheck', 'Snapshot', 'Undo') {
        if ($Fix.ContainsKey($k) -and $null -ne $Fix[$k] -and -not ($Fix[$k] -is [scriptblock])) { throw "Fix ${id}: '$k' must be a scriptblock" }
    }
    foreach ($k in 'NeedsNet', 'MayReboot', 'DiskHeavy') {
        if ($Fix.ContainsKey($k) -and $null -ne $Fix[$k] -and -not ($Fix[$k] -is [bool])) { throw "Fix ${id}: '$k' must be a boolean" }
    }
    if ($Fix.ContainsKey('MaxMinutes') -and $null -ne $Fix['MaxMinutes'] -and (-not ($Fix['MaxMinutes'] -is [int]) -or $Fix['MaxMinutes'] -le 0)) {
        throw "Fix ${id}: 'MaxMinutes' must be a positive integer"
    }
    foreach ($k in 'DependsOn', 'Triggers') {
        if (-not $Fix.ContainsKey($k) -or $null -eq $Fix[$k]) { continue }
        foreach ($item in @($Fix[$k])) {
            if (-not ($item -is [string]) -or -not $item) { throw "Fix ${id}: every $k entry must be a non-empty string" }
            if ($k -eq 'Triggers') {
                try { $null = [regex]::new($item) } catch { throw "Fix ${id}: Trigger '$item' is not a valid regex" }
            }
        }
    }
    $steps = @($Fix['Steps'])
    if ($steps.Count -eq 0 -or $null -eq $steps[0]) { throw "Fix ${id}: Steps must contain at least one step" }
    foreach ($s in $steps) {
        if (-not ($s -is [hashtable])) { throw "Fix ${id}: each step must be a hashtable" }
        if (-not ($s['Name'] -is [string]) -or -not $s['Name']) { throw "Fix ${id}: a step Name must be a non-empty string" }
        if (-not ($s['Run'] -is [scriptblock])) { throw "Fix ${id}: step '$($s['Name'])' is missing Run" }
        if ($s.ContainsKey('When') -and -not ($s['When'] -is [scriptblock])) { throw "Fix ${id}: step '$($s['Name'])' When must be a scriptblock" }
        if ($s.ContainsKey('Confirm') -and $null -ne $s['Confirm'] -and -not ($s['Confirm'] -is [bool])) { throw "Fix ${id}: step '$($s['Name'])' Confirm must be a boolean" }
        if ($s.ContainsKey('Preparatory') -and $null -ne $s['Preparatory'] -and -not ($s['Preparatory'] -is [bool])) { throw "Fix ${id}: step '$($s['Name'])' Preparatory must be a boolean" }
    }
    $defaults = @{ NeedsNet = $false; MayReboot = $false; DiskHeavy = $false; MaxMinutes = 30; DependsOn = @(); Triggers = @() }
    foreach ($k in $defaults.Keys) { if (-not $Fix.ContainsKey($k) -or $null -eq $Fix[$k]) { $Fix[$k] = $defaults[$k] } }
    $Fix['Steps'] = $steps
    $Fix['DependsOn'] = @($Fix['DependsOn'])
    $Fix['Triggers'] = @($Fix['Triggers'])
    $Fix
}

function Get-FixLibrary {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $seen = @{}
    $fixes = New-Object System.Collections.Generic.List[hashtable]
    foreach ($file in Get-ChildItem -LiteralPath $Path -Filter '*.ps1' -File | Sort-Object Name) {
        $def = & $file.FullName
        if (-not ($def -is [hashtable])) { throw "Fix file $($file.Name) did not return a hashtable" }
        $fix = Test-FixDefinition -Fix $def
        if ($file.BaseName -ne $fix.Id) { throw "Fix file $($file.Name) must be named $($fix.Id).ps1" }
        if ($seen.ContainsKey($fix.Id)) { throw "Duplicate fix id $($fix.Id)" }
        $seen[$fix.Id] = $true
        $fixes.Add($fix)
    }
    $fixes.ToArray()
}

function Resolve-FixPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][hashtable[]]$Library,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$SelectedIds
    )
    $byId = @{}
    foreach ($f in $Library) { $byId[$f.Id] = $f }
    foreach ($id in $SelectedIds) { if (-not $byId.ContainsKey($id)) { throw "Unknown fix id '$id'" } }
    $selected = @{}
    foreach ($id in $SelectedIds) { $selected[$id] = $true }
    $ordered = New-Object System.Collections.Generic.List[hashtable]
    $state = @{}
    $visit = {
        param([string]$Id)
        if ($state[$Id] -eq 'done') { return }
        if ($state[$Id] -eq 'visiting') { throw "Fix dependency cycle involving '$Id'" }
        $state[$Id] = 'visiting'
        foreach ($dep in $byId[$Id].DependsOn) {
            if ($selected.ContainsKey($dep)) { & $visit $dep }
        }
        $state[$Id] = 'done'
        $ordered.Add($byId[$Id])
    }
    foreach ($id in $SelectedIds) { & $visit $id }
    $ordered.ToArray()
}

function Get-RecommendedFixIds {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][hashtable[]]$Library,
        [Parameter()][AllowEmptyCollection()][string[]]$FindingKeys = @()
    )
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($fix in $Library) {
        $hit = $false
        foreach ($pattern in $fix.Triggers) {
            foreach ($key in $FindingKeys) { if ($key -match $pattern) { $hit = $true; break } }
            if ($hit) { break }
        }
        if ($hit) { $ids.Add([string]$fix.Id) }
    }
    $ids.ToArray()
}

Export-ModuleMember -Function Test-FixDefinition, Get-FixLibrary, Resolve-FixPlan, Get-RecommendedFixIds
