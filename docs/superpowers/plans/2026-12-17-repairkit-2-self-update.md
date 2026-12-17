# RepairKit Self-Update Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** RepairKit updates itself from signed GitHub releases (or a local folder) at startup, runs safely from read-only media, and can roll back, with a publisher toolchain that builds, signs and publishes releases.

**Architecture:** A stable starter (`RepairKit.cmd`) runs a launcher (`kit\launcher\Start-RepairKit.ps1`). The launcher uses `launcher\KitUpdate.psm1` to check, download, verify (RSA signature over `manifest.json` plus per-file SHA-256), self-test and atomically switch `kit\current.txt` to a new `kit\versions\<ver>\` folder, then hands off to that version's `RepairKit-Console.ps1`. Publisher scripts in `dev\` build the zip and manifest, sign with a key held in the publisher's Windows key store, and create the GitHub release.

**Tech Stack:** Windows PowerShell 5.1, .NET Framework 4.x (`RSACryptoServiceProvider`, `System.IO.Compression.ZipFile`, `AesCryptoServiceProvider`, `Rfc2898DeriveBytes`), GitHub REST API, Pester 5.9.2 (repo-local).

**Spec:** `docs/superpowers/specs/2026-12-17-repairkit-updates-and-newpc-design.md`, section A and build-order step 1. Base spec: `docs/superpowers/specs/2026-12-16-repairkit-design.md`.

## Global Constraints

- Must run on **Windows PowerShell 5.1**. No `?:`, `??`, `?.`, `ForEach-Object -Parallel`, `&&`/`||`.
- **ASCII-only source files.** Check: `LC_ALL=C grep -n '[^[:print:][:space:]]' <files>` prints nothing.
- Line endings: LF for every file except `RepairKit.cmd`, which is CRLF (`sed -i 's/\r*$/\r/' RepairKit.cmd`).
- Engine and `dev\` code runs external commands through `Invoke-Tool` (`engine\Common.psm1`) with a timeout. The launcher cannot load engine modules (it is deployed separately). It starts child processes through its own `Invoke-ChildProcess` with a timeout. The one exception is the final hand-off to the console, which is interactive and has no timeout.
- `launcher\KitUpdate.psm1` and `dev\*.psm1` start with `Set-StrictMode -Version 2.0`. Read JSON properties with `Get-JsonProp` (null-safe) where a property may be missing.
- Library functions emit items normally; callers wrap results in `@()` (base Ruling R10).
- Release trust (spec A.3), exactly:
  - signature: RSA PKCS#1 v1.5 over the exact bytes of `manifest.json`, SHA-256; keys under 2048 bits rejected; production key 3072 bits;
  - reject when: bad signature; zip or any file hash differs; extra or missing files; `version` not strictly newer than installed; file paths that are absolute, contain `\`, `:`, `.` or `..` segments.
  - `minLauncher` newer than the running launcher: stage the launcher, do not switch the kit version.
- Versions are `major.minor.patch`, compared as `[version]`.
- Update only at startup and never while an unfinished session (State `Running` or `PendingReboot`) exists in the output folder.
- Never overwrite `config\`, `tools\` or `output\` during an update.
- Tests:
  - never contact the network, real GitHub, `C:\ProgramData` or the real key container `RepairKit-Release`;
  - key-container tests use a unique `RepairKit-Test-<guid>` name and remove it in `AfterAll`;
  - all files go under `$TestDrive`.
- Run tests with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path <file>` from the repo root. The full suite is `tests\Invoke-Tests.ps1` with no `-Path`.
- Commit messages: conventional (`feat(update): ...`), ending with a blank line and a `Co-Authored-By:` trailer naming the model that wrote the commit.

## Rulings made while planning (deviations from the spec)

- **P1: Hold after rollback.** `-Rollback` writes `kit\hold.txt` with the version rolled back from. Updates skip releases at or below that version until a newer one appears. Without it, the next start would re-install the version the tech just rolled back from.
- **P2: Update sources.** An update source is either `github:<owner>/<repo>` or a folder path holding `manifest.json`, `manifest.sig` and the zip. This also gives shops an offline source (a network share or a master stick), and the tests use it.
- **P3: Elevation drops arguments.** `RepairKit.cmd` elevates by relaunching itself, which drops arguments. Arguments work from an already-elevated prompt. Double-click use has no arguments.
- **P4: Test hook.** The starter honors `RK_TEST=1` (skip elevation and the final `pause`) so tests can run it.

## File Structure

