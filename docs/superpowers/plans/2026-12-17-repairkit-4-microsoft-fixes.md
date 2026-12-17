# RepairKit Microsoft Fixes (Windows Update, Drivers, Defender) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Three new fixes that use Microsoft's own update sources:
- `Update.Windows` installs pending Windows updates in rounds across restarts.
- `Update.Drivers` installs driver updates that Windows Update offers.
- `AV.Scan` updates Defender definitions (online, or from the offline cache) and scans.

**Architecture:**
- `engine\WindowsUpdate.psm1` holds two layers:
  - The Windows Update Agent COM layer. It takes a session object, so tests pass a fake COM object.
  - Pure round logic. It works on plain records and keeps per-session state in `<session>\wu-<fix>.json`.
- COM calls always run in a child PowerShell process, `engine\WuaWorker.ps1`, with a timeout. Results come back as JSON.
- `engine\Defender.psm1` wraps `Get-MpComputerStatus`, `Get-MpThreat` and `MpCmdRun.exe`.
- The fixes are ordinary fix files that call these modules, so their tests mock module functions.

**Tech Stack:** Windows PowerShell 5.1, the Windows Update Agent COM API (`Microsoft.Update.Session`), the Defender cmdlets and `MpCmdRun.exe`, Pester 5.9.2 (repo-local).

**Spec:**
- `docs/superpowers/specs/2026-12-17-repairkit-updates-and-newpc-design.md`, section C and build-order step 3.
- Base spec: `docs/superpowers/specs/2026-12-16-repairkit-design.md`, which covers the fix contract, the never-do list, and the `Update.*` and `AV.Scan` rules.

## Global Constraints

- **PowerShell:** Must run on Windows PowerShell 5.1.
  - Do not use `?:`, `??`, `?.` or `&&`/`||`.
  - Modules start with `Set-StrictMode -Version 2.0`.
  - Read optional properties null-safely.
- **Files:** Source files are ASCII-only with LF line endings.
  - The Write/Edit tools may save CRLF. Convert with `sed -i 's/\r$//' <file>`.
  - Check with `LC_ALL=C grep -c '[^[:print:][:space:]]' <file>`, which should print 0.
- **Windows Update rules (spec C):**
  - The Windows Update Agent COM API runs in a child process with a timeout.
  - Search criteria: `IsInstalled=0 and IsHidden=0`, with `Type='Software'` for `Update.Windows` and `Type='Driver'` for `Update.Drivers`.
  - Previews are excluded (title contains "Preview"; optional, browse-only updates are excluded too).
  - Feature updates (major upgrades) are excluded unless the tech ticks them: `Ctx.IncludeFeatureUpdates`, default off.
  - Drivers never go through `Update.Windows`.
  - A round is download, install, then restart if required. There are at most 8 rounds.
  - Verify reads update history, because the API can report success when nothing installed.
  - An update that fails twice is skipped for the rest of this session and listed in the report.
- **Drivers:** Windows Update drivers only; no third-party driver tools.
  - Display drivers are offered separately and confirmed by the tech.
  - In New-PC mode (`Ctx.Mode -eq 'NewPC'`), the display step is skipped when `Ctx.VendorSuppliedDisplay` is true.
- **AV.Scan (spec C):**
  - Definitions: online with `MpCmdRun -SignatureUpdate`; offline with the cached `mpam-fe.exe`, run from a verified copy (`Copy-KitToolForUse`).
  - Then a quick scan. A full scan runs in Repair mode only.
  - Verify: no active threats.
  - Never disable or reconfigure the antivirus (never-do list).
