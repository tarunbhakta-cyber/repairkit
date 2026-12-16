# RepairKit Plan 1 of 4: Engine, Safety Layer and Customer Report

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A working, tested RepairKit engine. It loads fix files, enforces the safety gates, runs escalation ladders with per-step snapshot/rollback and verification, survives reboots, and always writes the customer report (with labor times) to the signed-in user's Downloads folder. It is driven by a console runner and ships with two real fixes (`Power.FastStartup`, `Print.Spooler`).

**Architecture:** PowerShell 5.1 modules under `engine\`, each with one job. `Common` runs external tools and finds the user's Downloads folder. `Snapshot` saves and restores state. `Session` handles the on-disk session, action log and resume task. `FixLibrary` loads, validates, orders and recommends fixes. `FixRunner` runs a fix's ladder and a whole plan. `Safety` handles the hardware gate and the restore point. `CustomerReport` writes the HTML/TXT report. Fixes are data files in `fixes\` that return a hashtable. The existing collector/analyzer move to `engine\`, and the analyzer additionally emits `findings.json`.

**Tech Stack:** Windows PowerShell 5.1, Pester 5.5+ (tests), git.

**Spec:** `docs/superpowers/specs/2026-12-16-repairkit-design.md`

**Later plans:**
- Plan 2: fix library, area by area. Includes:
  - Per-fix Prechecks: AC power, free space, pending reboot, BitLocker.
  - Write-trap tests proving Detect/Verify are read-only.
  - The 60-second reboot countdown.
- Plan 3: WinForms GUI. Includes "Roll back session", which restores all snapshots of a session in reverse.
- Plan 4: VM harness, chaos tests, manifest/signing, packaging.

## Global Constraints

- Must run on **Windows PowerShell 5.1**. No `?:`, `??`, `?.`, `ForEach-Object -Parallel`, `&&`/`||`, or `Get-Service`/`Set-Service` parameters added after 5.1 (e.g. `-StartupType AutomaticDelayedStart`).
- **ASCII-only source files.** Windows PowerShell 5.1 misreads UTF-8 without a BOM. Check: `LC_ALL=C grep -n '[^[:print:][:space:]]' <files>` prints nothing.
- Every external command runs through `Invoke-Tool` with a timeout. Never a bare `& dism.exe`.
- Fix IDs match `^[A-Za-z]+\.[A-Za-z]+$`. Risk is one of `Low`, `Medium`, `High`.
- Detect, Precheck and Verify are **read-only**.
- **Never-do list** (spec):
  - Never delete user files or profiles. Never empty the Recycle Bin.
  - Never disable or uninstall the antivirus. Never turn off the firewall or UAC.
  - Never touch BitLocker keys, firmware/BIOS, partitions or boot configuration.
  - No registry cleaners. Registry changes only to named keys, snapshotted first.
  - Never uninstall software not individually ticked.
  - Never reboot without a 60-second cancellable countdown.
- Customer report:
  - Labels are exactly **"Labor"** per service and **"Total labor"**.
  - Never mention who or what performed the work (no "automated", "script", "RepairKit", "AI").
  - Never show actual run time.
  - Failed or rolled-back steps are charged only when `chargeFailedAttempts` is `true` (default `false`).
- The customer report goes to the **signed-in user's** Downloads folder (User Shell Folders value `{374DE290-123F-4565-9164-39C4925E467B}`), falling back to `C:\Users\Public\Downloads`. Filename: `PC Service Report - <yyyy-MM-dd HHmm>.html` plus a `.txt` copy. It is rewritten after every step.
- Run all tests with: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit -Output Detailed"` from the repo root.

## File Structure

```
repair\                                   (repo root = RepairKit root)
  RepairKit.cmd                           NEW  double-click entry (console runner until Plan 3)
  RepairKit-Console.ps1                   NEW  console runner: scan -> approve -> fix -> report
  Run-RepairDiagnostics.cmd               KEEP (diagnostics only)
  Start-RepairDiagnostics.ps1             MODIFY  paths -> engine\
  labor-times.json                        NEW  shop-editable standard labor minutes
  .gitignore                              NEW
  engine\
    Collect-RepairDiagnostics.ps1         MOVED from root
    Analyze-RepairDiagnostics.ps1         MOVED from root; MODIFY: emit findings.json
    Common.psm1                           NEW  Invoke-Tool, Test-Internet, Get-InteractiveUser, Get-UserDownloadsFolder
    Snapshot.psm1                         NEW  New-Snapshot, Restore-Snapshot
    Session.psm1                          NEW  session.json, actions.jsonl, resume task
    FixLibrary.psm1                       NEW  Get-FixLibrary, Test-FixDefinition, Resolve-FixPlan, Get-RecommendedFixIds
    FixRunner.psm1                        NEW  Invoke-Fix, Invoke-RepairPlan
    Safety.psm1                           NEW  Test-SafetyGate, New-SafetyRestorePoint
    CustomerReport.psm1                   NEW  Get-FixLaborMinutes, Format-Labor, Write-CustomerReport
  fixes\
    Power.FastStartup.ps1                 NEW
    Print.Spooler.ps1                     NEW
  tests\
    unit\*.Tests.ps1                      NEW  one per module/fix
    fixtures\fixes\Test.One.ps1           NEW  harmless fixture fix (HKCU only)
    fixtures\pkg-shutdown-hang\...        NEW  analyzer fixture
```

The spec names one `FixEngine.psm1`. This plan splits it into `FixLibrary`, `FixRunner` and `Safety` so each file has one responsibility. The interfaces are unchanged.

### Fix definition contract (used by Tasks 5, 6, 10, 11, 12)

A fix file `fixes\<Id>.ps1` evaluates to one hashtable:

| Key | Type | Required | Meaning |
| --- | --- | --- | --- |
| `Id` | string | yes | `Area.Name` |
| `Title` | string | yes | Short title, shown to tech and customer |
| `Summary` | string | yes | One customer-friendly sentence of what was done |
| `Area` | string | yes | Spec area name |
| `Risk` | string | yes | `Low`/`Medium`/`High` |
| `Detect` | scriptblock | yes | `param($Ctx)` returns `@{ Applies = [bool]; Why = [string] }` (read-only) |
| `Steps` | hashtable[] | yes, at least 1 | Each `@{ Name = [string]; Run = { param($Ctx) ... } }`. Optional `When = { param($Ctx) [bool] }` and `Confirm = $true`. `Run` throws on failure and may return `@{ NeedsReboot = $true }`. |
| `Verify` | scriptblock | yes | `param($Ctx)` returns `@{ Passed = [bool]; Detail = [string] }` (read-only) |
| `Precheck` | scriptblock | no | `param($Ctx)` returns `@{ Ok = [bool]; Reason = [string] }` (read-only) |
| `Snapshot` | scriptblock | no | `param($Ctx)` returns hashtable[] of snapshot items (see Task 3) |
| `NeedsNet` | bool | no (`$false`) | Skip with a message when offline |
| `MayReboot` | bool | no (`$false`) | Informational, shown to the tech |
| `DiskHeavy` | bool | no (`$false`) | Locked when the disk is failing, even with an override |
| `MaxMinutes` | int | no (`30`) | Shown to the tech |
| `DependsOn` | string[] | no | Fix IDs that must run first when both are selected |
| `Triggers` | string[] | no | Regexes matched against analyzer finding keys |

`$Ctx` (the context hashtable) passed to every scriptblock:

```
SessionDirectory  string        folder for snapshots/logs
TestInternet      scriptblock   { [bool] }
Confirm           scriptblock   { param([string]$Message) [bool] }
Log               scriptblock   { param([hashtable]$Record) }
OnReport          scriptblock   { }   called after every step; rewrites the customer report
ToolsDir          string        RepairKit tools\ folder
Findings          object[]      analyzer findings (may be empty)
```

---

### Task 0: Repository setup, Pester 5, move diagnostics into engine\

**Files:**
- Create: `.gitignore`
- Move: `Collect-RepairDiagnostics.ps1` -> `engine\Collect-RepairDiagnostics.ps1`; `Analyze-RepairDiagnostics.ps1` -> `engine\Analyze-RepairDiagnostics.ps1`
- Modify: `Start-RepairDiagnostics.ps1` (two path lines), `README.md` (Advanced section paths)

**Interfaces:**
- Produces: `engine\Collect-RepairDiagnostics.ps1` and `engine\Analyze-RepairDiagnostics.ps1` at their new paths. Parameters are unchanged.

- [ ] **Step 1: Initialize git and ignore output folders**

```bash
cd /c/Users/Tarun/project/repair && git init
cat > .gitignore <<'EOF'
diagnostic-output/
output/
*.tmp
tools/*.iso
tools/*.wim
tools/*.esd
EOF
git add -A && git commit -m "chore: snapshot existing diagnostics before RepairKit work"
```

- [ ] **Step 2: Install Pester 5 for the current user (Windows PowerShell 5.1)**

```powershell
powershell.exe -NoProfile -Command "[Net.ServicePointManager]::SecurityProtocol = 'Tls12'; Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null; Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser -Force -SkipPublisherCheck; (Get-Module -ListAvailable Pester | Sort-Object Version -Descending | Select-Object -First 1).Version"
```

Expected: a version `5.x` printed.

- [ ] **Step 3: Move the diagnostics scripts and update the launcher paths**

```bash
cd /c/Users/Tarun/project/repair && mkdir -p engine fixes tests/unit tests/fixtures/fixes tools
git mv Collect-RepairDiagnostics.ps1 engine/Collect-RepairDiagnostics.ps1
git mv Analyze-RepairDiagnostics.ps1 engine/Analyze-RepairDiagnostics.ps1
```

In `Start-RepairDiagnostics.ps1` replace:

```powershell
$collector = Join-Path $here "Collect-RepairDiagnostics.ps1"
$analyzer = Join-Path $here "Analyze-RepairDiagnostics.ps1"
```

with:

```powershell
$collector = Join-Path $here "engine\Collect-RepairDiagnostics.ps1"
$analyzer = Join-Path $here "engine\Analyze-RepairDiagnostics.ps1"
```

In `README.md` "Advanced / Command Line", replace `.\Collect-RepairDiagnostics.ps1` with `.\engine\Collect-RepairDiagnostics.ps1` and `.\Analyze-RepairDiagnostics.ps1` with `.\engine\Analyze-RepairDiagnostics.ps1` (all occurrences).

- [ ] **Step 4: Verify everything still parses**

```bash
cd /c/Users/Tarun/project/repair && for f in Start-RepairDiagnostics.ps1 engine/*.ps1; do powershell -NoProfile -Command "\$e=\$null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path '$f').Path,[ref]\$null,[ref]\$e); if(\$e){'FAIL $f'} else {'ok $f'}"; done
```

Expected: three `ok` lines.

- [ ] **Step 5: Commit**

```bash
git add -A && git commit -m "chore: move diagnostics into engine/, add gitignore"
```

---

### Task 1: Common.psm1: Invoke-Tool, connectivity, signed-in user's Downloads folder

**Files:**
- Create: `engine\Common.psm1`
- Test: `tests\unit\Common.Tests.ps1`

**Interfaces:**
- Produces:
  - `Invoke-Tool -FilePath <string> [-ArgumentList <string[]>] [-TimeoutSec <int>=600]` returns `[pscustomobject]@{ ExitCode=[int]; Output=[string]; TimedOut=[bool]; Duration=[TimeSpan] }`. `ExitCode` is `-1` when the tool failed to start or timed out.
  - `ConvertFrom-ToolOutput -Text <string>` returns the string with NUL characters removed.
  - `Test-Internet [-TimeoutSec <int>=8]` returns `[bool]`.
  - `Get-InteractiveUser` returns `[pscustomobject]@{ UserName; Sid; ProfilePath }` or `$null`.
  - `Get-ShellFolderValue -Sid <string>` returns the raw Downloads value or `$null` (separate so tests can mock it).
  - `Get-UserDownloadsFolder [-User <object>]` returns an existing folder path.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Common.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
}

Describe 'Invoke-Tool' {
    It 'captures output and exit code' {
        $r = Invoke-Tool -FilePath 'cmd.exe' -ArgumentList '/c', 'echo hello& exit 3' -TimeoutSec 20
        $r.ExitCode | Should -Be 3
        $r.Output | Should -Match 'hello'
        $r.TimedOut | Should -BeFalse
    }
    It 'kills the process and reports a timeout' {
        $r = Invoke-Tool -FilePath 'ping.exe' -ArgumentList '-n', '30', '127.0.0.1' -TimeoutSec 2
        $r.TimedOut | Should -BeTrue
        $r.ExitCode | Should -Be -1
        $r.Duration.TotalSeconds | Should -BeLessThan 15
    }
    It 'reports a tool that cannot start' {
        $r = Invoke-Tool -FilePath 'C:\nope\missing-tool.exe' -TimeoutSec 5
        $r.ExitCode | Should -Be -1
        $r.Output | Should -Match 'Failed to start'
    }
}

Describe 'ConvertFrom-ToolOutput' {
    It 'removes NUL padding from UTF-16 output' {
        ConvertFrom-ToolOutput -Text ("a" + [char]0 + "b") | Should -Be 'ab'
    }
}