| File | Responsibility |
| --- | --- |
| `VERSION` | Kit version, e.g. `1.0.0`. Single source of truth. |
| `engine\Session.psm1` (modify) | `New-RepairSession -KitVersion` records the version in `session.json`. |
| `RepairKit-Console.ps1` (modify) | Reads `VERSION`, passes it to `New-RepairSession`. |
| `launcher\launcher-version.txt` | Launcher version, e.g. `1.0.0`. |
| `launcher\KitUpdate.psm1` | Layout, version pointer, hold, pending-session check, manifest verification, release sources, install, self-test, orchestration, rollback, copy-to-local. |
| `launcher\Start-RepairKit.ps1` | Launcher entry: decides whether to update, runs the right version's console. |
| `launcher\New-RepairKitStick.ps1` | Creates a stick (or folder) from an update source. |
| `launcher\release-key.xml` | Public key (created by the publisher with `dev\New-SigningKey.ps1`; not part of this plan's commits). |
| `RepairKit.cmd` (replace) | Starter: elevate, swap a staged launcher, run the launcher (or the console in a dev checkout). |
| `dev\ReleaseSigning.psm1` | Key generation, key container import/remove, passphrase-protected key backup, signing. |
| `dev\New-SigningKey.ps1` | One-time key setup and restore for the publisher. |
| `dev\Build-Release.ps1` | Builds zip + manifest + signature into a folder (a valid folder update source). |
| `dev\Publish.psm1` | Publish preconditions; GitHub release creation via REST. |
| `dev\Test-PublicReady.ps1` | Scans tracked files and history for data that must not be public. |
| `dev\Publish-Release.ps1` | Publisher entry: checks, tests, build, sign, publish. |
| `tests\helpers\Release.TestHelpers.ps1` | Test helper: build signed test releases. |
| `tests\unit\KitVersion.Tests.ps1`, `KitUpdate.Layout.Tests.ps1`, `ReleaseSigning.Tests.ps1`, `BuildRelease.Tests.ps1`, `KitUpdate.Install.Tests.ps1`, `KitUpdate.Update.Tests.ps1`, `Launcher.Tests.ps1`, `Publish.Tests.ps1` | Tests per task. |

---

### Task 1: Kit version identity

**Files:**
- Create: `VERSION`, `tests\unit\KitVersion.Tests.ps1`
- Modify: `engine\Session.psm1` (`New-RepairSession`), `RepairKit-Console.ps1` (after `$here = ...` and the `New-RepairSession` call), `.gitignore`

**Interfaces:**
- Produces:
  - `New-RepairSession -OutputRoot <string> [-Ticket <string>] [-KitVersion <string>]`. The session object gains `KitVersion` (string or `$null`).
  - The `VERSION` file content is `1.0.0` plus a newline.

- [ ] **Step 1: Write the failing tests**

`tests\unit\KitVersion.Tests.ps1`:

```powershell
Describe 'Kit version identity' {
    BeforeAll {
        $script:root = Join-Path $PSScriptRoot '..\..'
        Import-Module (Join-Path $script:root 'engine\Session.psm1') -Force
        Remove-Item -Path 'HKCU:\Software\RepairKitTest\Fixture' -Recurse -Force -ErrorAction SilentlyContinue
    }
    AfterAll { Remove-Item -Path 'HKCU:\Software\RepairKitTest' -Recurse -Force -ErrorAction SilentlyContinue }

    It 'has a VERSION file with major.minor.patch' {
        (Get-Content -LiteralPath (Join-Path $script:root 'VERSION') -Raw).Trim() | Should -Match '^\d+\.\d+\.\d+$'
    }
    It 'records the kit version in session.json' {
        $s = New-RepairSession -OutputRoot (Join-Path $TestDrive 'a') -Ticket 'kv' -KitVersion '1.2.3'
        $s.KitVersion | Should -Be '1.2.3'
        (Get-Content -LiteralPath (Join-Path $s.Directory 'session.json') -Raw | ConvertFrom-Json).KitVersion | Should -Be '1.2.3'
    }
    It 'the console stamps sessions with the VERSION file' {
        $out = Join-Path $TestDrive 'out'; $reports = Join-Path $TestDrive 'reports'
        New-Item -ItemType Directory -Path $reports -Force | Out-Null
        $console = Join-Path $script:root 'RepairKit-Console.ps1'
        $fixtures = Join-Path $PSScriptRoot '..\fixtures\fixes'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $console -Ticket 'KV' -Scan None -Fix 'Test.One' -Yes -SkipRestorePoint -NoAdminCheck -FixesPath $fixtures -OutputRoot $out -ReportFolder $reports | Out-Null
        $LASTEXITCODE | Should -Be 0
        $dir = (Get-ChildItem -LiteralPath $out -Directory | Select-Object -First 1).FullName
        $session = Get-Content -LiteralPath (Join-Path $dir 'session.json') -Raw | ConvertFrom-Json
        $session.KitVersion | Should -Be ((Get-Content -LiteralPath (Join-Path $script:root 'VERSION') -Raw).Trim())
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitVersion.Tests.ps1`
Expected: FAIL (no VERSION file; `-KitVersion` is not a parameter).

- [ ] **Step 3: Implement**

Create `VERSION` containing `1.0.0` and a trailing newline (LF).

In `engine\Session.psm1`, change the `New-RepairSession` param line to:

```powershell
    param([Parameter(Mandatory)][string]$OutputRoot, [string]$Ticket, [string]$KitVersion)
```

and add `KitVersion = $KitVersion` to the session object, directly after `Ticket = $Ticket`.

In `RepairKit-Console.ps1`, directly after `$here = Split-Path -Parent $PSCommandPath`, add:

```powershell
$kitVersion = $null
$versionFile = Join-Path $here 'VERSION'
if (Test-Path -LiteralPath $versionFile) { $kitVersion = (Get-Content -LiteralPath $versionFile -Raw).Trim() }
```

and change `New-RepairSession -OutputRoot $OutputRoot -Ticket $Ticket` to `New-RepairSession -OutputRoot $OutputRoot -Ticket $Ticket -KitVersion $kitVersion`.

Append to `.gitignore`:

```
release-out/
kit/
cache/
config/
*.backup
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitVersion.Tests.ps1`, then the full suite `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`.
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add VERSION engine/Session.psm1 RepairKit-Console.ps1 .gitignore tests/unit/KitVersion.Tests.ps1
git commit -m "feat(update): kit VERSION file, sessions record the kit version"
```

---

### Task 2: Layout, version pointer, hold and pending sessions (`launcher\KitUpdate.psm1`, part 1)

**Files:**
- Create: `launcher\KitUpdate.psm1`, `launcher\launcher-version.txt` (content `1.0.0` + LF), `tests\unit\KitUpdate.Layout.Tests.ps1`

**Interfaces:**
- Produces (exported from `KitUpdate.psm1`):
  - `Get-KitLayout -Root <string>` returns an object with the string properties Root, Kit, Launcher, LauncherNew, Versions, Current, Hold, Staging, Config, Cache, Tools, Output (all full paths).
  - `Get-JsonProp $Obj <string>` returns the property value or nothing.
  - `ConvertTo-KitVersion <string>` returns a `[version]`, or `$null` unless the text is `^\d+\.\d+\.\d+$`.
  - `Get-InstalledKitVersions -Layout` emits version strings, newest first. Only folders containing `RepairKit-Console.ps1` count.
  - `Get-CurrentKitVersion -Layout` reads `current.txt`, then `current.txt.tmp`, then the newest installed version. Returns a string or `$null`.
  - `Set-CurrentKitVersion -Layout -Version <string>` switches the pointer atomically.
  - `Get-KitHold -Layout` returns a string or `$null`. `Set-KitHold -Layout -Version` and `Clear-KitHold -Layout` manage the hold.
  - `Test-KitWritable -Path <string>` returns `[bool]`.
  - `Get-PendingSessionVersion -OutputRoot <string>` returns `$null` or an object with KitVersion (string, `''` when unknown), Directory and StartedAt.
  - `Resolve-RunVersion -Layout -OutputRoot <string>` returns an object with Version (`$null` if none), Path and Reason.
  - `Remove-OldKitVersions -Layout -Keep <string[]>`.
  - `Clear-KitStaging -Layout`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\KitUpdate.Layout.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    function New-FakeVersion {
        param($Layout, [string]$Version)
        $d = Join-Path $Layout.Versions $Version
        New-Item -ItemType Directory -Path $d -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $d 'RepairKit-Console.ps1') -Value '# fake' -Encoding ASCII
        $d
    }
    function New-FakeSession {
        param([string]$OutputRoot, [string]$Name, [string]$State, [string]$KitVersion, [string]$StartedAt)
        $d = Join-Path $OutputRoot $Name
        New-Item -ItemType Directory -Path $d -Force | Out-Null
        $o = [ordered]@{ State = $State; StartedAt = $StartedAt }
        if ($KitVersion) { $o.KitVersion = $KitVersion }
        ($o | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
    }
}

Describe 'Get-KitLayout' {
    It 'derives every folder from the root' {
        $l = Get-KitLayout -Root (Join-Path $TestDrive 'stick')
        $l.Kit | Should -Be (Join-Path $TestDrive 'stick\kit')
        $l.Launcher | Should -Be (Join-Path $TestDrive 'stick\kit\launcher')
        $l.LauncherNew | Should -Be (Join-Path $TestDrive 'stick\kit\launcher.new')
        $l.Versions | Should -Be (Join-Path $TestDrive 'stick\kit\versions')
        $l.Current | Should -Be (Join-Path $TestDrive 'stick\kit\current.txt')
        $l.Hold | Should -Be (Join-Path $TestDrive 'stick\kit\hold.txt')
        $l.Staging | Should -Be (Join-Path $TestDrive 'stick\kit\staging')
        $l.Config | Should -Be (Join-Path $TestDrive 'stick\config')
        $l.Output | Should -Be (Join-Path $TestDrive 'stick\output')
    }
    It 'handles a drive root with a trailing backslash' {
        (Get-KitLayout -Root 'E:\').Kit | Should -Be 'E:\kit'
    }
}

Describe 'Version pointer' {
    BeforeEach {
        $script:l = Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString()))
        New-Item -ItemType Directory -Path $script:l.Versions -Force | Out-Null
    }
    It 'parses only major.minor.patch' {
        ConvertTo-KitVersion '1.2.3' | Should -Be ([version]'1.2.3')
        ConvertTo-KitVersion '1.2' | Should -BeNullOrEmpty
        ConvertTo-KitVersion 'v1.2.3' | Should -BeNullOrEmpty
        ConvertTo-KitVersion '' | Should -BeNullOrEmpty
    }
    It 'lists installed versions newest first, ignoring folders without a console' {
        New-FakeVersion $script:l '1.2.0' | Out-Null
        New-FakeVersion $script:l '1.10.0' | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:l.Versions '2.0.0') | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:l.Versions 'junk') | Out-Null
        @(Get-InstalledKitVersions -Layout $script:l) | Should -Be @('1.10.0', '1.2.0')
    }
    It 'switches and reads current.txt' {
        New-FakeVersion $script:l '1.0.0' | Out-Null
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.0.0'
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.0.0'
        Set-CurrentKitVersion -Layout $script:l -Version '1.1.0'
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.1.0'
        Test-Path -LiteralPath ($script:l.Current + '.tmp') | Should -BeFalse
        Test-Path -LiteralPath ($script:l.Current + '.bak') | Should -BeFalse
    }
    It 'refuses to point at a version that is not installed' {
        { Set-CurrentKitVersion -Layout $script:l -Version '9.9.9' } | Should -Throw '*not installed*'
    }
    It 'falls back to current.txt.tmp, then the newest installed version' {
        New-FakeVersion $script:l '1.0.0' | Out-Null
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-Content -LiteralPath ($script:l.Current + '.tmp') -Value '1.0.0' -Encoding ASCII
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.0.0'
        Remove-Item -LiteralPath ($script:l.Current + '.tmp')
        Set-Content -LiteralPath $script:l.Current -Value 'garbage' -Encoding ASCII
        Get-CurrentKitVersion -Layout $script:l | Should -Be '1.1.0'
    }
    It 'returns null when nothing is installed' {
        Get-CurrentKitVersion -Layout $script:l | Should -BeNullOrEmpty
    }
    It 'keeps, sets and clears a hold' {
        Get-KitHold -Layout $script:l | Should -BeNullOrEmpty
        Set-KitHold -Layout $script:l -Version '1.1.0'
        Get-KitHold -Layout $script:l | Should -Be '1.1.0'
        Clear-KitHold -Layout $script:l
        Get-KitHold -Layout $script:l | Should -BeNullOrEmpty
    }
    It 'removes old versions but keeps current and the keep list' {
        foreach ($v in '1.0.0', '1.1.0', '1.2.0') { New-FakeVersion $script:l $v | Out-Null }
        New-Item -ItemType Directory -Path (Join-Path $script:l.Versions '1.3.0.tmp') | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.2.0'
        Remove-OldKitVersions -Layout $script:l -Keep @('1.1.0')
        @(Get-ChildItem -LiteralPath $script:l.Versions -Directory | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('1.1.0', '1.2.0')
    }
    It 'empties and recreates staging' {
        New-Item -ItemType Directory -Path $script:l.Staging -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:l.Staging 'x.zip') -Value 'x'
        Clear-KitStaging -Layout $script:l
        Test-Path -LiteralPath $script:l.Staging | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:l.Staging).Count | Should -Be 0
    }
}

Describe 'Writable media' {
    It 'is writable for a normal folder' { Test-KitWritable -Path $TestDrive | Should -BeTrue }
    It 'is not writable for a missing folder' { Test-KitWritable -Path (Join-Path $TestDrive 'nope') | Should -BeFalse }
    It 'leaves no probe files behind' {
        Test-KitWritable -Path $TestDrive | Out-Null
        @(Get-ChildItem -LiteralPath $TestDrive -Force -Filter '.rk-write-test-*').Count | Should -Be 0
    }
}

Describe 'Pending sessions and the version to run' {
    BeforeEach {
        $script:l = Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString()))
        New-Item -ItemType Directory -Path $script:l.Versions, $script:l.Output -Force | Out-Null
    }
    It 'returns null with no unfinished session' {
        New-FakeSession $script:l.Output 'a' 'Completed' '1.0.0' '2026-12-17T10:00:00'
        Get-PendingSessionVersion -OutputRoot $script:l.Output | Should -BeNullOrEmpty
        Get-PendingSessionVersion -OutputRoot (Join-Path $TestDrive 'missing') | Should -BeNullOrEmpty
    }
    It 'returns the newest Running or PendingReboot session' {
        New-FakeSession $script:l.Output 'a' 'Running' '1.0.0' '2026-12-17T10:00:00'
        New-FakeSession $script:l.Output 'b' 'PendingReboot' '1.1.0' '2026-12-17T11:00:00'
        $p = Get-PendingSessionVersion -OutputRoot $script:l.Output
        $p.KitVersion | Should -Be '1.1.0'
        $p.Directory | Should -Be (Join-Path $script:l.Output 'b')
    }
    It 'reports an empty KitVersion for sessions from before versioning' {
        New-FakeSession $script:l.Output 'a' 'Running' $null '2026-12-17T10:00:00'
        (Get-PendingSessionVersion -OutputRoot $script:l.Output).KitVersion | Should -Be ''
    }
    It 'skips unreadable session files' {
        $d = Join-Path $script:l.Output 'bad'; New-Item -ItemType Directory -Path $d | Out-Null
        Set-Content -LiteralPath (Join-Path $d 'session.json') -Value '{not json' -Encoding ASCII
        Get-PendingSessionVersion -OutputRoot $script:l.Output | Should -BeNullOrEmpty
    }
    It 'runs the version of an unfinished session when it is installed' {
        New-FakeVersion $script:l '1.0.0' | Out-Null
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.1.0'
        New-FakeSession $script:l.Output 'a' 'PendingReboot' '1.0.0' '2026-12-17T10:00:00'
        $r = Resolve-RunVersion -Layout $script:l -OutputRoot $script:l.Output
        $r.Version | Should -Be '1.0.0'
        $r.Path | Should -Be (Join-Path $script:l.Versions '1.0.0')
        $r.Reason | Should -Match 'unfinished session'
    }
    It 'runs current otherwise, and null when nothing is installed' {
        (Resolve-RunVersion -Layout $script:l -OutputRoot $script:l.Output).Version | Should -BeNullOrEmpty
        New-FakeVersion $script:l '1.1.0' | Out-Null
        Set-CurrentKitVersion -Layout $script:l -Version '1.1.0'
        (Resolve-RunVersion -Layout $script:l -OutputRoot $script:l.Output).Version | Should -Be '1.1.0'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitUpdate.Layout.Tests.ps1`
Expected: FAIL (module not found).

- [ ] **Step 3: Implement**

Create `launcher\launcher-version.txt` with `1.0.0` and LF.

Create `launcher\KitUpdate.psm1`:

```powershell
Set-StrictMode -Version 2.0

function Get-JsonProp {
    param($Obj, [Parameter(Mandatory)][string]$Name)
    if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name]) { $Obj.$Name }
}

function ConvertTo-KitVersion {
    param([string]$Text)
    if (-not $Text) { return $null }
    $t = $Text.Trim()
    if ($t -notmatch '^\d+\.\d+\.\d+$') { return $null }
    [version]$v = $null
    if ([version]::TryParse($t, [ref]$v)) { return $v }
    $null
}

function Get-KitLayout {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)
    $r = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $kit = $r + '\kit'
    [pscustomobject]@{
        Root = $r
        Kit = $kit
        Launcher = $kit + '\launcher'
        LauncherNew = $kit + '\launcher.new'
        Versions = $kit + '\versions'
        Current = $kit + '\current.txt'
        Hold = $kit + '\hold.txt'
        Staging = $kit + '\staging'
        Config = $r + '\config'
        Cache = $r + '\cache'
        Tools = $r + '\tools'
        Output = $r + '\output'
    }
}

function Test-KitVersionFolder {
    param([Parameter(Mandatory)]$Layout, [string]$Version)
    if (-not (ConvertTo-KitVersion $Version)) { return $false }
    Test-Path -LiteralPath (Join-Path (Join-Path $Layout.Versions $Version) 'RepairKit-Console.ps1') -PathType Leaf
}

function Get-InstalledKitVersions {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    if (-not (Test-Path -LiteralPath $Layout.Versions)) { return }
    Get-ChildItem -LiteralPath $Layout.Versions -Directory |
        Where-Object { Test-KitVersionFolder -Layout $Layout -Version $_.Name } |
        Sort-Object -Property @{ Expression = { [version]$_.Name } } -Descending |
        ForEach-Object { $_.Name }
}

function Read-SmallTextFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $t = Get-Content -LiteralPath $Path -Raw
    if ($t) { return $t.Trim() }
    $null
}

function Get-CurrentKitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    foreach ($file in @($Layout.Current, ($Layout.Current + '.tmp'))) {
        $t = Read-SmallTextFile $file
        if ($t -and (Test-KitVersionFolder -Layout $Layout -Version $t)) { return $t }
    }
    $installed = @(Get-InstalledKitVersions -Layout $Layout)
    if ($installed.Count -gt 0) { return $installed[0] }
    $null
}

function Write-SmallTextFileAtomic {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $tmp = $Path + '.tmp'
    [IO.File]::WriteAllText($tmp, $Text, [Text.Encoding]::ASCII)
    if ([IO.File]::Exists($Path)) {
        $bak = $Path + '.bak'
        try {
            [IO.File]::Replace($tmp, $Path, $bak)
            Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
        } catch {
            # FAT32/exFAT sticks do not support File.Replace; the file is tiny, so copy-over is the fallback.
            [IO.File]::Copy($tmp, $Path, $true)
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    } else {
        [IO.File]::Move($tmp, $Path)
    }
}

function Set-CurrentKitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$Version)
    if (-not (Test-KitVersionFolder -Layout $Layout -Version $Version)) { throw "RepairKit version $Version is not installed." }
    Write-SmallTextFileAtomic -Path $Layout.Current -Text $Version
}

function Get-KitHold {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    $t = Read-SmallTextFile $Layout.Hold
    if ($t -and (ConvertTo-KitVersion $t)) { return $t }
    $null
}

function Set-KitHold {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$Version)
    Write-SmallTextFileAtomic -Path $Layout.Hold -Text $Version
}

function Clear-KitHold {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    Remove-Item -LiteralPath $Layout.Hold -Force -ErrorAction SilentlyContinue
}

function Test-KitWritable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    $probe = Join-Path $Path ('.rk-write-test-' + [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllText($probe, 'x')
        [IO.File]::Delete($probe)
        return $true
    } catch {
        return $false
    }
}

function Get-PendingSessionVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$OutputRoot)
    if (-not (Test-Path -LiteralPath $OutputRoot -PathType Container)) { return $null }
    $best = $null
    foreach ($d in Get-ChildItem -LiteralPath $OutputRoot -Directory -ErrorAction SilentlyContinue) {
        $p = Join-Path $d.FullName 'session.json'
        if (-not (Test-Path -LiteralPath $p)) {
            $p = $p + '.tmp'
            if (-not (Test-Path -LiteralPath $p)) { continue }
        }
        try { $s = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } catch { continue }
        $state = [string](Get-JsonProp $s 'State')
        if ($state -ne 'Running' -and $state -ne 'PendingReboot') { continue }
        $started = [string](Get-JsonProp $s 'StartedAt')
        if ($null -eq $best -or [string]::CompareOrdinal($started, $best.StartedAt) -gt 0) {
            $best = [pscustomobject]@{ KitVersion = [string](Get-JsonProp $s 'KitVersion'); Directory = $d.FullName; StartedAt = $started }
        }
    }
    $best
}

function Resolve-RunVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$OutputRoot)
    $pending = Get-PendingSessionVersion -OutputRoot $OutputRoot
    if ($pending -and $pending.KitVersion -and (Test-KitVersionFolder -Layout $Layout -Version $pending.KitVersion)) {
        return [pscustomobject]@{
            Version = $pending.KitVersion
            Path = Join-Path $Layout.Versions $pending.KitVersion
            Reason = "Using RepairKit $($pending.KitVersion), the version the unfinished session started with."
        }
    }
    $cur = Get-CurrentKitVersion -Layout $Layout
    if (-not $cur) { return [pscustomobject]@{ Version = $null; Path = $null; Reason = 'No RepairKit version is installed.' } }
    [pscustomobject]@{ Version = $cur; Path = Join-Path $Layout.Versions $cur; Reason = '' }
}

function Remove-OldKitVersions {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [string[]]$Keep = @())
    if (-not (Test-Path -LiteralPath $Layout.Versions)) { return }
    $cur = Get-CurrentKitVersion -Layout $Layout
    foreach ($d in Get-ChildItem -LiteralPath $Layout.Versions -Directory) {
        if ($d.Name -eq $cur -or @($Keep) -contains $d.Name) { continue }
        Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Clear-KitStaging {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    if (Test-Path -LiteralPath $Layout.Staging) { Remove-Item -LiteralPath $Layout.Staging -Recurse -Force }
    New-Item -ItemType Directory -Path $Layout.Staging -Force | Out-Null
}

Export-ModuleMember -Function Get-JsonProp, ConvertTo-KitVersion, Get-KitLayout, Get-InstalledKitVersions, Get-CurrentKitVersion, Set-CurrentKitVersion, Get-KitHold, Set-KitHold, Clear-KitHold, Test-KitWritable, Get-PendingSessionVersion, Resolve-RunVersion, Remove-OldKitVersions, Clear-KitStaging
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitUpdate.Layout.Tests.ps1`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add launcher/KitUpdate.psm1 launcher/launcher-version.txt tests/unit/KitUpdate.Layout.Tests.ps1
git commit -m "feat(update): stick layout, atomic version pointer, hold and pending-session checks"
```

---

### Task 3: Signing keys, signatures and manifest verification

**Files:**
- Create: `dev\ReleaseSigning.psm1`, `dev\New-SigningKey.ps1`, `tests\unit\ReleaseSigning.Tests.ps1`
- Modify: `launcher\KitUpdate.psm1` (add verification functions and export them)

**Interfaces:**
- Consumes: `Get-JsonProp` and `ConvertTo-KitVersion` (Task 2).
- Produces:
  - In `dev\ReleaseSigning.psm1`:
    - `New-ReleaseKey [-KeySize <int>=3072]` returns `{ PublicXml; PrivateXml }`.
    - `Import-ReleaseKey -ContainerName -PrivateXml`.
    - `Test-ReleaseKeyContainer -ContainerName` returns `[bool]`.
    - `Remove-ReleaseKeyContainer -ContainerName`.
    - `Get-ReleasePublicKey -ContainerName` returns the public XML string.
    - `Protect-KeyBackup -PrivateXml -Passphrase <SecureString> -Path`.
    - `Unprotect-KeyBackup -Path -Passphrase <SecureString>` returns the private XML. A wrong passphrase throws.
    - `New-ReleaseSignature -DataPath -SignaturePath (-ContainerName | -PrivateXml)`.
  - In `launcher\KitUpdate.psm1`:
    - `Get-FileSha256 <path>` returns lowercase hex.
    - `Test-ManifestSignature -ManifestPath -SignaturePath -PublicKeyXml` returns `[bool]`.
    - `Read-ReleaseManifest -Path` returns the manifest object, or throws `invalid` reasons.
    - `Test-ReleaseManifest -ManifestPath -SignaturePath -PublicKeyXml [-InstalledVersion] -LauncherVersion` returns `{ Valid; Reason; Manifest; LauncherTooOld }`.
  - `dev\New-SigningKey.ps1 -BackupPath <path> [-ContainerName RepairKit-Release] [-PublicKeyPath launcher\release-key.xml] [-Passphrase <SecureString>] [-Restore] [-Force]`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ReleaseSigning.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    $script:key = New-ReleaseKey -KeySize 2048
    $script:other = New-ReleaseKey -KeySize 2048
    $script:pass = ConvertTo-SecureString 'correct horse battery' -AsPlainText -Force

    function New-TestManifest {
        param([string]$Dir, [hashtable]$Override = @{})
        New-Item -ItemType Directory -Path $Dir -Force | Out-Null
        $m = [ordered]@{
            schema = 1; version = '1.1.0'; released = '2026-12-17T10:00:00Z'; minLauncher = '1.0.0'
            zip = [ordered]@{ name = 'repairkit-1.1.0.zip'; sha256 = ('a' * 64) }
            files = @([ordered]@{ path = 'RepairKit-Console.ps1'; sha256 = ('b' * 64) }, [ordered]@{ path = 'engine/Common.psm1'; sha256 = ('c' * 64) })
            launcher = [ordered]@{ version = '1.0.0'; files = @([ordered]@{ path = 'Start-RepairKit.ps1'; sha256 = ('d' * 64) }) }
            tools = @()
        }
        foreach ($k in $Override.Keys) { $m[$k] = $Override[$k] }
        $p = Join-Path $Dir 'manifest.json'
        [IO.File]::WriteAllText($p, (ConvertTo-Json -InputObject $m -Depth 6), (New-Object Text.UTF8Encoding($false)))
        New-ReleaseSignature -DataPath $p -SignaturePath (Join-Path $Dir 'manifest.sig') -PrivateXml $script:key.PrivateXml
        $p
    }
}

Describe 'Release keys and signatures' {
    It 'creates a key pair of the requested size' {
        $k = New-ReleaseKey -KeySize 2048
        $k.PublicXml | Should -Match '<Modulus>'
        $k.PublicXml | Should -Not -Match '<D>'
        $k.PrivateXml | Should -Match '<D>'
    }
    It 'verifies a signature made with the matching key' {
        $p = New-TestManifest (Join-Path $TestDrive 'ok')
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'ok\manifest.sig') -PublicKeyXml $script:key.PublicXml | Should -BeTrue
    }
    It 'rejects a manifest changed by one byte' {
        $p = New-TestManifest (Join-Path $TestDrive 'tamper')
        $bytes = [IO.File]::ReadAllBytes($p); $bytes[10] = $bytes[10] -bxor 1; [IO.File]::WriteAllBytes($p, $bytes)
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'tamper\manifest.sig') -PublicKeyXml $script:key.PublicXml | Should -BeFalse
    }
    It 'rejects a signature from another key' {
        $p = New-TestManifest (Join-Path $TestDrive 'wrongkey')
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'wrongkey\manifest.sig') -PublicKeyXml $script:other.PublicXml | Should -BeFalse
    }
    It 'rejects garbage keys and missing files without throwing' {
        Test-ManifestSignature -ManifestPath (Join-Path $TestDrive 'none.json') -SignaturePath (Join-Path $TestDrive 'none.sig') -PublicKeyXml 'not xml' | Should -BeFalse
    }
    It 'rejects keys smaller than 2048 bits' {
        $small = New-ReleaseKey -KeySize 1024
        $d = Join-Path $TestDrive 'small'; New-Item -ItemType Directory -Path $d | Out-Null
        $p = Join-Path $d 'manifest.json'; Set-Content -LiteralPath $p -Value '{}' -Encoding ASCII
        New-ReleaseSignature -DataPath $p -SignaturePath (Join-Path $d 'manifest.sig') -PrivateXml $small.PrivateXml
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $d 'manifest.sig') -PublicKeyXml $small.PublicXml | Should -BeFalse
    }
}

Describe 'Key backup' {
    It 'round-trips the private key with the passphrase' {
        $f = Join-Path $TestDrive 'key.backup'
        Protect-KeyBackup -PrivateXml $script:key.PrivateXml -Passphrase $script:pass -Path $f
        Get-Content -LiteralPath $f -Raw | Should -Not -Match '<D>'
        Unprotect-KeyBackup -Path $f -Passphrase $script:pass | Should -Be $script:key.PrivateXml
    }
    It 'throws on a wrong passphrase' {
        $f = Join-Path $TestDrive 'key2.backup'
        Protect-KeyBackup -PrivateXml $script:key.PrivateXml -Passphrase $script:pass -Path $f
        { Unprotect-KeyBackup -Path $f -Passphrase (ConvertTo-SecureString 'wrong wrong wrong' -AsPlainText -Force) } | Should -Throw '*passphrase*'
    }
}

Describe 'Key container' {
    BeforeAll { $script:container = 'RepairKit-Test-' + [guid]::NewGuid().ToString('N') }
    AfterAll { Remove-ReleaseKeyContainer -ContainerName $script:container }
    It 'imports, signs with and removes a named key container' {
        Test-ReleaseKeyContainer -ContainerName $script:container | Should -BeFalse
        Import-ReleaseKey -ContainerName $script:container -PrivateXml $script:key.PrivateXml
        Test-ReleaseKeyContainer -ContainerName $script:container | Should -BeTrue
        Get-ReleasePublicKey -ContainerName $script:container | Should -Be $script:key.PublicXml
        $d = Join-Path $TestDrive 'container'; New-Item -ItemType Directory -Path $d | Out-Null
        $p = Join-Path $d 'm.json'; Set-Content -LiteralPath $p -Value '{"a":1}' -Encoding ASCII
        New-ReleaseSignature -DataPath $p -SignaturePath (Join-Path $d 'm.sig') -ContainerName $script:container
        Test-ManifestSignature -ManifestPath $p -SignaturePath (Join-Path $d 'm.sig') -PublicKeyXml $script:key.PublicXml | Should -BeTrue
        Remove-ReleaseKeyContainer -ContainerName $script:container
        Test-ReleaseKeyContainer -ContainerName $script:container | Should -BeFalse
    }
}

Describe 'New-SigningKey.ps1' {
    BeforeAll { $script:container2 = 'RepairKit-Test-' + [guid]::NewGuid().ToString('N') }
    AfterAll { Remove-ReleaseKeyContainer -ContainerName $script:container2 }
    It 'creates the container, the public key file and an encrypted backup, then restores from the backup' {
        $script = Join-Path $PSScriptRoot '..\..\dev\New-SigningKey.ps1'
        $pub = Join-Path $TestDrive 'release-key.xml'; $bak = Join-Path $TestDrive 'signing.backup'
        & $script -BackupPath $bak -ContainerName $script:container2 -PublicKeyPath $pub -Passphrase $script:pass -KeySize 2048 | Out-Null
        Test-ReleaseKeyContainer -ContainerName $script:container2 | Should -BeTrue
        $publicXml = Get-Content -LiteralPath $pub -Raw
        $publicXml | Should -Not -Match '<D>'
        { & $script -BackupPath $bak -ContainerName $script:container2 -PublicKeyPath $pub -Passphrase $script:pass -KeySize 2048 } | Should -Throw '*already exists*'
        Remove-ReleaseKeyContainer -ContainerName $script:container2
        Remove-Item -LiteralPath $pub
        & $script -Restore -BackupPath $bak -ContainerName $script:container2 -PublicKeyPath $pub -Passphrase $script:pass | Out-Null
        Get-ReleasePublicKey -ContainerName $script:container2 | Should -Be $publicXml
        (Get-Content -LiteralPath $pub -Raw) | Should -Be $publicXml
    }
    It 'refuses a short passphrase' {
        $script = Join-Path $PSScriptRoot '..\..\dev\New-SigningKey.ps1'
        { & $script -BackupPath (Join-Path $TestDrive 'x.backup') -ContainerName ('RepairKit-Test-' + [guid]::NewGuid().ToString('N')) -PublicKeyPath (Join-Path $TestDrive 'x.xml') -Passphrase (ConvertTo-SecureString 'short' -AsPlainText -Force) -KeySize 2048 } | Should -Throw '*12 characters*'
    }
}

Describe 'Release manifest checks' {
    It 'accepts a signed, newer release' {
        $p = New-TestManifest (Join-Path $TestDrive 'm1')
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm1\manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeTrue
        $r.LauncherTooOld | Should -BeFalse
        $r.Manifest.version | Should -Be '1.1.0'
    }
    It 'treats no installed version as 0.0.0' {
        $p = New-TestManifest (Join-Path $TestDrive 'm2')
        (Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm2\manifest.sig') -PublicKeyXml $script:key.PublicXml -LauncherVersion '1.0.0').Valid | Should -BeTrue
    }
    It 'rejects a release that is not newer (no downgrade or replay)' {
        $p = New-TestManifest (Join-Path $TestDrive 'm3')
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm3\manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.1.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeFalse
        $r.Reason | Should -Match 'not newer'
    }
    It 'rejects a bad signature before reading the manifest' {
        $p = New-TestManifest (Join-Path $TestDrive 'm4')
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm4\manifest.sig') -PublicKeyXml $script:other.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeFalse
        $r.Reason | Should -Match 'signature'
    }
    It 'flags a release that needs a newer launcher' {
        $p = New-TestManifest (Join-Path $TestDrive 'm5') @{ minLauncher = '2.0.0' }
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $TestDrive 'm5\manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeTrue
        $r.LauncherTooOld | Should -BeTrue
    }
    It 'rejects unsafe file paths even when signed' -TestCases @(
        @{ Bad = '../evil.ps1' }, @{ Bad = 'engine\Common.psm1' }, @{ Bad = '/abs.ps1' }, @{ Bad = 'C:/x.ps1' }, @{ Bad = 'a/./b.ps1' }, @{ Bad = '' }
    ) {
        param($Bad)
        $dir = Join-Path $TestDrive ('p' + [guid]::NewGuid().ToString('N'))
        $p = New-TestManifest $dir @{ files = @([ordered]@{ path = $Bad; sha256 = ('b' * 64) }) }
        $r = Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $dir 'manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0'
        $r.Valid | Should -BeFalse
        $r.Reason | Should -Match 'invalid'
    }
    It 'rejects malformed hashes, versions and zip names' -TestCases @(
        @{ Key = 'zip'; Value = [ordered]@{ name = 'repairkit-1.1.0.zip'; sha256 = 'xyz' } },
        @{ Key = 'zip'; Value = [ordered]@{ name = 'other-1.1.0.zip'; sha256 = ('a' * 64) } },
        @{ Key = 'version'; Value = '1.1' },
        @{ Key = 'schema'; Value = 2 },
        @{ Key = 'files'; Value = @() }
    ) {
        param($Key, $Value)
        $dir = Join-Path $TestDrive ('q' + [guid]::NewGuid().ToString('N'))
        $p = New-TestManifest $dir @{ $Key = $Value }
        (Test-ReleaseManifest -ManifestPath $p -SignaturePath (Join-Path $dir 'manifest.sig') -PublicKeyXml $script:key.PublicXml -InstalledVersion '1.0.0' -LauncherVersion '1.0.0').Valid | Should -BeFalse
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ReleaseSigning.Tests.ps1`
Expected: FAIL (module not found).

- [ ] **Step 3: Implement `dev\ReleaseSigning.psm1`**

```powershell
Set-StrictMode -Version 2.0

$script:ProvRsaAes = 24   # PROV_RSA_AES: supports SHA-256 signatures.

function New-RsaProvider {
    param([string]$ContainerName, [switch]$UseExisting)
    $p = New-Object System.Security.Cryptography.CspParameters($script:ProvRsaAes)
    if ($ContainerName) {
        $p.KeyContainerName = $ContainerName
        $p.KeyNumber = [int][System.Security.Cryptography.KeyNumber]::Signature
        if ($UseExisting) { $p.Flags = [System.Security.Cryptography.CspProviderFlags]::UseExistingKey }
    }
    New-Object System.Security.Cryptography.RSACryptoServiceProvider -ArgumentList $p
}

function New-ReleaseKey {
    [CmdletBinding()]
    param([int]$KeySize = 3072)
    $p = New-Object System.Security.Cryptography.CspParameters($script:ProvRsaAes)
    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider -ArgumentList $KeySize, $p
    try {
        $rsa.PersistKeyInCsp = $false
        [pscustomobject]@{ PublicXml = $rsa.ToXmlString($false); PrivateXml = $rsa.ToXmlString($true) }
    } finally { $rsa.Clear() }
}

function Test-ReleaseKeyContainer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName)
    try { $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting } catch { return $false }
    $rsa.Dispose()
    $true
}

function Import-ReleaseKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName, [Parameter(Mandatory)][string]$PrivateXml)
    $rsa = New-RsaProvider -ContainerName $ContainerName
    try {
        $rsa.PersistKeyInCsp = $true
        $rsa.FromXmlString($PrivateXml)
    } finally { $rsa.Dispose() }
}

function Get-ReleasePublicKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName)
    $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting
    try { $rsa.ToXmlString($false) } finally { $rsa.Dispose() }
}

function Remove-ReleaseKeyContainer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ContainerName)
    try { $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting } catch { return }
    $rsa.PersistKeyInCsp = $false
    $rsa.Clear()
}

function ConvertTo-PlainText {
    param([Parameter(Mandatory)][Security.SecureString]$Secure)
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Get-BackupKeys {
    param([string]$Passphrase, [byte[]]$Salt, [int]$Iterations)
    $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes -ArgumentList $Passphrase, $Salt, $Iterations
    try {
        $all = $kdf.GetBytes(64)
        [pscustomobject]@{ Enc = [byte[]]$all[0..31]; Mac = [byte[]]$all[32..63] }
    } finally { $kdf.Dispose() }
}

function Get-BackupMac {
    param([byte[]]$Key, [byte[]]$Salt, [byte[]]$Iv, [byte[]]$Data)
    $h = New-Object System.Security.Cryptography.HMACSHA256 -ArgumentList (, $Key)
    try { $h.ComputeHash([byte[]]($Salt + $Iv + $Data)) } finally { $h.Dispose() }
}

function Protect-KeyBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PrivateXml, [Parameter(Mandatory)][Security.SecureString]$Passphrase, [Parameter(Mandatory)][string]$Path)
    $iterations = 200000
    $salt = New-Object byte[] 16; $iv = New-Object byte[] 16
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    try { $rng.GetBytes($salt); $rng.GetBytes($iv) } finally { $rng.Dispose() }
    $keys = Get-BackupKeys -Passphrase (ConvertTo-PlainText $Passphrase) -Salt $salt -Iterations $iterations
    $aes = New-Object System.Security.Cryptography.AesCryptoServiceProvider
    try {
        $aes.KeySize = 256; $aes.Key = $keys.Enc; $aes.IV = $iv
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $plain = [Text.Encoding]::UTF8.GetBytes($PrivateXml)
        $enc = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length)
    } finally { $aes.Dispose() }
    $mac = Get-BackupMac -Key $keys.Mac -Salt $salt -Iv $iv -Data $enc
    $doc = [ordered]@{
        format = 'RepairKitKeyBackup'; version = 1; iterations = $iterations
        salt = [Convert]::ToBase64String($salt); iv = [Convert]::ToBase64String($iv)
        data = [Convert]::ToBase64String($enc); mac = [Convert]::ToBase64String($mac)
    }
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $doc), [Text.Encoding]::ASCII)
}

function Unprotect-KeyBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][Security.SecureString]$Passphrase)
    $doc = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($doc.format -ne 'RepairKitKeyBackup' -or $doc.version -ne 1) { throw 'This is not a RepairKit key backup file.' }
    $salt = [Convert]::FromBase64String($doc.salt); $iv = [Convert]::FromBase64String($doc.iv)
    $data = [Convert]::FromBase64String($doc.data); $mac = [Convert]::FromBase64String($doc.mac)
    $keys = Get-BackupKeys -Passphrase (ConvertTo-PlainText $Passphrase) -Salt $salt -Iterations ([int]$doc.iterations)
    $expected = Get-BackupMac -Key $keys.Mac -Salt $salt -Iv $iv -Data $data
    $diff = $expected.Length -bxor $mac.Length
    for ($i = 0; $i -lt [Math]::Min($expected.Length, $mac.Length); $i++) { $diff = $diff -bor ($expected[$i] -bxor $mac[$i]) }
    if ($diff -ne 0) { throw 'Wrong passphrase or damaged key backup.' }
    $aes = New-Object System.Security.Cryptography.AesCryptoServiceProvider
    try {
        $aes.KeySize = 256; $aes.Key = $keys.Enc; $aes.IV = $iv
        $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
        $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
        $plain = $aes.CreateDecryptor().TransformFinalBlock($data, 0, $data.Length)
    } finally { $aes.Dispose() }
    [Text.Encoding]::UTF8.GetString($plain)
}

function New-ReleaseSignature {
    [CmdletBinding(DefaultParameterSetName = 'Container')]
    param(
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][string]$SignaturePath,
        [Parameter(Mandatory, ParameterSetName = 'Container')][string]$ContainerName,
        [Parameter(Mandatory, ParameterSetName = 'Xml')][string]$PrivateXml
    )
    if ($PSCmdlet.ParameterSetName -eq 'Container') {
        $rsa = New-RsaProvider -ContainerName $ContainerName -UseExisting
    } else {
        $rsa = New-RsaProvider
        $rsa.PersistKeyInCsp = $false
        $rsa.FromXmlString($PrivateXml)
    }
    try {
        $sig = $rsa.SignData([IO.File]::ReadAllBytes($DataPath), 'SHA256')
        [IO.File]::WriteAllBytes($SignaturePath, $sig)
    } finally {
        if ($PSCmdlet.ParameterSetName -eq 'Xml') { $rsa.Clear() } else { $rsa.Dispose() }
    }
}

Export-ModuleMember -Function New-ReleaseKey, Test-ReleaseKeyContainer, Import-ReleaseKey, Get-ReleasePublicKey, Remove-ReleaseKeyContainer, Protect-KeyBackup, Unprotect-KeyBackup, New-ReleaseSignature
```

If `$rsa.Dispose()` is not available on this .NET build, use `$rsa.Clear()` in its place, except where it would delete a persisted container. `Clear()` on a persisted provider whose `PersistKeyInCsp` is `$true` only releases the handle.

- [ ] **Step 4: Implement `dev\New-SigningKey.ps1`**

```powershell
<#
.SYNOPSIS
    One-time setup of the RepairKit release signing key on the publisher's PC.
    Creates the key in this Windows user's key store, writes the public key into launcher\release-key.xml,
    and writes a passphrase-protected backup. Keep the backup offline (for example on a USB stick in a safe).
    -Restore re-imports the key from that backup on a new PC.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BackupPath,
    [string]$ContainerName = 'RepairKit-Release',
    [string]$PublicKeyPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'launcher\release-key.xml'),
    [Security.SecureString]$Passphrase,
    [int]$KeySize = 3072,
    [switch]$Restore,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseSigning.psm1') -Force

function Read-Passphrase {
    param([switch]$Confirm)
    $a = Read-Host 'Key backup passphrase (12+ characters)' -AsSecureString
    if ($Confirm) {
        $b = Read-Host 'Type it again' -AsSecureString
        $pa = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($a))
        $pb = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($b))
        if ($pa -ne $pb) { throw 'The passphrases do not match.' }
    }
    $a
}

if ((Test-ReleaseKeyContainer -ContainerName $ContainerName) -and -not $Force) {
    throw "A signing key named '$ContainerName' already exists in this user's key store. Use -Force to replace it."
}

if ($Restore) {
    if (-not $Passphrase) { $Passphrase = Read-Passphrase }
    $private = Unprotect-KeyBackup -Path $BackupPath -Passphrase $Passphrase
    Remove-ReleaseKeyContainer -ContainerName $ContainerName
    Import-ReleaseKey -ContainerName $ContainerName -PrivateXml $private
} else {
    if (-not $Passphrase) { $Passphrase = Read-Passphrase -Confirm }
    if ($Passphrase.Length -lt 12) { throw 'The passphrase must be at least 12 characters.' }
    if ((Test-Path -LiteralPath $BackupPath) -and -not $Force) { throw "$BackupPath already exists. Use -Force to overwrite it." }
    $key = New-ReleaseKey -KeySize $KeySize
    Protect-KeyBackup -PrivateXml $key.PrivateXml -Passphrase $Passphrase -Path $BackupPath
    Remove-ReleaseKeyContainer -ContainerName $ContainerName
    Import-ReleaseKey -ContainerName $ContainerName -PrivateXml $key.PrivateXml
}

$public = Get-ReleasePublicKey -ContainerName $ContainerName
$dir = Split-Path -Parent $PublicKeyPath
if ($dir) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
[IO.File]::WriteAllText($PublicKeyPath, $public, [Text.Encoding]::ASCII)
Write-Host "Signing key ready in key container '$ContainerName'." -ForegroundColor Green
Write-Host "Public key written to $PublicKeyPath (commit this file)."
if (-not $Restore) { Write-Host "Backup written to $BackupPath. Move it offline now; anyone with it and the passphrase can sign RepairKit releases." -ForegroundColor Yellow }
```

The short-passphrase test expects the message to contain `12 characters`. The length check runs before any key or file is created.

- [ ] **Step 5: Add verification to `launcher\KitUpdate.psm1`**

Insert these functions before `Export-ModuleMember`, and add them to the export list: `Get-FileSha256, Test-ManifestSignature, Read-ReleaseManifest, Test-ReleaseManifest`.

```powershell
function Get-FileSha256 {
    param([Parameter(Mandatory)][string]$Path)
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-ManifestSignature {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ManifestPath, [Parameter(Mandatory)][string]$SignaturePath, [Parameter(Mandatory)][string]$PublicKeyXml)
    try {
        $p = New-Object System.Security.Cryptography.CspParameters(24)
        $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider -ArgumentList $p
        try {
            $rsa.PersistKeyInCsp = $false
            $rsa.FromXmlString($PublicKeyXml)
            if ($rsa.KeySize -lt 2048) { return $false }
            return [bool]$rsa.VerifyData([IO.File]::ReadAllBytes($ManifestPath), 'SHA256', [IO.File]::ReadAllBytes($SignaturePath))
        } finally { $rsa.Clear() }
    } catch {
        return $false
    }
}

function Test-Sha256Text { param($Text) ([string]$Text) -match '^[0-9a-fA-F]{64}$' }

function Test-RelativeKitPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path.Contains('\') -or $Path.Contains(':') -or $Path.StartsWith('/')) { return $false }
    foreach ($seg in $Path.Split('/')) { if ($seg -eq '' -or $seg -eq '.' -or $seg -eq '..') { return $false } }
    $true
}

function Assert-FileEntries {
    param($Entries, [string]$What)
    $list = @($Entries)
    if ($list.Count -eq 0) { throw "$What has no files" }
    foreach ($f in $list) {
        if (-not (Test-RelativeKitPath ([string](Get-JsonProp $f 'path')))) { throw "$What has an unsafe path '$([string](Get-JsonProp $f 'path'))'" }
        if (-not (Test-Sha256Text (Get-JsonProp $f 'sha256'))) { throw "$What has a bad sha256 for '$([string](Get-JsonProp $f 'path'))'" }
    }
}

function Read-ReleaseManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $m = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ((Get-JsonProp $m 'schema') -ne 1) { throw 'unsupported schema' }
    $version = [string](Get-JsonProp $m 'version')
    if (-not (ConvertTo-KitVersion $version)) { throw "bad version '$version'" }
    if (-not (ConvertTo-KitVersion ([string](Get-JsonProp $m 'minLauncher')))) { throw 'bad minLauncher' }
    $zip = Get-JsonProp $m 'zip'
    if ([string](Get-JsonProp $zip 'name') -ne "repairkit-$version.zip") { throw 'zip name does not match the version' }
    if (-not (Test-Sha256Text (Get-JsonProp $zip 'sha256'))) { throw 'bad zip sha256' }
    Assert-FileEntries (Get-JsonProp $m 'files') 'files'
    $launcher = Get-JsonProp $m 'launcher'
    if (-not (ConvertTo-KitVersion ([string](Get-JsonProp $launcher 'version')))) { throw 'bad launcher version' }
    Assert-FileEntries (Get-JsonProp $launcher 'files') 'launcher'
    $m
}

function Test-ReleaseManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [Parameter(Mandatory)][string]$SignaturePath,
        [Parameter(Mandatory)][string]$PublicKeyXml,
        [string]$InstalledVersion,
        [Parameter(Mandatory)][string]$LauncherVersion
    )
    $fail = { param($r) [pscustomobject]@{ Valid = $false; Reason = $r; Manifest = $null; LauncherTooOld = $false } }
    if (-not (Test-ManifestSignature -ManifestPath $ManifestPath -SignaturePath $SignaturePath -PublicKeyXml $PublicKeyXml)) {
        return & $fail 'The release signature does not match the RepairKit release key.'
    }
    try { $m = Read-ReleaseManifest -Path $ManifestPath } catch { return & $fail "The release manifest is invalid: $($_.Exception.Message)" }
    $installed = [version]'0.0.0'
    if ($InstalledVersion) { $installed = [version]$InstalledVersion }
    if ([version][string]$m.version -le $installed) { return & $fail "Release $($m.version) is not newer than the installed $InstalledVersion." }
    [pscustomobject]@{ Valid = $true; Reason = ''; Manifest = $m; LauncherTooOld = ([version][string]$m.minLauncher -gt [version]$LauncherVersion) }
}
```

- [ ] **Step 6: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ReleaseSigning.Tests.ps1`, then `tests\unit\KitUpdate.Layout.Tests.ps1`.
Expected: all PASS.

- [ ] **Step 7: Commit**

```bash
git add dev/ReleaseSigning.psm1 dev/New-SigningKey.ps1 launcher/KitUpdate.psm1 tests/unit/ReleaseSigning.Tests.ps1
git commit -m "feat(update): release signing keys with encrypted backup, signed manifest verification"
```

---

### Task 4: Build a signed release (`dev\Build-Release.ps1`)

**Files:**
- Create: `dev\Build-Release.ps1`, `tests\helpers\Release.TestHelpers.ps1`, `tests\unit\BuildRelease.Tests.ps1`

**Interfaces:**
- Consumes:
  - `New-ReleaseSignature` (Task 3);
  - `Invoke-Tool -FilePath -ArgumentList -TimeoutSec`, which returns `{ ExitCode; Output; TimedOut; Duration }` (`engine\Common.psm1`);
  - `Test-ManifestSignature` and `Read-ReleaseManifest` (Task 3, used in tests).
- Produces:
  - `dev\Build-Release.ps1 -OutDir <string> [-Version] [-ContainerName RepairKit-Release | -PrivateKeyXml] [-PublicKeyPath] [-LauncherVersion] [-MinLauncher 1.0.0] [-RepoRoot]` returns `{ Version; OutDir; ZipPath; ManifestPath; SignaturePath }`.
  - The output folder holds `manifest.json`, `manifest.sig` and `repairkit-<ver>.zip`, so it is a valid folder update source (Ruling P2).
  - The package contains tracked files except `tests/`, `docs/`, `dev/`, `.superpowers/` and `.git*`. Its `VERSION` is set to the built version. `launcher/release-key.xml` comes from `-PublicKeyPath`, or from the repo's `launcher\release-key.xml`.
  - `tests\helpers\Release.TestHelpers.ps1` defines `New-TestRelease -Version <string> -OutDir <string> -Key <object from New-ReleaseKey> [-LauncherVersion] [-MinLauncher]`, which returns the build result. It writes the test public key to `<OutDir>\test-release-key.xml` and uses it as `-PublicKeyPath`.

- [ ] **Step 1: Write the test helper and the failing tests**

`tests\helpers\Release.TestHelpers.ps1`:

```powershell
# Dot-source in BeforeAll. Builds a signed release from this repo with a test key.
function New-TestRelease {
    param(
        [Parameter(Mandatory)][string]$Version,
        [Parameter(Mandatory)][string]$OutDir,
        [Parameter(Mandatory)]$Key,
        [string]$LauncherVersion,
        [string]$MinLauncher = '1.0.0'
    )
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    $pub = Join-Path $OutDir 'test-release-key.xml'
    [IO.File]::WriteAllText($pub, $Key.PublicXml, [Text.Encoding]::ASCII)
    $build = Join-Path $PSScriptRoot '..\..\dev\Build-Release.ps1'
    $buildArgs = @{ OutDir = $OutDir; Version = $Version; PrivateKeyXml = $Key.PrivateXml; PublicKeyPath = $pub; MinLauncher = $MinLauncher }
    if ($LauncherVersion) { $buildArgs.LauncherVersion = $LauncherVersion }
    & $build @buildArgs
}
```

`tests\unit\BuildRelease.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $script:key = New-ReleaseKey -KeySize 2048
    $script:out = Join-Path $TestDrive 'rel'
    $script:build = New-TestRelease -Version '1.4.2' -OutDir $script:out -Key $script:key -LauncherVersion '1.0.3'
    $script:manifest = Read-ReleaseManifest -Path $script:build.ManifestPath
    $script:x = Join-Path $TestDrive 'x'
    [IO.Compression.ZipFile]::ExtractToDirectory($script:build.ZipPath, $script:x)
}