- **Never-do list:** never change Windows Update policies (the kit only warns), never touch firmware/BIOS, and never reboot by itself. A step returns `NeedsReboot` and the engine handles the restart.
- **Tests:**
  - Tests never touch the network, COM or Defender. Everything is mocked or faked.
  - Run them with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path <file>`, from the repo root.
- **Commits:** conventional messages, ending with a blank line and `Co-Authored-By: <model> <noreply@anthropic.com>`.

## Rulings made while planning

- **P1 Scope split.** Section C's `WU.Repair` ladder (ISO checks, DISM, in-place upgrade) and `Update.Apps` (winget repair from new catalog entries) are big and independent. They move to Plan 4b. This plan delivers `Update.Windows`, `Update.Drivers` and `AV.Scan`.
- **P2 "Hidden for this session" without changing the PC.** The spec says an update that fails twice "is hidden for this session". Setting WUA's `IsHidden` would persist beyond the session and change the PC. The kit records the failure in `<session>\wu-<fix>.json` (`givenUp`) and excludes it in later rounds. The report lists it.
- **P3 Rounds are steps.** The engine resumes at the step after a restart, so `Update.Windows` has 8 identical round steps. Each step has a `When` that is false once a round finds nothing left to do (state flag `done`), so later rounds are skipped without another search.
- **P4 Tech choice for drivers.** The engine confirms per step, not per item. Display drivers get their own confirmed step, which runs first so that Verify knows whether display drivers are in scope. The other drivers form a second confirmed step, and there is one unconfirmed second pass.
- **P5 AV.Scan Verify needs a scan.** Verify passes only when, in this session (since `Ctx.SessionStartedAt`):
  - in Repair mode, a full scan finished;
  - in New-PC mode, a quick or full scan finished;
  - and the definitions are under 24 hours old;
  - and there are no active threats.
  This stops the ladder from declaring "Fixed" right after the definitions update.
- **P6 Context keys.** The console adds:
  - `Mode = 'Repair'`
  - `IncludeFeatureUpdates = $false`
  - `SessionStartedAt = $session.StartedAt`
  New-PC mode (Plan 6) will set these differently.
- **P7 Defender Offline scan left out.** The base spec's `AV.Scan` ends with a scheduled Defender Offline scan. Section C, which is newer, stops at the full scan. That scan restarts the PC into a separate environment and gives no result the kit can verify in this session, so it is not in this plan.
- **P8 Driver verify.** The base spec's `Update.Drivers` verify ("the device status is OK and the driver version changed") is met through Windows Update history: every driver installed shows code 2 or 3, and nothing selectable is left. A per-device check needs PnP mapping from WUA, which does not expose the device instance, so it is not attempted.
- **P9 Areas.** `Update.Windows` and `Update.Drivers` use the base spec's area `Software updates`. `AV.Scan` uses `Malware / drivers / printing`.

## File Structure

| File | Responsibility |
| --- | --- |
| `engine\WindowsUpdate.psm1` | The COM layer (`ConvertTo-WuUpdateRecord`, `Find-WuUpdates`, `Install-WuUpdates`, `Get-WuHistory`), `Invoke-WuaWorker`, the selection rules, session state, rounds, completeness and the policy note. |
| `engine\WuaWorker.ps1` | Child-process entry point: creates `Microsoft.Update.Session`, runs one action and writes JSON. |
| `engine\Defender.psm1` | `Get-DefenderState`, `Get-DefenderActiveThreats`, `Get-MpCmdRunPath`, `Update-DefenderSignatures`, `Start-DefenderScan`. |
| `fixes\Update.Windows.ps1`, `fixes\Update.Drivers.ps1`, `fixes\AV.Scan.ps1` | The fixes. |
| `RepairKit-Console.ps1` (modify) | Imports the new modules and adds the context keys. |
| `labor-times.json` (modify) | Labor minutes for the new steps. |
| `tests\unit\WindowsUpdate.Com.Tests.ps1`, `WindowsUpdate.Round.Tests.ps1`, `Fix.Update.Windows.Tests.ps1`, `Fix.Update.Drivers.Tests.ps1`, `Defender.Tests.ps1`, `Fix.AV.Scan.Tests.ps1` | Tests. |

---

### Task 1: Windows Update COM layer and the worker process

**Files:**
- Create: `engine\WindowsUpdate.psm1`, `engine\WuaWorker.ps1`, `tests\unit\WindowsUpdate.Com.Tests.ps1`

**Interfaces:**
- Produces, in `WindowsUpdate.psm1`:
  - `ConvertTo-WuUpdateRecord -Update <obj>` returns `{ Id; Title; KBs:string[]; Categories:string[]; BrowseOnly:bool; IsDownloaded:bool; RebootBehavior:int; DriverClass:string }`.
  - `Find-WuUpdates -WuSession <obj> -Type Software|Driver` returns records, using criteria `IsInstalled=0 and IsHidden=0 and Type='<Type>'`.
  - `Install-WuUpdates -WuSession <obj> -Type <t> -Ids <string[]> [-NewCollection <scriptblock>]` returns `{ RebootRequired:bool; Results:@({ Id; Title; ResultCode:int; HResult:int }) }`.
    - It accepts EULAs.
    - It downloads only if some picked update is not yet downloaded.
    - It returns an empty `Results` when none of the ids are found.
  - `Get-WuHistory -WuSession <obj> [-Count 300]` returns `{ Id; Title; ResultCode:int; HResult:int; Operation:int; Date:string }`, newest first, as WUA returns them.
  - `Invoke-WuaWorker -Action Search|Install|History [-Type Software] [-Ids @()] [-TimeoutSec 1200] [-WorkerPath <ps1>]` returns the worker's `data`.
    - It throws if the worker timed out, wrote no output, or reported `ok=false`.
    - The temp folder is always removed.
  - The module needs `Invoke-Tool` (from `engine\Common.psm1`, imported globally by the console; tests import it).
- `engine\WuaWorker.ps1 -Action <a> [-Type] [-InFile <json {ids}>] -OutFile <json>` writes UTF-8 JSON (no BOM): `{ ok:true, data }` or `{ ok:false, error }`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\WindowsUpdate.Com.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    function New-FakeUpdate {
        param([string]$Id, [string]$Title, [string[]]$Cats = @('Security Updates'), [bool]$BrowseOnly = $false, [bool]$Downloaded = $true, [string]$DriverClass)
        $u = [pscustomobject]@{
            Title = $Title; Identity = [pscustomobject]@{ UpdateID = $Id }; KBArticleIDs = @('5000001')
            Categories = @($Cats | ForEach-Object { [pscustomobject]@{ Name = $_ } }); BrowseOnly = $BrowseOnly
            IsDownloaded = $Downloaded; EulaAccepted = $false; InstallationBehavior = [pscustomobject]@{ RebootBehavior = 1 }
        }
        if ($DriverClass) { $u | Add-Member NoteProperty DriverClass $DriverClass }
        $u | Add-Member ScriptMethod AcceptEula { $this.EulaAccepted = $true }
        $u
    }
    function New-FakeWuSession {
        param([object[]]$Updates = @(), [object[]]$History = @(), [int[]]$ResultCodes = @(), [bool]$Reboot = $false)
        $script:calls = @{ criteria = @(); downloaded = 0; installed = @() }
        $searcher = [pscustomobject]@{ U = $Updates; H = $History }
        $searcher | Add-Member ScriptMethod Search { param($c) $script:calls.criteria += $c; [pscustomobject]@{ Updates = $this.U } }
        $searcher | Add-Member ScriptMethod GetTotalHistoryCount { @($this.H).Count }
        $searcher | Add-Member ScriptMethod QueryHistory { param($start, $n) @($this.H)[$start..($start + $n - 1)] }
        $downloader = [pscustomobject]@{ Updates = $null }
        $downloader | Add-Member ScriptMethod Download { $script:calls.downloaded++ }
        $installer = [pscustomobject]@{ Updates = $null; Codes = $ResultCodes; Reboot = $Reboot }
        $installer | Add-Member ScriptMethod Install {
            $script:calls.installed = @($this.Updates | ForEach-Object { $_.Identity.UpdateID })
            $res = [pscustomobject]@{ RebootRequired = $this.Reboot; Codes = $this.Codes }
            $res | Add-Member ScriptMethod GetUpdateResult { param($i) [pscustomobject]@{ ResultCode = $this.Codes[$i]; HResult = $(if ($this.Codes[$i] -eq 4) { -2145124318 } else { 0 }) } }
            $res
        }
        $s = [pscustomobject]@{ S = $searcher; D = $downloader; I = $installer }
        $s | Add-Member ScriptMethod CreateUpdateSearcher { $this.S }
        $s | Add-Member ScriptMethod CreateUpdateDownloader { $this.D }
        $s | Add-Member ScriptMethod CreateUpdateInstaller { $this.I }
        $s
    }
    $script:list = { New-Object System.Collections.ArrayList }
}

Describe 'Windows Update COM layer' {
    It 'searches with the spec criteria and returns plain records' {
        $s = New-FakeWuSession -Updates @((New-FakeUpdate 'a' '2026-12 Cumulative Update'), (New-FakeUpdate 'd' 'Intel - Display - 31.0' -Cats @('Drivers') -DriverClass 'Display'))
        $r = @(Find-WuUpdates -WuSession $s -Type Driver)
        $script:calls.criteria[0] | Should -Be "IsInstalled=0 and IsHidden=0 and Type='Driver'"
        $r.Count | Should -Be 2
        $r[0].Id | Should -Be 'a'; $r[0].KBs | Should -Be @('5000001'); $r[0].Categories | Should -Be @('Security Updates')
        $r[0].DriverClass | Should -Be ''; $r[1].DriverClass | Should -Be 'Display'; $r[0].RebootBehavior | Should -Be 1
    }
    It 'installs only the requested ids, accepts EULAs, skips download when already downloaded' {
        $a = New-FakeUpdate 'a' 'A'; $b = New-FakeUpdate 'b' 'B'
        $s = New-FakeWuSession -Updates @($a, $b) -ResultCodes @(2) -Reboot $true
        $r = Install-WuUpdates -WuSession $s -Type Software -Ids @('b') -NewCollection $script:list
        $script:calls.installed | Should -Be @('b')
        $script:calls.downloaded | Should -Be 0
        $b.EulaAccepted | Should -BeTrue; $a.EulaAccepted | Should -BeFalse
        $r.RebootRequired | Should -BeTrue
        $r.Results[0].Id | Should -Be 'b'; $r.Results[0].ResultCode | Should -Be 2
    }
    It 'downloads when needed and reports per-update failures' {
        $s = New-FakeWuSession -Updates @((New-FakeUpdate 'a' 'A' -Downloaded $false), (New-FakeUpdate 'b' 'B')) -ResultCodes @(2, 4)
        $r = Install-WuUpdates -WuSession $s -Type Software -Ids @('a', 'b') -NewCollection $script:list
        $script:calls.downloaded | Should -Be 1
        $r.Results[1].ResultCode | Should -Be 4
        $r.Results[1].HResult | Should -Be -2145124318
    }
    It 'returns no results when no requested id is offered' {
        $s = New-FakeWuSession -Updates @((New-FakeUpdate 'a' 'A'))
        $r = Install-WuUpdates -WuSession $s -Type Software -Ids @('zzz') -NewCollection $script:list
        @($r.Results).Count | Should -Be 0; $r.RebootRequired | Should -BeFalse
    }
    It 'reads update history' {
        $h = @([pscustomobject]@{ Title = 'A'; UpdateIdentity = [pscustomobject]@{ UpdateID = 'a' }; ResultCode = 2; HResult = 0; Operation = 1; Date = [datetime]'2026-12-17T10:00:00' })
        $s = New-FakeWuSession -History $h
        $r = @(Get-WuHistory -WuSession $s -Count 50)
        $r.Count | Should -Be 1; $r[0].Id | Should -Be 'a'; $r[0].ResultCode | Should -Be 2
        @(Get-WuHistory -WuSession (New-FakeWuSession) -Count 50).Count | Should -Be 0
    }
}

Describe 'Invoke-WuaWorker' {
    BeforeAll {
        $script:fake = Join-Path $TestDrive 'fake-worker.ps1'
        Set-Content -LiteralPath $script:fake -Encoding ASCII -Value @'
param([string]$Action, [string]$Type, [string]$InFile, [string]$OutFile)
$ids = @((Get-Content -LiteralPath $InFile -Raw | ConvertFrom-Json).ids)
if ($Action -eq 'History') { Start-Sleep -Seconds 30 }
if ($Action -eq 'Install') { [IO.File]::WriteAllText($OutFile, '{"ok":false,"error":"boom (0x80240022)"}'); exit 0 }
$data = @(@{ Id = 'x'; Title = "T-$Type-$($ids -join ',')" })
[IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $true; data = $data } -Depth 5))
'@
    }
    It 'runs the worker in a child process and returns its data' {
        $r = @(Invoke-WuaWorker -Action Search -Type Driver -Ids @('p', 'q') -WorkerPath $script:fake -TimeoutSec 60)
        $r[0].Title | Should -Be 'T-Driver-p,q'
    }
    It 'throws the worker error' {
        { Invoke-WuaWorker -Action Install -WorkerPath $script:fake -TimeoutSec 60 } | Should -Throw '*boom (0x80240022)*'
    }
    It 'throws on timeout' {
        { Invoke-WuaWorker -Action History -WorkerPath $script:fake -TimeoutSec 2 } | Should -Throw '*did not answer*'
    }
    It 'throws when the worker writes nothing' {
        $bad = Join-Path $TestDrive 'bad-worker.ps1'; Set-Content -LiteralPath $bad -Value 'exit 3' -Encoding ASCII
        { Invoke-WuaWorker -Action Search -WorkerPath $bad -TimeoutSec 60 } | Should -Throw '*exit 3*'
    }
}

Describe 'WuaWorker.ps1' {
    It 'parses' {
        $errs = $null
        [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\..\engine\WuaWorker.ps1'), [ref]$null, [ref]$errs)
        @($errs).Count | Should -Be 0
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\WindowsUpdate.Com.Tests.ps1`
Expected: FAIL (module not found).