Describe 'Get-UserDownloadsFolder' {
    It 'returns Public Downloads when no user is signed in' {
        Get-UserDownloadsFolder -User $null | Should -Be (Join-Path $env:PUBLIC 'Downloads')
    }
    It 'expands %USERPROFILE% with the customer profile, not the admin one' {
        $profileDir = Join-Path $TestDrive 'customer'
        New-Item -ItemType Directory -Path (Join-Path $profileDir 'Downloads') -Force | Out-Null
        Mock Get-ShellFolderValue -ModuleName Common { '%USERPROFILE%\Downloads' }
        $user = [pscustomobject]@{ UserName = 'PC\customer'; Sid = 'S-1-5-21-1'; ProfilePath = $profileDir }
        Get-UserDownloadsFolder -User $user | Should -Be (Join-Path $profileDir 'Downloads')
    }
    It 'follows a redirected (OneDrive) Downloads folder' {
        $redirected = Join-Path $TestDrive 'OneDrive\Downloads'
        New-Item -ItemType Directory -Path $redirected -Force | Out-Null
        Mock Get-ShellFolderValue -ModuleName Common { $redirected }
        $user = [pscustomobject]@{ UserName = 'PC\c'; Sid = 'S-1-5-21-2'; ProfilePath = $TestDrive }
        Get-UserDownloadsFolder -User $user | Should -Be $redirected
    }
    It 'falls back to Public Downloads when the folder does not exist' {
        Mock Get-ShellFolderValue -ModuleName Common { 'Z:\does-not-exist\Downloads' }
        $user = [pscustomobject]@{ UserName = 'PC\c'; Sid = 'S-1-5-21-3'; ProfilePath = $TestDrive }
        Get-UserDownloadsFolder -User $user | Should -Be (Join-Path $env:PUBLIC 'Downloads')
    }
}

Describe 'Test-Internet' {
    It 'returns false when the request fails' {
        Mock Invoke-WebRequest -ModuleName Common { throw 'offline' }
        Test-Internet | Should -BeFalse
    }
    It 'returns true on the expected probe content' {
        Mock Invoke-WebRequest -ModuleName Common { [pscustomobject]@{ Content = 'Microsoft Connect Test' } }
        Test-Internet | Should -BeTrue
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Common.Tests.ps1 -Output Detailed"`
Expected: FAIL (module file not found).

- [ ] **Step 3: Implement `engine\Common.psm1`**

```powershell
Set-StrictMode -Version 2.0

function ConvertTo-ProcessArgument {
    param([string]$Argument)
    if ($Argument -eq '') { return '""' }
    if ($Argument -notmatch '[\s"]') { return $Argument }
    '"' + (($Argument -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function ConvertFrom-ToolOutput {
    param([AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return '' }
    $Text -replace "`0", ''
}

function Invoke-Tool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSec = 600
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (@($ArgumentList) | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
    } catch {
        return [pscustomobject]@{ ExitCode = -1; Output = "Failed to start ${FilePath}: $($_.Exception.Message)"; TimedOut = $false; Duration = $sw.Elapsed }
    }
    $stdout = $proc.StandardOutput.ReadToEndAsync()
    $stderr = $proc.StandardError.ReadToEndAsync()
    $timedOut = -not $proc.WaitForExit($TimeoutSec * 1000)
    if ($timedOut) {
        try { $proc.Kill() } catch { }
        [void]$proc.WaitForExit(5000)
    }
    $text = ''
    try { $text = $stdout.Result + $stderr.Result } catch { }
    $exit = -1
    if (-not $timedOut) { $exit = $proc.ExitCode }
    [pscustomobject]@{
        ExitCode = $exit
        Output = (ConvertFrom-ToolOutput $text)
        TimedOut = $timedOut
        Duration = $sw.Elapsed
    }
}

function Test-Internet {
    param([int]$TimeoutSec = 8)
    try {
        $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec $TimeoutSec
        return ([string]$r.Content -match 'Microsoft Connect Test')
    } catch {
        return $false
    }
}

function Get-InteractiveUser {
    $name = $null
    try { $name = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName } catch { }
    if (-not $name) {
        try {
            $explorer = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction Stop | Select-Object -First 1
            if ($explorer) {
                $owner = Invoke-CimMethod -InputObject $explorer -MethodName GetOwner
                if ($owner.User) { $name = "$($owner.Domain)\$($owner.User)" }
            }
        } catch { }
    }
    if (-not $name) { return $null }
    try {
        $sid = (New-Object System.Security.Principal.NTAccount($name)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    } catch {
        return $null
    }
    $profilePath = (Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ErrorAction SilentlyContinue).ProfileImagePath
    [pscustomobject]@{ UserName = $name; Sid = $sid; ProfilePath = $profilePath }
}

function Get-ShellFolderValue {
    param([Parameter(Mandatory)][string]$Sid)
    $guid = '{374DE290-123F-4565-9164-39C4925E467B}'
    $key = "Registry::HKEY_USERS\$Sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
    $item = Get-ItemProperty -LiteralPath $key -Name $guid -ErrorAction SilentlyContinue
    if ($item) { return $item.$guid }
    return $null
}

function Get-UserDownloadsFolder {
    param($User)
    $public = Join-Path $env:PUBLIC 'Downloads'
    if (-not $User -or -not $User.Sid) { return $public }
    $path = $null
    $raw = Get-ShellFolderValue -Sid $User.Sid
    if ($raw) {
        if ($User.ProfilePath) { $raw = $raw -replace '%USERPROFILE%', $User.ProfilePath.Replace('$', '$$') }
        $path = [Environment]::ExpandEnvironmentVariables($raw)
    } elseif ($User.ProfilePath) {
        $path = Join-Path $User.ProfilePath 'Downloads'
    }
    if ($path -and (Test-Path -LiteralPath $path -PathType Container)) { return $path }
    return $public
}

Export-ModuleMember -Function Invoke-Tool, ConvertFrom-ToolOutput, Test-Internet, Get-InteractiveUser, Get-ShellFolderValue, Get-UserDownloadsFolder
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Common.Tests.ps1 -Output Detailed"`
Expected: all tests PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/Common.psm1 tests/unit/Common.Tests.ps1 && git commit -m "feat(engine): Invoke-Tool with timeout, connectivity check, customer Downloads lookup"
```

---

### Task 2: Snapshot.psm1: save and restore registry values, services, files

**Files:**
- Create: `engine\Snapshot.psm1`
- Test: `tests\unit\Snapshot.Tests.ps1`

**Interfaces:**
- Consumes: `Invoke-Tool` (Task 1), used for `sc.exe config`.
- Produces:
  - Snapshot item hashtables, one of:
    - `@{ Type='Registry'; Path='HKLM:\...'; Value='Name' }`
    - `@{ Type='Service'; Name='Spooler' }`
    - `@{ Type='File'; Path='C:\...' }`
  - `New-Snapshot -Directory <string> -Name <string> [-Items <hashtable[]>]` returns the `[string]` path to `snapshot.json`.
  - `Restore-Snapshot -ManifestPath <string>` returns `[pscustomobject]@{ Success=[bool]; Errors=[string[]] }`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Snapshot.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Snapshot.psm1') -Force
    $script:key = "HKCU:\Software\RepairKitTest\$([guid]::NewGuid().ToString('N'))"
    New-Item -Path $script:key -Force | Out-Null
}
AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Registry snapshot' {
    It 'restores a changed DWORD value' {
        New-ItemProperty -Path $script:key -Name 'Flag' -Value 1 -PropertyType DWord -Force | Out-Null
        $m = New-Snapshot -Directory $TestDrive -Name 'reg1' -Items @(@{ Type = 'Registry'; Path = $script:key; Value = 'Flag' })
        Set-ItemProperty -Path $script:key -Name 'Flag' -Value 0
        (Restore-Snapshot -ManifestPath $m).Success | Should -BeTrue
        (Get-ItemProperty -Path $script:key).Flag | Should -Be 1
    }
    It 'removes a value that did not exist before' {
        $m = New-Snapshot -Directory $TestDrive -Name 'reg2' -Items @(@{ Type = 'Registry'; Path = $script:key; Value = 'NewOne' })
        New-ItemProperty -Path $script:key -Name 'NewOne' -Value 'x' -PropertyType String -Force | Out-Null
        Restore-Snapshot -ManifestPath $m | Out-Null
        (Get-Item -Path $script:key).GetValueNames() | Should -Not -Contain 'NewOne'
    }
    It 'restores string, expandable and multi-string kinds' {
        New-ItemProperty -Path $script:key -Name 'S' -Value 'abc' -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $script:key -Name 'E' -Value '%windir%\x' -PropertyType ExpandString -Force | Out-Null
        New-ItemProperty -Path $script:key -Name 'M' -Value @('a', 'b') -PropertyType MultiString -Force | Out-Null
        $items = 'S', 'E', 'M' | ForEach-Object { @{ Type = 'Registry'; Path = $script:key; Value = $_ } }
        $m = New-Snapshot -Directory $TestDrive -Name 'reg3' -Items $items
        Remove-ItemProperty -Path $script:key -Name 'S', 'E', 'M'
        Restore-Snapshot -ManifestPath $m | Out-Null
        $k = Get-Item -Path $script:key
        $k.GetValue('S') | Should -Be 'abc'
        $k.GetValue('E', $null, 'DoNotExpandEnvironmentNames') | Should -Be '%windir%\x'
        $k.GetValueKind('E') | Should -Be 'ExpandString'
        @($k.GetValue('M')) | Should -Be @('a', 'b')
    }
}

Describe 'File snapshot' {
    It 'restores file content' {
        $f = Join-Path $TestDrive 'hosts.txt'
        Set-Content -LiteralPath $f -Value 'original'
        $m = New-Snapshot -Directory $TestDrive -Name 'file1' -Items @(@{ Type = 'File'; Path = $f })
        Set-Content -LiteralPath $f -Value 'changed'
        Restore-Snapshot -ManifestPath $m | Out-Null
        Get-Content -LiteralPath $f | Should -Be 'original'
    }
    It 'removes a file that did not exist before' {
        $f = Join-Path $TestDrive 'new.txt'
        $m = New-Snapshot -Directory $TestDrive -Name 'file2' -Items @(@{ Type = 'File'; Path = $f })
        Set-Content -LiteralPath $f -Value 'created'
        Restore-Snapshot -ManifestPath $m | Out-Null
        Test-Path -LiteralPath $f | Should -BeFalse
    }
}

Describe 'Service snapshot' {
    It 'restores delayed-auto start and running state via sc.exe' {
        Mock Get-ItemProperty -ModuleName Snapshot { [pscustomobject]@{ Start = 2; DelayedAutostart = 1 } }
        Mock Get-Service -ModuleName Snapshot { [pscustomobject]@{ Name = 'FakeSvc'; Status = 'Running' } }
        Mock Invoke-Tool -ModuleName Snapshot { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false; Duration = [TimeSpan]::Zero } }
        Mock Start-Service -ModuleName Snapshot { }
        $m = New-Snapshot -Directory $TestDrive -Name 'svc1' -Items @(@{ Type = 'Service'; Name = 'FakeSvc' })
        (Restore-Snapshot -ManifestPath $m).Success | Should -BeTrue
        Should -Invoke Invoke-Tool -ModuleName Snapshot -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq 'config FakeSvc start= delayed-auto' }
        Should -Invoke Start-Service -ModuleName Snapshot -Times 1
    }
    It 'reports an error instead of throwing when sc.exe fails' {
        Mock Get-ItemProperty -ModuleName Snapshot { [pscustomobject]@{ Start = 4 } }
        Mock Get-Service -ModuleName Snapshot { [pscustomobject]@{ Name = 'FakeSvc'; Status = 'Stopped' } }
        Mock Invoke-Tool -ModuleName Snapshot { [pscustomobject]@{ ExitCode = 5; Output = 'Access is denied.'; TimedOut = $false; Duration = [TimeSpan]::Zero } }
        Mock Stop-Service -ModuleName Snapshot { }
        $m = New-Snapshot -Directory $TestDrive -Name 'svc2' -Items @(@{ Type = 'Service'; Name = 'FakeSvc' })
        $r = Restore-Snapshot -ManifestPath $m
        $r.Success | Should -BeFalse
        $r.Errors[0] | Should -Match 'Access is denied'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Snapshot.Tests.ps1 -Output Detailed"`
Expected: FAIL (module not found).

- [ ] **Step 3: Implement `engine\Snapshot.psm1`**

```powershell
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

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
                    Copy-Item -LiteralPath $item.Path -Destination $copy -Force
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
                        Remove-ItemProperty -LiteralPath $e.Path -Name $e.Value -ErrorAction SilentlyContinue
                    }
                }
                'Service' {
                    if ($e.Exists) {
                        $mode = Get-ServiceStartMode -Start $e.Start -Delayed $e.Delayed
                        $r = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'config', $e.Name, 'start=', $mode -TimeoutSec 60
                        if ($r.ExitCode -ne 0) { throw "sc config $($e.Name) failed ($($r.ExitCode)): $($r.Output.Trim())" }
                        if ($e.Status -eq 'Running') { Start-Service -Name $e.Name -ErrorAction Stop }
                        elseif ($e.Status -eq 'Stopped') { Stop-Service -Name $e.Name -Force -ErrorAction Stop }
                    }
                }
                'File' {
                    if ($e.Exists) { Copy-Item -LiteralPath $e.Copy -Destination $e.Path -Force -ErrorAction Stop }
                    elseif (Test-Path -LiteralPath $e.Path) { Remove-Item -LiteralPath $e.Path -Force -ErrorAction Stop }
                }
            }
        } catch {
            $target = if ($e.Type -eq 'Service') { $e.Name } else { "$($e.Path) $($e.PSObject.Properties['Value'].Value)" }
            $errors.Add("$($e.Type) ${target}: $($_.Exception.Message)")
        }
    }
    [pscustomobject]@{ Success = ($errors.Count -eq 0); Errors = $errors.ToArray() }
}

Export-ModuleMember -Function New-Snapshot, Restore-Snapshot
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Snapshot.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/Snapshot.psm1 tests/unit/Snapshot.Tests.ps1 && git commit -m "feat(engine): snapshot and restore registry, services, files"
```

---

### Task 3: Session.psm1: session state on disk, action log, reboot-resume task

**Files:**
- Create: `engine\Session.psm1`
- Test: `tests\unit\Session.Tests.ps1`

**Interfaces:**
- Produces:
  - `New-RepairSession -OutputRoot <string> [-Ticket <string>]` returns a session object with these properties:
    - `SchemaVersion=1`, `Id`, `Ticket`, `Directory`, `Computer`, `ComputerModel`
    - `StartedAt`, `FinishedAt`
    - `State` (`Created`|`Running`|`PendingReboot`|`Completed`|`Cancelled`)
    - `ScanType` (`Quick`|`Full`|`None`|$null), `Intake`
    - `Plan` (string[] fix IDs), `Results` (object[]), `Attention` (string[])
    - `RestorePoint`, `Override`, `CustomerReportPath`
  - `Save-RepairSession -Session <object>` writes `session.json` atomically.
  - `Read-RepairSession -Directory <string>` returns the session object.
  - `Get-UnfinishedSession -OutputRoot <string>` returns the newest session with `State` `Running` or `PendingReboot`, or `$null`.
  - `Write-ActionLog -Session <object> -Record <hashtable>` appends one JSON line to `actions.jsonl` (adds `time`).
  - `Register-ResumeTask -Session <object> -LauncherPath <string>` / `Unregister-ResumeTask`. The task name is `RepairKit-Resume`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Session.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Session.psm1') -Force
}