Describe 'Build-Release' {
    It 'writes manifest, signature and zip into the output folder' {
        $script:build.Version | Should -Be '1.4.2'
        Test-Path -LiteralPath (Join-Path $script:out 'manifest.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:out 'manifest.sig') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:out 'repairkit-1.4.2.zip') | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:out -Directory).Count | Should -Be 0
    }
    It 'signs the manifest with the given key' {
        Test-ManifestSignature -ManifestPath $script:build.ManifestPath -SignaturePath $script:build.SignaturePath -PublicKeyXml $script:key.PublicXml | Should -BeTrue
    }
    It 'records version, launcher version, minLauncher and the zip hash' {
        $script:manifest.version | Should -Be '1.4.2'
        $script:manifest.minLauncher | Should -Be '1.0.0'
        $script:manifest.launcher.version | Should -Be '1.0.3'
        $script:manifest.zip.sha256 | Should -Be (Get-FileSha256 $script:build.ZipPath)
    }
    It 'packages the kit and leaves out tests, docs and dev tools' {
        foreach ($f in 'RepairKit-Console.ps1', 'RepairKit.cmd', 'engine\FixRunner.psm1', 'fixes\Print.Spooler.ps1', 'launcher\KitUpdate.psm1', 'labor-times.json') {
            Test-Path -LiteralPath (Join-Path $script:x $f) | Should -BeTrue -Because $f
        }
        foreach ($d in 'tests', 'docs', 'dev', '.superpowers') { Test-Path -LiteralPath (Join-Path $script:x $d) | Should -BeFalse -Because $d }
        Test-Path -LiteralPath (Join-Path $script:x '.gitignore') | Should -BeFalse
    }
    It 'stamps VERSION, the launcher version and the public key into the package' {
        (Get-Content -LiteralPath (Join-Path $script:x 'VERSION') -Raw).Trim() | Should -Be '1.4.2'
        (Get-Content -LiteralPath (Join-Path $script:x 'launcher\launcher-version.txt') -Raw).Trim() | Should -Be '1.0.3'
        (Get-Content -LiteralPath (Join-Path $script:x 'launcher\release-key.xml') -Raw) | Should -Be $script:key.PublicXml
    }
    It 'lists every packaged file with its hash, and nothing else' {
        $actual = @(Get-ChildItem -LiteralPath $script:x -Recurse -File | ForEach-Object { $_.FullName.Substring($script:x.Length + 1) -replace '\\', '/' } | Sort-Object)
        @($script:manifest.files | ForEach-Object { $_.path } | Sort-Object) | Should -Be $actual
        foreach ($f in @($script:manifest.files)) {
            Get-FileSha256 (Join-Path $script:x ($f.path -replace '/', '\')) | Should -Be $f.sha256
        }
    }
    It 'lists the launcher files relative to launcher/' {
        @($script:manifest.launcher.files | ForEach-Object { $_.path }) | Should -Contain 'KitUpdate.psm1'
        @($script:manifest.launcher.files | ForEach-Object { $_.path }) | Should -Contain 'release-key.xml'
    }
    It 'refuses a malformed version and a missing public key' {
        $b = Join-Path $PSScriptRoot '..\..\dev\Build-Release.ps1'
        { & $b -OutDir (Join-Path $TestDrive 'bad1') -Version '1.4' -PrivateKeyXml $script:key.PrivateXml -PublicKeyPath (Join-Path $script:out 'test-release-key.xml') } | Should -Throw '*1.2.3*'
        { & $b -OutDir (Join-Path $TestDrive 'bad2') -Version '1.4.3' -PrivateKeyXml $script:key.PrivateXml -PublicKeyPath (Join-Path $TestDrive 'nokey.xml') } | Should -Throw '*New-SigningKey*'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\BuildRelease.Tests.ps1`
Expected: FAIL (Build-Release.ps1 not found).

- [ ] **Step 3: Implement `dev\Build-Release.ps1`**

```powershell
<#
.SYNOPSIS
    Builds a signed RepairKit release into a folder: manifest.json, manifest.sig, repairkit-<ver>.zip.
    The folder is a valid update source by itself (a share or a master stick can serve it).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutDir,
    [string]$Version,
    [string]$ContainerName = 'RepairKit-Release',
    [string]$PrivateKeyXml,
    [string]$PublicKeyPath,
    [string]$LauncherVersion,
    [string]$MinLauncher = '1.0.0',
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'ReleaseSigning.psm1') -Force
Import-Module (Join-Path $RepoRoot 'engine\Common.psm1') -Force
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not $Version) { $Version = (Get-Content -LiteralPath (Join-Path $RepoRoot 'VERSION') -Raw).Trim() }
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version '$Version' must look like 1.2.3." }
if ($MinLauncher -notmatch '^\d+\.\d+\.\d+$') { throw "MinLauncher '$MinLauncher' must look like 1.2.3." }
if ($LauncherVersion -and $LauncherVersion -notmatch '^\d+\.\d+\.\d+$') { throw "LauncherVersion '$LauncherVersion' must look like 1.2.3." }
$keyFile = $PublicKeyPath
if (-not $keyFile) { $keyFile = Join-Path $RepoRoot 'launcher\release-key.xml' }
if (-not (Test-Path -LiteralPath $keyFile -PathType Leaf)) { throw "No release public key at $keyFile. Run dev\New-SigningKey.ps1 first." }

$git = Invoke-Tool -FilePath 'git' -ArgumentList @('-C', $RepoRoot, 'ls-files') -TimeoutSec 60
if ($git.ExitCode -ne 0) { throw "git ls-files failed: $($git.Output)" }
$excluded = '^(tests|docs|dev|\.superpowers)/|^\.git'
$tracked = @(([string]$git.Output) -split "`r?`n" | Where-Object { $_ -and $_ -notmatch $excluded })

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$stage = Join-Path $OutDir "stage-$Version"
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    foreach ($f in $tracked) {
        $src = Join-Path $RepoRoot ($f -replace '/', '\')
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { continue }
        $dst = Join-Path $stage ($f -replace '/', '\')
        New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
        Copy-Item -LiteralPath $src -Destination $dst
    }
    $ascii = [Text.Encoding]::ASCII
    [IO.File]::WriteAllText((Join-Path $stage 'VERSION'), "$Version`n", $ascii)
    New-Item -ItemType Directory -Path (Join-Path $stage 'launcher') -Force | Out-Null
    Copy-Item -LiteralPath $keyFile -Destination (Join-Path $stage 'launcher\release-key.xml') -Force
    if ($LauncherVersion) { [IO.File]::WriteAllText((Join-Path $stage 'launcher\launcher-version.txt'), "$LauncherVersion`n", $ascii) }
    $launcherVersionText = (Get-Content -LiteralPath (Join-Path $stage 'launcher\launcher-version.txt') -Raw).Trim()

    $fileEntries = @(Get-ChildItem -LiteralPath $stage -Recurse -File | ForEach-Object {
        [ordered]@{
            path = $_.FullName.Substring($stage.Length + 1) -replace '\\', '/'
            sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    } | Sort-Object { $_.path })
    $launcherEntries = @($fileEntries | Where-Object { $_.path -like 'launcher/*' } | ForEach-Object {
        [ordered]@{ path = $_.path.Substring('launcher/'.Length); sha256 = $_.sha256 }
    })

    $zipName = "repairkit-$Version.zip"
    $zipPath = Join-Path $OutDir $zipName
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath, [IO.Compression.CompressionLevel]::Optimal, $false)

    $manifest = [ordered]@{
        schema = 1
        version = $Version
        released = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
        minLauncher = $MinLauncher
        zip = [ordered]@{ name = $zipName; sha256 = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant() }
        files = $fileEntries
        launcher = [ordered]@{ version = $launcherVersionText; files = $launcherEntries }
        tools = @()
    }
    $manifestPath = Join-Path $OutDir 'manifest.json'
    $sigPath = Join-Path $OutDir 'manifest.sig'
    [IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject $manifest -Depth 6), (New-Object Text.UTF8Encoding($false)))
    if ($PrivateKeyXml) {
        New-ReleaseSignature -DataPath $manifestPath -SignaturePath $sigPath -PrivateXml $PrivateKeyXml
    } else {
        New-ReleaseSignature -DataPath $manifestPath -SignaturePath $sigPath -ContainerName $ContainerName
    }
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}

[pscustomobject]@{ Version = $Version; OutDir = $OutDir; ZipPath = $zipPath; ManifestPath = $manifestPath; SignaturePath = $sigPath }
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\BuildRelease.Tests.ps1`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add dev/Build-Release.ps1 tests/helpers/Release.TestHelpers.ps1 tests/unit/BuildRelease.Tests.ps1
git commit -m "feat(update): build signed releases into a folder update source"
```

---

### Task 5: Release sources, install and self-test (`KitUpdate.psm1`, part 3)

**Files:**
- Modify: `launcher\KitUpdate.psm1` (add functions and export them)
- Create: `tests\unit\KitUpdate.Install.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 2-4.
- Produces (exported):
  - `Get-ReleaseSource -Source <string>` returns `{ Kind = 'GitHub'|'Folder'; Owner; Repo; Path }`. An invalid source throws.
  - `Get-LatestRelease -Source <object> [-TimeoutSec 10]` returns `{ Version; Manifest; Signature; Zip }`. These are URLs (GitHub) or file paths (Folder).
  - `Save-ReleaseAsset -From <url|path> -To <path> [-TimeoutSec 300]`. Only `https://` URLs are allowed.
  - `Install-KitVersion -Layout -ZipPath -Manifest <object>` returns the installed version folder path. It throws on any mismatch and leaves nothing behind.
  - `Invoke-ChildProcess -FilePath -ArgumentList <string[]> [-TimeoutSec 120]` returns `{ ExitCode; Output; TimedOut }`.
  - `Test-KitVersion -VersionPath [-TimeoutSec 120]` returns `{ Passed; Detail }`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\KitUpdate.Install.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    $script:key = New-ReleaseKey -KeySize 2048
    $script:rel = New-TestRelease -Version '1.1.0' -OutDir (Join-Path $TestDrive 'rel110') -Key $script:key
    $script:manifest = Read-ReleaseManifest -Path $script:rel.ManifestPath
    function New-Layout { $l = Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))); New-Item -ItemType Directory -Path $l.Versions -Force | Out-Null; $l }
    function Copy-Manifest { param($M) $M | ConvertTo-Json -Depth 6 | ConvertFrom-Json }
}

