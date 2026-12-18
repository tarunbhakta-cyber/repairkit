Set-StrictMode -Version 2.0

function Test-LaborMinutes {
    param($Value, [string]$Key)
    $isInt = ($Value -is [int]) -or ($Value -is [long])
    if (-not $isInt -or $Value -lt 0 -or $Value -gt [int]::MaxValue) {
        throw "Labor table: '$Key' must be a whole number of minutes, 0 or more (found '$Value')."
    }
}

function Read-LaborTable {
    param([Parameter(Mandatory)][string]$Path)
    $table = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if (-not ($table -is [pscustomobject])) { throw "Labor table: $Path must contain a JSON object." }
    $scan = $table.PSObject.Properties['scan']
    if ($scan -and $null -ne $scan.Value) {
        if (-not ($scan.Value -is [pscustomobject])) { throw "Labor table: 'scan' must be an object of minute values." }
        foreach ($p in $scan.Value.PSObject.Properties) { Test-LaborMinutes $p.Value "scan.$($p.Name)" }
    }
    $fixes = $table.PSObject.Properties['fixes']
    if ($fixes -and $null -ne $fixes.Value) {
        if (-not ($fixes.Value -is [pscustomobject])) { throw "Labor table: 'fixes' must be an object of fix ids." }
        foreach ($f in $fixes.Value.PSObject.Properties) {
            if (-not ($f.Value -is [pscustomobject])) { throw "Labor table: 'fixes.$($f.Name)' must be an object of step minute values." }
            foreach ($p in $f.Value.PSObject.Properties) { Test-LaborMinutes $p.Value "fixes.$($f.Name).$($p.Name)" }
        }
    }
    $table
}

# Adds the kit's labor entries for fixes the shop table does not list yet (a stick made before the fix
# existed would bill it 0 minutes). Shop values always win; a fix the shop lists keeps the shop's whole entry.
function Merge-LaborTable {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Shop, $Kit)
    $merged = [pscustomobject]@{}
    foreach ($p in $Shop.PSObject.Properties) {
        if ($p.Name -ne 'fixes') { $merged | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }
    }
    $fixes = [pscustomobject]@{}
    $shopFixes = Get-PropValue $Shop 'fixes'
    if ($null -ne $shopFixes) {
        foreach ($f in $shopFixes.PSObject.Properties) { $fixes | Add-Member -NotePropertyName $f.Name -NotePropertyValue $f.Value }
    }
    $kitFixes = Get-PropValue $Kit 'fixes'
    if ($null -ne $kitFixes) {
        foreach ($f in $kitFixes.PSObject.Properties) {
            if (-not $fixes.PSObject.Properties[$f.Name]) { $fixes | Add-Member -NotePropertyName $f.Name -NotePropertyValue $f.Value }
        }
    }
    if ($null -ne $shopFixes -or $null -ne $kitFixes) { $merged | Add-Member -NotePropertyName 'fixes' -NotePropertyValue $fixes }
    $merged
}

function Get-PropValue {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

function Get-FixLaborMinutes {
    param([Parameter(Mandatory)]$Result, [Parameter(Mandatory)]$LaborTable)
    $fixes = Get-PropValue $LaborTable 'fixes'
    $table = Get-PropValue $fixes $Result.Id
    $chargeFailed = (Get-PropValue $LaborTable 'chargeFailedAttempts') -eq $true
    $total = 0
    foreach ($step in @($Result.Steps | Where-Object { $_ })) {
        $charge = ($step.Status -eq 'Completed') -or ($step.Status -eq 'Failed' -and $chargeFailed)
        if (-not $charge) { continue }
        $min = Get-PropValue $table $step.Name
        if ($null -eq $min) { $min = Get-PropValue $table 'default' }
        if ($null -ne $min) { $total += [int]$min }
    }
    $total
}

function Format-Labor {
    param([Parameter(Mandatory, Position = 0)][int]$Minutes)
    $h = [math]::Floor($Minutes / 60)
    $m = $Minutes % 60
    if ($h -eq 0) { return "$m min" }
    if ($m -eq 0) { return "$h h" }
    "$h h $m min"
}

function Get-CustomerStatusText {
    param($Result)
    switch ($Result.Status) {
        'Fixed' { 'Completed' }
        'NotNeeded' { 'Checked - no problem found' }
        'Skipped' {
            $m = [string](Get-PropValue $Result 'Message')
            if ($m -eq 'No internet connection.') { 'Not performed - no internet connection was available' }
            elseif ([string](Get-PropValue $Result 'SkipReason') -eq 'Precheck') { 'Not performed - could not be started (see recommendations below)' }
            elseif ($m -eq 'Not approved by technician.') { 'Not performed - declined by technician' }
            elseif ($m -like 'Locked:*') { 'Not performed - postponed until the hardware issue below is resolved' }
            else { 'Not performed - not needed at this time' }
        }
        'PendingReboot' { 'In progress - restart required' }
        'Running' { 'In progress' }
        default { 'Could not be completed - see recommendations below' }
    }
}

function Write-AtomicFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content,
        [Parameter(Mandatory)][System.Text.Encoding]$Encoding
    )
    $tmp = $Path + '.tmp'
    $bak = $Path + '.bak'
    [System.IO.File]::WriteAllText($tmp, $Content, $Encoding)
    if ([System.IO.File]::Exists($Path)) {
        [System.IO.File]::Replace($tmp, $Path, $bak)
        Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
    } else {
        [System.IO.File]::Move($tmp, $Path)
    }
}