Describe 'Repair session' {
    It 'creates a ticket folder with session.json' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'T 1/2'
        $s.Directory | Should -Match 'T_1_2-\d{8}-\d{6}$'
        Test-Path (Join-Path $s.Directory 'session.json') | Should -BeTrue
        $s.State | Should -Be 'Created'
    }
    It 'round-trips results and plan through disk' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'rt'
        $s.Plan = @('A.One', 'B.Two')
        $s.Results = @([pscustomobject]@{ Id = 'A.One'; Status = 'Fixed' })
        Save-RepairSession -Session $s
        $r = Read-RepairSession -Directory $s.Directory
        @($r.Plan) | Should -Be @('A.One', 'B.Two')
        @($r.Results)[0].Status | Should -Be 'Fixed'
    }
    It 'finds the newest unfinished session' {
        $root = Join-Path $TestDrive 'unfinished'
        $done = New-RepairSession -OutputRoot $root -Ticket 'done'
        $done.State = 'Completed'; Save-RepairSession $done
        Start-Sleep -Milliseconds 1100
        $open = New-RepairSession -OutputRoot $root -Ticket 'open'
        $open.State = 'PendingReboot'; Save-RepairSession $open
        (Get-UnfinishedSession -OutputRoot $root).Ticket | Should -Be 'open'
    }
    It 'returns null when nothing is unfinished' {
        Get-UnfinishedSession -OutputRoot (Join-Path $TestDrive 'empty') | Should -BeNullOrEmpty
    }
    It 'appends JSON lines to actions.jsonl' {
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'log'
        Write-ActionLog -Session $s -Record @{ fix = 'A.One'; step = 'x'; result = 'Completed' }
        Write-ActionLog -Session $s -Record @{ fix = 'A.One'; step = 'y'; result = 'Failed' }
        $lines = Get-Content (Join-Path $s.Directory 'actions.jsonl')
        $lines.Count | Should -Be 2
        ($lines[1] | ConvertFrom-Json).result | Should -Be 'Failed'
        ($lines[0] | ConvertFrom-Json).time | Should -Not -BeNullOrEmpty
    }
}

Describe 'Resume task' {
    It 'registers an elevated at-logon task that resumes this session' {
        Mock Register-ScheduledTask -ModuleName Session { }
        Mock New-ScheduledTaskAction -ModuleName Session { param($Execute, $Argument) [pscustomobject]@{ Execute = $Execute; Argument = $Argument } }
        Mock New-ScheduledTaskTrigger -ModuleName Session { 'trigger' }
        Mock New-ScheduledTaskPrincipal -ModuleName Session { 'principal' }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'resume'
        Register-ResumeTask -Session $s -LauncherPath 'E:\RepairKit\RepairKit-Console.ps1'
        Should -Invoke New-ScheduledTaskAction -ModuleName Session -ParameterFilter { $Argument -match '-Resume' -and $Argument -match [regex]::Escape($s.Directory) }
        Should -Invoke Register-ScheduledTask -ModuleName Session -ParameterFilter { $TaskName -eq 'RepairKit-Resume' }
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Session.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 3: Implement `engine\Session.psm1`**

```powershell
Set-StrictMode -Version 2.0

function New-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputRoot, [string]$Ticket)
    $safeTicket = 'NoTicket'
    if ($Ticket) { $safeTicket = ($Ticket -replace '[^\w\-]', '_') }
    $dir = Join-Path $OutputRoot ("{0}-{1}" -f $safeTicket, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $model = $null
    try { $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop; $model = ("{0} {1}" -f $cs.Manufacturer, $cs.Model).Trim() } catch { }
    $session = [pscustomobject]@{
        SchemaVersion = 1
        Id = [guid]::NewGuid().ToString()
        Ticket = $Ticket
        Directory = $dir
        Computer = $env:COMPUTERNAME
        ComputerModel = $model
        StartedAt = (Get-Date).ToString('o')
        FinishedAt = $null
        State = 'Created'
        ScanType = $null
        Intake = $null
        Plan = @()
        Results = @()
        Attention = @()
        RestorePoint = $null
        Override = $null
        CustomerReportPath = $null
    }
    Save-RepairSession -Session $session
    $session
}

function Save-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)]$Session)
    $path = Join-Path $Session.Directory 'session.json'
    $tmp = "$path.tmp"
    ConvertTo-Json -InputObject $Session -Depth 10 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Read-RepairSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)
    $data = Get-Content -LiteralPath (Join-Path $Directory 'session.json') -Raw | ConvertFrom-Json
    foreach ($name in 'Plan', 'Results', 'Attention') {
        $data.$name = @($data.$name | Where-Object { $null -ne $_ })
    }
    $data
}

function Get-UnfinishedSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputRoot)
    if (-not (Test-Path -LiteralPath $OutputRoot)) { return $null }
    $candidates = foreach ($d in Get-ChildItem -LiteralPath $OutputRoot -Directory -ErrorAction SilentlyContinue) {
        if (Test-Path -LiteralPath (Join-Path $d.FullName 'session.json')) {
            try { Read-RepairSession -Directory $d.FullName } catch { }
        }
    }
    @($candidates | Where-Object { $_.State -in 'Running', 'PendingReboot' } | Sort-Object StartedAt -Descending) | Select-Object -First 1
}

function Write-ActionLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][hashtable]$Record)
    $Record['time'] = (Get-Date).ToString('o')
    $line = ConvertTo-Json -InputObject $Record -Compress -Depth 5
    Add-Content -LiteralPath (Join-Path $Session.Directory 'actions.jsonl') -Value $line -Encoding UTF8
}

function Register-ResumeTask {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$LauncherPath)
    $argument = "-NoProfile -ExecutionPolicy Bypass -File `"$LauncherPath`" -Resume `"$($Session.Directory)`""
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argument
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -GroupId 'BUILTIN\Administrators' -RunLevel Highest
    Register-ScheduledTask -TaskName 'RepairKit-Resume' -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
}

function Unregister-ResumeTask {
    Unregister-ScheduledTask -TaskName 'RepairKit-Resume' -Confirm:$false -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function New-RepairSession, Save-RepairSession, Read-RepairSession, Get-UnfinishedSession, Write-ActionLog, Register-ResumeTask, Unregister-ResumeTask
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Session.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/Session.psm1 tests/unit/Session.Tests.ps1 && git commit -m "feat(engine): on-disk repair session, action log, resume task"
```

---

### Task 4: FixLibrary.psm1: load, validate, order and recommend fixes

**Files:**
- Create: `engine\FixLibrary.psm1`, `tests\fixtures\fixes\Test.One.ps1`
- Test: `tests\unit\FixLibrary.Tests.ps1`

**Interfaces:**
- Produces:
  - `Test-FixDefinition -Fix <hashtable>` throws a descriptive error on any contract violation (see the contract table above) and returns the fix with defaults filled in (`NeedsNet=$false`, `MayReboot=$false`, `DiskHeavy=$false`, `MaxMinutes=30`, `DependsOn=@()`, `Triggers=@()`).
  - `Get-FixLibrary -Path <string>` returns a hashtable[] of validated fixes. It throws on duplicate IDs or on a file whose name does not equal `<Id>.ps1`.
  - `Resolve-FixPlan -Library <hashtable[]> -SelectedIds <string[]>` returns a hashtable[] in dependency order. It throws on an unknown ID or a cycle.
  - `Get-RecommendedFixIds -Library <hashtable[]> -FindingKeys <string[]>` returns string[] of the IDs whose `Triggers` regex matches any key.

- [ ] **Step 1: Write the fixture fix**

`tests\fixtures\fixes\Test.One.ps1` (touches only `HKCU:\Software\RepairKitTest\Fixture`):

```powershell
@{
    Id = 'Test.One'
    Title = 'Test fix one'
    Summary = 'Set a harmless test value.'
    Area = 'Test'
    Risk = 'Low'
    Triggers = @('^test-trigger$')
    Detect = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Fixture' -Name 'Value' -ErrorAction SilentlyContinue).Value
        @{ Applies = ($v -ne 1); Why = "Value is '$v'." }
    }
    Snapshot = { param($Ctx) @(@{ Type = 'Registry'; Path = 'HKCU:\Software\RepairKitTest\Fixture'; Value = 'Value' }) }
    Steps = @(
        @{ Name = 'Set test value'; Run = { param($Ctx)
            New-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Force | Out-Null
            Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Fixture' -Name 'Value' -Value 1 -Type DWord
        } }
    )
    Verify = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Fixture' -Name 'Value' -ErrorAction SilentlyContinue).Value
        @{ Passed = ($v -eq 1); Detail = "Value is '$v'." }
    }
}
```

- [ ] **Step 2: Write the failing tests**

`tests\unit\FixLibrary.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    function New-MinimalFix([string]$Id, [string[]]$DependsOn = @(), [string[]]$Triggers = @()) {
        @{
            Id = $Id; Title = "T $Id"; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'step'; Run = { } })
            Verify = { @{ Passed = $true; Detail = '' } }
            DependsOn = $DependsOn; Triggers = $Triggers
        }
    }
}

Describe 'Test-FixDefinition' {
    It 'fills defaults' {
        $f = Test-FixDefinition -Fix (New-MinimalFix 'A.One')
        $f.NeedsNet | Should -BeFalse
        $f.DiskHeavy | Should -BeFalse
        $f.MaxMinutes | Should -Be 30
    }
    It 'rejects a bad id' {
        $f = New-MinimalFix 'bad id'
        { Test-FixDefinition -Fix $f } | Should -Throw '*Id*'
    }
    It 'rejects a bad risk value' {
        $f = New-MinimalFix 'A.One'; $f.Risk = 'Scary'
        { Test-FixDefinition -Fix $f } | Should -Throw '*Risk*'
    }
    It 'rejects a missing Verify' {
        $f = New-MinimalFix 'A.One'; $f.Remove('Verify')
        { Test-FixDefinition -Fix $f } | Should -Throw '*Verify*'
    }
    It 'rejects a step without Run' {
        $f = New-MinimalFix 'A.One'; $f.Steps = @(@{ Name = 'x' })
        { Test-FixDefinition -Fix $f } | Should -Throw '*Run*'
    }
}

Describe 'Get-FixLibrary' {
    It 'loads the fixture fix' {
        $lib = Get-FixLibrary -Path (Join-Path $PSScriptRoot '..\fixtures\fixes')
        @($lib).Count | Should -Be 1
        $lib[0].Id | Should -Be 'Test.One'
    }
    It 'rejects a file whose name does not match its Id' {
        $dir = Join-Path $TestDrive 'lib'; New-Item -ItemType Directory $dir | Out-Null
        Copy-Item (Join-Path $PSScriptRoot '..\fixtures\fixes\Test.One.ps1') (Join-Path $dir 'Wrong.Name.ps1')
        { Get-FixLibrary -Path $dir } | Should -Throw '*Wrong.Name*'
    }
}

Describe 'Resolve-FixPlan' {
    BeforeAll {
        $script:lib = @(
            (Test-FixDefinition (New-MinimalFix 'WU.Repair' -DependsOn @('Net.Reset', 'Time.Sync'))),
            (Test-FixDefinition (New-MinimalFix 'Time.Sync' -DependsOn @('Net.Reset'))),
            (Test-FixDefinition (New-MinimalFix 'Net.Reset')),
            (Test-FixDefinition (New-MinimalFix 'Print.Spooler'))
        )
    }
    It 'orders dependencies first' {
        $ids = (Resolve-FixPlan -Library $script:lib -SelectedIds 'WU.Repair', 'Print.Spooler', 'Net.Reset', 'Time.Sync') | ForEach-Object { $_.Id }
        [array]::IndexOf($ids, 'Net.Reset') | Should -BeLessThan ([array]::IndexOf($ids, 'Time.Sync'))
        [array]::IndexOf($ids, 'Time.Sync') | Should -BeLessThan ([array]::IndexOf($ids, 'WU.Repair'))
        $ids.Count | Should -Be 4
    }
    It 'does not add unselected dependencies' {
        $ids = (Resolve-FixPlan -Library $script:lib -SelectedIds 'WU.Repair') | ForEach-Object { $_.Id }
        $ids | Should -Be @('WU.Repair')
    }
    It 'throws on an unknown id' {
        { Resolve-FixPlan -Library $script:lib -SelectedIds 'No.Such' } | Should -Throw '*No.Such*'
    }
    It 'throws on a cycle' {
        $cyc = @((Test-FixDefinition (New-MinimalFix 'A.A' -DependsOn @('B.B'))), (Test-FixDefinition (New-MinimalFix 'B.B' -DependsOn @('A.A'))))
        { Resolve-FixPlan -Library $cyc -SelectedIds 'A.A', 'B.B' } | Should -Throw '*cycle*'
    }
}