- [ ] **Step 3: Implement**

`engine\WindowsUpdate.psm1`, the first part (Task 2 appends to it):

```powershell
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
```

`engine\WuaWorker.ps1`:

```powershell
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
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/WindowsUpdate.psm1 engine/WuaWorker.ps1 tests/unit/WindowsUpdate.Com.Tests.ps1
git commit -m "feat(wu): Windows Update Agent layer run in a timed child process"
```

---

### Task 2: Selection rules, session state, rounds and completeness

**Files:**
- Modify: `engine\WindowsUpdate.psm1` (append functions and extend the export list)
- Create: `tests\unit\WindowsUpdate.Round.Tests.ps1`

**Interfaces:**
- Consumes: `Invoke-WuaWorker` (Task 1). Tests mock it with `-ModuleName WindowsUpdate`.
- Produces:
  - `Select-WuUpdates -Updates <records> [-IncludeFeature] [-Exclude <ids>] [-DriverFilter All|NonDisplay|Display]` returns the records to install. It drops:
    - titles matching `\bPreview\b`;
    - `BrowseOnly` updates;
    - feature updates (title matches `Feature update`, or the categories contain `Upgrades`), unless `-IncludeFeature`;
    - excluded ids;
    - records that don't fit the driver filter (`DriverClass -eq 'Display'`).
  - `Read-WuState -SessionDirectory <d> -Name <fix>` returns a hashtable `{ attempts:hashtable; titles:hashtable; installed:string[]; givenUp:string[]; allowDisplay:bool; done:bool }`, read from `<d>\wu-<Name>.json`, or defaults.
  - `Save-WuState -SessionDirectory -Name -State <hashtable>` writes through a `.tmp` file and a rename.
  - `Invoke-WuRound -SessionDirectory -Name [-Type Software|Driver] [-IncludeFeature] [-DriverFilter All] [-InstallTimeoutSec 7200]` returns `@{ NeedsReboot:bool; Installed:int }`.
    - With nothing left to do, it sets `done=$true` and returns `Installed=0`.
    - It throws when the round installed nothing.
    - It counts attempts per update; on the second failure the update goes into `givenUp`.
    - Result codes 2 (succeeded) and 3 (succeeded with errors) count as installed.
  - `Test-WuComplete -SessionDirectory -Name [-Type] [-IncludeFeature] [-DriverFilter]` returns `@{ Passed:bool; Detail:string }`. It passes only when:
    - nothing selectable is left;
    - every update this session installed appears in history with code 2 or 3;
    - and nothing was given up.
  - `Get-WuPolicyNote` returns `''` or a warning sentence. It warns when `HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate` has `WUServer` or `DisableWindowsUpdateAccess=1`, or its `AU` subkey has `NoAutoUpdate=1`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\WindowsUpdate.Round.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    function Rec { param([string]$Id, [string]$Title, [string[]]$Cats = @('Security Updates'), [bool]$BrowseOnly = $false, [string]$DriverClass = '')
        [pscustomobject]@{ Id = $Id; Title = $Title; KBs = @(); Categories = $Cats; BrowseOnly = $BrowseOnly; IsDownloaded = $true; RebootBehavior = 0; DriverClass = $DriverClass } }
}

Describe 'Select-WuUpdates' {
    It 'drops previews, optional, feature updates and excluded ids' {
        $u = @(
            (Rec 'cu' '2026-12 Cumulative Update for Windows 11'),
            (Rec 'pv' '2026-12 Cumulative Update Preview for Windows 11'),
            (Rec 'opt' 'Optional thing' -BrowseOnly $true),
            (Rec 'fu' 'Windows 11, version 26H2 Feature update'),
            (Rec 'up' 'Something' -Cats @('Upgrades')),
            (Rec 'gone' 'Failed one')
        )
        @(Select-WuUpdates -Updates $u -Exclude @('gone')).Id | Should -Be @('cu')
        @(Select-WuUpdates -Updates $u -Exclude @('gone') -IncludeFeature).Id | Should -Be @('cu', 'fu', 'up')
    }
    It 'splits display drivers from the rest' {
        $u = @((Rec 'net' 'Intel - Net' -DriverClass 'Net'), (Rec 'gpu' 'NVIDIA - Display' -DriverClass 'Display'))
        @(Select-WuUpdates -Updates $u -DriverFilter NonDisplay).Id | Should -Be @('net')
        @(Select-WuUpdates -Updates $u -DriverFilter Display).Id | Should -Be @('gpu')
        @(Select-WuUpdates -Updates $u).Count | Should -Be 2
    }
}

Describe 'Session state' {
    It 'starts empty and round-trips' {
        $d = Join-Path $TestDrive 's1'; New-Item -ItemType Directory $d | Out-Null
        $s = Read-WuState -SessionDirectory $d -Name 'Update.Windows'
        $s.attempts.Count | Should -Be 0; @($s.installed).Count | Should -Be 0; $s.done | Should -BeFalse
        $s.attempts['a'] = 1; $s.titles['a'] = 'A'; $s.installed = @('b'); $s.givenUp = @('c'); $s.done = $true; $s.allowDisplay = $true
        Save-WuState -SessionDirectory $d -Name 'Update.Windows' -State $s
        $t = Read-WuState -SessionDirectory $d -Name 'Update.Windows'
        $t.attempts['a'] | Should -Be 1; $t.titles['a'] | Should -Be 'A'; @($t.installed) | Should -Be @('b'); @($t.givenUp) | Should -Be @('c')
        $t.done | Should -BeTrue; $t.allowDisplay | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $d 'wu-Update.Windows.json') | Should -BeTrue
    }
}

Describe 'Invoke-WuRound' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null }

    It 'installs the selected updates and asks for a restart when Windows needs one' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'a' 'A'), (Rec 'p' 'A Preview')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $true; Results = @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 2; HResult = 0 }) } }
        $r = Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows'
        $r.NeedsReboot | Should -BeTrue; $r.Installed | Should -Be 1
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' -and (@($Ids) -join ',') -eq 'a' }
        @((Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').installed) | Should -Be @('a')
    }
    It 'marks the run done when nothing is left' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate { @() }
        $r = Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows'
        $r.Installed | Should -Be 0; $r.NeedsReboot | Should -BeFalse
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').done | Should -BeTrue
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -Times 0 -ParameterFilter { $Action -eq 'Install' }
    }
    It 'gives an update up after two failures and stops offering it' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'bad' 'Bad update')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $false; Results = @([pscustomobject]@{ Id = 'bad'; Title = 'Bad update'; ResultCode = 4; HResult = -2145124318 }) } }
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw '*Bad update (0x80240022)*'
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').attempts['bad'] | Should -Be 1
        { Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows' } | Should -Throw
        @((Read-WuState -SessionDirectory $script:d -Name 'Update.Windows').givenUp) | Should -Be @('bad')
        (Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Windows').Installed | Should -Be 0
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -Times 2 -ParameterFilter { $Action -eq 'Install' }
    }
    It 'passes the driver filter and type through' {
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'gpu' 'GPU' -DriverClass 'Display'), (Rec 'net' 'Net' -DriverClass 'Net')) }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' } {
            [pscustomobject]@{ RebootRequired = $false; Results = @([pscustomobject]@{ Id = 'net'; Title = 'Net'; ResultCode = 2; HResult = 0 }) } }
        Invoke-WuRound -SessionDirectory $script:d -Name 'Update.Drivers' -Type Driver -DriverFilter NonDisplay | Out-Null
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Install' -and $Type -eq 'Driver' -and (@($Ids) -join ',') -eq 'net' }
    }
}