function Read-ReportJson {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { return ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { return $null }
}

# Spec E. Built from the session's state files so it appears even when a fix was declined,
# run unattended or never selected. Only the final outcome recorded in the files is believed:
# nothing is called removed or undone unless the file says so. Shop (trusted) tools are never shown.
function Get-RemoteAccessReportSection {
    param($Session)
    $dir = [string](Get-PropValue $Session 'Directory')
    if (-not $dir) { return $null }
    $scan = Read-ReportJson (Join-Path $dir 'scam-scan.json')
    $remote = Read-ReportJson (Join-Path $dir 'remote-access.json')
    $check = Read-ReportJson (Join-Path $dir 'scam-check.json')
    $remoteTools = Get-PropValue $remote 'tools'
    $tools = New-Object System.Collections.Generic.List[object]
    $recs = New-Object System.Collections.Generic.List[string]
    # Tools come from the start scan and from the removal round: the round also runs when the start scan
    # did not (no scan, a resumed session, a scan error). Shop (trusted) tools are never listed.
    $order = New-Object System.Collections.Generic.List[string]
    $names = @{}
    $trusted = @{}
    foreach ($t in @(Get-PropValue $scan 'tools')) {
        if ($null -eq $t -or $t -is [string] -or $t -is [ValueType]) { continue }
        $id = [string](Get-PropValue $t 'id')
        if (-not $id) { continue }
        if ([bool](Get-PropValue $t 'trusted')) { $trusted[$id] = $true; continue }
        if (-not $names.ContainsKey($id)) { $order.Add($id); $names[$id] = [string](Get-PropValue $t 'name') }
    }
    if ($remoteTools -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $remoteTools.PSObject.Properties) {
            if ($trusted.ContainsKey($p.Name) -or $names.ContainsKey($p.Name)) { continue }
            $order.Add($p.Name); $names[$p.Name] = ''
        }
    }
    foreach ($id in $order) {
        $rec = Get-PropValue $remoteTools $id
        $decision = [string](Get-PropValue $rec 'decision')
        $outcome = [string](Get-PropValue $rec 'outcome')
        $name = [string](Get-PropValue $rec 'name')
        if (-not $name) { $name = [string]$names[$id] }
        if (-not $name) { continue }
        $status = 'Not removed'
        if ($decision -eq 'approved' -and $outcome -eq 'Removed') { $status = 'Removed' }
        elseif ($decision -eq 'approved' -and $outcome -eq 'PendingRestart') { $status = 'Removal finishes after a restart' }
        elseif ($decision -eq 'approved' -and $outcome -eq 'Failed') {
            $status = 'Could not be removed - see recommendations below'
            $recs.Add("$name could not be removed. Further service is recommended.")
        }
        elseif ($decision -eq 'declined') { $status = 'Kept at your request' }
        $tools.Add([pscustomobject]@{ Name = $name; Status = $status })
    }
    # Fixed customer wording per kind of change: a sign title can hold account, file or host names.
    $failText = @{
        DisableAccount = 'An account change could not be completed.'
        DisableRdp = 'A remote access setting could not be turned off.'
        DisableRemoteAssistance = 'A remote access setting could not be turned off.'
        RemoveProxy = 'A network setting could not be restored.'
        RemoveHostsEntry = 'A redirect in the hosts file could not be removed.'
        QuarantineFile = 'A suspicious file could not be moved.'
        RemoveFirewallRule = 'A firewall rule could not be removed.'
    }
    $done = New-Object System.Collections.Generic.List[string]
    $items = Get-PropValue $check 'items'
    if ($items -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $items.PSObject.Properties) {
            $o = [string](Get-PropValue $p.Value 'outcome')
            $text = [string](Get-PropValue $p.Value 'doneText')
            if ($o -eq 'Done' -and $text -and -not $done.Contains($text)) { $done.Add($text) }
            elseif ($o -eq 'Failed') {
                $action = [string](Get-PropValue $p.Value 'action')
                $r = 'A change could not be completed.'
                if ($failText.ContainsKey($action)) { $r = $failText[$action] }
                $r = "$r Further service is recommended."
                if (-not $recs.Contains($r)) { $recs.Add($r) }
            }
        }
    }
    foreach ($s in @(Get-PropValue $scan 'signs')) {
        if ($null -eq $s -or [string](Get-PropValue $s 'action')) { continue }
        $text = [string](Get-PropValue $s 'reportText')
        if ($text -and -not $recs.Contains($text)) { $recs.Add($text) }
    }
    if ($tools.Count -eq 0 -and $done.Count -eq 0 -and $recs.Count -eq 0) { return $null }
    $warning = ''
    if ($tools.Count -gt 0) {
        $warning = 'If you did not install this program yourself, someone may have been able to access this computer. Microsoft and other companies never call you uninvited to fix your computer. Change your passwords (email and banking first) from a safe device, and contact your bank if you shared payment details or allowed a payment.'
    }
    [pscustomobject]@{ Tools = $tools.ToArray(); Done = $done.ToArray(); Warning = $warning; Recommendations = $recs.ToArray() }
}