Describe 'Get-RecommendedFixIds' {
    It 'matches triggers against finding keys' {
        $lib = @(
            (Test-FixDefinition (New-MinimalFix 'Power.FastStartup' -Triggers @('^kp41-shutdown-hang$'))),
            (Test-FixDefinition (New-MinimalFix 'WU.Repair' -Triggers @('^wu-KB\d+$', '^dism-corrupt$')))
        )
        $ids = Get-RecommendedFixIds -Library $lib -FindingKeys @('wu-KB5135566', 'tdr')
        $ids | Should -Be @('WU.Repair')
    }
}
```

- [ ] **Step 3: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\FixLibrary.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 4: Implement `engine\FixLibrary.psm1`**

```powershell
Set-StrictMode -Version 2.0

function Test-FixDefinition {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][hashtable]$Fix)
    $id = [string]$Fix['Id']
    if ($id -notmatch '^[A-Za-z]+\.[A-Za-z]+$') { throw "Fix Id '$id' must look like Area.Name" }
    foreach ($k in 'Title', 'Summary', 'Area') {
        if (-not ($Fix[$k] -is [string]) -or -not $Fix[$k]) { throw "Fix ${id}: '$k' must be a non-empty string" }
    }
    if ($Fix['Risk'] -notin 'Low', 'Medium', 'High') { throw "Fix ${id}: Risk must be Low, Medium or High" }
    foreach ($k in 'Detect', 'Verify') {
        if (-not ($Fix[$k] -is [scriptblock])) { throw "Fix ${id}: '$k' must be a scriptblock" }
    }
    foreach ($k in 'Precheck', 'Snapshot', 'Undo') {
        if ($Fix.ContainsKey($k) -and $null -ne $Fix[$k] -and -not ($Fix[$k] -is [scriptblock])) { throw "Fix ${id}: '$k' must be a scriptblock" }
    }
    $steps = @($Fix['Steps'])
    if ($steps.Count -eq 0 -or $null -eq $steps[0]) { throw "Fix ${id}: Steps must contain at least one step" }
    foreach ($s in $steps) {
        if (-not ($s -is [hashtable])) { throw "Fix ${id}: each step must be a hashtable" }
        if (-not $s['Name']) { throw "Fix ${id}: a step is missing Name" }
        if (-not ($s['Run'] -is [scriptblock])) { throw "Fix ${id}: step '$($s['Name'])' is missing Run" }
        if ($s.ContainsKey('When') -and -not ($s['When'] -is [scriptblock])) { throw "Fix ${id}: step '$($s['Name'])' When must be a scriptblock" }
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
    $fixes = foreach ($file in Get-ChildItem -LiteralPath $Path -Filter '*.ps1' -File | Sort-Object Name) {
        $def = & $file.FullName
        if (-not ($def -is [hashtable])) { throw "Fix file $($file.Name) did not return a hashtable" }
        $fix = Test-FixDefinition -Fix $def
        if ($file.BaseName -ne $fix.Id) { throw "Fix file $($file.Name) must be named $($fix.Id).ps1" }
        if ($seen.ContainsKey($fix.Id)) { throw "Duplicate fix id $($fix.Id)" }
        $seen[$fix.Id] = $true
        $fix
    }
    @($fixes)
}

function Resolve-FixPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable[]]$Library, [Parameter(Mandatory)][string[]]$SelectedIds)
    $byId = @{}
    foreach ($f in $Library) { $byId[$f.Id] = $f }
    foreach ($id in $SelectedIds) { if (-not $byId.ContainsKey($id)) { throw "Unknown fix id '$id'" } }
    $selected = @{}
    foreach ($id in $SelectedIds) { $selected[$id] = $true }
    $ordered = New-Object System.Collections.Generic.List[hashtable]
    $state = @{}
    $visit = $null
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
    param([Parameter(Mandatory)][hashtable[]]$Library, [string[]]$FindingKeys = @())
    $ids = foreach ($fix in $Library) {
        $hit = $false
        foreach ($pattern in $fix.Triggers) {
            foreach ($key in $FindingKeys) { if ($key -match $pattern) { $hit = $true; break } }
            if ($hit) { break }
        }
        if ($hit) { $fix.Id }
    }
    @($ids)
}

Export-ModuleMember -Function Test-FixDefinition, Get-FixLibrary, Resolve-FixPlan, Get-RecommendedFixIds
```

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\FixLibrary.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 6: Commit**

```bash
git add engine/FixLibrary.psm1 tests/unit/FixLibrary.Tests.ps1 tests/fixtures/fixes/Test.One.ps1 && git commit -m "feat(engine): fix library loading, validation, dependency ordering, recommendations"
```

---

### Task 5: FixRunner.psm1: Invoke-Fix (escalation ladder, verify, per-step rollback, reboot)

**Files:**
- Create: `engine\FixRunner.psm1` (Invoke-Fix only; Invoke-RepairPlan is added in Task 6)
- Test: `tests\unit\FixRunner.Tests.ps1`

**Interfaces:**
- Consumes: `New-Snapshot`, `Restore-Snapshot` (Task 2).
- Produces: `Invoke-Fix -Fix <hashtable> -Context <hashtable> [-StartStep <int>=0]` returns `[pscustomobject]` with these properties:
  - `Id`, `Title`, `Summary`
  - `Status`: `Fixed` | `Failed` | `NotNeeded` | `Skipped` | `PendingReboot`
  - `Message`: why, or the verify detail
  - `NextStep`: int, used with `PendingReboot`
  - `Steps`: array of `[pscustomobject]@{ Name; Status = Completed|Failed|Skipped|Declined; Detail; RolledBack=[bool]; Seconds }`
  - `StartedAt`, `FinishedAt`

  Behavior:
  1. When `StartStep` is greater than 0 (a resume), Verify runs first: if it passes, the status is `Fixed` and no steps run.
  2. Detect: when `Applies` is false, the status is `NotNeeded`.
  3. Precheck: when `Ok` is false, the status is `Skipped` with the reason.
  4. When `NeedsNet` is set and `Context.TestInternet` returns false, the status is `Skipped`, with the message `No internet connection.`
  5. Each step, in order from `StartStep`:
     1. `When` false: the step is `Skipped`.
     2. `Confirm`: the engine calls `Context.Confirm`; false means `Declined`.
     3. A snapshot is taken before the step.
     4. `Run`. If it throws, the snapshot is restored, the step is `Failed`, and the next step runs.
     5. If `Run` returned `NeedsReboot`, the result is `PendingReboot` with `NextStep = i+1`.
     6. Verify: if it passes, the result is `Fixed`.
  6. If no step got Verify to pass, the result is `Failed`.

  Every step result is logged via `Context.Log`, and `Context.OnReport` is called after every step.

- [ ] **Step 1: Write the failing tests**

`tests\unit\FixRunner.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Snapshot.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    $script:key = 'HKCU:\Software\RepairKitTest\Runner'
    function New-Ctx {
        $script:logs = New-Object System.Collections.Generic.List[object]
        $script:reports = 0
        @{
            SessionDirectory = $TestDrive
            TestInternet = { $true }
            Confirm = { param($m) $true }
            Log = { param($r) $script:logs.Add($r) }
            OnReport = { $script:reports++ }
            ToolsDir = $TestDrive
            Findings = @()
        }
    }
    function New-Fix([object[]]$Steps, [scriptblock]$Verify, [scriptblock]$Detect = { @{ Applies = $true; Why = 'broken' } }) {
        Test-FixDefinition @{
            Id = 'Test.Fix'; Title = 'Test'; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = $Detect; Verify = $Verify; Steps = $Steps
            Snapshot = { param($Ctx) @(@{ Type = 'Registry'; Path = 'HKCU:\Software\RepairKitTest\Runner'; Value = 'V' }) }
        }
    }
}
BeforeEach {
    Remove-Item -Path $script:key -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -Path $script:key -Force | Out-Null
    $script:ran = New-Object System.Collections.Generic.List[string]
}
AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Invoke-Fix' {
    It 'returns NotNeeded without running steps when Detect says no' {
        $fix = New-Fix -Detect { @{ Applies = $false; Why = 'already fine' } } -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Be 'already fine'
        $script:ran.Count | Should -Be 0
    }
    It 'returns Skipped when Precheck fails' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { $script:ran.Add('a') } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.Precheck = { @{ Ok = $false; Reason = 'On battery' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'On battery'
    }
    It 'returns Skipped when offline and the fix needs internet' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $true; Detail = '' } }
        $fix.NeedsNet = $true
        $ctx = New-Ctx; $ctx.TestInternet = { $false }
        (Invoke-Fix -Fix $fix -Context $ctx).Status | Should -Be 'Skipped'
    }
    It 'stops at the first step that makes Verify pass' {
        $fix = New-Fix -Steps @(
            @{ Name = 'gentle'; Run = { $script:ran.Add('gentle'); Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Runner' -Name 'V' -Value 1 } },
            @{ Name = 'strong'; Run = { $script:ran.Add('strong') } }
        ) -Verify { @{ Passed = ((Get-ItemProperty 'HKCU:\Software\RepairKitTest\Runner').V -eq 1); Detail = 'checked' } }
        $ctx = New-Ctx
        $r = Invoke-Fix -Fix $fix -Context $ctx
        $r.Status | Should -Be 'Fixed'
        @($script:ran) | Should -Be @('gentle')
        $script:reports | Should -BeGreaterThan 0
    }
    It 'rolls back a failed step and escalates to the next one' {
        $fix = New-Fix -Steps @(
            @{ Name = 'breaks'; Run = { Set-ItemProperty -Path 'HKCU:\Software\RepairKitTest\Runner' -Name 'V' -Value 99; throw 'boom' } },
            @{ Name = 'works'; Run = { $script:ran.Add('works') } }
        ) -Verify { @{ Passed = ($script:ran -contains 'works'); Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Fixed'
        $r.Steps[0].Status | Should -Be 'Failed'
        $r.Steps[0].RolledBack | Should -BeTrue
        $r.Steps[0].Detail | Should -Match 'boom'
        (Get-Item -Path $script:key).GetValueNames() | Should -Not -Contain 'V'
    }
    It 'returns Failed when no step makes Verify pass' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }, @{ Name = 'b'; Run = { } }) -Verify { @{ Passed = $false; Detail = 'still broken' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Be 'still broken'
        @($r.Steps | Where-Object Status -eq 'Completed').Count | Should -Be 2
    }
    It 'pauses for a reboot and resumes at the next step' {
        $fix = New-Fix -Steps @(
            @{ Name = 'needs reboot'; Run = { @{ NeedsReboot = $true } } },
            @{ Name = 'after reboot'; Run = { $script:ran.Add('after') } }
        ) -Verify { @{ Passed = ($script:ran -contains 'after'); Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'PendingReboot'
        $r.NextStep | Should -Be 1
        $r2 = Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep 1
        $r2.Status | Should -Be 'Fixed'
    }
    It 'on resume, verifies first and skips steps if already fixed' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { } }, @{ Name = 'b'; Run = { $script:ran.Add('b') } }) -Verify { @{ Passed = $true; Detail = 'ok' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx) -StartStep 1
        $r.Status | Should -Be 'Fixed'
        $script:ran.Count | Should -Be 0
    }
    It 'marks a declined confirmation and skips a step whose When is false' {
        $fix = New-Fix -Steps @(
            @{ Name = 'conditional'; When = { $false }; Run = { $script:ran.Add('c') } },
            @{ Name = 'big one'; Confirm = $true; Run = { $script:ran.Add('big') } }
        ) -Verify { @{ Passed = $false; Detail = 'no' } }
        $ctx = New-Ctx; $ctx.Confirm = { param($m) $false }
        $r = Invoke-Fix -Fix $fix -Context $ctx
        $r.Steps[0].Status | Should -Be 'Skipped'
        $r.Steps[1].Status | Should -Be 'Declined'
        $script:ran.Count | Should -Be 0
    }
    It 'treats a Detect that throws as Failed, never as Fixed' {
        $fix = New-Fix -Detect { throw 'wmi broken' } -Steps @(@{ Name = 'a'; Run = { } }) -Verify { @{ Passed = $true; Detail = '' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Failed'
        $r.Message | Should -Match 'wmi broken'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\FixRunner.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 3: Implement `engine\FixRunner.psm1`**

```powershell
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Snapshot.psm1')
Import-Module (Join-Path $PSScriptRoot 'Session.psm1')

function Invoke-ContextCallback {
    param([hashtable]$Context, [string]$Name, [object[]]$Arguments = @())
    if ($Context.ContainsKey($Name) -and $Context[$Name] -is [scriptblock]) {
        try { & $Context[$Name] @Arguments } catch { }
    }
}

function New-StepRecord {
    param([string]$Name, [string]$Status, [string]$Detail = '', [bool]$RolledBack = $false, [double]$Seconds = 0)
    [pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail; RolledBack = $RolledBack; Seconds = [math]::Round($Seconds, 1) }
}

function Invoke-Fix {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Fix,
        [Parameter(Mandatory)][hashtable]$Context,
        [int]$StartStep = 0
    )
    $result = [pscustomobject]@{
        Id = $Fix.Id; Title = $Fix.Title; Summary = $Fix.Summary
        Status = 'Failed'; Message = ''; NextStep = 0
        Steps = @(); StartedAt = (Get-Date).ToString('o'); FinishedAt = $null
    }
    $steps = New-Object System.Collections.Generic.List[object]
    $finish = {
        param([string]$Status, [string]$Message)
        $result.Status = $Status
        $result.Message = $Message
        $result.Steps = $steps.ToArray()
        $result.FinishedAt = (Get-Date).ToString('o')
        Invoke-ContextCallback $Context 'Log' @(@{ fix = $Fix.Id; event = 'finish'; status = $Status; message = $Message })
        Invoke-ContextCallback $Context 'OnReport'
        $result
    }

    try {
        if ($StartStep -gt 0) {
            $v = & $Fix.Verify $Context
            if ($v.Passed) { return (& $finish 'Fixed' ([string]$v.Detail)) }
        } else {
            $d = & $Fix.Detect $Context
            if (-not $d.Applies) { return (& $finish 'NotNeeded' ([string]$d.Why)) }
        }
        if ($Fix.ContainsKey('Precheck') -and $Fix.Precheck) {
            $p = & $Fix.Precheck $Context
            if (-not $p.Ok) { return (& $finish 'Skipped' ([string]$p.Reason)) }
        }
        if ($Fix.NeedsNet -and -not (& $Context.TestInternet)) {
            return (& $finish 'Skipped' 'No internet connection.')
        }
    } catch {
        return (& $finish 'Failed' "Check failed: $($_.Exception.Message)")
    }

    $lastDetail = 'No step resolved the problem.'
    for ($i = $StartStep; $i -lt $Fix.Steps.Count; $i++) {
        $step = $Fix.Steps[$i]
        $name = [string]$step.Name
        if ($step.ContainsKey('When') -and $step.When) {
            $applies = $false
            try { $applies = [bool](& $step.When $Context) } catch { $applies = $false }
            if (-not $applies) {
                $steps.Add((New-StepRecord $name 'Skipped' 'Not applicable on this PC.'))
                Invoke-ContextCallback $Context 'Log' @(@{ fix = $Fix.Id; step = $name; status = 'Skipped' })
                continue
            }
        }
        if ($step.ContainsKey('Confirm') -and $step.Confirm) {
            $ok = $false
            try { $ok = [bool](& $Context.Confirm "$($Fix.Title): $name") } catch { $ok = $false }
            if (-not $ok) {
                $steps.Add((New-StepRecord $name 'Declined' 'Not approved by technician.'))
                Invoke-ContextCallback $Context 'Log' @(@{ fix = $Fix.Id; step = $name; status = 'Declined' })
                continue
            }
        }

        $manifest = $null
        if ($Fix.ContainsKey('Snapshot') -and $Fix.Snapshot) {
            try {
                $items = @(& $Fix.Snapshot $Context)
                $manifest = New-Snapshot -Directory $Context.SessionDirectory -Name "$($Fix.Id)-$i" -Items $items
            } catch {
                $steps.Add((New-StepRecord $name 'Failed' "Could not save current state, step not run: $($_.Exception.Message)"))
                Invoke-ContextCallback $Context 'Log' @(@{ fix = $Fix.Id; step = $name; status = 'Failed'; detail = 'snapshot failed' })
                continue
            }
        }

        $sw = [Diagnostics.Stopwatch]::StartNew()
        $out = $null
        try {
            $out = & $step.Run $Context
        } catch {
            $err = $_.Exception.Message
            $rolled = $false
            if ($manifest) {
                $rb = Restore-Snapshot -ManifestPath $manifest
                $rolled = $rb.Success
                if (-not $rb.Success) { $err += " | Rollback errors: " + ($rb.Errors -join '; ') }
            }
            $steps.Add((New-StepRecord $name 'Failed' $err $rolled $sw.Elapsed.TotalSeconds))
            Invoke-ContextCallback $Context 'Log' @(@{ fix = $Fix.Id; step = $name; status = 'Failed'; detail = $err; rolledBack = $rolled; seconds = $sw.Elapsed.TotalSeconds })
            Invoke-ContextCallback $Context 'OnReport'
            continue
        }
        $steps.Add((New-StepRecord $name 'Completed' '' $false $sw.Elapsed.TotalSeconds))
        Invoke-ContextCallback $Context 'Log' @(@{ fix = $Fix.Id; step = $name; status = 'Completed'; seconds = $sw.Elapsed.TotalSeconds })

        $needsReboot = $false
        foreach ($o in @($out)) { if ($o -is [hashtable] -and $o['NeedsReboot']) { $needsReboot = $true } }
        if ($needsReboot) {
            $result.NextStep = $i + 1
            return (& $finish 'PendingReboot' "Restart required after: $name")
        }

        try {
            $v = & $Fix.Verify $Context
            $lastDetail = [string]$v.Detail
            if ($v.Passed) { return (& $finish 'Fixed' $lastDetail) }
        } catch {
            $lastDetail = "Verification error: $($_.Exception.Message)"
        }
        Invoke-ContextCallback $Context 'OnReport'
    }
    & $finish 'Failed' $lastDetail
}

Export-ModuleMember -Function Invoke-Fix
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\FixRunner.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add engine/FixRunner.psm1 tests/unit/FixRunner.Tests.ps1 && git commit -m "feat(engine): escalation ladder with verify, per-step rollback, reboot pause"
```

---

### Task 6: Safety.psm1 and Invoke-RepairPlan

**Files:**
- Create: `engine\Safety.psm1`
- Modify: `engine\FixRunner.psm1` (add `Invoke-RepairPlan`, export it)
- Test: `tests\unit\Safety.Tests.ps1`, `tests\unit\RepairPlan.Tests.ps1`

**Interfaces:**
- Consumes: `Invoke-Fix` (Task 5); `Save-RepairSession`, `Register-ResumeTask`, `Unregister-ResumeTask` (Task 3).
- Produces:
  - `Test-SafetyGate -Flags <object> [-OverrideReason <string>] -Plan <hashtable[]>` returns `[pscustomobject]@{ Allowed=[bool]; Reason=[string]; LockedIds=[string[]] }`. `Flags` has `BackupNow` (string[]) and `Bench` (string[]).
    - No flags: allowed, nothing locked.
    - Flags and no override: not allowed, all fixes locked.
    - Flags and an override: allowed, but when `BackupNow` is non-empty every `DiskHeavy` fix is locked.
  - `New-SafetyRestorePoint -Description <string>` returns `[pscustomobject]@{ Created=[bool]; Message=[string] }`. It always restores the `SystemRestorePointCreationFrequency` value it changed.
  - `Invoke-RepairPlan -Session <object> -Plan <hashtable[]> -Context <hashtable> [-LauncherPath <string>] [-LockedIds <string[]>]` returns `[string]` final state (`Completed` | `PendingReboot`).
    - It sets `Session.State`, appends or replaces `Session.Results` per fix, and saves the session after every fix.
    - It skips fixes already `Fixed`/`NotNeeded`/`Skipped`/`Failed` in `Session.Results`, and resumes a `PendingReboot` fix at its `NextStep`.
    - Locked fixes get status `Skipped` with the message `Locked: hardware problem detected.`
    - On `PendingReboot`, it registers the resume task and returns.
    - On completion, it unregisters the resume task and sets `FinishedAt`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Safety.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Safety.psm1') -Force
    $script:plan = @(
        @{ Id = 'WU.Repair'; DiskHeavy = $true },
        @{ Id = 'Net.Reset'; DiskHeavy = $false }
    )
}

Describe 'Test-SafetyGate' {
    It 'allows everything when there are no flags' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @(); Bench = @() }) -Plan $script:plan
        $g.Allowed | Should -BeTrue
        $g.LockedIds.Count | Should -Be 0
    }
    It 'blocks everything when flagged and no override is given' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @('SMART failing'); Bench = @() }) -Plan $script:plan
        $g.Allowed | Should -BeFalse
        $g.LockedIds | Should -Be @('WU.Repair', 'Net.Reset')
    }
    It 'with override, still locks disk-heavy fixes when the disk is failing' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @('SMART failing'); Bench = @() }) -OverrideReason 'customer approved, backup done' -Plan $script:plan
        $g.Allowed | Should -BeTrue
        $g.LockedIds | Should -Be @('WU.Repair')
    }
    It 'with override on a bench flag only, locks nothing' {
        $g = Test-SafetyGate -Flags ([pscustomobject]@{ BackupNow = @(); Bench = @('WHEA') }) -OverrideReason 'reason' -Plan $script:plan
        $g.LockedIds.Count | Should -Be 0
    }
}