Describe 'Release sources' {
    It 'parses github:owner/repo' {
        $s = Get-ReleaseSource -Source 'github:my-shop/RepairKit'
        $s.Kind | Should -Be 'GitHub'; $s.Owner | Should -Be 'my-shop'; $s.Repo | Should -Be 'RepairKit'
    }
    It 'accepts an existing folder and rejects anything else' {
        (Get-ReleaseSource -Source $script:rel.OutDir).Kind | Should -Be 'Folder'
        { Get-ReleaseSource -Source (Join-Path $TestDrive 'missing') } | Should -Throw '*github:owner/repo*'
        { Get-ReleaseSource -Source 'github:bad name/x' } | Should -Throw
    }
    It 'reads the latest release from a folder' {
        $r = Get-LatestRelease -Source (Get-ReleaseSource -Source $script:rel.OutDir)
        $r.Version | Should -Be '1.1.0'
        $r.Manifest | Should -Be $script:rel.ManifestPath
        $r.Signature | Should -Be $script:rel.SignaturePath
        $r.Zip | Should -Be $script:rel.ZipPath
    }
    It 'reads the latest release from GitHub (mocked)' {
        Mock Invoke-RestMethod -ModuleName KitUpdate {
            [pscustomobject]@{ tag_name = 'v1.2.3'; assets = @(
                [pscustomobject]@{ name = 'manifest.json'; browser_download_url = 'https://github.com/o/r/releases/download/v1.2.3/manifest.json' },
                [pscustomobject]@{ name = 'manifest.sig'; browser_download_url = 'https://github.com/o/r/releases/download/v1.2.3/manifest.sig' },
                [pscustomobject]@{ name = 'repairkit-1.2.3.zip'; browser_download_url = 'https://github.com/o/r/releases/download/v1.2.3/repairkit-1.2.3.zip' }) }
        }
        $r = Get-LatestRelease -Source (Get-ReleaseSource -Source 'github:o/r') -TimeoutSec 7
        $r.Version | Should -Be '1.2.3'
        $r.Zip | Should -Be 'https://github.com/o/r/releases/download/v1.2.3/repairkit-1.2.3.zip'
        Should -Invoke Invoke-RestMethod -ModuleName KitUpdate -Times 1 -ParameterFilter { $Uri -eq 'https://api.github.com/repos/o/r/releases/latest' -and $TimeoutSec -eq 7 -and $Headers['User-Agent'] }
    }
    It 'throws when a GitHub release lacks an asset or has a non-version tag' {
        Mock Invoke-RestMethod -ModuleName KitUpdate { [pscustomobject]@{ tag_name = 'v1.2.3'; assets = @([pscustomobject]@{ name = 'manifest.json'; browser_download_url = 'https://x/manifest.json' }) } }
        { Get-LatestRelease -Source (Get-ReleaseSource -Source 'github:o/r') } | Should -Throw '*manifest.sig*'
        Mock Invoke-RestMethod -ModuleName KitUpdate { [pscustomobject]@{ tag_name = 'latest'; assets = @() } }
        { Get-LatestRelease -Source (Get-ReleaseSource -Source 'github:o/r') } | Should -Throw '*not a version*'
    }
    It 'copies folder assets and refuses plain http' {
        $to = Join-Path $TestDrive 'copied.json'
        Save-ReleaseAsset -From $script:rel.ManifestPath -To $to
        (Get-FileSha256 $to) | Should -Be (Get-FileSha256 $script:rel.ManifestPath)
        { Save-ReleaseAsset -From 'http://example.com/x.zip' -To (Join-Path $TestDrive 'x.zip') } | Should -Throw '*https*'
    }
    It 'downloads https assets with a timeout (mocked)' {
        Mock Invoke-WebRequest -ModuleName KitUpdate { }
        Save-ReleaseAsset -From 'https://github.com/o/r/a.zip' -To (Join-Path $TestDrive 'a.zip') -TimeoutSec 42
        Should -Invoke Invoke-WebRequest -ModuleName KitUpdate -Times 1 -ParameterFilter { $Uri -eq 'https://github.com/o/r/a.zip' -and $TimeoutSec -eq 42 -and $UseBasicParsing }
    }
}