Describe 'Test-WuComplete' {
    BeforeEach { $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null }

    It 'passes when nothing is left and history confirms every install' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.installed = @('a'); $s.titles['a'] = 'A'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @() }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'History' } { @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 2; HResult = 0; Operation = 1; Date = '' }) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Passed | Should -BeTrue; $v.Detail | Should -Match 'Installed 1 update'
    }
    It 'fails when history does not confirm an install' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.installed = @('a'); $s.titles['a'] = 'Cumulative A'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @() }
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'History' } { @([pscustomobject]@{ Id = 'a'; Title = 'A'; ResultCode = 4; HResult = 1; Operation = 1; Date = '' }) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Passed | Should -BeFalse; $v.Detail | Should -Match 'Not confirmed by update history: Cumulative A'
    }
    It 'fails and lists updates still pending or given up' {
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.givenUp = @('bad'); $s.titles['bad'] = 'Bad update'
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        Mock Invoke-WuaWorker -ModuleName WindowsUpdate -ParameterFilter { $Action -eq 'Search' } { @((Rec 'bad' 'Bad update'), (Rec 'new' 'New update')) }
        $v = Test-WuComplete -SessionDirectory $script:d -Name 'Update.Windows'
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match '1 still pending: New update'
        $v.Detail | Should -Match 'Failed twice and skipped for this session: Bad update'
        Should -Invoke Invoke-WuaWorker -ModuleName WindowsUpdate -Times 0 -ParameterFilter { $Action -eq 'History' }
    }
}

Describe 'Get-WuPolicyNote' {
    It 'warns when a Windows Update policy is set, and is silent otherwise' {
        Mock Get-ItemProperty -ModuleName WindowsUpdate { $null }
        Get-WuPolicyNote | Should -Be ''
        Mock Get-ItemProperty -ModuleName WindowsUpdate -ParameterFilter { $Path -like '*\WindowsUpdate' } { [pscustomobject]@{ WUServer = 'http://wsus' } }
        Get-WuPolicyNote | Should -Match 'managed by a policy'
        Mock Get-ItemProperty -ModuleName WindowsUpdate -ParameterFilter { $Path -like '*\WindowsUpdate' } { $null }
        Mock Get-ItemProperty -ModuleName WindowsUpdate -ParameterFilter { $Path -like '*\AU' } { [pscustomobject]@{ NoAutoUpdate = 1 } }
        Get-WuPolicyNote | Should -Match 'managed by a policy'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\WindowsUpdate.Round.Tests.ps1`
Expected: FAIL (functions not found).

- [ ] **Step 3: Implement (append to `engine\WindowsUpdate.psm1`, before `Export-ModuleMember`, and extend the export list with `Select-WuUpdates, Read-WuState, Save-WuState, Invoke-WuRound, Test-WuComplete, Get-WuPolicyNote`)**

```powershell
function Select-WuUpdates {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Updates = @(),
        [switch]$IncludeFeature,
        [AllowEmptyCollection()][string[]]$Exclude = @(),
        [ValidateSet('All', 'NonDisplay', 'Display')][string]$DriverFilter = 'All'
    )
    foreach ($u in @($Updates | Where-Object { $null -ne $_ })) {
        $title = [string]$u.Title
        if ($title -match '\bPreview\b') { continue }
        if ([bool]$u.BrowseOnly) { continue }
        $isFeature = ($title -match 'Feature update') -or (@($u.Categories) -contains 'Upgrades')
        if ($isFeature -and -not $IncludeFeature) { continue }
        if (@($Exclude) -contains [string]$u.Id) { continue }
        $isDisplay = ([string]$u.DriverClass) -eq 'Display'
        if ($DriverFilter -eq 'NonDisplay' -and $isDisplay) { continue }
        if ($DriverFilter -eq 'Display' -and -not $isDisplay) { continue }
        $u
    }
}

function Get-WuStatePath {
    param([string]$SessionDirectory, [string]$Name)
    Join-Path $SessionDirectory ('wu-{0}.json' -f $Name)
}

function Read-WuState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$Name)
    $st = @{ attempts = @{}; titles = @{}; installed = @(); givenUp = @(); allowDisplay = $false; done = $false }
    $p = Get-WuStatePath $SessionDirectory $Name
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
    foreach ($k in 'attempts', 'titles') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { foreach ($q in $o.Value.PSObject.Properties) { $st[$k][$q.Name] = $q.Value } }
    }
    foreach ($k in 'installed', 'givenUp') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { $st[$k] = @($o.Value | ForEach-Object { [string]$_ }) }
    }
    foreach ($k in 'allowDisplay', 'done') {
        $o = $doc.PSObject.Properties[$k]
        if ($o) { $st[$k] = [bool]$o.Value }
    }
    $st
}

function Save-WuState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][hashtable]$State)
    $p = Get-WuStatePath $SessionDirectory $Name
    $doc = [ordered]@{
        attempts = $State.attempts; titles = $State.titles; installed = @($State.installed); givenUp = @($State.givenUp)
        allowDisplay = [bool]$State.allowDisplay; done = [bool]$State.done
    }
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 5), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath "$p.tmp" -Destination $p -Force
}

function Invoke-WuRound {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionDirectory,
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [switch]$IncludeFeature,
        [ValidateSet('All', 'NonDisplay', 'Display')][string]$DriverFilter = 'All',
        [int]$InstallTimeoutSec = 7200
    )
    $state = Read-WuState -SessionDirectory $SessionDirectory -Name $Name
    $found = @(Invoke-WuaWorker -Action Search -Type $Type)
    $todo = @(Select-WuUpdates -Updates $found -IncludeFeature:$IncludeFeature -Exclude @($state.givenUp) -DriverFilter $DriverFilter)
    if ($todo.Count -eq 0) {
        $state.done = $true
        Save-WuState -SessionDirectory $SessionDirectory -Name $Name -State $state
        return @{ NeedsReboot = $false; Installed = 0 }
    }
    foreach ($u in $todo) { $state.titles[[string]$u.Id] = [string]$u.Title }
    $r = Invoke-WuaWorker -Action Install -Type $Type -Ids @($todo | ForEach-Object { [string]$_.Id }) -TimeoutSec $InstallTimeoutSec
    $ok = 0
    $failed = @()
    foreach ($x in @($r.Results)) {
        if ($null -eq $x) { continue }
        $id = [string]$x.Id
        if (@(2, 3) -contains [int]$x.ResultCode) {
            $ok++
            if (@($state.installed) -notcontains $id) { $state.installed = @($state.installed) + $id }
        } else {
            $n = 1
            if ($state.attempts.ContainsKey($id)) { $n = [int]$state.attempts[$id] + 1 }
            $state.attempts[$id] = $n
            if ($n -ge 2 -and @($state.givenUp) -notcontains $id) { $state.givenUp = @($state.givenUp) + $id }
            $failed += ('{0} (0x{1:X8})' -f [string]$x.Title, [int]$x.HResult)
        }
    }
    Save-WuState -SessionDirectory $SessionDirectory -Name $Name -State $state
    if ($ok -eq 0) { throw "No update installed in this round: $($failed -join '; ')" }
    @{ NeedsReboot = [bool]$r.RebootRequired; Installed = $ok }
}

function Test-WuComplete {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionDirectory,
        [Parameter(Mandatory)][string]$Name,
        [ValidateSet('Software', 'Driver')][string]$Type = 'Software',
        [switch]$IncludeFeature,
        [ValidateSet('All', 'NonDisplay', 'Display')][string]$DriverFilter = 'All'
    )
    $state = Read-WuState -SessionDirectory $SessionDirectory -Name $Name
    $titleOf = { param($id) if ($state.titles.ContainsKey($id)) { [string]$state.titles[$id] } else { $id } }
    $found = @(Invoke-WuaWorker -Action Search -Type $Type)
    $left = @(Select-WuUpdates -Updates $found -IncludeFeature:$IncludeFeature -Exclude @($state.givenUp) -DriverFilter $DriverFilter)
    $missing = @()
    if (@($state.installed).Count -gt 0) {
        $hist = @(Invoke-WuaWorker -Action History -TimeoutSec 600)
        foreach ($id in @($state.installed)) {
            $ok = @($hist | Where-Object { $null -ne $_ -and [string]$_.Id -eq $id -and @(2, 3) -contains [int]$_.ResultCode })
            if ($ok.Count -eq 0) { $missing += (& $titleOf $id) }
        }
    }
    $given = @(@($state.givenUp) | ForEach-Object { & $titleOf $_ })
    $parts = @("Installed $(@($state.installed).Count) update(s).")
    if ($left.Count -gt 0) { $parts += "$($left.Count) still pending: $(@($left | ForEach-Object { $_.Title }) -join '; ')." }
    if ($missing.Count -gt 0) { $parts += "Not confirmed by update history: $($missing -join '; ')." }
    if ($given.Count -gt 0) { $parts += "Failed twice and skipped for this session: $($given -join '; ')." }
    @{ Passed = (($left.Count -eq 0) -and ($missing.Count -eq 0) -and ($given.Count -eq 0)); Detail = ($parts -join ' ') }
}