Describe 'New-SafetyRestorePoint' {
    It 'reports failure and restores the frequency setting' {
        Mock Enable-ComputerRestore -ModuleName Safety { }
        Mock Get-ItemProperty -ModuleName Safety { $null }
        Mock New-ItemProperty -ModuleName Safety { }
        Mock Remove-ItemProperty -ModuleName Safety { }
        Mock Checkpoint-Computer -ModuleName Safety { throw 'System Protection is off' }
        $r = New-SafetyRestorePoint -Description 'test'
        $r.Created | Should -BeFalse
        $r.Message | Should -Match 'System Protection'
        Should -Invoke Remove-ItemProperty -ModuleName Safety -Times 1
    }
    It 'reports success' {
        Mock Enable-ComputerRestore -ModuleName Safety { }
        Mock Get-ItemProperty -ModuleName Safety { [pscustomobject]@{ SystemRestorePointCreationFrequency = 1440 } }
        Mock New-ItemProperty -ModuleName Safety { }
        Mock Checkpoint-Computer -ModuleName Safety { }
        (New-SafetyRestorePoint -Description 'test').Created | Should -BeTrue
        Should -Invoke New-ItemProperty -ModuleName Safety -ParameterFilter { $Value -eq 1440 }
    }
}
```

`tests\unit\RepairPlan.Tests.ps1`:

```powershell
BeforeAll {
    foreach ($m in 'Common', 'Snapshot', 'Session', 'FixLibrary', 'FixRunner') {
        Import-Module (Join-Path $PSScriptRoot "..\..\engine\$m.psm1") -Force
    }
    function New-PlanFix([string]$Id, [scriptblock]$Run, [scriptblock]$Verify, [bool]$DiskHeavy = $false) {
        Test-FixDefinition @{
            Id = $Id; Title = $Id; Summary = 's'; Area = 'A'; Risk = 'Low'; DiskHeavy = $DiskHeavy
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'only'; Run = $Run }); Verify = $Verify
        }
    }
    function New-PlanCtx($Session) {
        $script:reportCalls = 0
        @{
            SessionDirectory = $Session.Directory; TestInternet = { $true }; Confirm = { $true }
            Log = { param($r) }; OnReport = { $script:reportCalls++ }; ToolsDir = $TestDrive; Findings = @()
        }
    }
}