Describe 'Install-KitVersion' {
    It 'installs a release whose files match the manifest' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        $p | Should -Be (Join-Path $l.Versions '1.1.0')
        Test-Path -LiteralPath (Join-Path $p 'RepairKit-Console.ps1') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $p 'VERSION') -Raw).Trim() | Should -Be '1.1.0'
        Test-Path -LiteralPath "$p.tmp" | Should -BeFalse
    }
    It 'rejects a zip whose checksum differs' {
        $l = New-Layout
        $bad = Join-Path $TestDrive 'bad.zip'; Copy-Item -LiteralPath $script:rel.ZipPath -Destination $bad
        $fs = [IO.File]::Open($bad, 'Append'); $fs.WriteByte(0); $fs.Close()
        { Install-KitVersion -Layout $l -ZipPath $bad -Manifest $script:manifest } | Should -Throw '*checksum*'
        @(Get-ChildItem -LiteralPath $l.Versions).Count | Should -Be 0
    }
    It 'rejects a changed file' {
        $l = New-Layout
        $m = Copy-Manifest $script:manifest
        ($m.files | Where-Object { $_.path -eq 'RepairKit-Console.ps1' }).sha256 = ('0' * 64)
        { Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $m } | Should -Throw '*RepairKit-Console.ps1*'
        @(Get-ChildItem -LiteralPath $l.Versions).Count | Should -Be 0
    }
    It 'rejects a file the manifest does not list, and a listed file that is missing' {
        $l = New-Layout
        $m = Copy-Manifest $script:manifest
        $m.files = @($m.files | Where-Object { $_.path -ne 'VERSION' })
        { Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $m } | Should -Throw '*Unexpected file: VERSION*'
        $m2 = Copy-Manifest $script:manifest
        $m2.files = @($m2.files) + [pscustomobject]@{ path = 'engine/Ghost.psm1'; sha256 = ('1' * 64) }
        { Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $m2 } | Should -Throw '*Missing file: engine/Ghost.psm1*'
    }
    It 'replaces a leftover folder of the same version' {
        $l = New-Layout
        $old = Join-Path $l.Versions '1.1.0'; New-Item -ItemType Directory -Path $old | Out-Null
        Set-Content -LiteralPath (Join-Path $old 'stale.txt') -Value 'x'
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        Test-Path -LiteralPath (Join-Path $p 'stale.txt') | Should -BeFalse
    }
}

Describe 'Child processes and the self-test' {
    It 'captures exit code and output' {
        $r = Invoke-ChildProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-Command', 'Write-Output "hi there"; exit 3') -TimeoutSec 60
        $r.ExitCode | Should -Be 3
        $r.Output | Should -Match 'hi there'
        $r.TimedOut | Should -BeFalse
    }
    It 'kills a child that runs too long' {
        $r = Invoke-ChildProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 30') -TimeoutSec 2
        $r.TimedOut | Should -BeTrue
    }
    It 'passes an installed release' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        $t = Test-KitVersion -VersionPath $p
        $t.Detail | Should -Match 'passed'
        $t.Passed | Should -BeTrue
    }
    It 'fails a version with a file that does not parse' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        Add-Content -LiteralPath (Join-Path $p 'engine\Common.psm1') -Value 'function Broken {'
        $t = Test-KitVersion -VersionPath $p
        $t.Passed | Should -BeFalse
        $t.Detail | Should -Match 'Common.psm1'
    }
    It 'fails a version whose console lists no fixes' {
        $l = New-Layout
        $p = Install-KitVersion -Layout $l -ZipPath $script:rel.ZipPath -Manifest $script:manifest
        Get-ChildItem -LiteralPath (Join-Path $p 'fixes') -File | Remove-Item
        $t = Test-KitVersion -VersionPath $p
        $t.Passed | Should -BeFalse
        $t.Detail | Should -Match 'no fixes'
    }
    It 'fails a folder without a console' {
        (Test-KitVersion -VersionPath $TestDrive).Passed | Should -BeFalse
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitUpdate.Install.Tests.ps1`
Expected: FAIL (functions not found).

- [ ] **Step 3: Implement (add to `launcher\KitUpdate.psm1` and export)**

Add to the export list: `Get-ReleaseSource, Get-LatestRelease, Save-ReleaseAsset, Install-KitVersion, Invoke-ChildProcess, Test-KitVersion`.

```powershell
$script:UserAgent = 'RepairKit-Updater'

function Enable-Tls12 {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}

function Get-ReleaseSource {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Source)
    if ($Source -match '^github:([A-Za-z0-9-]+)/([A-Za-z0-9._-]+)$') {
        return [pscustomobject]@{ Kind = 'GitHub'; Owner = $Matches[1]; Repo = $Matches[2]; Path = $null }
    }
    if ($Source -notmatch '^github:' -and (Test-Path -LiteralPath $Source -PathType Container)) {
        return [pscustomobject]@{ Kind = 'Folder'; Owner = $null; Repo = $null; Path = (Resolve-Path -LiteralPath $Source).Path }
    }
    throw "Update source '$Source' is neither github:owner/repo nor an existing folder."
}

function Get-LatestRelease {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Source, [int]$TimeoutSec = 10)
    if ($Source.Kind -eq 'Folder') {
        $mp = Join-Path $Source.Path 'manifest.json'
        if (-not (Test-Path -LiteralPath $mp -PathType Leaf)) { throw "No manifest.json in $($Source.Path)." }
        $m = Get-Content -LiteralPath $mp -Raw | ConvertFrom-Json
        $ver = [string](Get-JsonProp $m 'version')
        $zipName = [string](Get-JsonProp (Get-JsonProp $m 'zip') 'name')
        if (-not (ConvertTo-KitVersion $ver) -or -not $zipName) { throw "The manifest in $($Source.Path) has no valid version or zip name." }
        return [pscustomobject]@{ Version = $ver; Manifest = $mp; Signature = (Join-Path $Source.Path 'manifest.sig'); Zip = (Join-Path $Source.Path $zipName) }
    }
    Enable-Tls12
    $headers = @{ 'User-Agent' = $script:UserAgent; 'Accept' = 'application/vnd.github+json' }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$($Source.Owner)/$($Source.Repo)/releases/latest" -Headers $headers -TimeoutSec $TimeoutSec -UseBasicParsing
    $tag = [string](Get-JsonProp $rel 'tag_name')
    $ver = $tag.TrimStart('v', 'V')
    if (-not (ConvertTo-KitVersion $ver)) { throw "The latest release tag '$tag' is not a version." }
    $urls = @{}
    foreach ($name in @('manifest.json', 'manifest.sig', "repairkit-$ver.zip")) {
        $asset = @(Get-JsonProp $rel 'assets') | Where-Object { [string](Get-JsonProp $_ 'name') -eq $name } | Select-Object -First 1
        if (-not $asset) { throw "Release $tag has no $name." }
        $urls[$name] = [string](Get-JsonProp $asset 'browser_download_url')
    }
    [pscustomobject]@{ Version = $ver; Manifest = $urls['manifest.json']; Signature = $urls['manifest.sig']; Zip = $urls["repairkit-$ver.zip"] }
}

function Save-ReleaseAsset {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$From, [Parameter(Mandatory)][string]$To, [int]$TimeoutSec = 300)
    if ($From -match '^https://') {
        Enable-Tls12
        Invoke-WebRequest -Uri $From -OutFile $To -UseBasicParsing -TimeoutSec $TimeoutSec -Headers @{ 'User-Agent' = $script:UserAgent }
        return
    }
    if ($From -match '^[a-zA-Z][a-zA-Z0-9+.-]*://') { throw "Only https downloads are allowed: $From" }
    Copy-Item -LiteralPath $From -Destination $To -Force
}

function Install-KitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$ZipPath, [Parameter(Mandatory)]$Manifest)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if ((Get-FileSha256 $ZipPath) -ne ([string]$Manifest.zip.sha256).ToLowerInvariant()) {
        throw 'The download is damaged: the zip checksum does not match the signed manifest.'
    }
    $version = [string]$Manifest.version
    New-Item -ItemType Directory -Path $Layout.Versions -Force | Out-Null
    $final = Join-Path $Layout.Versions $version
    $tmp = [IO.Path]::GetFullPath("$final.tmp")
    foreach ($p in @($tmp, $final)) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force } }
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $tmp)
        $expected = @{}
        foreach ($f in @($Manifest.files)) { $expected[[string]$f.path] = ([string]$f.sha256).ToLowerInvariant() }
        $problems = New-Object System.Collections.Generic.List[string]
        $seen = @{}
        foreach ($a in Get-ChildItem -LiteralPath $tmp -Recurse -File) {
            $rel = $a.FullName.Substring($tmp.Length + 1) -replace '\\', '/'
            $seen[$rel] = $true
            if (-not $expected.ContainsKey($rel)) { $problems.Add("Unexpected file: $rel"); continue }
            if ((Get-FileSha256 $a.FullName) -ne $expected[$rel]) { $problems.Add("Changed file: $rel") }
        }
        foreach ($k in $expected.Keys) { if (-not $seen.ContainsKey($k)) { $problems.Add("Missing file: $k") } }
        if ($problems.Count -gt 0) {
            throw ('The release files do not match the signed manifest. ' + (@($problems | Select-Object -First 3) -join '; '))
        }
        Rename-Item -LiteralPath $tmp -NewName (Split-Path -Leaf $final)
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    }
    $final
}

function Invoke-ChildProcess {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList = @(), [int]$TimeoutSec = 120)
    $quoted = foreach ($a in @($ArgumentList)) {
        if ($a -eq '' -or $a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (@($quoted) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    $done = $p.WaitForExit($TimeoutSec * 1000)
    if (-not $done) {
        try { $p.Kill() } catch { }
        [void]$p.WaitForExit(5000)
    } else {
        $p.WaitForExit()
    }
    $text = ''
    if ($out.Wait(5000)) { $text += $out.Result }
    if ($err.Wait(5000)) { $text += $err.Result }
    $code = -1
    if ($done) { $code = $p.ExitCode }
    [pscustomobject]@{ ExitCode = $code; Output = $text; TimedOut = (-not $done) }
}

function Test-KitVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$VersionPath, [int]$TimeoutSec = 120)
    $fail = { param($d) [pscustomobject]@{ Passed = $false; Detail = $d } }
    $console = Join-Path $VersionPath 'RepairKit-Console.ps1'
    if (-not (Test-Path -LiteralPath $console -PathType Leaf)) { return & $fail 'RepairKit-Console.ps1 is missing.' }
    $root = [IO.Path]::GetFullPath($VersionPath).TrimEnd('\')
    foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -File | Where-Object { $_.Extension -eq '.ps1' -or $_.Extension -eq '.psm1' }) {
        $tokens = $null; $errs = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
        if ($errs -and @($errs).Count -gt 0) {
            return & $fail ("Does not parse: {0}: {1}" -f $f.FullName.Substring($root.Length + 1), @($errs)[0].Message)
        }
    }
    $r = Invoke-ChildProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $console, '-ListFixes') -TimeoutSec $TimeoutSec
    if ($r.TimedOut) { return & $fail "Listing fixes timed out after $TimeoutSec s." }
    if ($r.ExitCode -ne 0) { return & $fail "Listing fixes exited with code $($r.ExitCode)." }
    if ($r.Output -notmatch '(?m)^[A-Za-z]+\.[A-Za-z]+\s') { return & $fail 'The console listed no fixes.' }
    [pscustomobject]@{ Passed = $true; Detail = 'Self-test passed.' }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitUpdate.Install.Tests.ps1`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add launcher/KitUpdate.psm1 tests/unit/KitUpdate.Install.Tests.ps1
git commit -m "feat(update): GitHub and folder release sources, verified install, bounded self-test"
```

---

### Task 6: Update orchestration, launcher staging and rollback (`KitUpdate.psm1`, part 4)

**Files:**
- Modify: `launcher\KitUpdate.psm1` (add functions and export them)
- Create: `tests\unit\KitUpdate.Update.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 2-5.
- Produces (exported):
  - `Save-LauncherUpdate -Layout -VersionPath -Manifest -Destination <string>`. It copies the release's launcher files, checks them against `manifest.launcher.files` and replaces `Destination`. When `Destination` is `Layout.LauncherNew` it also writes the `verified` marker, which contains the launcher version.
  - `Invoke-KitUpdate -Layout -Source <string> -PublicKeyXml <string> -LauncherVersion <string> [-InstallLauncher] [-TimeoutSec 10] [-DownloadTimeoutSec 300]` returns `{ Updated; Version; Reason; LauncherStaged }`. It never throws.
  - `Invoke-KitRollback -Layout` returns `{ RolledBack; From; To; Reason }` and sets the hold (Ruling P1).

- [ ] **Step 1: Write the failing tests**

`tests\unit\KitUpdate.Update.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    $script:key = New-ReleaseKey -KeySize 2048
    $script:otherKey = New-ReleaseKey -KeySize 2048
    $script:r100 = New-TestRelease -Version '1.0.0' -OutDir (Join-Path $TestDrive 'r100') -Key $script:key
    $script:r101 = New-TestRelease -Version '1.0.1' -OutDir (Join-Path $TestDrive 'r101') -Key $script:key -LauncherVersion '1.0.1'
    $script:rWrongKey = New-TestRelease -Version '1.0.2' -OutDir (Join-Path $TestDrive 'rwrong') -Key $script:otherKey
    $script:rNeedsLauncher = New-TestRelease -Version '1.0.3' -OutDir (Join-Path $TestDrive 'rneeds') -Key $script:key -LauncherVersion '2.0.0' -MinLauncher '2.0.0'
    $script:tampered = Join-Path $TestDrive 'rtampered'
    Copy-Item -LiteralPath $script:r101.OutDir -Destination $script:tampered -Recurse
    $mp = Join-Path $script:tampered 'manifest.json'
    (Get-Content -LiteralPath $mp -Raw).Replace('"version":  "1.0.1"', '"version":  "1.0.9"') | Set-Content -LiteralPath $mp -Encoding ASCII -NoNewline
    function New-Layout { Get-KitLayout -Root (Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))) }
    function Update { param($Layout, $Source, [string]$Launcher = '1.0.0', [switch]$InstallLauncher)
        Invoke-KitUpdate -Layout $Layout -Source $Source -PublicKeyXml $script:key.PublicXml -LauncherVersion $Launcher -InstallLauncher:$InstallLauncher }
}