function Get-WuPolicyNote {
    [CmdletBinding()]
    param()
    $base = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $managed = $false
    $p = Get-ItemProperty -Path $base -ErrorAction SilentlyContinue
    if ($p) {
        if ($p.PSObject.Properties['WUServer'] -and $p.WUServer) { $managed = $true }
        if ($p.PSObject.Properties['DisableWindowsUpdateAccess'] -and [int]$p.DisableWindowsUpdateAccess -eq 1) { $managed = $true }
    }
    $au = Get-ItemProperty -Path "$base\AU" -ErrorAction SilentlyContinue
    if ($au -and $au.PSObject.Properties['NoAutoUpdate'] -and [int]$au.NoAutoUpdate -eq 1) { $managed = $true }
    if ($managed) { return 'Windows Update is managed by a policy (for example a management agent); updates may be blocked. RepairKit does not change these policies.' }
    ''
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then `tests\unit\WindowsUpdate.Com.Tests.ps1`. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/WindowsUpdate.psm1 tests/unit/WindowsUpdate.Round.Tests.ps1
git commit -m "feat(wu): update selection, session state, rounds and history-checked completeness"
```

---

### Task 3: `Update.Windows` fix and console wiring

**Files:**
- Create: `fixes\Update.Windows.ps1`, `tests\unit\Fix.Update.Windows.Tests.ps1`
- Modify:
  - `RepairKit-Console.ps1`: add `'WindowsUpdate'` to the module import list, and add the `$context` keys `Mode = 'Repair'`, `IncludeFeatureUpdates = $false` and `SessionStartedAt = [string]$session.StartedAt`.
  - `labor-times.json`: add the step minutes.

**Interfaces:**
- Consumes: `Select-WuUpdates`, `Invoke-WuaWorker`, `Read-WuState`, `Invoke-WuRound`, `Test-WuComplete` and `Get-WuPolicyNote` (Tasks 1-2).
- Produces the fix `Update.Windows`, which has:
  - 8 steps, named `Install Windows updates (round N)` for N = 1 to 8;
  - `When` = the state is not `done`;
  - `Run` = `Invoke-WuRound -Name 'Update.Windows' -Type Software`;
  - `Verify` = `Test-WuComplete`.
  - Detect:
    - Offline, it applies, so the engine skips it with "No internet connection".
    - Online, it applies when selectable updates exist.
    - It appends the policy note when one exists.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Fix.Update.Windows.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Update.Windows.ps1'))
    function Rec { param([string]$Id, [string]$Title) [pscustomobject]@{ Id = $Id; Title = $Title; KBs = @(); Categories = @('Security Updates'); BrowseOnly = $false; IsDownloaded = $true; RebootBehavior = 0; DriverClass = '' } }
}

Describe 'Update.Windows' {
    BeforeEach {
        $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null
        $script:ctx = @{ SessionDirectory = $script:d; TestInternet = { $true }; IncludeFeatureUpdates = $false }
        Mock Get-WuPolicyNote { '' }
    }
    It 'has 8 round steps and needs the internet' {
        @($script:fix.Steps).Count | Should -Be 8
        $script:fix.Steps[0].Name | Should -Be 'Install Windows updates (round 1)'
        $script:fix.Steps[7].Name | Should -Be 'Install Windows updates (round 8)'
        $script:fix.NeedsNet | Should -BeTrue; $script:fix.MayReboot | Should -BeTrue
    }
    It 'applies when updates are pending and lists them' {
        Mock Invoke-WuaWorker { @((Rec 'a' '2026-12 Cumulative Update'), (Rec 'p' 'Something Preview')) }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeTrue; $d.Why | Should -Match '1 Windows update\(s\) to install: 2026-12 Cumulative Update'
    }
    It 'does not apply when Windows is up to date, and adds the policy note' {
        Mock Invoke-WuaWorker { @() }
        Mock Get-WuPolicyNote { 'Windows Update is managed by a policy.' }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeFalse; $d.Why | Should -Match 'up to date'; $d.Why | Should -Match 'managed by a policy'
    }
    It 'applies offline without searching, so the engine reports no internet' {
        Mock Invoke-WuaWorker { throw 'should not search offline' }
        $script:ctx.TestInternet = { $false }
        (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
        Should -Invoke Invoke-WuaWorker -Times 0
    }
    It 'runs a round with the context feature-update choice' {
        Mock Invoke-WuRound { @{ NeedsReboot = $true; Installed = 1 } }
        $script:ctx.IncludeFeatureUpdates = $true
        $out = & $script:fix.Steps[0].Run $script:ctx
        $out.NeedsReboot | Should -BeTrue
        Should -Invoke Invoke-WuRound -ParameterFilter { $Name -eq 'Update.Windows' -and $Type -eq 'Software' -and $IncludeFeature -and $SessionDirectory -eq $script:d }
    }
    It 'skips later rounds once a round found nothing to do' {
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeTrue
        $s = Read-WuState -SessionDirectory $script:d -Name 'Update.Windows'; $s.done = $true
        Save-WuState -SessionDirectory $script:d -Name 'Update.Windows' -State $s
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeFalse
    }
    It 'verifies through update history' {
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'Installed 3 update(s).' } }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
        Should -Invoke Test-WuComplete -ParameterFilter { $Name -eq 'Update.Windows' -and $Type -eq 'Software' -and -not $IncludeFeature }
    }
}

Describe 'Labor and console wiring' {
    It 'has labor minutes for every round' {
        $l = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\labor-times.json') -Raw | ConvertFrom-Json
        foreach ($n in 1..8) { $l.fixes.'Update.Windows'."Install Windows updates (round $n)" | Should -BeGreaterThan 0 }
    }
    It 'imports the module and passes the new context keys' {
        $c = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\RepairKit-Console.ps1') -Raw
        $c | Should -Match "'WindowsUpdate'"
        $c | Should -Match "Mode = 'Repair'"
        $c | Should -Match 'IncludeFeatureUpdates = \$false'
        $c | Should -Match 'SessionStartedAt = '
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.Update.Windows.Tests.ps1`
Expected: FAIL (fix file not found).

- [ ] **Step 3: Implement**

`fixes\Update.Windows.ps1`:

```powershell
@{
    Id = 'Update.Windows'
    Title = 'Install Windows updates'
    Summary = 'Installed pending Windows security and quality updates.'
    Area = 'Software updates'
    Risk = 'Low'
    NeedsNet = $true
    MayReboot = $true
    MaxMinutes = 480
    Detect = { param($Ctx)
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check for Windows updates without internet.' } }
        $found = @(Invoke-WuaWorker -Action Search -Type Software)
        $todo = @(Select-WuUpdates -Updates $found -IncludeFeature:([bool]$Ctx['IncludeFeatureUpdates']))
        $note = Get-WuPolicyNote
        if ($todo.Count -eq 0) { return @{ Applies = $false; Why = (@('Windows is up to date.', $note) | Where-Object { $_ }) -join ' ' } }
        $names = @($todo | Select-Object -First 5 | ForEach-Object { $_.Title }) -join '; '
        @{ Applies = $true; Why = (@("$($todo.Count) Windows update(s) to install: $names", $note) | Where-Object { $_ }) -join ' ' }
    }
    Steps = @(foreach ($n in 1..8) {
        @{
            Name = "Install Windows updates (round $n)"
            When = { param($Ctx) -not (Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Windows').done }
            Run = { param($Ctx) Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Windows' -Type Software -IncludeFeature:([bool]$Ctx['IncludeFeatureUpdates']) }
        }
    })
    Verify = { param($Ctx)
        Test-WuComplete -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Windows' -Type Software -IncludeFeature:([bool]$Ctx['IncludeFeatureUpdates'])
    }
}
```

`labor-times.json`: under `fixes`, add

```json
    "Update.Windows": {
      "Install Windows updates (round 1)": 30,
      "Install Windows updates (round 2)": 15,
      "Install Windows updates (round 3)": 15,
      "Install Windows updates (round 4)": 15,
      "Install Windows updates (round 5)": 15,
      "Install Windows updates (round 6)": 15,
      "Install Windows updates (round 7)": 15,
      "Install Windows updates (round 8)": 15
    }
```

`RepairKit-Console.ps1`:
- Change the import loop list to `'Common', 'Snapshot', 'Session', 'FixLibrary', 'FixRunner', 'Safety', 'CustomerReport', 'ToolCache', 'WindowsUpdate'`.
- In the `$context` hashtable, add:

```powershell
        Mode = 'Repair'
        IncludeFeatureUpdates = $false
        SessionStartedAt = [string]$session.StartedAt
```

Some existing tests count the fixes in `fixes\` or list them, for example in Console and FixLibrary tests. Search them with `Select-String -Path tests\unit\*.ps1 -Pattern 'Power.FastStartup'` and update any assertion that hard-codes the set of shipped fixes, so it includes the new fix. Do not loosen other assertions.

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then the full suite. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add fixes/Update.Windows.ps1 tests/unit/Fix.Update.Windows.Tests.ps1 RepairKit-Console.ps1 labor-times.json
git commit -m "feat(fixes): Update.Windows installs pending updates in up to 8 rounds"
```

---

### Task 4: `Update.Drivers` fix

**Files:**
- Create: `fixes\Update.Drivers.ps1`, `tests\unit\Fix.Update.Drivers.Tests.ps1`
- Modify: `labor-times.json`

**Interfaces:**
- Consumes: the `WindowsUpdate.psm1` functions (Tasks 1-2) and the context keys `Mode` and `VendorSuppliedDisplay` (missing means `$false`).
- Produces the fix `Update.Drivers`, with steps in this order:
  1. `Install display driver updates`:
     - `Confirm=$true`.
     - `When` = display allowed (not (`Mode -eq 'NewPC'` and `VendorSuppliedDisplay`)) and display updates are offered.
     - `Run` sets `allowDisplay=$true` in the state, then runs the Display round.
  2. `Install driver updates`: `Confirm=$true`; `Run` runs the NonDisplay round.
  3. `Install driver updates (second pass)`: `Run` runs the round with `All` if `allowDisplay`, otherwise `NonDisplay`.
  - `Verify` = `Test-WuComplete -Type Driver`, with a filter of `All` if `allowDisplay`, otherwise `NonDisplay`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Fix.Update.Drivers.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Update.Drivers.ps1'))
    function Rec { param([string]$Id, [string]$Title, [string]$Class) [pscustomobject]@{ Id = $Id; Title = $Title; KBs = @(); Categories = @('Drivers'); BrowseOnly = $false; IsDownloaded = $true; RebootBehavior = 0; DriverClass = $Class } }
}