function Write-CustomerReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)]$LaborTable,
        [Parameter(Mandatory)][string]$Folder,
        [switch]$Final
    )
    $folderNorm = [IO.Path]::GetFullPath($Folder).TrimEnd('\')
    $sameFolder = $false
    if ($Session.CustomerReportPath) {
        $prevFolder = [IO.Path]::GetFullPath((Split-Path $Session.CustomerReportPath -Parent)).TrimEnd('\')
        $sameFolder = [string]::Equals($prevFolder, $folderNorm, [StringComparison]::OrdinalIgnoreCase)
    }
    if (-not $sameFolder) {
        $Session.CustomerReportPath = Join-Path $Folder ("PC Service Report - {0}.html" -f (Get-Date -Format 'yyyy-MM-dd HHmm'))
    }
    $htmlPath = $Session.CustomerReportPath
    $txtPath = [System.IO.Path]::ChangeExtension($htmlPath, '.txt')
    $enc = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }

    $rows = New-Object System.Collections.Generic.List[object]
    $scanType = [string]$Session.ScanType
    if ($scanType -and $scanType -ne 'None') {
        $scanMin = [int](Get-PropValue (Get-PropValue $LaborTable 'scan') $scanType)
        $rows.Add([pscustomobject]@{ Title = "$scanType diagnostic scan"; Summary = 'Checked hardware health, system logs, storage, security and stability.'; Status = 'Completed'; Minutes = $scanMin })
    }
    foreach ($r in @($Session.Results | Where-Object { $_ })) {
        $rows.Add([pscustomobject]@{ Title = $r.Title; Summary = $r.Summary; Status = (Get-CustomerStatusText $r); Minutes = (Get-FixLaborMinutes -Result $r -LaborTable $LaborTable) })
    }
    $total = 0; foreach ($row in $rows) { $total += $row.Minutes }

    $attention = New-Object System.Collections.Generic.List[string]
    foreach ($a in @($Session.Attention | Where-Object { $_ })) { $attention.Add([string]$a) }
    foreach ($r in @($Session.Results | Where-Object { $_ -and $_.Status -eq 'Failed' })) {
        $attention.Add("$($r.Title): could not be completed. Further service is recommended.")
    }
    # Follow-up notes a fix leaves for the customer (for example updates that could not be installed).
    foreach ($r in @($Session.Results | Where-Object { $_ })) {
        $note = ([string](Get-PropValue $r 'ReportNote')).Trim()
        if ($note) { $attention.Add("$($r.Title): $note") }
    }

    $scamSection = $null
    try { $scamSection = Get-RemoteAccessReportSection -Session $Session } catch { $scamSection = $null }
    if ($scamSection) { foreach ($a in @($scamSection.Recommendations)) { $attention.Add([string]$a) } }
    $showScam = $scamSection -and (@($scamSection.Tools).Count -gt 0 -or @($scamSection.Done).Count -gt 0)

    $stateText = 'Service in progress'
    if ($Final) { $stateText = 'Service completed' }
    $date = Get-Date -Format 'MMMM d, yyyy h:mm tt'
    $computer = $Session.Computer
    if ($Session.ComputerModel) { $computer = "$($Session.ComputerModel) ($($Session.Computer))" }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("<!DOCTYPE html><html lang='en'><head><meta charset='utf-8'><title>PC Service Report</title><style>")
    [void]$sb.Append("body{font-family:Segoe UI,Arial,sans-serif;max-width:820px;margin:24px auto;color:#1f2328;padding:0 16px}")
    [void]$sb.Append("h1{font-size:24px;margin-bottom:4px}h2{font-size:17px;margin-top:28px;border-bottom:1px solid #ccc;padding-bottom:4px}")
    [void]$sb.Append("table{border-collapse:collapse;width:100%}td,th{border-bottom:1px solid #e5e5e5;padding:8px;text-align:left;vertical-align:top}")
    [void]$sb.Append(".labor{white-space:nowrap;text-align:right}.total{font-weight:700;text-align:right;margin-top:10px}.muted{color:#59636e}")
    [void]$sb.Append(".state{display:inline-block;padding:2px 10px;border-radius:10px;background:#ddf4ff}</style></head><body>")
    [void]$sb.Append("<h1>PC Service Report</h1><div class='muted'>$(& $enc $date)</div><p><span class='state'>$(& $enc $stateText)</span></p>")
    [void]$sb.Append("<table><tr><th>Computer</th><td>$(& $enc $computer)</td></tr>")
    if ($Session.Ticket) { [void]$sb.Append("<tr><th>Ticket</th><td>$(& $enc $Session.Ticket)</td></tr>") }
    [void]$sb.Append("</table><h2>Services performed</h2><table><tr><th>Service</th><th>Result</th><th class='labor'>Labor</th></tr>")
    foreach ($row in $rows) {
        [void]$sb.Append("<tr><td><b>$(& $enc $row.Title)</b><div class='muted'>$(& $enc $row.Summary)</div></td><td>$(& $enc $row.Status)</td><td class='labor'>$(& $enc (Format-Labor $row.Minutes))</td></tr>")
    }
    [void]$sb.Append("</table><div class='total'>Total labor: $(& $enc (Format-Labor $total))</div>")
    if ($showScam) {
        [void]$sb.Append("<h2>Remote access check</h2>")
        if (@($scamSection.Tools).Count -gt 0) {
            [void]$sb.Append("<table><tr><th>Remote-control program found</th><th>Result</th></tr>")
            foreach ($t in @($scamSection.Tools)) { [void]$sb.Append("<tr><td>$(& $enc $t.Name)</td><td>$(& $enc $t.Status)</td></tr>") }
            [void]$sb.Append("</table>")
        }
        if ($scamSection.Warning) { [void]$sb.Append("<p><b>$(& $enc $scamSection.Warning)</b></p>") }
        if (@($scamSection.Done).Count -gt 0) {
            [void]$sb.Append("<ul>")
            foreach ($d in @($scamSection.Done)) { [void]$sb.Append("<li>$(& $enc $d)</li>") }
            [void]$sb.Append("</ul>")
        }
    }
    if ($attention.Count -gt 0) {
        [void]$sb.Append("<h2>Recommendations</h2><ul>")
        foreach ($a in $attention) { [void]$sb.Append("<li>$(& $enc $a)</li>") }
        [void]$sb.Append("</ul>")
    }
    [void]$sb.Append("</body></html>")

    $txt = New-Object System.Text.StringBuilder
    [void]$txt.AppendLine('PC Service Report')
    [void]$txt.AppendLine($date)
    [void]$txt.AppendLine($stateText)
    [void]$txt.AppendLine("Computer: $computer")
    if ($Session.Ticket) { [void]$txt.AppendLine("Ticket: $($Session.Ticket)") }
    [void]$txt.AppendLine('')
    [void]$txt.AppendLine('Services performed:')
    foreach ($row in $rows) {
        [void]$txt.AppendLine(" - $($row.Title): $($row.Status). Labor: $(Format-Labor $row.Minutes)")
        [void]$txt.AppendLine("   $($row.Summary)")
    }
    [void]$txt.AppendLine("Total labor: $(Format-Labor $total)")
    if ($showScam) {
        [void]$txt.AppendLine('')
        [void]$txt.AppendLine('Remote access check:')
        foreach ($t in @($scamSection.Tools)) { [void]$txt.AppendLine(" - $($t.Name): $($t.Status)") }
        if ($scamSection.Warning) { [void]$txt.AppendLine($scamSection.Warning) }
        foreach ($d in @($scamSection.Done)) { [void]$txt.AppendLine(" - $d") }
    }
    if ($attention.Count -gt 0) {
        [void]$txt.AppendLine('')
        [void]$txt.AppendLine('Recommendations:')
        foreach ($a in $attention) { [void]$txt.AppendLine(" - $a") }
    }

    $utf8 = New-Object System.Text.UTF8Encoding($true)
    Write-AtomicFile -Path $htmlPath -Content $sb.ToString() -Encoding $utf8
    Write-AtomicFile -Path $txtPath -Content $txt.ToString() -Encoding $utf8
    $htmlPath
}

Export-ModuleMember -Function Read-LaborTable, Merge-LaborTable, Get-FixLaborMinutes, Format-Labor, Write-CustomerReport