Describe 'Invoke-KitUpdate' {
    It 'installs the first version on an empty stick and installs the launcher directly' {
        $l = New-Layout
        $r = Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher
        $r.Updated | Should -BeTrue
        $r.Version | Should -Be '1.0.0'
        $r.Reason | Should -Match 'Installed RepairKit 1.0.0'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        Test-Path -LiteralPath (Join-Path $l.Launcher 'Start-RepairKit.ps1') | Should -BeTrue
        Test-Path -LiteralPath $l.LauncherNew | Should -BeFalse
        Test-Path -LiteralPath $l.Staging | Should -BeFalse
    }
    It 'updates to a newer release, keeps the previous version and stages a newer launcher' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:r101.OutDir
        $r.Updated | Should -BeTrue
        $r.Reason | Should -Match '1.0.0 -> 1.0.1'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.1'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.1', '1.0.0')
        $r.LauncherStaged | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $l.LauncherNew 'verified') -Raw).Trim() | Should -Be '1.0.1'
        Test-Path -LiteralPath (Join-Path $l.LauncherNew 'KitUpdate.psm1') | Should -BeTrue
    }
    It 'says up to date and does nothing for the same or an older release' {
        $l = New-Layout
        Update $l $script:r101.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:r101.OutDir -Launcher '1.0.1'
        $r.Updated | Should -BeFalse; $r.Reason | Should -Match 'up to date'
        $r = Update $l $script:r100.OutDir -Launcher '1.0.1'
        $r.Updated | Should -BeFalse
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.1'
    }
    It 'rejects a release signed with another key' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:rWrongKey.OutDir
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'rejected.*signature'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.0')
    }
    It 'rejects a tampered manifest' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:tampered
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'signature'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
    }
    It 'stages the launcher but does not switch when the release needs a newer launcher' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l $script:rNeedsLauncher.OutDir
        $r.Updated | Should -BeFalse
        $r.LauncherStaged | Should -BeTrue
        $r.Reason | Should -Match 'restart RepairKit'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        (Get-Content -LiteralPath (Join-Path $l.LauncherNew 'verified') -Raw).Trim() | Should -Be '2.0.0'
    }
    It 'keeps the current version when the source is unreachable' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Update $l (Join-Path $TestDrive 'nowhere')
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'Update check failed'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
    }
    It 'throws away a version that fails its self-test' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Mock Test-KitVersion -ModuleName KitUpdate { [pscustomobject]@{ Passed = $false; Detail = 'boom' } }
        $r = Update $l $script:r101.OutDir
        $r.Updated | Should -BeFalse
        $r.Reason | Should -Match 'self-test: boom'
        @(Get-InstalledKitVersions -Layout $l) | Should -Be @('1.0.0')
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
    }
}

Describe 'Rollback and hold' {
    It 'rolls back to the previous version and holds the bad one' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Update $l $script:r101.OutDir | Out-Null
        $r = Invoke-KitRollback -Layout $l
        $r.RolledBack | Should -BeTrue
        $r.From | Should -Be '1.0.1'; $r.To | Should -Be '1.0.0'
        Get-CurrentKitVersion -Layout $l | Should -Be '1.0.0'
        Get-KitHold -Layout $l | Should -Be '1.0.1'
        $u = Update $l $script:r101.OutDir
        $u.Updated | Should -BeFalse
        $u.Reason | Should -Match 'on hold'
    }
    It 'clears the hold when a newer release installs' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        Set-KitHold -Layout $l -Version '1.0.0'
        Update $l $script:r101.OutDir | Out-Null
        Get-KitHold -Layout $l | Should -BeNullOrEmpty
    }
    It 'says so when there is nothing to roll back to' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $r = Invoke-KitRollback -Layout $l
        $r.RolledBack | Should -BeFalse
        $r.Reason | Should -Match 'No earlier'
    }
}

Describe 'Save-LauncherUpdate' {
    It 'refuses launcher files that do not match the manifest' {
        $l = New-Layout
        Update $l $script:r100.OutDir -Launcher '0.0.0' -InstallLauncher | Out-Null
        $vp = Join-Path $l.Versions '1.0.0'
        Add-Content -LiteralPath (Join-Path $vp 'launcher\KitUpdate.psm1') -Value '# changed'
        $m = Read-ReleaseManifest -Path $script:r100.ManifestPath
        { Save-LauncherUpdate -Layout $l -VersionPath $vp -Manifest $m -Destination $l.LauncherNew } | Should -Throw '*KitUpdate.psm1*'
        Test-Path -LiteralPath $l.LauncherNew | Should -BeFalse
    }
}
```

`(Get-Content ...).Replace('"version":  "1.0.1"', ...)` relies on PowerShell 5.1's `ConvertTo-Json` writing two spaces after the colon. If the build writes a different spacing, change the test to use a regex replace: `-replace '("version":\s*)"1\.0\.1"', '$1"1.0.9"'`. Do not weaken the assertion.

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitUpdate.Update.Tests.ps1`
Expected: FAIL (functions not found).

- [ ] **Step 3: Implement (add to `launcher\KitUpdate.psm1` and export)**

Add to the export list: `Save-LauncherUpdate, Invoke-KitUpdate, Invoke-KitRollback`.

```powershell
function Save-LauncherUpdate {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$VersionPath, [Parameter(Mandatory)]$Manifest, [Parameter(Mandatory)][string]$Destination)
    $srcRoot = Join-Path $VersionPath 'launcher'
    $tmp = "$Destination.tmp"
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        foreach ($f in @($Manifest.launcher.files)) {
            $rel = ([string]$f.path) -replace '/', '\'
            $src = Join-Path $srcRoot $rel
            if (-not (Test-Path -LiteralPath $src -PathType Leaf) -or (Get-FileSha256 $src) -ne ([string]$f.sha256).ToLowerInvariant()) {
                throw "A launcher file does not match the signed manifest: $($f.path)"
            }
            $dst = Join-Path $tmp $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst
        }
        if ($Destination -eq $Layout.LauncherNew) {
            [IO.File]::WriteAllText((Join-Path $tmp 'verified'), [string]$Manifest.launcher.version, [Text.Encoding]::ASCII)
        }
        if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force }
        Rename-Item -LiteralPath $tmp -NewName (Split-Path -Leaf $Destination)
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Invoke-KitUpdate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Layout,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$PublicKeyXml,
        [Parameter(Mandatory)][string]$LauncherVersion,
        [switch]$InstallLauncher,
        [int]$TimeoutSec = 10,
        [int]$DownloadTimeoutSec = 300
    )
    $current = Get-CurrentKitVersion -Layout $Layout
    $res = [pscustomobject]@{ Updated = $false; Version = $current; Reason = ''; LauncherStaged = $false }
    $installedPath = $null
    $switched = $false
    $keepInstalled = $false
    try {
        $src = Get-ReleaseSource -Source $Source
        $latest = Get-LatestRelease -Source $src -TimeoutSec $TimeoutSec
        $installedV = [version]'0.0.0'
        if ($current) { $installedV = [version]$current }
        if ([version]$latest.Version -le $installedV) { $res.Reason = "RepairKit $current is up to date."; return $res }
        $hold = Get-KitHold -Layout $Layout
        if ($hold -and [version]$latest.Version -le [version]$hold) {
            $res.Reason = "Release $($latest.Version) is on hold after a rollback; waiting for a newer release."
            return $res
        }
        Clear-KitStaging -Layout $Layout
        $mp = Join-Path $Layout.Staging 'manifest.json'
        $sp = Join-Path $Layout.Staging 'manifest.sig'
        Save-ReleaseAsset -From $latest.Manifest -To $mp -TimeoutSec $DownloadTimeoutSec
        Save-ReleaseAsset -From $latest.Signature -To $sp -TimeoutSec $DownloadTimeoutSec
        $checkLauncher = $LauncherVersion
        if ($InstallLauncher) { $checkLauncher = '999.999.999' }
        $check = Test-ReleaseManifest -ManifestPath $mp -SignaturePath $sp -PublicKeyXml $PublicKeyXml -InstalledVersion $current -LauncherVersion $checkLauncher
        if (-not $check.Valid) { $res.Reason = "Update $($latest.Version) rejected: $($check.Reason)"; return $res }
        $m = $check.Manifest
        $newVersion = [string]$m.version
        if ($newVersion -ne $latest.Version) { $res.Reason = "Update $($latest.Version) rejected: the signed manifest is for version $newVersion."; return $res }
        $zp = Join-Path $Layout.Staging ([string]$m.zip.name)
        Save-ReleaseAsset -From $latest.Zip -To $zp -TimeoutSec $DownloadTimeoutSec
        $installedPath = Install-KitVersion -Layout $Layout -ZipPath $zp -Manifest $m
        $test = Test-KitVersion -VersionPath $installedPath
        if (-not $test.Passed) { $res.Reason = "Update $newVersion failed its self-test: $($test.Detail)"; return $res }
        if ($InstallLauncher) {
            Save-LauncherUpdate -Layout $Layout -VersionPath $installedPath -Manifest $m -Destination $Layout.Launcher
        } elseif ([version][string]$m.launcher.version -gt [version]$LauncherVersion) {
            Save-LauncherUpdate -Layout $Layout -VersionPath $installedPath -Manifest $m -Destination $Layout.LauncherNew
            $res.LauncherStaged = $true
        }
        if ($check.LauncherTooOld) {
            $keepInstalled = $true
            $res.Reason = "RepairKit $newVersion needs a newer launcher. The launcher update is staged; restart RepairKit to finish updating."
            return $res
        }
        Set-CurrentKitVersion -Layout $Layout -Version $newVersion
        $switched = $true
        Clear-KitHold -Layout $Layout
        $keep = @($newVersion)
        if ($current) { $keep += $current }
        Remove-OldKitVersions -Layout $Layout -Keep $keep
        $res.Updated = $true
        $res.Version = $newVersion
        if ($current) { $res.Reason = "Updated RepairKit $current -> $newVersion." } else { $res.Reason = "Installed RepairKit $newVersion." }
        return $res
    } catch {
        $res.Reason = "Update check failed: $($_.Exception.Message)"
        return $res
    } finally {
        if ($installedPath -and -not $switched -and -not $keepInstalled -and (Test-Path -LiteralPath $installedPath)) {
            Remove-Item -LiteralPath $installedPath -Recurse -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $Layout.Staging) { Remove-Item -LiteralPath $Layout.Staging -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-KitRollback {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    $cur = Get-CurrentKitVersion -Layout $Layout
    $prev = $null
    if ($cur) { $prev = @(Get-InstalledKitVersions -Layout $Layout) | Where-Object { [version]$_ -lt [version]$cur } | Select-Object -First 1 }
    if (-not $prev) {
        return [pscustomobject]@{ RolledBack = $false; From = $cur; To = $null; Reason = 'No earlier RepairKit version is kept on this stick.' }
    }
    Set-CurrentKitVersion -Layout $Layout -Version $prev
    Set-KitHold -Layout $Layout -Version $cur
    [pscustomobject]@{ RolledBack = $true; From = $cur; To = $prev; Reason = "Rolled back RepairKit $cur -> $prev. Version $cur will not be installed again; the next newer release will be." }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\KitUpdate.Update.Tests.ps1`
Expected: all PASS.

- [ ] **Step 5: Commit**

```bash
git add launcher/KitUpdate.psm1 tests/unit/KitUpdate.Update.Tests.ps1
git commit -m "feat(update): update orchestration with launcher staging, rollback and hold"
```

---

### Task 7: Launcher, starter, stick creation and read-only media

**Files:**
- Modify: `launcher\KitUpdate.psm1` (add `Read-KitSettings`, `New-KitFolderSecurity`, `Copy-KitToLocal`, and export them)
- Create: `launcher\Start-RepairKit.ps1`, `launcher\New-RepairKitStick.ps1`, `tests\unit\Launcher.Tests.ps1`
- Replace: `RepairKit.cmd` (CRLF)

**Interfaces:**
- Consumes: Tasks 2-6. The console's parameters `-OutputRoot`, `-LaborTimesPath` and `-ListFixes` (`RepairKit-Console.ps1`).
- Produces:
  - `Read-KitSettings -Layout` returns `{ UpdateSource }` (string or `$null`), read from `config\settings.json` (`{"updateSource": "..."}`).
  - `New-KitFolderSecurity` returns a `DirectorySecurity` that grants only Administrators (S-1-5-32-544) and SYSTEM (S-1-5-18) FullControl, inherited, with inheritance from the parent removed.
  - `Copy-KitToLocal -Layout -LocalRoot [-NoAcl]` returns the local layout. It copies the launcher, the current version and any `config\` files missing locally.
  - `launcher\Start-RepairKit.ps1 [-Root] [-NoUpdate] [-Rollback] [-CopyToLocal] [-LocalRoot] [-NoLocalAcl] [<console args>...]` exits with the console's exit code: 1 if no version is installed, 0 or 1 for `-Rollback`.
  - `launcher\New-RepairKitStick.ps1 -Target <path> -Source <source> [-PublicKeyPath]` creates a ready stick or folder.
  - `RepairKit.cmd`: the starter. `RK_TEST=1` skips elevation and the final pause (Ruling P4).

- [ ] **Step 1: Write the failing tests**

`tests\unit\Launcher.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\ReleaseSigning.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\launcher\KitUpdate.psm1') -Force
    . (Join-Path $PSScriptRoot '..\helpers\Release.TestHelpers.ps1')
    $script:key = New-ReleaseKey -KeySize 2048
    $script:r100 = New-TestRelease -Version '1.0.0' -OutDir (Join-Path $TestDrive 'r100') -Key $script:key
    $script:r101 = New-TestRelease -Version '1.0.1' -OutDir (Join-Path $TestDrive 'r101') -Key $script:key
    $script:pub = Join-Path $script:r100.OutDir 'test-release-key.xml'
    $script:maker = Join-Path $PSScriptRoot '..\..\launcher\New-RepairKitStick.ps1'
    function New-Stick {
        param([string]$Name, [string]$Source = $script:r100.OutDir)
        $t = Join-Path $TestDrive $Name
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:maker -Target $t -Source $Source -PublicKeyPath $script:pub | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "New-RepairKitStick failed with $LASTEXITCODE" }
        $t
    }
    function Set-StickSource { param([string]$Stick, [string]$Source)
        $p = Join-Path $Stick 'config\settings.json'
        ([ordered]@{ updateSource = $Source } | ConvertTo-Json) | Set-Content -LiteralPath $p -Encoding ASCII }
    function Invoke-Launcher { param([string]$Stick, [string[]]$Arguments)
        $l = Join-Path $Stick 'kit\launcher\Start-RepairKit.ps1'
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $l @Arguments 2>&1
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String) } }
}

Describe 'New-RepairKitStick' {
    It 'lays out a working stick from an update source' {
        $s = New-Stick 'stick1'
        Test-Path -LiteralPath (Join-Path $s 'RepairKit.cmd') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\Start-RepairKit.ps1') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\verified') | Should -BeFalse
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
        Test-Path -LiteralPath (Join-Path $s 'config\labor-times.json') | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $s 'config\settings.json') -Raw | ConvertFrom-Json).updateSource | Should -Be $script:r100.OutDir
        foreach ($d in 'cache', 'tools', 'output') { Test-Path -LiteralPath (Join-Path $s $d) | Should -BeTrue }
    }
    It 'keeps existing config files' {
        $s = New-Stick 'stick2'
        Set-Content -LiteralPath (Join-Path $s 'config\labor-times.json') -Value '{"custom":true}' -Encoding ASCII
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:maker -Target $s -Source $script:r100.OutDir -PublicKeyPath $script:pub | Out-Null
        (Get-Content -LiteralPath (Join-Path $s 'config\labor-times.json') -Raw) | Should -Match 'custom'
    }
}

Describe 'Start-RepairKit' {
    It 'updates at startup, then runs the new version' {
        $s = New-Stick 'up1'
        Set-StickSource $s $script:r101.OutDir
        $r = Invoke-Launcher $s @('-ListFixes')
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'Updated RepairKit 1.0.0 -> 1.0.1'
        $r.Text | Should -Match 'Print\.Spooler'
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.1'
    }
    It 'skips the update with -NoUpdate' {
        $s = New-Stick 'up2'
        Set-StickSource $s $script:r101.OutDir
        (Invoke-Launcher $s @('-NoUpdate', '-ListFixes')).Code | Should -Be 0
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
    }
    It 'does not update while a session is unfinished' {
        $s = New-Stick 'up3'
        Set-StickSource $s $script:r101.OutDir
        $d = Join-Path $s 'output\T-1'; New-Item -ItemType Directory -Path $d | Out-Null
        '{"State":"PendingReboot","StartedAt":"2026-12-17T10:00:00","KitVersion":"1.0.0"}' | Set-Content -LiteralPath (Join-Path $d 'session.json') -Encoding ASCII
        $r = Invoke-Launcher $s @('-ListFixes')
        $r.Text | Should -Match 'unfinished session'
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
    }
    It 'runs without updating when no update source is set' {
        $s = New-Stick 'up4'
        Remove-Item -LiteralPath (Join-Path $s 'config\settings.json')
        $r = Invoke-Launcher $s @('-ListFixes')
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'no update source'
    }
    It 'rolls back with -Rollback -Yes' {
        $s = New-Stick 'up5'
        Set-StickSource $s $script:r101.OutDir
        Invoke-Launcher $s @('-ListFixes') | Out-Null
        $r = Invoke-Launcher $s @('-Rollback', '-Yes')
        $r.Code | Should -Be 0
        $r.Text | Should -Match 'Rolled back RepairKit 1.0.1 -> 1.0.0'
        (Get-Content -LiteralPath (Join-Path $s 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.0'
    }
    It 'fails clearly when no version is installed' {
        $s = New-Stick 'up6'
        Remove-Item -LiteralPath (Join-Path $s 'kit\versions') -Recurse -Force
        $r = Invoke-Launcher $s @('-NoUpdate', '-ListFixes')
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'No RepairKit version is installed'
    }
}

Describe 'Read-only media' {
    It 'runs from read-only media without updating, and copies to this PC with -CopyToLocal' {
        $s = New-Stick 'ro'
        Set-StickSource $s $script:r101.OutDir
        $kit = Join-Path $s 'kit'
        $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $deny = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'CreateFiles, CreateDirectories, WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
        $acl = Get-Acl -LiteralPath $kit; $acl.AddAccessRule($deny); Set-Acl -LiteralPath $kit -AclObject $acl
        try {
            $local = Join-Path $TestDrive 'local'
            $r = Invoke-Launcher $s @('-LocalRoot', $local, '-ListFixes')
            $r.Code | Should -Be 0
            $r.Text | Should -Match 'read-only'
            (Get-Content -LiteralPath (Join-Path $kit 'current.txt') -Raw).Trim() | Should -Be '1.0.0'
            $r2 = Invoke-Launcher $s @('-LocalRoot', $local, '-CopyToLocal', '-NoLocalAcl', '-ListFixes')
            $r2.Code | Should -Be 0
            $r2.Text | Should -Match ([regex]::Escape($local))
            (Get-Content -LiteralPath (Join-Path $local 'kit\current.txt') -Raw).Trim() | Should -Be '1.0.1'
            Test-Path -LiteralPath (Join-Path $local 'config\labor-times.json') | Should -BeTrue
        } finally {
            $acl = Get-Acl -LiteralPath $kit; [void]$acl.RemoveAccessRule($deny); Set-Acl -LiteralPath $kit -AclObject $acl
        }
    }
    It 'builds a folder ACL for Administrators and SYSTEM only' {
        $sec = New-KitFolderSecurity
        $sec.AreAccessRulesProtected | Should -BeTrue
        $rules = @($sec.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier]))
        @($rules | ForEach-Object { $_.IdentityReference.Value } | Sort-Object) | Should -Be @('S-1-5-18', 'S-1-5-32-544')
        foreach ($r in $rules) { $r.FileSystemRights.ToString() | Should -Match 'FullControl'; $r.AccessControlType | Should -Be 'Allow' }
    }
}