Describe 'Update.Drivers' {
    BeforeEach {
        $script:d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $script:d | Out-Null
        $script:ctx = @{ SessionDirectory = $script:d; TestInternet = { $true }; Mode = 'Repair' }
    }
    It 'has the display step first, both confirmed, then an unconfirmed second pass' {
        @($script:fix.Steps).Name | Should -Be @('Install display driver updates', 'Install driver updates', 'Install driver updates (second pass)')
        $script:fix.Steps[0].Confirm | Should -BeTrue; $script:fix.Steps[1].Confirm | Should -BeTrue
        $script:fix.Steps[2].ContainsKey('Confirm') | Should -BeFalse
    }
    It 'detects offered drivers and counts display ones' {
        Mock Invoke-WuaWorker { @((Rec 'n' 'Intel - Net' 'Net'), (Rec 'g' 'NVIDIA - Display' 'Display')) }
        $r = & $script:fix.Detect $script:ctx
        $r.Applies | Should -BeTrue; $r.Why | Should -Match '2 driver update\(s\)'; $r.Why | Should -Match '1 display'
        Should -Invoke Invoke-WuaWorker -ParameterFilter { $Type -eq 'Driver' }
    }
    It 'does not apply when no drivers are offered' {
        Mock Invoke-WuaWorker { @() }
        (& $script:fix.Detect $script:ctx).Applies | Should -BeFalse
    }
    It 'offers the display step only when display drivers exist and the mode allows it' {
        Mock Invoke-WuaWorker { @((Rec 'g' 'GPU' 'Display')) }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeTrue
        $script:ctx.Mode = 'NewPC'; $script:ctx.VendorSuppliedDisplay = $true
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
        $script:ctx.VendorSuppliedDisplay = $false
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeTrue
        Mock Invoke-WuaWorker { @((Rec 'n' 'Net' 'Net')) }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
    }
    It 'the display step allows display drivers for the rest of the run' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        (Read-WuState -SessionDirectory $script:d -Name 'Update.Drivers').allowDisplay | Should -BeTrue
        Should -Invoke Invoke-WuRound -ParameterFilter { $DriverFilter -eq 'Display' -and $Type -eq 'Driver' -and $Name -eq 'Update.Drivers' }
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Invoke-WuRound -ParameterFilter { $DriverFilter -eq 'All' }
    }
    It 'without the display step, other steps and Verify leave display drivers out' {
        Mock Invoke-WuRound { @{ NeedsReboot = $false; Installed = 1 } }
        Mock Test-WuComplete { @{ Passed = $true; Detail = 'ok' } }
        & $script:fix.Steps[1].Run $script:ctx | Out-Null
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Invoke-WuRound -Times 2 -ParameterFilter { $DriverFilter -eq 'NonDisplay' }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
        Should -Invoke Test-WuComplete -ParameterFilter { $DriverFilter -eq 'NonDisplay' -and $Type -eq 'Driver' }
    }
    It 'has labor minutes for every step' {
        $l = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\labor-times.json') -Raw | ConvertFrom-Json
        foreach ($s in @($script:fix.Steps)) { $l.fixes.'Update.Drivers'.($s.Name) | Should -BeGreaterThan 0 }
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.Update.Drivers.Tests.ps1`
Expected: FAIL (fix file not found).

- [ ] **Step 3: Implement**

`fixes\Update.Drivers.ps1`:

```powershell
@{
    Id = 'Update.Drivers'
    Title = 'Install driver updates from Windows Update'
    Summary = 'Installed driver updates offered by Windows Update.'
    Area = 'Software updates'
    Risk = 'Medium'
    NeedsNet = $true
    MayReboot = $true
    MaxMinutes = 240
    Detect = { param($Ctx)
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check for driver updates without internet.' } }
        $todo = @(Select-WuUpdates -Updates @(Invoke-WuaWorker -Action Search -Type Driver))
        if ($todo.Count -eq 0) { return @{ Applies = $false; Why = 'No driver updates are offered by Windows Update.' } }
        $display = @($todo | Where-Object { [string]$_.DriverClass -eq 'Display' }).Count
        $names = @($todo | Select-Object -First 5 | ForEach-Object { $_.Title }) -join '; '
        @{ Applies = $true; Why = "$($todo.Count) driver update(s) ($display display): $names" }
    }
    Steps = @(
        @{
            Name = 'Install display driver updates'
            Confirm = $true
            When = { param($Ctx)
                if ([string]$Ctx['Mode'] -eq 'NewPC' -and [bool]$Ctx['VendorSuppliedDisplay']) { return $false }
                @(Select-WuUpdates -Updates @(Invoke-WuaWorker -Action Search -Type Driver) -DriverFilter Display).Count -gt 0
            }
            Run = { param($Ctx)
                $s = Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers'
                $s.allowDisplay = $true
                Save-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -State $s
                Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter Display
            }
        },
        @{
            Name = 'Install driver updates'
            Confirm = $true
            Run = { param($Ctx) Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter NonDisplay }
        },
        @{
            Name = 'Install driver updates (second pass)'
            Run = { param($Ctx)
                $f = 'NonDisplay'
                if ((Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers').allowDisplay) { $f = 'All' }
                Invoke-WuRound -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter $f
            }
        }
    )
    Verify = { param($Ctx)
        $f = 'NonDisplay'
        if ((Read-WuState -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers').allowDisplay) { $f = 'All' }
        Test-WuComplete -SessionDirectory $Ctx.SessionDirectory -Name 'Update.Drivers' -Type Driver -DriverFilter $f
    }
}
```

`labor-times.json`: under `fixes`, add

```json
    "Update.Drivers": {
      "Install display driver updates": 15,
      "Install driver updates": 20,
      "Install driver updates (second pass)": 10
    }
```

Update any test that hard-codes the set of shipped fixes, as in Task 3.

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then the full suite. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add fixes/Update.Drivers.ps1 tests/unit/Fix.Update.Drivers.Tests.ps1 labor-times.json
git commit -m "feat(fixes): Update.Drivers installs Windows Update drivers, display drivers confirmed separately"
```

---

### Task 5: Defender module and the `AV.Scan` fix

**Files:**
- Create: `engine\Defender.psm1`, `fixes\AV.Scan.ps1`, `tests\unit\Defender.Tests.ps1`, `tests\unit\Fix.AV.Scan.Tests.ps1`
- Modify:
  - `RepairKit-Console.ps1`: add `'Defender'` to the module import list.
  - `labor-times.json`

**Interfaces:**
- Consumes:
  - `Invoke-Tool` (Common).
  - The context's `TestInternet`, `GetTool` (returns a `Get-KitTool` result), `ToolCatalogPath`, `SessionDirectory`, `Mode` and `SessionStartedAt`.
  - `Copy-KitToolForUse -Tool -Destination -CatalogPath` (ToolCache), which returns the path of a verified copy.
- Produces, in `Defender.psm1`:
  - `Get-DefenderState` returns `{ Available:bool; Reason; SignatureAgeHours:double|null; SignatureVersion; QuickScanEnd; FullScanEnd }`.
  - `Get-DefenderActiveThreats` returns the `Get-MpThreat` objects where `IsActive` is true.
  - `Get-MpCmdRunPath` returns the newest `ProgramData\Microsoft\Windows Defender\Platform\<ver>\MpCmdRun.exe`, otherwise `Program Files\Windows Defender\MpCmdRun.exe`. It throws if neither exists.
  - `Update-DefenderSignatures -Online <bool> -GetPackage <scriptblock> [-TimeoutSec 900]` returns `{ Source:'online'|'offline package' }`. It tries online first when online, then the offline package. It throws with both reasons if neither works.
  - `Start-DefenderScan -Type Quick|Full [-TimeoutSec]`:
    - Runs `MpCmdRun -Scan -ScanType 1|2`.
    - Exit codes 0 and 2 are accepted (2 = threats were found).
    - On a timeout or any other code, it throws.
- Produces the fix `AV.Scan`, with steps:
  1. `Update Defender definitions`
  2. `Quick scan`
  3. `Full scan`, whose `When` = `Mode -ne 'NewPC'`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Defender.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Defender.psm1') -Force
    function New-Status { param([bool]$On = $true, [int]$AgeHours = 2)
        [pscustomobject]@{ AMServiceEnabled = $On; AntivirusEnabled = $On; AntivirusSignatureLastUpdated = (Get-Date).AddHours(-$AgeHours)
            AntivirusSignatureVersion = '1.467.49.0'; QuickScanEndTime = (Get-Date).AddDays(-1); FullScanEndTime = $null } }
}

Describe 'Get-DefenderState' {
    It 'reports an active Defender with the definitions age' {
        Mock Get-MpComputerStatus -ModuleName Defender { New-Status -AgeHours 30 }
        $s = Get-DefenderState
        $s.Available | Should -BeTrue; [int]$s.SignatureAgeHours | Should -Be 30; $s.SignatureVersion | Should -Be '1.467.49.0'
    }
    It 'reports Defender as unavailable when it is off or missing' {
        Mock Get-MpComputerStatus -ModuleName Defender { New-Status -On $false }
        (Get-DefenderState).Available | Should -BeFalse
        Mock Get-MpComputerStatus -ModuleName Defender { throw 'not found' }
        $s = Get-DefenderState
        $s.Available | Should -BeFalse; $s.Reason | Should -Match 'not available'
    }
}

Describe 'Get-DefenderActiveThreats' {
    It 'returns only active threats' {
        Mock Get-MpThreat -ModuleName Defender { @([pscustomobject]@{ ThreatName = 'A'; IsActive = $true }, [pscustomobject]@{ ThreatName = 'B'; IsActive = $false }) }
        @(Get-DefenderActiveThreats).ThreatName | Should -Be @('A')
    }
}

Describe 'Get-MpCmdRunPath' {
    It 'prefers the newest platform folder' {
        $pd = Join-Path $TestDrive 'pd'; $pf = Join-Path $TestDrive 'pf'
        foreach ($v in '4.18.24090.11-0', '4.18.25010.11-0') { $d = Join-Path $pd "Microsoft\Windows Defender\Platform\$v"; New-Item -ItemType Directory $d -Force | Out-Null; Set-Content (Join-Path $d 'MpCmdRun.exe') 'x' }
        $old = $env:ProgramData; $oldPf = $env:ProgramFiles
        try {
            $env:ProgramData = $pd; $env:ProgramFiles = $pf
            Get-MpCmdRunPath | Should -Match '4\.18\.25010\.11-0\\MpCmdRun\.exe$'
            Remove-Item (Join-Path $pd 'Microsoft') -Recurse -Force
            { Get-MpCmdRunPath } | Should -Throw '*MpCmdRun.exe was not found*'
            $d = Join-Path $pf 'Windows Defender'; New-Item -ItemType Directory $d -Force | Out-Null; Set-Content (Join-Path $d 'MpCmdRun.exe') 'x'
            Get-MpCmdRunPath | Should -Be (Join-Path $d 'MpCmdRun.exe')
        } finally { $env:ProgramData = $old; $env:ProgramFiles = $oldPf }
    }
}

Describe 'Update-DefenderSignatures' {
    BeforeEach { Mock Get-MpCmdRunPath -ModuleName Defender { 'C:\fake\MpCmdRun.exe' } }
    It 'updates online when it works' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        $script:pkgCalls = 0
        (Update-DefenderSignatures -Online $true -GetPackage { $script:pkgCalls++; 'C:\pkg\mpam-fe.exe' }).Source | Should -Be 'online'
        $script:pkgCalls | Should -Be 0
        Should -Invoke Invoke-Tool -ModuleName Defender -ParameterFilter { $FilePath -eq 'C:\fake\MpCmdRun.exe' -and ($ArgumentList -join ' ') -eq '-SignatureUpdate' }
    }
    It 'falls back to the offline package when the online update fails, and uses it directly when offline' {
        Mock Invoke-Tool -ModuleName Defender -ParameterFilter { $FilePath -like '*MpCmdRun.exe' } { [pscustomobject]@{ ExitCode = 2; Output = 'no connection'; TimedOut = $false } }
        Mock Invoke-Tool -ModuleName Defender -ParameterFilter { $FilePath -like '*mpam-fe.exe' } { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        (Update-DefenderSignatures -Online $true -GetPackage { 'C:\pkg\mpam-fe.exe' }).Source | Should -Be 'offline package'
        (Update-DefenderSignatures -Online $false -GetPackage { 'C:\pkg\mpam-fe.exe' }).Source | Should -Be 'offline package'
        Should -Invoke Invoke-Tool -ModuleName Defender -Times 1 -ParameterFilter { $FilePath -like '*MpCmdRun.exe' }
    }
    It 'throws with both reasons when nothing works' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 5; Output = 'bad'; TimedOut = $false } }
        { Update-DefenderSignatures -Online $true -GetPackage { throw 'The tool is not available offline.' } } | Should -Throw '*online update failed*not available offline*'
    }
}

Describe 'Start-DefenderScan' {
    BeforeEach { Mock Get-MpCmdRunPath -ModuleName Defender { 'C:\fake\MpCmdRun.exe' } }
    It 'runs the scan type and accepts threat-found exit codes' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 2; Output = ''; TimedOut = $false } }
        (Start-DefenderScan -Type Full -TimeoutSec 60).ExitCode | Should -Be 2
        Should -Invoke Invoke-Tool -ModuleName Defender -ParameterFilter { ($ArgumentList -join ' ') -eq '-Scan -ScanType 2' -and $TimeoutSec -eq 60 }
    }
    It 'throws on a timeout or an error' {
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        { Start-DefenderScan -Type Quick -TimeoutSec 120 } | Should -Throw '*did not finish within 2 minute*'
        Mock Invoke-Tool -ModuleName Defender { [pscustomobject]@{ ExitCode = 5; Output = 'denied'; TimedOut = $false } }
        { Start-DefenderScan -Type Quick } | Should -Throw '*exit 5*denied*'
    }
}
```

`tests\unit\Fix.AV.Scan.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Defender.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\AV.Scan.ps1'))
    $script:start = (Get-Date).AddMinutes(-30)
    function S { param([bool]$Available = $true, $Age = 1.0, $Quick = $null, $Full = $null)
        [pscustomobject]@{ Available = $Available; Reason = $(if ($Available) { '' } else { 'Microsoft Defender is not the active antivirus on this PC.' }); SignatureAgeHours = $Age; SignatureVersion = '1.4'; QuickScanEnd = $Quick; FullScanEnd = $Full } }
}