Describe 'Invoke-RepairPlan' {
    It 'runs all fixes, saves results and completes' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'plan'
        $plan = @((New-PlanFix 'A.One' { } { @{ Passed = $true; Detail = 'ok' } }), (New-PlanFix 'B.Two' { } { @{ Passed = $false; Detail = 'nope' } }))
        $state = Invoke-RepairPlan -Session $s -Plan $plan -Context (New-PlanCtx $s)
        $state | Should -Be 'Completed'
        $saved = Read-RepairSession -Directory $s.Directory
        $saved.State | Should -Be 'Completed'
        (@($saved.Results) | Where-Object Id -eq 'A.One').Status | Should -Be 'Fixed'
        (@($saved.Results) | Where-Object Id -eq 'B.Two').Status | Should -Be 'Failed'
        $script:reportCalls | Should -BeGreaterThan 1
    }
    It 'marks locked fixes as Skipped without running them' {
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'locked'
        $script:heavyRan = $false
        $plan = @(New-PlanFix 'WU.Repair' { $script:heavyRan = $true } { @{ Passed = $true; Detail = '' } } $true)
        Invoke-RepairPlan -Session $s -Plan $plan -Context (New-PlanCtx $s) -LockedIds @('WU.Repair') | Out-Null
        $script:heavyRan | Should -BeFalse
        @($s.Results)[0].Status | Should -Be 'Skipped'
        @($s.Results)[0].Message | Should -Match 'Locked'
    }
    It 'stops for reboot, registers resume, then resumes only the unfinished fix' {
        Mock Register-ResumeTask -ModuleName FixRunner { }
        Mock Unregister-ResumeTask -ModuleName FixRunner { }
        $s = New-RepairSession -OutputRoot $TestDrive -Ticket 'reboot'
        $script:count = 0
        $rebootFix = Test-FixDefinition @{
            Id = 'R.Boot'; Title = 'R'; Summary = 's'; Area = 'A'; Risk = 'Low'
            Detect = { @{ Applies = $true; Why = '' } }
            Steps = @(@{ Name = 'first'; Run = { @{ NeedsReboot = $true } } }, @{ Name = 'second'; Run = { $script:count++ } })
            Verify = { @{ Passed = ($script:count -gt 0); Detail = '' } }
        }
        $first = New-PlanFix 'A.First' { } { @{ Passed = $true; Detail = '' } }
        $state = Invoke-RepairPlan -Session $s -Plan @($first, $rebootFix) -Context (New-PlanCtx $s) -LauncherPath 'X:\RepairKit-Console.ps1'
        $state | Should -Be 'PendingReboot'
        Should -Invoke Register-ResumeTask -ModuleName FixRunner -Times 1
        $resumed = Read-RepairSession -Directory $s.Directory
        $state2 = Invoke-RepairPlan -Session $resumed -Plan @($first, $rebootFix) -Context (New-PlanCtx $resumed)
        $state2 | Should -Be 'Completed'
        (@($resumed.Results) | Where-Object Id -eq 'R.Boot').Status | Should -Be 'Fixed'
        @($resumed.Results).Count | Should -Be 2
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Safety.Tests.ps1, tests\unit\RepairPlan.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 3: Implement `engine\Safety.psm1`**

```powershell
Set-StrictMode -Version 2.0

function Test-SafetyGate {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Flags, [string]$OverrideReason, [Parameter(Mandatory)][hashtable[]]$Plan)
    $backup = @($Flags.BackupNow | Where-Object { $_ })
    $bench = @($Flags.Bench | Where-Object { $_ })
    if ($backup.Count -eq 0 -and $bench.Count -eq 0) {
        return [pscustomobject]@{ Allowed = $true; Reason = ''; LockedIds = @() }
    }
    $reason = (@($backup) + @($bench)) -join ' '
    if (-not $OverrideReason) {
        return [pscustomobject]@{ Allowed = $false; Reason = "Hardware problem detected: $reason"; LockedIds = @($Plan | ForEach-Object { $_.Id }) }
    }
    $locked = @()
    if ($backup.Count -gt 0) { $locked = @($Plan | Where-Object { $_.DiskHeavy } | ForEach-Object { $_.Id }) }
    [pscustomobject]@{ Allowed = $true; Reason = "Override: $OverrideReason"; LockedIds = $locked }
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
        New-ItemProperty -LiteralPath $key -Name $name -Value 0 -PropertyType DWord -Force | Out-Null
        Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        [pscustomobject]@{ Created = $true; Message = "Restore point created: $Description" }
    } catch {
        [pscustomobject]@{ Created = $false; Message = $_.Exception.Message }
    } finally {
        if ($null -eq $old) {
            Remove-ItemProperty -LiteralPath $key -Name $name -ErrorAction SilentlyContinue
        } else {
            New-ItemProperty -LiteralPath $key -Name $name -Value $old -PropertyType DWord -Force | Out-Null
        }
    }
}

Export-ModuleMember -Function Test-SafetyGate, New-SafetyRestorePoint
```

- [ ] **Step 4: Add `Invoke-RepairPlan` to `engine\FixRunner.psm1`**

Insert before the `Export-ModuleMember` line, then change that line to export both functions:

```powershell
function Set-SessionResult {
    param($Session, $Result)
    $others = @($Session.Results | Where-Object { $_ -and $_.Id -ne $Result.Id })
    $Session.Results = @($others) + @($Result)
}

function Invoke-RepairPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][hashtable[]]$Plan,
        [Parameter(Mandatory)][hashtable]$Context,
        [string]$LauncherPath,
        [string[]]$LockedIds = @()
    )
    $Session.Plan = @($Plan | ForEach-Object { $_.Id })
    $Session.State = 'Running'
    Save-RepairSession -Session $Session
    $final = @('Fixed', 'NotNeeded', 'Skipped', 'Failed')
    foreach ($fix in $Plan) {
        $previous = @($Session.Results | Where-Object { $_ -and $_.Id -eq $fix.Id }) | Select-Object -First 1
        if ($previous -and $previous.Status -in $final) { continue }
        if ($LockedIds -contains $fix.Id) {
            $locked = [pscustomobject]@{
                Id = $fix.Id; Title = $fix.Title; Summary = $fix.Summary; Status = 'Skipped'
                Message = 'Locked: hardware problem detected.'; NextStep = 0; Steps = @()
                StartedAt = (Get-Date).ToString('o'); FinishedAt = (Get-Date).ToString('o')
            }
            Set-SessionResult $Session $locked
            Save-RepairSession -Session $Session
            continue
        }
        $start = 0
        if ($previous -and $previous.Status -eq 'PendingReboot') { $start = [int]$previous.NextStep }
        $result = Invoke-Fix -Fix $fix -Context $Context -StartStep $start
        if ($previous -and $previous.Status -eq 'PendingReboot') {
            $result.Steps = @($previous.Steps) + @($result.Steps)
        }
        Set-SessionResult $Session $result
        Save-RepairSession -Session $Session
        if ($result.Status -eq 'PendingReboot') {
            $Session.State = 'PendingReboot'
            Save-RepairSession -Session $Session
            if ($LauncherPath) { Register-ResumeTask -Session $Session -LauncherPath $LauncherPath }
            return 'PendingReboot'
        }
    }
    $Session.State = 'Completed'
    $Session.FinishedAt = (Get-Date).ToString('o')
    Save-RepairSession -Session $Session
    Unregister-ResumeTask
    'Completed'
}

Export-ModuleMember -Function Invoke-Fix, Invoke-RepairPlan
```

(Remove the old `Export-ModuleMember -Function Invoke-Fix` line.)

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit -Output Detailed"`
Expected: all PASS (including the earlier tasks).

- [ ] **Step 6: Commit**

```bash
git add engine/Safety.psm1 engine/FixRunner.psm1 tests/unit/Safety.Tests.ps1 tests/unit/RepairPlan.Tests.ps1 && git commit -m "feat(engine): safety gate, restore point, plan runner with reboot resume"
```

---

### Task 7: CustomerReport.psm1 and labor-times.json

**Files:**
- Create: `engine\CustomerReport.psm1`, `labor-times.json`
- Test: `tests\unit\CustomerReport.Tests.ps1`

**Interfaces:**
- Consumes: the session object (Task 3) and its `Results` (Task 5 shape).
- Produces:
  - `Read-LaborTable -Path <string>` returns an object with `chargeFailedAttempts`, `scan` and `fixes`.
  - `Get-FixLaborMinutes -Result <object> -LaborTable <object>` returns `[int]`: the sum of the step minutes for steps with `Status` `Completed` (plus `Failed` when `chargeFailedAttempts`). It uses the step-name minutes, else the fix `default`, else 0.
  - `Format-Labor -Minutes <int>` returns e.g. `45 min`, `1 h`, `1 h 5 min`.
  - `Write-CustomerReport -Session <object> -LaborTable <object> -Folder <string> [-Final]` returns `[string]` the HTML path. It sets `Session.CustomerReportPath` on the first call and reuses that file name afterwards. It writes the `.html` and a `.txt` next to it.

- [ ] **Step 1: Write `labor-times.json`**

```json
{
  "chargeFailedAttempts": false,
  "scan": { "Quick": 30, "Full": 60, "None": 0 },
  "fixes": {
    "Power.FastStartup": { "Disable Fast Startup": 10 },
    "Print.Spooler": { "Restart print spooler and clear stuck jobs": 20 }
  }
}
```

- [ ] **Step 2: Write the failing tests**

`tests\unit\CustomerReport.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    function New-Labor([bool]$ChargeFailed = $false) {
        [pscustomobject]@{
            chargeFailedAttempts = $ChargeFailed
            scan = [pscustomobject]@{ Quick = 30; Full = 60; None = 0 }
            fixes = [pscustomobject]@{
                'WU.Repair' = [pscustomobject]@{ 'Reset update cache' = 15; 'DISM RestoreHealth (online)' = 30 }
                'Net.Reset' = [pscustomobject]@{ default = 20 }
            }
        }
    }
    function New-ReportSession {
        [pscustomobject]@{
            Ticket = 'T-42'; Computer = 'DESK1'; ComputerModel = 'Dell OptiPlex 3060'
            StartedAt = '2026-12-16T10:00:00'; State = 'Completed'; ScanType = 'Full'
            Attention = @('Hard drive shows early signs of failure; replacement recommended.')
            CustomerReportPath = $null
            Results = @(
                [pscustomobject]@{ Id = 'WU.Repair'; Title = 'Repair Windows Update'; Summary = 'Repaired <Windows> update components.'; Status = 'Fixed'; Message = ''
                    Steps = @([pscustomobject]@{ Name = 'Reset update cache'; Status = 'Completed' }, [pscustomobject]@{ Name = 'DISM RestoreHealth (online)'; Status = 'Completed' }) },
                [pscustomobject]@{ Id = 'Net.Reset'; Title = 'Reset network'; Summary = 'Reset network settings.'; Status = 'Failed'; Message = 'still offline'
                    Steps = @([pscustomobject]@{ Name = 'Flush DNS'; Status = 'Failed' }) },
                [pscustomobject]@{ Id = 'Print.Spooler'; Title = 'Printing'; Summary = 'Restarted printing.'; Status = 'NotNeeded'; Message = 'fine'; Steps = @() }
            )
        }
    }
}

Describe 'Labor calculation' {
    It 'sums completed steps only by default' {
        $s = New-ReportSession
        Get-FixLaborMinutes -Result $s.Results[0] -LaborTable (New-Labor) | Should -Be 45
        Get-FixLaborMinutes -Result $s.Results[1] -LaborTable (New-Labor) | Should -Be 0
    }
    It 'charges failed attempts when the shop setting is on, using the fix default' {
        Get-FixLaborMinutes -Result (New-ReportSession).Results[1] -LaborTable (New-Labor $true) | Should -Be 20
    }
    It 'formats minutes' {
        Format-Labor 45 | Should -Be '45 min'
        Format-Labor 60 | Should -Be '1 h'
        Format-Labor 65 | Should -Be '1 h 5 min'
        Format-Labor 0 | Should -Be '0 min'
    }
}

Describe 'Write-CustomerReport' {
    It 'writes html and txt with labor per service and total labor' {
        $s = New-ReportSession
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $html | Should -Match 'PC Service Report - \d{4}-\d{2}-\d{2} \d{4}\.html$'
        $content = Get-Content -LiteralPath $html -Raw
        $content | Should -Match 'Labor'
        $content | Should -Match 'Total labor: 1 h 45 min'
        $content | Should -Match 'Full diagnostic scan'
        $content | Should -Match 'Hard drive shows early signs'
        $content | Should -Match '&lt;Windows&gt;'
        Test-Path ([System.IO.Path]::ChangeExtension($html, '.txt')) | Should -BeTrue
    }
    It 'never mentions how the work was performed or actual run time' {
        $s = New-ReportSession
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $all = (Get-Content -LiteralPath $html -Raw) + (Get-Content -LiteralPath ([System.IO.Path]::ChangeExtension($html, '.txt')) -Raw)
        $all | Should -Not -Match '(?i)automat|repairkit|claude|\bAI\b|script|robot|software tool|elapsed|seconds'
    }
    It 'keeps the same file name across rewrites' {
        $s = New-ReportSession
        $first = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        Start-Sleep -Seconds 1
        $second = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive -Final
        $second | Should -Be $first
    }
    It 'shows in-progress wording before the final write' {
        $s = New-ReportSession; $s.State = 'Running'
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder $TestDrive
        Get-Content -LiteralPath $html -Raw | Should -Match 'Service in progress'
    }
}
```

- [ ] **Step 3: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\CustomerReport.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 4: Implement `engine\CustomerReport.psm1`**

```powershell
Set-StrictMode -Version 2.0

function Read-LaborTable {
    param([Parameter(Mandatory)][string]$Path)
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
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
    $table = Get-PropValue $LaborTable.fixes $Result.Id
    $total = 0
    foreach ($step in @($Result.Steps | Where-Object { $_ })) {
        $charge = ($step.Status -eq 'Completed') -or ($step.Status -eq 'Failed' -and $LaborTable.chargeFailedAttempts)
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
        'Skipped' { "Not performed - $($Result.Message)" }
        'PendingReboot' { 'In progress - restart required' }
        default { 'Could not be completed - see recommendations below' }
    }
}

function Write-CustomerReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)]$LaborTable,
        [Parameter(Mandatory)][string]$Folder,
        [switch]$Final
    )
    if (-not $Session.CustomerReportPath -or (Split-Path $Session.CustomerReportPath -Parent) -ne $Folder) {
        $Session.CustomerReportPath = Join-Path $Folder ("PC Service Report - {0}.html" -f (Get-Date -Format 'yyyy-MM-dd HHmm'))
    }
    $htmlPath = $Session.CustomerReportPath
    $txtPath = [System.IO.Path]::ChangeExtension($htmlPath, '.txt')
    $enc = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }

    $rows = New-Object System.Collections.Generic.List[object]
    $scanType = [string]$Session.ScanType
    if ($scanType -and $scanType -ne 'None') {
        $scanMin = [int](Get-PropValue $LaborTable.scan $scanType)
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
    if ($attention.Count -gt 0) {
        [void]$txt.AppendLine('')
        [void]$txt.AppendLine('Recommendations:')
        foreach ($a in $attention) { [void]$txt.AppendLine(" - $a") }
    }

    $utf8 = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($htmlPath, $sb.ToString(), $utf8)
    [System.IO.File]::WriteAllText($txtPath, $txt.ToString(), $utf8)
    $htmlPath
}

Export-ModuleMember -Function Read-LaborTable, Get-FixLaborMinutes, Format-Labor, Write-CustomerReport
```

- [ ] **Step 5: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\CustomerReport.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 6: Commit**

```bash
git add engine/CustomerReport.psm1 labor-times.json tests/unit/CustomerReport.Tests.ps1 && git commit -m "feat(report): customer service report with standard labor times"
```

---

### Task 8: Analyzer emits findings.json (finding keys + flags)

**Files:**
- Modify: `engine\Analyze-RepairDiagnostics.ps1`
- Create: `tests\fixtures\pkg-shutdown-hang\collection-metadata.json`, `tests\fixtures\pkg-shutdown-hang\events\high-signal-system-events.json`
- Test: `tests\unit\Analyzer.Tests.ps1`

**Interfaces:**
- Produces: `<OutputPath without .md>.findings.json` with the shape:
  `{ "topCause": string, "confidence": string, "flags": { "BackupNow": [string], "Bench": [string] }, "findings": [ { "Key": string, "Cause": string, "Score": int, "Text": string } ] }`.
  The `-PassThru` object gains `FindingsPath`. Finding `Key` values are the analyzer's existing group keys (e.g. `kp41-shutdown-hang`, `wu-KB5135566`, `dism-corrupt`, `tdr`, `stor-disk-7`).

- [ ] **Step 1: Write the fixture package**

`tests\fixtures\pkg-shutdown-hang\collection-metadata.json`:

```json
{"collectedAt":"2026-12-16T12:00:00-05:00","isAdministrator":true,"daysBack":30,"runHealthChecks":false,"fastStartupEnabled":true}
```

`tests\fixtures\pkg-shutdown-hang\events\high-signal-system-events.json`:

```json
[
 {"TimeCreated":"2026-11-20T09:00:00-05:00","Id":6005,"Level":4,"ProviderName":"EventLog","Message":"The Event log service was started."},
 {"TimeCreated":"2026-11-25T15:55:03-05:00","Id":1074,"Level":4,"ProviderName":"User32","Message":"initiated the power off"},
 {"TimeCreated":"2026-12-02T10:15:39-05:00","Id":41,"Level":1,"ProviderName":"Microsoft-Windows-Kernel-Power","Message":"rebooted without cleanly shutting down","EventData":{"BugcheckCode":"0","PowerButtonTimestamp":"0"}}
]
```

- [ ] **Step 2: Write the failing test**

`tests\unit\Analyzer.Tests.ps1`:

```powershell
Describe 'Analyzer findings.json' {
    It 'emits finding keys and flags for the fix engine' {
        $out = Join-Path $TestDrive 'report.md'
        $analyzer = Join-Path $PSScriptRoot '..\..\engine\Analyze-RepairDiagnostics.ps1'
        $res = & $analyzer -Path (Join-Path $PSScriptRoot '..\fixtures\pkg-shutdown-hang') -OutputPath $out -PassThru 6>$null
        $res.FindingsPath | Should -Be (Join-Path $TestDrive 'report.findings.json')
        $f = Get-Content -LiteralPath $res.FindingsPath -Raw | ConvertFrom-Json
        @($f.findings | ForEach-Object { $_.Key }) | Should -Contain 'kp41-shutdown-hang'
        @($f.flags.BackupNow).Count | Should -Be 0
        $f.confidence | Should -Not -BeNullOrEmpty
    }
}
```

- [ ] **Step 3: Run the test and confirm it fails**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Analyzer.Tests.ps1 -Output Detailed"`
Expected: FAIL (`FindingsPath` is null).

- [ ] **Step 4: Modify the analyzer**

4a. In the aggregate block, add the key to each group object. Find:

```powershell
    [pscustomobject]@{
        Cause = $items[0].Cause
        Score = [int][math]::Round($base * $mult * $recency)
```

and replace it with:

```powershell
    [pscustomobject]@{
        Key = $items[0].Key
        Cause = $items[0].Cause
        Score = [int][math]::Round($base * $mult * $recency)
```

4b. After the line `$HtmlPath = [System.IO.Path]::ChangeExtension($OutputPath, ".html")`, add:

```powershell
$FindingsPath = [System.IO.Path]::ChangeExtension($OutputPath, ".findings.json")
```

4c. Immediately before the `# Markdown report` section header comment block, add:

```powershell
$findingsDoc = [ordered]@{
    topCause = $topLabel
    confidence = $confidence
    flags = [ordered]@{ BackupNow = @($script:Flags.BackupNow); Bench = @($script:Flags.Bench) }
    findings = @($groups | Sort-Object Score -Descending | ForEach-Object {
        [ordered]@{ Key = [string]$_.Key; Cause = $_.Cause; Score = $_.Score; Text = [string]$_.Text }
    })
}
ConvertTo-Json -InputObject $findingsDoc -Depth 5 | Set-Content -LiteralPath $FindingsPath -Encoding UTF8
```

4d. In the `-PassThru` object at the end, add the property `FindingsPath = $FindingsPath` after `HtmlPath = $HtmlPath`.

- [ ] **Step 5: Run the analyzer tests plus the earlier known-answer scenarios**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Analyzer.Tests.ps1 -Output Detailed"`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add engine/Analyze-RepairDiagnostics.ps1 tests/unit/Analyzer.Tests.ps1 tests/fixtures/pkg-shutdown-hang && git commit -m "feat(analyzer): emit findings.json with finding keys and safety flags"
```

---

### Task 9: Fix: Power.FastStartup

**Files:**
- Create: `fixes\Power.FastStartup.ps1`
- Test: `tests\unit\Fix.Power.FastStartup.Tests.ps1`

**Interfaces:**
- Consumes: the fix contract (Task 4).
- Produces: the fix `Power.FastStartup`. Its trigger is `^kp41-shutdown-hang$`. Its single step is named exactly `Disable Fast Startup`, which matches the `labor-times.json` key.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Fix.Power.FastStartup.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Power.FastStartup.ps1'))
}
Describe 'Power.FastStartup' {
    It 'applies when Fast Startup is on' {
        Mock Get-ItemProperty { [pscustomobject]@{ HiberbootEnabled = 1 } }
        (& $script:fix.Detect @{}).Applies | Should -BeTrue
    }
    It 'does not apply when Fast Startup is already off' {
        Mock Get-ItemProperty { [pscustomobject]@{ HiberbootEnabled = 0 } }
        (& $script:fix.Detect @{}).Applies | Should -BeFalse
    }
    It 'sets HiberbootEnabled to 0' {
        Mock Set-ItemProperty { }
        & $script:fix.Steps[0].Run @{}
        Should -Invoke Set-ItemProperty -Times 1 -ParameterFilter { $Name -eq 'HiberbootEnabled' -and $Value -eq 0 }
    }
    It 'verifies by reading the value back' {
        Mock Get-ItemProperty { [pscustomobject]@{ HiberbootEnabled = 0 } }
        (& $script:fix.Verify @{}).Passed | Should -BeTrue
    }
    It 'snapshots the registry value it changes' {
        $items = @(& $script:fix.Snapshot @{})
        $items[0].Type | Should -Be 'Registry'
        $items[0].Value | Should -Be 'HiberbootEnabled'
    }
    It 'is triggered by an unfinished shutdown finding' {
        'kp41-shutdown-hang' -match $script:fix.Triggers[0] | Should -BeTrue
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Fix.Power.FastStartup.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 3: Implement `fixes\Power.FastStartup.ps1`**

```powershell
@{
    Id = 'Power.FastStartup'
    Title = 'Turn off Fast Startup'
    Summary = 'Changed shutdown to a full, clean shutdown to stop incomplete shutdowns.'
    Area = 'Slow PC / startup / disk'
    Risk = 'Low'
    MaxMinutes = 1
    Triggers = @('^kp41-shutdown-hang$')
    Detect = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
        if ($v -eq 1) { @{ Applies = $true; Why = 'Fast Startup is turned on.' } }
        else { @{ Applies = $false; Why = 'Fast Startup is already off.' } }
    }
    Snapshot = { param($Ctx)
        @(@{ Type = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'; Value = 'HiberbootEnabled' })
    }
    Steps = @(
        @{ Name = 'Disable Fast Startup'; Run = { param($Ctx)
            Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -Value 0 -Type DWord -ErrorAction Stop
        } }
    )
    Verify = { param($Ctx)
        $v = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
        @{ Passed = ($v -eq 0); Detail = "HiberbootEnabled is $v." }
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Fix.Power.FastStartup.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add fixes/Power.FastStartup.ps1 tests/unit/Fix.Power.FastStartup.Tests.ps1 && git commit -m "feat(fixes): Power.FastStartup"
```

---

### Task 10: Fix: Print.Spooler

**Files:**
- Create: `fixes\Print.Spooler.ps1`
- Test: `tests\unit\Fix.Print.Spooler.Tests.ps1`

**Interfaces:**
- Consumes: `Invoke-Tool` (Task 1) and the fix contract (Task 4).
- Produces: the fix `Print.Spooler`. Its single step is named exactly `Restart print spooler and clear stuck jobs`, which matches the `labor-times.json` key. Spool files count as stuck when they are older than 10 minutes.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Fix.Print.Spooler.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Print.Spooler.ps1'))
    $script:spool = Join-Path $TestDrive 'PRINTERS'
    New-Item -ItemType Directory -Path $script:spool -Force | Out-Null
}
BeforeEach {
    Get-ChildItem $script:spool | Remove-Item -Force
    Mock Get-ItemProperty { [pscustomobject]@{ DefaultSpoolDirectory = $script:spool } } -ParameterFilter { $Path -like '*Control\Print\Printers*' }
}
Describe 'Print.Spooler' {
    It 'does not apply when the spooler is healthy and the queue is clear' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        (& $script:fix.Detect @{}).Applies | Should -BeFalse
    }
    It 'applies when the spooler is stopped' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Stopped'; StartType = 'Automatic' } }
        (& $script:fix.Detect @{}).Applies | Should -BeTrue
    }
    It 'applies when print jobs are stuck' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        $f = New-Item -ItemType File -Path (Join-Path $script:spool '00012.SPL')
        $f.LastWriteTime = (Get-Date).AddHours(-1)
        (& $script:fix.Detect @{}).Applies | Should -BeTrue
    }
    It 'does not apply when the spooler service does not exist' {
        Mock Get-Service { $null }
        (& $script:fix.Detect @{}).Applies | Should -BeFalse
    }
    It 'stops, clears only spool files, sets automatic start and starts' {
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Invoke-Tool { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        New-Item -ItemType File -Path (Join-Path $script:spool '1.SPL') | Out-Null
        New-Item -ItemType File -Path (Join-Path $script:spool '1.SHD') | Out-Null
        New-Item -ItemType File -Path (Join-Path $script:spool 'keep.txt') | Out-Null
        & $script:fix.Steps[0].Run @{}
        (Get-ChildItem $script:spool).Name | Should -Be @('keep.txt')
        Should -Invoke Invoke-Tool -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq 'config Spooler start= auto' }
        Should -Invoke Start-Service -Times 1
    }
    It 'throws when sc.exe fails so the engine rolls back' {
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Invoke-Tool { [pscustomobject]@{ ExitCode = 5; Output = 'Access is denied.'; TimedOut = $false } }
        { & $script:fix.Steps[0].Run @{} } | Should -Throw '*Access is denied*'
    }
    It 'verifies running, automatic and empty queue' {
        Mock Get-Service { [pscustomobject]@{ Name = 'Spooler'; Status = 'Running'; StartType = 'Automatic' } }
        (& $script:fix.Verify @{}).Passed | Should -BeTrue
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Fix.Print.Spooler.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 3: Implement `fixes\Print.Spooler.ps1`**

```powershell
@{
    Id = 'Print.Spooler'
    Title = 'Repair printing'
    Summary = 'Restarted the print service and cleared stuck print jobs.'
    Area = 'Malware / drivers / printing'
    Risk = 'Low'
    MaxMinutes = 5
    Triggers = @('^scm-.*Print Spooler', '^print-')
    Detect = { param($Ctx)
        $svc = Get-Service -Name 'Spooler' -ErrorAction SilentlyContinue
        if (-not $svc) { return @{ Applies = $false; Why = 'The Print Spooler service is not present.' } }
        $dir = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue).DefaultSpoolDirectory
        if (-not $dir) { $dir = Join-Path $env:SystemRoot 'System32\spool\PRINTERS' }
        $stuck = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.SPL', '.SHD' -and $_.LastWriteTime -lt (Get-Date).AddMinutes(-10) })
        $reasons = @()
        if ([string]$svc.Status -ne 'Running') { $reasons += "Print Spooler is $($svc.Status)." }
        if ([string]$svc.StartType -eq 'Disabled') { $reasons += 'Print Spooler is disabled.' }
        if ($stuck.Count -gt 0) { $reasons += "$($stuck.Count) stuck print job file(s)." }
        if ($reasons.Count -gt 0) { @{ Applies = $true; Why = ($reasons -join ' ') } }
        else { @{ Applies = $false; Why = 'Printing service is healthy.' } }
    }
    Snapshot = { param($Ctx) @(@{ Type = 'Service'; Name = 'Spooler' }) }
    Steps = @(
        @{ Name = 'Restart print spooler and clear stuck jobs'; Run = { param($Ctx)
            Stop-Service -Name 'Spooler' -Force -ErrorAction Stop
            $dir = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue).DefaultSpoolDirectory
            if (-not $dir) { $dir = Join-Path $env:SystemRoot 'System32\spool\PRINTERS' }
            Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -in '.SPL', '.SHD' } |
                Remove-Item -Force -ErrorAction Stop
            $r = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'config', 'Spooler', 'start=', 'auto' -TimeoutSec 60
            if ($r.ExitCode -ne 0) { throw "sc config Spooler failed ($($r.ExitCode)): $($r.Output)" }
            Start-Service -Name 'Spooler' -ErrorAction Stop
        } }
    )
    Verify = { param($Ctx)
        $svc = Get-Service -Name 'Spooler' -ErrorAction SilentlyContinue
        $dir = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue).DefaultSpoolDirectory
        if (-not $dir) { $dir = Join-Path $env:SystemRoot 'System32\spool\PRINTERS' }
        $stuck = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.SPL', '.SHD' -and $_.LastWriteTime -lt (Get-Date).AddMinutes(-10) })
        $ok = $svc -and [string]$svc.Status -eq 'Running' -and [string]$svc.StartType -eq 'Automatic' -and $stuck.Count -eq 0
        @{ Passed = [bool]$ok; Detail = "Spooler $($svc.Status) / $($svc.StartType), stuck files: $($stuck.Count)." }
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Fix.Print.Spooler.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add fixes/Print.Spooler.ps1 tests/unit/Fix.Print.Spooler.Tests.ps1 && git commit -m "feat(fixes): Print.Spooler"
```

---

### Task 11: Console runner, RepairKit.cmd, end-to-end test

**Files:**
- Create: `RepairKit-Console.ps1`, `RepairKit.cmd`
- Test: `tests\unit\Console.Tests.ps1`
- Modify: `README.md` (add a "RepairKit (repair)" section)

**Interfaces:**
- Consumes: everything above.
- Produces: `RepairKit-Console.ps1`, which takes these parameters:
  - `-Ticket <string>`
  - `-Scan Quick|Full|None` (default `Quick`)
  - `-Fix <string[]>`
  - `-Yes`
  - `-OverrideReason <string>`
  - `-Resume <sessionDir>`
  - `-ListFixes`
  - `-SkipRestorePoint`
  - `-NoAdminCheck` (tests only)
  - `-FixesPath <string>`
  - `-OutputRoot <string>`
  - `-ReportFolder <string>`
  - `-LaborTimesPath <string>`

  Exit codes: `0` completed, `3` pending reboot, `2` blocked by the safety gate, `1` error.

- [ ] **Step 1: Write the failing end-to-end test**

`tests\unit\Console.Tests.ps1`:

```powershell
Describe 'RepairKit-Console end to end' {
    BeforeAll {
        Remove-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Recurse -Force -ErrorAction SilentlyContinue
        $script:root = Join-Path $PSScriptRoot '..\..'
    }
    AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

    It 'runs an approved fix, writes the session and the customer report' {
        $out = Join-Path $TestDrive 'out'; $reports = Join-Path $TestDrive 'Downloads'
        New-Item -ItemType Directory $reports | Out-Null
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $fixtures = Join-Path $PSScriptRoot '..\fixtures\fixes'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -Ticket 'E2E' -Scan None -Fix 'Test.One' -Yes -SkipRestorePoint -NoAdminCheck -FixesPath $fixtures -OutputRoot $out -ReportFolder $reports | Out-Null
        $LASTEXITCODE | Should -Be 0
        $sessionDir = (Get-ChildItem $out -Directory | Select-Object -First 1).FullName
        $session = Get-Content (Join-Path $sessionDir 'session.json') -Raw | ConvertFrom-Json
        $session.State | Should -Be 'Completed'
        @($session.Results)[0].Status | Should -Be 'Fixed'
        $html = Get-ChildItem $reports -Filter 'PC Service Report - *.html' | Select-Object -First 1
        $html | Should -Not -BeNullOrEmpty
        $text = Get-Content $html.FullName -Raw
        $text | Should -Match 'Test fix one'
        $text | Should -Match 'Service completed'
        $text | Should -Match 'Total labor'
        Test-Path (Join-Path $sessionDir 'actions.jsonl') | Should -BeTrue
    }

    It 'lists fixes without admin rights' {
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -ListFixes -FixesPath (Join-Path $PSScriptRoot '..\fixtures\fixes')
        ($output -join "`n") | Should -Match 'Test.One'
    }
}
```

- [ ] **Step 2: Run the test and confirm it fails**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit\Console.Tests.ps1 -Output Detailed"`
Expected: FAIL (script not found).

- [ ] **Step 3: Implement `RepairKit-Console.ps1`**

```powershell
<#
.SYNOPSIS
    RepairKit console runner: scan, approve fixes, repair, verify, customer report.
    The GUI (Plan 3) replaces this for techs. This stays for scripted use and tests.
#>
[CmdletBinding()]
param(
    [string]$Ticket,
    [ValidateSet('Quick', 'Full', 'None')][string]$Scan = 'Quick',
    [string[]]$Fix = @(),
    [switch]$Yes,
    [string]$OverrideReason,
    [string]$Resume,
    [switch]$ListFixes,
    [switch]$SkipRestorePoint,
    [switch]$NoAdminCheck,
    [string]$FixesPath,
    [string]$OutputRoot,
    [string]$ReportFolder,
    [string]$LaborTimesPath
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $PSCommandPath
foreach ($m in 'Common', 'Snapshot', 'Session', 'FixLibrary', 'FixRunner', 'Safety', 'CustomerReport') {
    Import-Module (Join-Path $here "engine\$m.psm1") -Force -Global
}
if (-not $FixesPath) { $FixesPath = Join-Path $here 'fixes' }
if (-not $OutputRoot) { $OutputRoot = Join-Path $here 'output' }
if (-not $LaborTimesPath) { $LaborTimesPath = Join-Path $here 'labor-times.json' }

$library = @(Get-FixLibrary -Path $FixesPath)

if ($ListFixes) {
    $library | ForEach-Object { [pscustomobject]@{ Id = $_.Id; Risk = $_.Risk; Area = $_.Area; Title = $_.Title } } | Format-Table -AutoSize | Out-String -Width 200 | Write-Output
    exit 0
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $NoAdminCheck) {
    Write-Host 'RepairKit must run as Administrator. Use RepairKit.cmd.' -ForegroundColor Red
    exit 1
}

function Confirm-Tech {
    param([string]$Message)
    if ($Yes) { return $true }
    $a = Read-Host "$Message [Y/n]"
    return ($a -eq '' -or $a -match '^[Yy]')
}

$labor = Read-LaborTable -Path $LaborTimesPath
if (-not $ReportFolder) { $ReportFolder = Get-UserDownloadsFolder -User (Get-InteractiveUser) }
New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null

try {
    # ---- Session: resume or new ----
    $findings = @()
    $flags = [pscustomobject]@{ BackupNow = @(); Bench = @() }
    if ($Resume) {
        $session = Read-RepairSession -Directory $Resume
        Unregister-ResumeTask
        Write-Host "Resuming session $($session.Ticket) after restart." -ForegroundColor Cyan
        $selectedIds = @($session.Plan)
    } else {
        $open = Get-UnfinishedSession -OutputRoot $OutputRoot
        if ($open -and (Confirm-Tech "An unfinished session ($($open.Ticket), $($open.State)) exists. Resume it instead?")) {
            $session = $open
            $selectedIds = @($session.Plan)
            $Resume = $session.Directory
        } else {
            $session = New-RepairSession -OutputRoot $OutputRoot -Ticket $Ticket
            $session.ScanType = $Scan
            Save-RepairSession $session
        }
    }
    Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder | Out-Null
    Save-RepairSession $session

    # ---- Scan ----
    if (-not $Resume -and $Scan -ne 'None') {
        Write-Host "Running $Scan diagnostic scan..." -ForegroundColor Cyan
        $collectArgs = @{ OutputRoot = (Join-Path $session.Directory 'evidence'); PassThru = $true; Intake = @{ Ticket = $Ticket } }
        if ($Scan -eq 'Full') { $collectArgs.RunHealthChecks = $true }
        $pkg = & (Join-Path $here 'engine\Collect-RepairDiagnostics.ps1') @collectArgs | Where-Object { $_ -and $_.PSObject.Properties['FolderPath'] } | Select-Object -Last 1
        $source = $pkg.FolderPath
        if ($pkg.ZipPath) { $source = $pkg.ZipPath }
        $analysis = & (Join-Path $here 'engine\Analyze-RepairDiagnostics.ps1') -Path $source -OutputPath (Join-Path $session.Directory 'analysis.md') -PassThru | Where-Object { $_ -and $_.PSObject.Properties['FindingsPath'] } | Select-Object -Last 1
        $doc = Get-Content -LiteralPath $analysis.FindingsPath -Raw | ConvertFrom-Json
        $findings = @($doc.findings)
        $flags = $doc.flags
        $session.Attention = @(@($flags.BackupNow) + @($flags.Bench) | Where-Object { $_ } | ForEach-Object { "Hardware check: $_" })
        Save-RepairSession $session
        Write-Host "Most likely cause: $($doc.topCause) (confidence $($doc.confidence))" -ForegroundColor Yellow
    }

    # ---- Choose fixes (tech approves) ----
    if (-not $Resume) {
        $recommended = @(Get-RecommendedFixIds -Library $library -FindingKeys @($findings | ForEach-Object { $_.Key }))
        $candidates = @(@($recommended) + @($Fix) | Where-Object { $_ } | Select-Object -Unique)
        $selectedIds = @()
        foreach ($id in $candidates) {
            $f = $library | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            if (-not $f) { Write-Host "Unknown fix: $id" -ForegroundColor Red; continue }
            $why = ''
            try { $why = (& $f.Detect @{}).Why } catch { $why = "check failed: $($_.Exception.Message)" }
            if (Confirm-Tech ("Apply '{0}' (risk {1})? {2}" -f $f.Title, $f.Risk, $why)) { $selectedIds += $id }
        }
    }
    if ($selectedIds.Count -eq 0) {
        Write-Host 'No fixes selected.' -ForegroundColor Yellow
        $session.State = 'Completed'; $session.FinishedAt = (Get-Date).ToString('o'); Save-RepairSession $session
        $path = Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder -Final
        Save-RepairSession $session
        Write-Host "Customer report: $path" -ForegroundColor Green
        exit 0
    }
    $plan = @(Resolve-FixPlan -Library $library -SelectedIds $selectedIds)

    # ---- Safety gate ----
    $gate = Test-SafetyGate -Flags $flags -OverrideReason $OverrideReason -Plan $plan
    if (-not $gate.Allowed) {
        Write-Host $gate.Reason -ForegroundColor Red
        if ($Yes) { exit 2 }
        $reason = Read-Host 'Type a reason to override (or press Enter to stop)'
        if (-not $reason) { exit 2 }
        $gate = Test-SafetyGate -Flags $flags -OverrideReason $reason -Plan $plan
        $session.Override = $reason
    }

    # ---- Restore point ----
    if (-not $Resume -and -not $SkipRestorePoint) {
        $rp = New-SafetyRestorePoint -Description "Before PC service $($session.Ticket)"
        $session.RestorePoint = $rp.Message
        Save-RepairSession $session
        if (-not $rp.Created) {
            Write-Host "Restore point could not be created: $($rp.Message)" -ForegroundColor Red
            if ($Yes) { exit 2 }
            $reason = Read-Host 'Type a reason to continue without a restore point (or press Enter to stop)'
            if (-not $reason) { exit 2 }
            $session.Override = "$($session.Override) | No restore point: $reason"
        }
    }

    # ---- Run ----
    $context = @{
        SessionDirectory = $session.Directory
        TestInternet = { Test-Internet }
        Confirm = { param($m) Confirm-Tech $m }
        Log = { param($r) Write-ActionLog -Session $session -Record $r; if ($r.status) { Write-Host ("  {0} {1} {2}" -f $r.fix, $r.step, $r.status) } }
        OnReport = { Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder | Out-Null }
        ToolsDir = (Join-Path $here 'tools')
        Findings = $findings
    }
    $state = Invoke-RepairPlan -Session $session -Plan $plan -Context $context -LauncherPath $PSCommandPath -LockedIds $gate.LockedIds
    $final = ($state -eq 'Completed')
    $path = Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder -Final:$final
    Save-RepairSession $session

    foreach ($r in @($session.Results)) { Write-Host ("{0,-22} {1,-13} {2}" -f $r.Id, $r.Status, $r.Message) }
    Write-Host "Customer report: $path" -ForegroundColor Green
    if ($state -eq 'PendingReboot') {
        Write-Host 'A restart is required. RepairKit will continue automatically after sign-in.' -ForegroundColor Yellow
        exit 3
    }
    exit 0
} catch {
    Write-Host "RepairKit error: $($_.Exception.Message)" -ForegroundColor Red
    try {
        if ($session) {
            $session.Attention = @(@($session.Attention) + 'Service was interrupted before completion.')
            Write-CustomerReport -Session $session -LaborTable $labor -Folder $ReportFolder | Out-Null
            Save-RepairSession $session
        }
    } catch { }
    exit 1
}
```

- [ ] **Step 4: Implement `RepairKit.cmd`**

Write it with CRLF line endings: `sed -i 's/\r*$/\r/' RepairKit.cmd` after creating it.

```bat
@echo off
rem Double-click to run RepairKit. Asks for admin rights, then guides you through.
net session >nul 2>&1
if errorlevel 1 (
    powershell.exe -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-NoExit','-File','\"%~dp0RepairKit-Console.ps1\"'"
    exit /b
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File "%~dp0RepairKit-Console.ps1" %*
```

- [ ] **Step 5: Run the full test suite**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester -MinimumVersion 5.5; Invoke-Pester -Path tests\unit -Output Detailed"`
Expected: all PASS.

Then the ASCII and parse checks:

```bash
cd /c/Users/Tarun/project/repair && LC_ALL=C grep -rn '[^[:print:][:space:]]' --include=*.ps1 --include=*.psm1 . ; for f in RepairKit-Console.ps1 engine/*.ps1 engine/*.psm1 fixes/*.ps1; do powershell -NoProfile -Command "\$e=\$null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path '$f').Path,[ref]\$null,[ref]\$e); if(\$e){'FAIL $f'}"; done; echo checks-done
```

Expected: only `checks-done`.

- [ ] **Step 6: Add a README section**

Append to `README.md`:

```markdown
## RepairKit (repair) - preview

`RepairKit.cmd` runs a scan, shows recommended fixes for approval, applies them with a restore point and automatic rollback, and writes a customer report to the signed-in user's Downloads folder (`PC Service Report - <date>.html`).

- List fixes: `.\RepairKit-Console.ps1 -ListFixes`
- Fix one thing without a scan: `.\RepairKit-Console.ps1 -Scan None -Fix Print.Spooler`
- Labor times on the customer report come from `labor-times.json` (edit to match your shop's rates).
```

- [ ] **Step 7: Commit**

```bash
git add RepairKit-Console.ps1 RepairKit.cmd tests/unit/Console.Tests.ps1 README.md && git commit -m "feat: RepairKit console runner with customer report and resume"
```

---

### Task 12: Real-PC smoke test (with the user's approval)

**Files:** none (verification only)

- [ ] **Step 1: Ask the user before running on their PC.** This creates a restore point and may restart the print spooler. Do not run it without an explicit yes.

- [ ] **Step 2: Run elevated**

```powershell
Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','"C:\Users\Tarun\project\repair\RepairKit-Console.ps1"','-Ticket','SMOKE','-Scan','Quick','-Fix','Power.FastStartup','-Yes'
```

Expected:
- `Power.FastStartup` reports `NotNeeded` (Fast Startup was turned off on 2026-12-16).
- `output\SMOKE-*\session.json` shows `State: Completed`.
- `PC Service Report - <date>.html` appears in `C:\Users\Tarun\Downloads`, with "Quick diagnostic scan ... Labor: 30 min" and "Total labor: 30 min".

- [ ] **Step 3: Record the result in the plan and commit.** Nothing to commit if no code changed.