Describe 'RepairKit.cmd starter' {
    It 'swaps in a verified staged launcher, then runs it' {
        $s = New-Stick 'cmd1'
        $new = Join-Path $s 'kit\launcher.new'
        Copy-Item -LiteralPath (Join-Path $s 'kit\launcher') -Destination $new -Recurse
        Set-Content -LiteralPath (Join-Path $new 'marker-new.txt') -Value 'new' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $new 'verified') -Value '1.0.9' -Encoding ASCII
        $env:RK_TEST = '1'
        try { $out = & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-String } finally { Remove-Item Env:\RK_TEST }
        $LASTEXITCODE | Should -Be 0
        $out | Should -Match 'Print\.Spooler'
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\marker-new.txt') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher\verified') | Should -BeFalse
        Test-Path -LiteralPath $new | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $s 'kit\launcher.old') | Should -BeFalse
    }
    It 'ignores a staged launcher without the verified marker' {
        $s = New-Stick 'cmd2'
        $new = Join-Path $s 'kit\launcher.new'
        New-Item -ItemType Directory -Path $new | Out-Null
        Set-Content -LiteralPath (Join-Path $new 'Start-RepairKit.ps1') -Value 'exit 9' -Encoding ASCII
        $env:RK_TEST = '1'
        try { & cmd.exe /c (Join-Path $s 'RepairKit.cmd') -NoUpdate -ListFixes 2>&1 | Out-Null } finally { Remove-Item Env:\RK_TEST }
        $LASTEXITCODE | Should -Be 0
        Test-Path -LiteralPath $new | Should -BeTrue
    }
    It 'has CRLF line endings' {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '..\..\RepairKit.cmd'))
        $text = [Text.Encoding]::ASCII.GetString($bytes)
        ($text -split "`r`n").Count | Should -BeGreaterThan 5
        $text -match "[^`r]`n" | Should -BeFalse
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Launcher.Tests.ps1`
Expected: FAIL (scripts not found).

- [ ] **Step 3: Add the helpers to `launcher\KitUpdate.psm1` and export them**

Add to the export list: `Read-KitSettings, New-KitFolderSecurity, Copy-KitToLocal`.

```powershell
function Read-KitSettings {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout)
    $source = $null
    $p = Join-Path $Layout.Config 'settings.json'
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        try {
            $s = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
            $v = [string](Get-JsonProp $s 'updateSource')
            if ($v) { $source = $v }
        } catch { $source = $null }
    }
    [pscustomobject]@{ UpdateSource = $source }
}

function New-KitFolderSecurity {
    $sec = New-Object System.Security.AccessControl.DirectorySecurity
    $sec.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-32-544', 'S-1-5-18')) {
        $id = New-Object System.Security.Principal.SecurityIdentifier($sid)
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($id, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow')
        $sec.AddAccessRule($rule)
    }
    $sec
}

function Copy-KitToLocal {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string]$LocalRoot, [switch]$NoAcl)
    $run = Get-CurrentKitVersion -Layout $Layout
    if (-not $run) { throw 'There is no RepairKit version on the media to copy.' }
    New-Item -ItemType Directory -Path $LocalRoot -Force | Out-Null
    if (-not $NoAcl) { Set-Acl -LiteralPath $LocalRoot -AclObject (New-KitFolderSecurity) }
    $local = Get-KitLayout -Root $LocalRoot
    foreach ($d in @($local.Kit, $local.Versions, $local.Config, $local.Output)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    if (Test-Path -LiteralPath $local.Launcher) { Remove-Item -LiteralPath $local.Launcher -Recurse -Force }
    Copy-Item -LiteralPath $Layout.Launcher -Destination $local.Launcher -Recurse
    $destVersion = Join-Path $local.Versions $run
    if (-not (Test-Path -LiteralPath $destVersion)) { Copy-Item -LiteralPath (Join-Path $Layout.Versions $run) -Destination $destVersion -Recurse }
    $localCurrent = Get-CurrentKitVersion -Layout $local
    if (-not $localCurrent -or [version]$localCurrent -lt [version]$run) { Set-CurrentKitVersion -Layout $local -Version $run }
    if (Test-Path -LiteralPath $Layout.Config) {
        foreach ($f in Get-ChildItem -LiteralPath $Layout.Config -File) {
            $dest = Join-Path $local.Config $f.Name
            if (-not (Test-Path -LiteralPath $dest)) { Copy-Item -LiteralPath $f.FullName -Destination $dest }
        }
    }
    $local
}
```

- [ ] **Step 4: Implement `launcher\Start-RepairKit.ps1`**

```powershell
<#
.SYNOPSIS
    RepairKit launcher. Checks for a signed update at startup, then starts the right version's console.
    Started by RepairKit.cmd. Options it does not know are passed to the console.
#>
[CmdletBinding()]
param(
    [string]$Root,
    [switch]$NoUpdate,
    [switch]$Rollback,
    [switch]$CopyToLocal,
    [string]$LocalRoot = (Join-Path $env:ProgramData 'RepairKit'),
    [switch]$NoLocalAcl,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$ConsoleArgs = @()
)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $PSCommandPath
Import-Module (Join-Path $here 'KitUpdate.psm1') -Force
if (-not $Root) { $Root = Split-Path -Parent (Split-Path -Parent $here) }
$layout = Get-KitLayout -Root $Root
$launcherVersion = (Get-Content -LiteralPath (Join-Path $here 'launcher-version.txt') -Raw).Trim()
$keyPath = Join-Path $here 'release-key.xml'
$publicKey = $null
if (Test-Path -LiteralPath $keyPath -PathType Leaf) { $publicKey = Get-Content -LiteralPath $keyPath -Raw }
$ConsoleArgs = @($ConsoleArgs | Where-Object { $null -ne $_ })

if ($Rollback) {
    $cur = Get-CurrentKitVersion -Layout $layout
    if (-not ($ConsoleArgs -contains '-Yes')) {
        $a = Read-Host "Roll back RepairKit $cur to the previous version? [y/N]"
        if ($a -notmatch '^[Yy]') { Write-Host 'Rollback cancelled.'; exit 1 }
    }
    $r = Invoke-KitRollback -Layout $layout
    Write-Host $r.Reason
    if ($r.RolledBack) { exit 0 } else { exit 1 }
}

$writable = Test-KitWritable -Path $layout.Kit
$outputRoot = $layout.Output
if (-not $writable) {
    if ($CopyToLocal) {
        Write-Host "RepairKit is on read-only media. Copying it to $LocalRoot ..." -ForegroundColor Cyan
        $layout = Copy-KitToLocal -Layout $layout -LocalRoot $LocalRoot -NoAcl:$NoLocalAcl
        $writable = $true
        $outputRoot = $layout.Output
    } else {
        $outputRoot = Join-Path $LocalRoot 'output'
        Write-Host 'RepairKit is running from read-only media, so it cannot update itself here. Use -CopyToLocal to copy it to this PC and update.' -ForegroundColor Yellow
    }
}
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null

$settings = Read-KitSettings -Layout $layout
$pending = Get-PendingSessionVersion -OutputRoot $outputRoot
if ($pending) {
    Write-Host "An unfinished session exists ($($pending.Directory)). Skipping the update check so it resumes with the same version." -ForegroundColor Yellow
} elseif ($NoUpdate -or -not $writable) {
    # No update check.
} elseif (-not $publicKey) {
    Write-Host 'Updates are off: this launcher has no release key.' -ForegroundColor Yellow
} elseif (-not $settings.UpdateSource) {
    Write-Host 'Updates are off: no update source in config\settings.json.' -ForegroundColor Yellow
} else {
    Write-Host 'Checking for a RepairKit update...' -ForegroundColor Cyan
    $u = Invoke-KitUpdate -Layout $layout -Source $settings.UpdateSource -PublicKeyXml $publicKey -LauncherVersion $launcherVersion
    $color = 'Gray'
    if ($u.Updated) { $color = 'Green' }
    Write-Host $u.Reason -ForegroundColor $color
    if ($u.LauncherStaged) { Write-Host 'A launcher update is ready. It takes effect the next time RepairKit starts.' -ForegroundColor Yellow }
}

$run = Resolve-RunVersion -Layout $layout -OutputRoot $outputRoot
if (-not $run.Version) {
    Write-Host 'No RepairKit version is installed here. Create the stick with launcher\New-RepairKitStick.ps1.' -ForegroundColor Red
    exit 1
}
if ($run.Reason) { Write-Host $run.Reason -ForegroundColor Yellow }
Write-Host "Starting RepairKit $($run.Version) from $($run.Path)" -ForegroundColor Cyan

$console = Join-Path $run.Path 'RepairKit-Console.ps1'
$childArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $console)
if (-not ($ConsoleArgs -contains '-OutputRoot')) { $childArgs += @('-OutputRoot', $outputRoot) }
$labor = Join-Path $layout.Config 'labor-times.json'
if ((Test-Path -LiteralPath $labor) -and -not ($ConsoleArgs -contains '-LaborTimesPath')) { $childArgs += @('-LaborTimesPath', $labor) }
$childArgs += $ConsoleArgs
# Interactive hand-off: the console is the program the tech is using, so it has no timeout.
& (Join-Path $PSHOME 'powershell.exe') @childArgs
exit $LASTEXITCODE
```

- [ ] **Step 5: Implement `launcher\New-RepairKitStick.ps1`**

```powershell
<#
.SYNOPSIS
    Creates a RepairKit USB stick (or folder) from an update source:
    github:<owner>/<repo>, or a folder made by dev\Build-Release.ps1.
    Existing config\ files (labor times, settings) are kept.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][string]$Source,
    [string]$PublicKeyPath = (Join-Path $PSScriptRoot 'release-key.xml')
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'KitUpdate.psm1') -Force
if (-not (Test-Path -LiteralPath $PublicKeyPath -PathType Leaf)) { throw "No release public key at $PublicKeyPath." }
$publicKey = Get-Content -LiteralPath $PublicKeyPath -Raw
New-Item -ItemType Directory -Path $Target -Force | Out-Null
$layout = Get-KitLayout -Root $Target
foreach ($d in @($layout.Kit, $layout.Versions, $layout.Config, $layout.Cache, $layout.Tools, $layout.Output)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

$u = Invoke-KitUpdate -Layout $layout -Source $Source -PublicKeyXml $publicKey -LauncherVersion '0.0.0' -InstallLauncher
if (-not $u.Updated -and -not (Get-CurrentKitVersion -Layout $layout)) { throw "Could not install RepairKit: $($u.Reason)" }
Write-Host $u.Reason

$versionPath = Join-Path $layout.Versions (Get-CurrentKitVersion -Layout $layout)
Copy-Item -LiteralPath (Join-Path $versionPath 'RepairKit.cmd') -Destination (Join-Path $layout.Root 'RepairKit.cmd') -Force
$labor = Join-Path $layout.Config 'labor-times.json'
if (-not (Test-Path -LiteralPath $labor)) { Copy-Item -LiteralPath (Join-Path $versionPath 'labor-times.json') -Destination $labor }
$settings = Join-Path $layout.Config 'settings.json'
if (-not (Test-Path -LiteralPath $settings)) {
    [IO.File]::WriteAllText($settings, (ConvertTo-Json -InputObject ([ordered]@{ updateSource = $Source })), [Text.Encoding]::ASCII)
}
Write-Host "RepairKit is ready on $($layout.Root). Double-click RepairKit.cmd to start." -ForegroundColor Green
```

- [ ] **Step 6: Replace `RepairKit.cmd` (then convert to CRLF)**

```bat
@echo off
setlocal
rem RepairKit starter. Updates never change this file.
rem It asks for admin rights, finishes a staged launcher update, then starts the launcher.
rem In a development checkout (no kit\ folder) it starts RepairKit-Console.ps1 directly.
rem Options work from an already-elevated prompt; the elevation relaunch does not pass them on.
set "RK_ROOT=%~dp0"
set "RK_SELF=%~f0"
if defined RK_TEST goto elevated
net session >nul 2>&1
if not errorlevel 1 goto elevated
powershell.exe -NoProfile -Command "Start-Process -FilePath $env:RK_SELF -Verb RunAs"
exit /b

:elevated
if exist "%RK_ROOT%kit\launcher.new\verified" call :swaplauncher
if not exist "%RK_ROOT%kit\launcher\Start-RepairKit.ps1" goto devmode
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%RK_ROOT%kit\launcher\Start-RepairKit.ps1" -Root "%RK_ROOT%." %*
set "RK_EXIT=%errorlevel%"
goto done

:devmode
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%RK_ROOT%RepairKit-Console.ps1" %*
set "RK_EXIT=%errorlevel%"

:done
if not defined RK_TEST pause
exit /b %RK_EXIT%

:swaplauncher
if exist "%RK_ROOT%kit\launcher.old" rmdir /s /q "%RK_ROOT%kit\launcher.old"
move "%RK_ROOT%kit\launcher" "%RK_ROOT%kit\launcher.old" >nul 2>&1
if errorlevel 1 goto :eof
move "%RK_ROOT%kit\launcher.new" "%RK_ROOT%kit\launcher" >nul 2>&1
if errorlevel 1 (
    move "%RK_ROOT%kit\launcher.old" "%RK_ROOT%kit\launcher" >nul 2>&1
    goto :eof
)
del /q "%RK_ROOT%kit\launcher\verified" >nul 2>&1
rmdir /s /q "%RK_ROOT%kit\launcher.old"
goto :eof
```

Then run `sed -i 's/\r*$/\r/' RepairKit.cmd`.

- [ ] **Step 7: Run the tests and confirm they pass**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Launcher.Tests.ps1`, then the full suite.
Expected: all PASS.

- [ ] **Step 8: Commit**

```bash
git add launcher/KitUpdate.psm1 launcher/Start-RepairKit.ps1 launcher/New-RepairKitStick.ps1 RepairKit.cmd tests/unit/Launcher.Tests.ps1
git commit -m "feat(update): launcher with startup update, starter with launcher swap, stick creation, read-only media"
```

---

### Task 8: Publishing and the public-repository check

**Files:**
- Create: `dev\Publish.psm1`, `dev\Test-PublicReady.ps1`, `dev\Publish-Release.ps1`, `tests\unit\Publish.Tests.ps1`
- Modify: `README.md` (append a section)

**Interfaces:**
- Consumes: `Invoke-Tool` (`engine\Common.psm1`), `dev\Build-Release.ps1` (Task 4), `Test-ManifestSignature` (Task 3).
- Produces:
  - `Test-PublishPreconditions -RepoRoot -Version` returns `{ Ok; Problems[] }`. It reports:
    - a dirty tree;
    - no upstream;
    - unpushed commits;
    - an existing tag `v<ver>`.
  - `New-GitHubRelease -Owner -Repo -Tag -Commit -Name -Token -Assets <string[]>` returns the release `html_url`.
  - `dev\Test-PublicReady.ps1 [-RepoRoot] [-PassThru]` writes findings. It exits 1 if there are any. With `-PassThru` it returns finding objects `{ Where; What }`.
  - `dev\Publish-Release.ps1 -Owner -Repo [-ContainerName RepairKit-Release]`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Publish.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\dev\Publish.psm1') -Force
    $script:ready = Join-Path $PSScriptRoot '..\..\dev\Test-PublicReady.ps1'
    function New-TempRepo {
        param([string]$Name, [string]$Email = 'dev@example.com')
        $d = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Path $d | Out-Null
        & git -C $d init -q 2>&1 | Out-Null
        & git -C $d config user.email $Email
        & git -C $d config user.name 'Dev'
        & git -C $d config commit.gpgsign false
        Set-Content -LiteralPath (Join-Path $d 'README.md') -Value 'hello' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $d 'VERSION') -Value '1.0.0' -Encoding ASCII
        & git -C $d add -A
        & git -C $d commit -q -m 'init' 2>&1 | Out-Null
        $d
    }
}