Describe 'AV.Scan' {
    BeforeEach {
        $script:ctx = @{ SessionDirectory = $TestDrive; TestInternet = { $true }; Mode = 'Repair'; SessionStartedAt = $script:start.ToString('o'); ToolCatalogPath = 'C:\cat.json'
            GetTool = { param($Id) [pscustomobject]@{ Id = $Id; Available = $true; Path = 'E:\cache\ms.defender-defs\mpam-fe.exe'; Sha256 = 'aa'; Reason = '' } } }
        Mock Get-DefenderActiveThreats { @() }
    }
    It 'has the three steps, full scan in Repair mode only' {
        @($script:fix.Steps).Name | Should -Be @('Update Defender definitions', 'Quick scan', 'Full scan')
        (& $script:fix.Steps[2].When $script:ctx) | Should -BeTrue
        $script:ctx.Mode = 'NewPC'
        (& $script:fix.Steps[2].When $script:ctx) | Should -BeFalse
    }
    It 'does not apply when Defender is not the active antivirus' {
        Mock Get-DefenderState { S -Available $false }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeFalse; $d.Why | Should -Match 'not the active antivirus'
    }
    It 'applies when Defender is active and reports the definitions age and threats' {
        Mock Get-DefenderState { S -Age 30 }
        Mock Get-DefenderActiveThreats { @([pscustomobject]@{ ThreatName = 'Trojan:X'; IsActive = $true }) }
        $d = & $script:fix.Detect $script:ctx
        $d.Applies | Should -BeTrue; $d.Why | Should -Match '30 hour'; $d.Why | Should -Match '1 active threat'
    }
    It 'updates definitions with the offline package taken from a verified copy' {
        Mock Copy-KitToolForUse { Join-Path $Destination 'mpam-fe.exe' }
        Mock Update-DefenderSignatures { $script:pkg = & $GetPackage; [pscustomobject]@{ Source = 'offline package' } }
        $script:ctx.TestInternet = { $false }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        Should -Invoke Update-DefenderSignatures -ParameterFilter { $Online -eq $false }
        Should -Invoke Copy-KitToolForUse -ParameterFilter { $Tool.Id -eq 'ms.defender-defs' -and $CatalogPath -eq 'C:\cat.json' -and $Destination -eq (Join-Path $TestDrive 'tools') }
        $script:pkg | Should -Be (Join-Path (Join-Path $TestDrive 'tools') 'mpam-fe.exe')
    }
    It 'reports a cached package that is not available' {
        $script:ctx.GetTool = { param($Id) [pscustomobject]@{ Id = $Id; Available = $false; Path = $null; Sha256 = $null; Reason = 'The tool is not available offline.' } }
        Mock Update-DefenderSignatures { & $GetPackage }
        { & $script:fix.Steps[0].Run $script:ctx } | Should -Throw '*not available offline*'
    }
    It 'runs the scans with long timeouts' {
        Mock Start-DefenderScan { [pscustomobject]@{ ExitCode = 0 } }
        & $script:fix.Steps[1].Run $script:ctx | Out-Null
        & $script:fix.Steps[2].Run $script:ctx | Out-Null
        Should -Invoke Start-DefenderScan -ParameterFilter { $Type -eq 'Quick' -and $TimeoutSec -eq 3600 }
        Should -Invoke Start-DefenderScan -ParameterFilter { $Type -eq 'Full' -and $TimeoutSec -eq 21600 }
    }
    It 'Verify in Repair mode needs a full scan in this session, fresh definitions and no active threats' {
        Mock Get-DefenderState { S -Quick (Get-Date) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        Mock Get-DefenderState { S -Full (Get-Date) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
        Mock Get-DefenderState { S -Full ($script:start.AddHours(-1)) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        Mock Get-DefenderState { S -Full (Get-Date) -Age 30 }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        Mock Get-DefenderState { S -Full (Get-Date) }
        Mock Get-DefenderActiveThreats { @([pscustomobject]@{ ThreatName = 'Trojan:X'; IsActive = $true }) }
        $v = & $script:fix.Verify $script:ctx
        $v.Passed | Should -BeFalse; $v.Detail | Should -Match 'Trojan:X'
    }
    It 'Verify in New-PC mode accepts a quick scan' {
        $script:ctx.Mode = 'NewPC'
        Mock Get-DefenderState { S -Quick (Get-Date) }
        (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
    }
    It 'has labor minutes for every step' {
        $l = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\labor-times.json') -Raw | ConvertFrom-Json
        foreach ($s in @($script:fix.Steps)) { $l.fixes.'AV.Scan'.($s.Name) | Should -BeGreaterThan 0 }
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Defender.Tests.ps1`, and the same with `tests\unit\Fix.AV.Scan.Tests.ps1`.
Expected: FAIL (module and fix not found).

- [ ] **Step 3: Implement**

`engine\Defender.psm1`:

```powershell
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
```

`fixes\AV.Scan.ps1`:

```powershell
@{
    Id = 'AV.Scan'
    Title = 'Scan for malware with Microsoft Defender'
    Summary = 'Updated Microsoft Defender and scanned the PC for malware.'
    Area = 'Malware / drivers / printing'
    Risk = 'Low'
    MaxMinutes = 420
    Detect = { param($Ctx)
        $s = Get-DefenderState
        if (-not $s.Available) { return @{ Applies = $false; Why = $s.Reason } }
        $threats = @(Get-DefenderActiveThreats)
        $age = 'unknown'
        if ($null -ne $s.SignatureAgeHours) { $age = "$([int]$s.SignatureAgeHours) hour(s)" }
        @{ Applies = $true; Why = "Defender definitions are $age old; $($threats.Count) active threat(s)." }
    }
    Steps = @(
        @{ Name = 'Update Defender definitions'; Run = { param($Ctx)
            $online = [bool](& $Ctx.TestInternet)
            $get = {
                $t = & $Ctx.GetTool 'ms.defender-defs'
                if (-not $t.Available) { throw "Offline Defender definitions are not available: $($t.Reason)" }
                Copy-KitToolForUse -Tool $t -Destination (Join-Path $Ctx.SessionDirectory 'tools') -CatalogPath $Ctx.ToolCatalogPath
            }
            Update-DefenderSignatures -Online $online -GetPackage $get | Out-Null
        } },
        @{ Name = 'Quick scan'; Run = { param($Ctx) Start-DefenderScan -Type Quick -TimeoutSec 3600 | Out-Null } },
        @{ Name = 'Full scan'; When = { param($Ctx) [string]$Ctx['Mode'] -ne 'NewPC' }; Run = { param($Ctx) Start-DefenderScan -Type Full -TimeoutSec 21600 | Out-Null } }
    )
    Verify = { param($Ctx)
        $s = Get-DefenderState
        if (-not $s.Available) { return @{ Passed = $false; Detail = $s.Reason } }
        $threats = @(Get-DefenderActiveThreats)
        $start = [datetime]::MinValue
        if ($Ctx['SessionStartedAt']) { $start = [datetime]$Ctx['SessionStartedAt'] }
        $quick = ($null -ne $s.QuickScanEnd) -and ([datetime]$s.QuickScanEnd -ge $start)
        $full = ($null -ne $s.FullScanEnd) -and ([datetime]$s.FullScanEnd -ge $start)
        $scanned = $full -or (([string]$Ctx['Mode'] -eq 'NewPC') -and $quick)
        $fresh = ($null -ne $s.SignatureAgeHours) -and ($s.SignatureAgeHours -lt 24)
        $parts = @("Definitions $($s.SignatureVersion).")
        if (-not $fresh) { $parts += 'Definitions are older than 24 hours.' }
        if (-not $scanned) { $parts += 'The required scan has not completed in this session.' }
        if ($threats.Count -gt 0) { $parts += "$($threats.Count) active threat(s): $(@($threats | ForEach-Object { $_.ThreatName }) -join '; ')." } else { $parts += 'No active threats.' }
        @{ Passed = ($fresh -and $scanned -and $threats.Count -eq 0); Detail = ($parts -join ' ') }
    }
}
```

Note: do not add `.GetNewClosure()` to the package scriptblock. Without it, the scriptblock stays bound to the fix's scope, so `$Ctx` and `Copy-KitToolForUse` (and the test mocks) resolve while the step is running. A closure would move command lookup into a dynamic module.

`labor-times.json`: under `fixes`, add

```json
    "AV.Scan": {
      "Update Defender definitions": 5,
      "Quick scan": 15,
      "Full scan": 30
    }
```

`RepairKit-Console.ps1`: add `'Defender'` to the module import list, after `'WindowsUpdate'`.

Update any test that hard-codes the set of shipped fixes, as in Task 3.

- [ ] **Step 4: Run the tests and confirm they pass**

Run both Step 2 commands, then the full suite. Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/Defender.psm1 fixes/AV.Scan.ps1 tests/unit/Defender.Tests.ps1 tests/unit/Fix.AV.Scan.Tests.ps1 RepairKit-Console.ps1 labor-times.json
git commit -m "feat(fixes): AV.Scan updates Defender online or from the verified offline package, then scans"
```

---

## After the plan (not tasks for subagents)

- Real-PC checks, each approved by the shop owner first:
  - one `Update.Windows` round on a test PC;
  - `AV.Scan` offline, to confirm that `mpam-fe.exe` runs silently with no arguments.
- Existing sticks keep their `config\labor-times.json`. New fix steps have no labor minutes there until the shop adds them, or recreates the stick config.
- Plan 4b: `WU.Repair` (base-spec ladder plus the "Reinstall current version via Windows Update" rung) and `Update.Apps` (winget, with App Installer and `Microsoft.WinGet.Client` catalog entries).