Describe 'Test-PublicReady' {
    It 'finds nothing in a clean repository' {
        $r = New-TempRepo 'clean'
        @(& $script:ready -RepoRoot $r -PassThru).Count | Should -Be 0
    }
    It 'finds a token in history even after it was deleted' {
        $r = New-TempRepo 'token'
        Set-Content -LiteralPath (Join-Path $r 'cfg.txt') -Value ('token=ghp_' + ('A' * 36)) -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'oops' 2>&1 | Out-Null
        Remove-Item -LiteralPath (Join-Path $r 'cfg.txt')
        & git -C $r add -A; & git -C $r commit -q -m 'remove' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.What -match 'GitHub token' }).Count | Should -BeGreaterThan 0
    }
    It 'finds a private key and session output in tracked files' {
        $r = New-TempRepo 'files'
        New-Item -ItemType Directory -Path (Join-Path $r 'output\T1') | Out-Null
        Set-Content -LiteralPath (Join-Path $r 'output\T1\session.json') -Value '{}' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $r 'key.xml') -Value '<RSAKeyValue><Modulus>x</Modulus><D>y</D></RSAKeyValue>' -Encoding ASCII
        & git -C $r add -A -f; & git -C $r commit -q -m 'bad' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.Where -eq 'output/T1/session.json' }).Count | Should -Be 1
        @($f | Where-Object { $_.What -match 'private key' }).Count | Should -BeGreaterThan 0
    }
    It 'flags personal email addresses in content and commit metadata, but allows noreply and example addresses' {
        $r = New-TempRepo 'email' -Email 'someone.private@gmail.com'
        Set-Content -LiteralPath (Join-Path $r 'notes.txt') -Value "Co-Authored-By: Bot <noreply@anthropic.com>`ncontact: a.person@hotmail.com" -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'notes' 2>&1 | Out-Null
        $f = @(& $script:ready -RepoRoot $r -PassThru)
        @($f | Where-Object { $_.What -match 'a\.person@hotmail\.com' }).Count | Should -BeGreaterThan 0
        @($f | Where-Object { $_.What -match 'someone\.private@gmail\.com' }).Count | Should -BeGreaterThan 0
        @($f | Where-Object { $_.What -match 'noreply@anthropic\.com' }).Count | Should -Be 0
    }
    It 'exits 1 when there are findings' {
        $r = New-TempRepo 'exit' -Email 'x.y@gmail.com'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script:ready -RepoRoot $r | Out-Null
        $LASTEXITCODE | Should -Be 1
    }
}

Describe 'Test-PublishPreconditions' {
    It 'reports a dirty tree and a missing upstream' {
        $r = New-TempRepo 'pre1'
        Set-Content -LiteralPath (Join-Path $r 'new.txt') -Value 'x' -Encoding ASCII
        $p = Test-PublishPreconditions -RepoRoot $r -Version '1.0.0'
        $p.Ok | Should -BeFalse
        ($p.Problems -join ' ') | Should -Match 'uncommitted'
        ($p.Problems -join ' ') | Should -Match 'upstream'
    }
    It 'passes when clean and pushed, and fails when the tag exists or commits are unpushed' {
        $bare = Join-Path $TestDrive 'remote.git'
        & git init -q --bare $bare 2>&1 | Out-Null
        $r = New-TempRepo 'pre2'
        & git -C $r remote add origin $bare
        & git -C $r push -q -u origin HEAD 2>&1 | Out-Null
        (Test-PublishPreconditions -RepoRoot $r -Version '1.0.0').Ok | Should -BeTrue
        & git -C $r tag v1.0.0
        ((Test-PublishPreconditions -RepoRoot $r -Version '1.0.0').Problems -join ' ') | Should -Match 'v1.0.0'
        Set-Content -LiteralPath (Join-Path $r 'more.txt') -Value 'x' -Encoding ASCII
        & git -C $r add -A; & git -C $r commit -q -m 'more' 2>&1 | Out-Null
        ((Test-PublishPreconditions -RepoRoot $r -Version '1.0.1').Problems -join ' ') | Should -Match 'not pushed'
    }
}

Describe 'New-GitHubRelease' {
    It 'creates the release and uploads every asset with the token' {
        $a1 = Join-Path $TestDrive 'manifest.json'; Set-Content -LiteralPath $a1 -Value '{}' -Encoding ASCII
        $a2 = Join-Path $TestDrive 'repairkit-1.0.0.zip'; Set-Content -LiteralPath $a2 -Value 'z' -Encoding ASCII
        Mock Invoke-RestMethod -ModuleName Publish {
            if ($Uri -like 'https://api.github.com/*') {
                [pscustomobject]@{ id = 7; upload_url = 'https://uploads.github.com/repos/o/r/releases/7/assets{?name,label}'; html_url = 'https://github.com/o/r/releases/tag/v1.0.0' }
            } else { [pscustomobject]@{ state = 'uploaded' } }
        }
        $url = New-GitHubRelease -Owner 'o' -Repo 'r' -Tag 'v1.0.0' -Commit 'abc123' -Name 'RepairKit 1.0.0' -Token 't0k' -Assets @($a1, $a2)
        $url | Should -Be 'https://github.com/o/r/releases/tag/v1.0.0'
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://api.github.com/repos/o/r/releases' -and $Method -eq 'Post' -and $Headers['Authorization'] -eq 'Bearer t0k' -and $Body -match '"tag_name":\s*"v1.0.0"' -and $Body -match 'abc123' }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://uploads.github.com/repos/o/r/releases/7/assets?name=manifest.json' -and $InFile -eq $a1 }
        Should -Invoke Invoke-RestMethod -ModuleName Publish -Times 1 -ParameterFilter { $Uri -eq 'https://uploads.github.com/repos/o/r/releases/7/assets?name=repairkit-1.0.0.zip' -and $ContentType -eq 'application/octet-stream' }
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Publish.Tests.ps1`
Expected: FAIL (module and script not found).

- [ ] **Step 3: Implement `dev\Publish.psm1`**

```powershell
Set-StrictMode -Version 2.0
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'engine\Common.psm1')

function Invoke-Git {
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string[]]$Arguments)
    Invoke-Tool -FilePath 'git' -ArgumentList (@('-C', $RepoRoot) + $Arguments) -TimeoutSec 60
}

function Test-PublishPreconditions {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string]$Version)
    $problems = New-Object System.Collections.Generic.List[string]
    $status = Invoke-Git $RepoRoot @('status', '--porcelain')
    if ([string]$status.Output -match '\S') { $problems.Add('The working tree has uncommitted changes.') }
    $up = Invoke-Git $RepoRoot @('rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}')
    if ($up.ExitCode -ne 0) {
        $problems.Add('This branch has no upstream. Push it to GitHub first.')
    } else {
        $ahead = Invoke-Git $RepoRoot @('rev-list', '--count', '@{u}..HEAD')
        if (([string]$ahead.Output).Trim() -ne '0') { $problems.Add('Some commits are not pushed to GitHub.') }
    }
    $tag = Invoke-Git $RepoRoot @('tag', '-l', "v$Version")
    if (([string]$tag.Output).Trim()) { $problems.Add("Tag v$Version already exists. Bump VERSION first.") }
    [pscustomobject]@{ Ok = ($problems.Count -eq 0); Problems = @($problems) }
}

function New-GitHubRelease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Owner,
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Tag,
        [Parameter(Mandatory)][string]$Commit,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string[]]$Assets
    )
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'Authorization' = "Bearer $Token"; 'Accept' = 'application/vnd.github+json'; 'User-Agent' = 'RepairKit-Publisher' }
    $body = ConvertTo-Json -InputObject ([ordered]@{ tag_name = $Tag; target_commitish = $Commit; name = $Name; body = $Name; draft = $false; prerelease = $false })
    $rel = Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Owner/$Repo/releases" -Headers $headers -Body $body -ContentType 'application/json' -TimeoutSec 60 -UseBasicParsing
    $upload = ([string]$rel.upload_url) -replace '\{.*\}$', ''
    foreach ($a in $Assets) {
        $name = Split-Path -Leaf $a
        Invoke-RestMethod -Method Post -Uri ($upload + '?name=' + [uri]::EscapeDataString($name)) -Headers $headers -InFile $a -ContentType 'application/octet-stream' -TimeoutSec 600 -UseBasicParsing | Out-Null
    }
    [string]$rel.html_url
}

Export-ModuleMember -Function Test-PublishPreconditions, New-GitHubRelease
```

- [ ] **Step 4: Implement `dev\Test-PublicReady.ps1`**

```powershell
<#
.SYNOPSIS
    Checks that the repository is safe to make public: no customer data, keys, tokens or personal
    email addresses in tracked files, history or commit metadata. Exit code 1 when anything is found.
#>
[CmdletBinding()]
param([string]$RepoRoot = (Split-Path -Parent $PSScriptRoot), [switch]$PassThru)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\engine\Common.psm1') -Force

$findings = New-Object System.Collections.Generic.List[object]
function Add-Finding { param([string]$Where, [string]$What) $findings.Add([pscustomobject]@{ Where = $Where; What = $What }) }
function Invoke-Git { param([string[]]$Arguments)
    $r = Invoke-Tool -FilePath 'git' -ArgumentList (@('-C', $RepoRoot) + $Arguments) -TimeoutSec 300
    if ($r.ExitCode -ne 0) { throw "git $($Arguments -join ' ') failed: $($r.Output)" }
    @(([string]$r.Output) -split "`r?`n") }

$allowedEmail = '@(anthropic\.com|example\.(com|org|net)|users\.noreply\.github\.com)$'
$emailPattern = '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
$contentPatterns = [ordered]@{
    'GitHub token' = 'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}'
    'PEM private key' = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
    'RSA private key (XML)' = '<RSAKeyValue>.*<D>'
}

# 1. Files that must never be tracked.
foreach ($f in Invoke-Git @('ls-files')) {
    if (-not $f) { continue }
    if ($f -match '^(output|diagnostic-output|config|cache|kit|release-out)/' -or
        $f -match '\.(backup|pfx|pem|key|evtx|dmp)$' -or
        $f -match '(^|/)(session\.json|actions\.jsonl)$' -or
        $f -match 'PC Service Report') {
        Add-Finding $f 'This file must not be in a public repository.'
    }
}

# 2. Secrets and email addresses anywhere in history (added lines of every commit).
$commit = ''
foreach ($line in Invoke-Git @('log', '--all', '-p', '--no-color', '--format=commit %H')) {
    if ($line -match '^commit ([0-9a-f]{40})$') { $commit = $Matches[1].Substring(0, 7); continue }
    if (-not $line.StartsWith('+') -or $line.StartsWith('+++')) { continue }
    foreach ($k in $contentPatterns.Keys) {
        if ($line -match $contentPatterns[$k]) { Add-Finding "commit $commit" "$k in history." }
    }
    foreach ($m in [regex]::Matches($line, $emailPattern)) {
        if ($m.Value -notmatch $allowedEmail) { Add-Finding "commit $commit" "Email address in content: $($m.Value)" }
    }
}

# 3. Commit author and committer emails become public with the repository.
$seen = @{}
foreach ($line in Invoke-Git @('log', '--all', '--format=%ae%n%ce')) {
    if (-not $line -or $seen.ContainsKey($line)) { continue }
    $seen[$line] = $true
    if ($line -notmatch $allowedEmail) { Add-Finding 'commit metadata' "Commit email will be public: $line (use your GitHub noreply address)" }
}

if ($PassThru) { return $findings.ToArray() }
if ($findings.Count -eq 0) { Write-Host 'Public-ready check passed.' -ForegroundColor Green; exit 0 }
foreach ($f in $findings) { Write-Host ("{0}: {1}" -f $f.Where, $f.What) -ForegroundColor Red }
Write-Host "$($findings.Count) problem(s). Fix them before making the repository public." -ForegroundColor Red
exit 1
```

- [ ] **Step 5: Implement `dev\Publish-Release.ps1`**

```powershell
<#
.SYNOPSIS
    Publishes the current VERSION as a signed GitHub release.
    Requires: clean tree pushed to GitHub, a new VERSION, the signing key on this PC (dev\New-SigningKey.ps1),
    passing tests and a passing public-ready check. Uses gh if installed, otherwise a token
    (GITHUB_TOKEN environment variable or a prompt). The token is never saved.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Owner,
    [Parameter(Mandatory)][string]$Repo,
    [string]$ContainerName = 'RepairKit-Release'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'engine\Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Publish.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ReleaseSigning.psm1') -Force
Import-Module (Join-Path $root 'launcher\KitUpdate.psm1') -Force

$version = (Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw).Trim()
$pre = Test-PublishPreconditions -RepoRoot $root -Version $version
if (-not $pre.Ok) { $pre.Problems | ForEach-Object { Write-Host $_ -ForegroundColor Red }; exit 1 }
if (-not (Test-ReleaseKeyContainer -ContainerName $ContainerName)) { Write-Host "No signing key '$ContainerName' on this PC. Run dev\New-SigningKey.ps1 (or -Restore)." -ForegroundColor Red; exit 1 }

& (Join-Path $PSScriptRoot 'Test-PublicReady.ps1') -RepoRoot $root
if ($LASTEXITCODE -ne 0) { exit 1 }

Write-Host 'Running the test suite...' -ForegroundColor Cyan
$t = Invoke-Tool -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'tests\Invoke-Tests.ps1')) -TimeoutSec 3600
if ($t.ExitCode -ne 0) { Write-Host 'Tests failed. Not publishing.' -ForegroundColor Red; exit 1 }

$out = Join-Path $root "release-out\$version"
$b = & (Join-Path $PSScriptRoot 'Build-Release.ps1') -OutDir $out -Version $version -ContainerName $ContainerName
$publicKey = Get-Content -LiteralPath (Join-Path $root 'launcher\release-key.xml') -Raw
if (-not (Test-ManifestSignature -ManifestPath $b.ManifestPath -SignaturePath $b.SignaturePath -PublicKeyXml $publicKey)) {
    Write-Host 'The release was signed with a key that does not match launcher\release-key.xml. Not publishing.' -ForegroundColor Red
    exit 1
}
$commit = ([string](Invoke-Tool -FilePath 'git' -ArgumentList @('-C', $root, 'rev-parse', 'HEAD') -TimeoutSec 30).Output).Trim()
$assets = @($b.ManifestPath, $b.SignaturePath, $b.ZipPath)

if (Get-Command gh -ErrorAction SilentlyContinue) {
    $r = Invoke-Tool -FilePath 'gh' -ArgumentList (@('release', 'create', "v$version") + $assets + @('--repo', "$Owner/$Repo", '--target', $commit, '--title', "RepairKit $version", '--notes', "RepairKit $version")) -TimeoutSec 900
    if ($r.ExitCode -ne 0) { Write-Host "gh release create failed: $($r.Output)" -ForegroundColor Red; exit 1 }
    Write-Host ([string]$r.Output)
} else {
    $token = $env:GITHUB_TOKEN
    if (-not $token) {
        $s = Read-Host 'GitHub token with contents:write on this repository' -AsSecureString
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
        try { $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    $url = New-GitHubRelease -Owner $Owner -Repo $Repo -Tag "v$version" -Commit $commit -Name "RepairKit $version" -Token $token -Assets $assets
    Write-Host "Published: $url" -ForegroundColor Green
}
```

- [ ] **Step 6: Append to `README.md`**

````markdown
## RepairKit updates and USB sticks

RepairKit updates itself from signed releases. A stick looks like this:

```
RepairKit.cmd        double-click to start (asks for admin rights)
kit\                 launcher and the installed versions (managed by updates)
config\              labor-times.json and settings.json (yours; updates never change them)
tools\               your Windows ISOs
output\              session folders
```

- **Make a stick:** `powershell -ExecutionPolicy Bypass -File launcher\New-RepairKitStick.ps1 -Target E:\ -Source github:<owner>/<repo>`
- **Update:** automatic at startup when online, never during an unfinished session. Start with `-NoUpdate` to skip.
- **Roll back:** `RepairKit.cmd -Rollback` (from an elevated prompt). The rolled-back version is skipped until a newer release appears.
- **Read-only media (ISO):** RepairKit runs as-is; `-CopyToLocal` copies it to `C:\ProgramData\RepairKit` and updates it there.
- **Offline source:** any folder made by `dev\Build-Release.ps1` (a share or a master stick) works as `updateSource` in `config\settings.json`.

### Publishing (publisher's PC only)

1. Once: `dev\New-SigningKey.ps1 -BackupPath <offline place>\repairkit-signing.backup`, then commit `launcher\release-key.xml`. Keep the backup and its passphrase offline; `-Restore` re-imports them on a new PC.
2. Once before the repository goes public: `dev\Test-PublicReady.ps1` must pass.
3. Each release: bump `VERSION`, commit, push, then `dev\Publish-Release.ps1 -Owner <owner> -Repo <repo>`.
````

- [ ] **Step 7: Run the tests and checks**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Publish.Tests.ps1`, then the full suite, then:

```bash
cd /c/Users/Tarun/project/repair && LC_ALL=C grep -rn '[^[:print:][:space:]]' --include=*.ps1 --include=*.psm1 --include=*.cmd --include=*.json --include=*.txt launcher dev engine fixes tests RepairKit-Console.ps1 RepairKit.cmd VERSION ; for f in launcher/*.ps1 launcher/*.psm1 dev/*.ps1 dev/*.psm1; do powershell -NoProfile -Command "\$e=\$null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path '$f').Path,[ref]\$null,[ref]\$e); if(\$e){'FAIL $f'}"; done; echo checks-done
```

Expected: all tests PASS; the checks print only `checks-done`.

- [ ] **Step 8: Commit**

```bash
git add dev/Publish.psm1 dev/Test-PublicReady.ps1 dev/Publish-Release.ps1 tests/unit/Publish.Tests.ps1 README.md
git commit -m "feat(update): publish signed GitHub releases, public-repository safety check"
```

---

## After the plan (not tasks for subagents)

- The publisher runs `dev\New-SigningKey.ps1` and commits `launcher\release-key.xml`.
- The publisher creates the public GitHub repository and runs `dev\Test-PublicReady.ps1`, then fixes any findings. Commit emails in history may need the GitHub noreply address; rewriting history needs the publisher's explicit decision.
- First release: `dev\Publish-Release.ps1`, then `launcher\New-RepairKitStick.ps1` onto a real stick.
