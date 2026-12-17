# RepairKit: Self-Update, Update Sources and New-PC Mode

Date: 2026-12-17
Status: Design approved in conversation 2026-12-17 (sections 1-4). Awaiting review of this written spec.
Extends: `2026-12-16-repairkit-design.md` (the base spec). Where they differ, this spec wins.

## Goal

1. RepairKit updates itself from a USB stick (or runs safely from read-only media) without a tech re-flashing sticks.
2. RepairKit uses Microsoft and PC-maker update sources to fix and heal PCs: Windows Update, Windows repair, Defender, winget/Store apps, and the PC maker's drivers, apps and firmware.
3. A **New PC** mode prepares a brand-new computer for a customer: all Windows updates, the PC maker's drivers, apps and firmware, apps and Defender, then a "Ready for customer" report, unattended across restarts.

## Changes to the base spec

| Base spec | Now |
| --- | --- |
| Out of scope: "auto-update of RepairKit itself" | In scope (section A). |
| Out of scope: "Remote/unattended operation" | New-PC mode runs unattended across restarts on the PC in front of the tech (section E). Remote operation and a central dashboard stay out of scope. |
| Never-do: "Never touch ... firmware/BIOS" | Firmware/BIOS updates are allowed **only** through the PC maker's own tool, **only** with the safeguards in section E.4. Default on in New-PC mode, default off in Repair mode (tech ticks each one). Third-party flashing tools stay forbidden. BitLocker keys stay untouchable; suspending BitLocker for one restart is allowed (E.4). |
| `manifest.json` with SHA-256 of every file; code-signing certificate before rollout | Replaced by the signed release manifest (A.3). Authenticode signing of scripts stays optional. |

Everything else in the base spec stands: snapshots and rollback, restore point, never lie, the hardware safety gate, the customer report rules.

## Decisions made

| Topic | Decision |
| --- | --- |
| Update host | A **public** GitHub repository with GitHub Releases. Anonymous download; no token on any stick. |
| Trust | A signing key pair. The private key lives only on the publisher's PC (user certificate store, non-exportable where possible). Kits carry only the public key. |
| When the kit updates | Only at startup, never while a session is unfinished. |
| New-PC timing | After Windows setup, signed in as the customer's account (the shop names the PC for the customer). No Sysprep, no setup-screen (OOBE) automation. |
| Kaseya | Recommended order: setup, then RepairKit New-PC mode, then install the Kaseya agent. If Windows Update policies are present (e.g. Kaseya patch management), the kit warns and does not change them. |
| PC makers covered | Dell (Dell Command Update), HP business models (HP Image Assistant), Lenovo ThinkPad/ThinkCentre (LSUClient). All others, and consumer HP: Windows Update drivers only. |

## A. Self-update

### A.1 Layout on the stick

```
X:\RepairKit.cmd          Starter. Applies a staged launcher update, then runs the launcher. Almost never changes.
X:\kit\launcher\          Start-RepairKit.ps1: update check, then starts the current version. Holds the public key.
X:\kit\versions\<ver>\    A full kit version (engine, fixes, console, GUI later). The newest two are kept.
X:\kit\current.txt        The version to run. Replaced atomically (write tmp, then rename).
X:\kit\staging\           Downloads in progress. Emptied at every start.
X:\config\                labor-times.json and settings.json (repo owner/name, channel). Never overwritten by an update.
X:\cache\                 PC-maker tools and Defender definitions (section B).
X:\tools\                 The tech's Windows ISOs. Never touched by an update.
X:\output\                Session folders.
```

The existing repo layout becomes the content of one `kit\versions\<ver>\` folder. `labor-times.json` moves to `config\`. The engine reads it from `config\`, and falls back to the copy shipped in the version folder only when `config\` has none (first run).

### A.2 Startup sequence

1. `RepairKit.cmd`. If `kit\launcher.new\` exists and holds a `verified` marker written by the launcher, replace `kit\launcher\` with it (rename the old one to `launcher.old`, rename the new one in, delete the old). Then run the launcher elevated. The starter never overwrites itself.
2. The launcher decides whether to check for updates. It skips the check when any of these is true:
   - an unfinished session exists (it resumes with the version recorded in that session);
   - `-NoUpdate` was passed;
   - there is no internet (`Test-Internet`).
3. Check: `GET https://api.github.com/repos/<owner>/<repo>/releases/latest`, TLS 1.2 forced, 10 s timeout, anonymous. If the release version is not newer than `current.txt`, continue with the current version.
4. Download `manifest.json`, `manifest.sig` and `repairkit-<ver>.zip` into `kit\staging\`. Each download has its own timeout.
5. Verify (A.3). Any failure: delete staging, tell the tech the reason in one line, run the current version.
6. Extract to `kit\versions\<ver>.tmp\`. Check every file against the manifest hashes. Rename to `kit\versions\<ver>\`.
7. Self-test in a child PowerShell process:
   - every `.ps1`/`.psm1` parses;
   - `RepairKit-Console.ps1 -ListFixes` exits 0 and lists at least one fix.
   On failure, delete the version folder and run the current one.
8. Write `current.txt` atomically. Delete versions older than the previous one.
9. If the manifest carries a new launcher, stage it as `kit\launcher.new\` with the `verified` marker. It takes effect at the next start.
10. Start the current version's console (later the GUI), passing through the tech's arguments.

`RepairKit.cmd -Rollback` switches `current.txt` to the previous kept version, after confirmation.

### A.3 Release manifest and verification

`manifest.json`:

```json
{
  "schema": 1,
  "version": "1.3.0",
  "released": "2026-12-20T10:00:00Z",
  "minLauncher": "1.0.0",
  "zip": { "name": "repairkit-1.3.0.zip", "sha256": "<hex>" },
  "files": [ { "path": "engine/FixRunner.psm1", "sha256": "<hex>" } ],
  "launcher": { "version": "1.0.0", "files": [ { "path": "Start-RepairKit.ps1", "sha256": "<hex>" } ] },
  "tools": [ ]
}
```

`manifest.sig` is an RSA-3072 PKCS#1 v1.5 signature over the exact bytes of `manifest.json`, hashed with SHA-256. Verification uses .NET classes available to Windows PowerShell 5.1 (`RSACryptoServiceProvider` or `RSACng`, public key in XML or PEM in the launcher).

The kit refuses a release when:

- the signature does not verify against the embedded public key;
- the zip or any file hash differs from the manifest;
- `version` is not strictly newer than the installed version (no downgrade, including replays of old signed releases);
- `minLauncher` is newer than the running launcher. In that case the launcher updates itself first (step 9), and the kit version update waits for the next start.

Versions are compared as `[version]` (major.minor.patch).

### A.4 Read-only media

The launcher tests whether `kit\` is writable (create and delete a temp file).

- **Not writable, update available:** the tech chooses "Copy to this PC and update" or "Run from media". Copying puts the kit in `C:\ProgramData\RepairKit\`, with the ACL limited to Administrators and SYSTEM, updates it there and runs it.
- **Not writable, either way:** session output goes to `C:\ProgramData\RepairKit\output\`, and the customer report still goes to the customer's Downloads folder.

### A.5 Publishing (publisher's PC only)

`dev\Publish-Release.ps1 -Version 1.3.0`:

1. Refuses to run if the working tree is dirty or the tests fail.
2. Builds the zip from tracked files only: no `tests\`, `.devmodules\`, `output\` or `.superpowers\`.
3. Writes `manifest.json` and signs it with the private key from the user certificate store.
4. Creates the GitHub release with the three assets.

GitHub release creation uses `gh` if installed, otherwise the REST API with a token the publisher supplies at run time. The token is never stored in the repo or on a stick.

`dev\New-SigningKey.ps1` creates the key pair once and exports the public key into `launcher\`. Losing the private key means rotating the public key: a release signed with the old key that ships a launcher carrying the new key.

### A.6 Before the repo goes public

A check, done once and then on every release:

- no customer data, diagnostics, session output or names in tracked files or history;
- no tokens or keys;
- `.gitignore` covers `output\`, `diagnostic-output\`, `.devmodules\`, `.superpowers\`, `cache\` and `config\`.

## B. Tool cache

### B.1 Trust rules

A downloaded tool or definitions file runs only when both hold:

1. `Get-AuthenticodeSignature` reports `Valid`, and the signer subject contains the publisher named for that tool in the signed manifest (`Dell Inc`, `HP Inc.`, `Lenovo`, `Microsoft Corporation`).
2. The download URL's host is in that tool's allowlist in the signed manifest.

Items with no Authenticode signature (a PowerShell module from the Gallery) must match a SHA-256 pinned in the manifest.

### B.2 Tools

| Id | What | Publisher | Notes |
| --- | --- | --- | --- |
| `dell.dcu` | Dell Command Update 5.x, plus .NET Desktop Runtime 10 (prerequisite) | Dell Inc / Microsoft Corporation | `dcu-cli.exe` |
| `hp.hpia` | HP Image Assistant 5.x | HP Inc. | Business models; check HP's platform list |
| `lenovo.lsuclient` | LSUClient PowerShell module | pinned SHA-256 | Bundled in the release if its license allows; otherwise PowerShell Gallery with a pinned hash |
| `ms.defender-defs` | `mpam-fe.exe` (x64) | Microsoft Corporation | Run directly to apply offline |
| `ms.appinstaller` | App Installer msixbundle (winget) + `Microsoft.WinGet.Client` module | Microsoft Corporation | Used to repair or install winget |

### B.3 Freshness and offline use

- The signed manifest lists tool ids, sources, publisher and minimum versions.
- Defender definitions refresh when older than 24 hours. Other tools refresh when a newer signed version is available, checked at most daily.
- Every cached file has a sidecar `.json` recording version, sha256, signer and download time.
- `RepairKit.cmd -RefreshCache` downloads everything for offline use.
- With no internet, cached tools are used if present. Otherwise the fix reports "tool not available offline" and falls back (C/D).

### B.4 On the PC

- If the PC maker's tool is already installed at or above the minimum version, the kit uses it. Otherwise it installs it silently from the cache.
- New-PC mode leaves the tool installed.
- Repair mode uninstalls any tool the kit installed itself, unless the tech ticks "keep". Snapshots record "installed by RepairKit".

## C. Microsoft fixes

These extend the base spec's fixes. Each follows the fix contract: Detect, Snapshot, steps with escalation, and Verify.

- **`Update.Windows` (Windows Update rounds)**
  - Uses the Windows Update Agent COM API (`Microsoft.Update.Session`) in a child process with a timeout.
  - Search criteria: `IsInstalled=0 and IsHidden=0`. It excludes:
    - previews (title contains "Preview");
    - feature updates (major version upgrades), unless the tech ticks them;
    - drivers in this fix (drivers belong to `Update.Drivers`).
  - A round is: download, install, reboot if required.
  - Verify reads update history after the reboot, because the API can report success when nothing installed.
  - An update that fails twice is hidden for this session and listed on the report.
  - Cap: 8 rounds.
- **`Update.Drivers`:** Windows Update driver category. Each driver is listed and ticked. In New-PC mode all are pre-ticked except display drivers, which are pre-ticked only when the PC maker's tool did not supply one.
- **`WU.Repair`:** as in the base spec, with one new rung before the ISO in-place upgrade: "Reinstall current version via Windows Update". There is no command line for it, so the kit opens Settings > System > Recovery, shows the tech what to click, and waits for confirmation. It is skipped on Windows versions without that option.
- **`AV.Scan`:**
  1. Online: `MpCmdRun -SignatureUpdate`; offline: run the cached `mpam-fe.exe`.
  2. Quick scan.
  3. Full scan, Repair mode only.
  Verify: no active threats.
- **`Update.Apps`:**
  - Needs a signed-in user, because the winget CLI does not work as SYSTEM.
  - If winget is missing or broken: `Repair-WinGetPackageManager` from the cached module, then the cached App Installer.
  - Runs `winget upgrade` and Store app updates with the base spec's exclusions.
- **Troubleshooters:** the legacy MSDT troubleshooters are deprecated. No fix depends on them.

## D. PC-maker fix: `Vendor.Updates`

- **Detect:** `Win32_ComputerSystem.Manufacturer`/`Model` and `Win32_BIOS.SMBIOSBIOSVersion`. Applies when the maker is supported and the tool reports applicable updates.
- **Categories:** drivers, PC-maker apps, firmware/BIOS. Firmware follows E.4. In Repair mode firmware items are unticked by default.
- **Dell:** `dcu-cli.exe /scan` to list, then `/applyUpdates -updateType=driver,application[,bios,firmware] -silent -reboot=disable -outputLog=<session>\dcu.log`. Exit codes are mapped from Dell's CLI reference; "reboot required" becomes PendingReboot.
- **HP:** `HPImageAssistant.exe /Operation:Analyze /Action:List`, then `/Action:Install /Selection:All /Category:<categories> /Silent /ReportFolder:<session>\hpia /SoftpaqDownloadFolder:<cache>`. Unsupported platform: fall back to `Update.Drivers`.
- **Lenovo:** `Get-LSUpdate | Where-Object { $_.Installer.Unattended }`, filtered by Type/Category per tick (BIOS/UEFI/firmware only when allowed), then `Save-LSUpdate` and `Install-LSUpdate`. Packages without type information are treated as firmware (excluded unless firmware is allowed).
- **Verify:** re-scan with the same tool; the ticked items are no longer listed as applicable. Firmware: the BIOS version changed (E.4).
- **Timeouts:** each tool call is bounded (default 60 minutes per apply). Partial success is reported per item.

## E. New-PC mode

### E.1 Start

The launcher asks for a mode: **Repair** or **New PC**. New PC shows one approval screen with the run order, firmware on/off, and the "include major Windows upgrade" tick (default off). Then it runs unattended.

### E.2 Order

1. **Pre-check.** It blocks the run on:
   - no mains power;
   - battery below 50%;
   - less than 20 GB free.
   It warns but continues on:
   - no internet (offline cache only);
   - Windows Update policies present (e.g. Kaseya): "Windows Update is managed by a policy; updates may be blocked". Policies are not changed.
   Then it creates a restore point.
2. **`Update.Windows` rounds.**
3. **`Vendor.Updates`:** drivers and apps.
4. **`Vendor.Updates`:** firmware, one item per restart (E.4).
5. **`Update.Windows` + `Update.Drivers`:** one more pass.
6. **`Update.Apps` and `AV.Scan` (quick).** These need a signed-in user.
7. **Final check and "Ready for customer" report.**

### E.3 Unattended restarts

- For steps 1-5 the kit copies the running version to `C:\ProgramData\RepairKit\run\<ver>\`, with the ACL limited to Administrators and SYSTEM. It registers a scheduled task that runs at **system startup** as **SYSTEM** from that copy, so nobody has to sign in between restarts. Code never runs as SYSTEM from removable media.
- Progress shows in the customer report and in a status file. The console shows it when someone signs in.
- When step 5 ends, the startup task is replaced by the existing at-logon resume task for step 6.
- When the run finishes or stops, both tasks are removed and `run\` is deleted. Session output stays in the session folder.
- **Global caps:** 8 restarts for the whole run, a timeout per step, and 6 hours total. Hitting a cap stops cleanly with the report saying what is left.

### E.4 Firmware safeguards

Firmware is installed only when all of these hold, checked right before each item:

- the PC maker's tool lists it as applicable to this exact model;
- on mains power, battery at least 50%;
- no other installer running (Windows Installer mutex free, no pending Windows Update install).

Then:

1. If BitLocker protects the OS volume: `Suspend-BitLocker -RebootCount 1`. Keys are never read, exported or changed.
2. Install one firmware item.
3. Restart.
4. Verify: the BIOS version (or the item's version, as the tool reports it) changed. If it didn't: report "firmware update did not apply" and do not retry.

### E.5 "Ready for customer" report

It follows the base customer-report rules: labels "Labor"/"Total labor", no mention of automation, no run times. Contents:

- Windows version and build, before and after;
- BIOS version, before and after;
- updates, drivers and apps installed;
- Defender status;
- what is left (failed updates, devices without drivers, items the tech must do).

Labor uses new `labor-times.json` keys under `fixes."NewPC.Setup"`.

## F. Errors

- Every step is saved to disk before and after it runs (base spec plus R21).
- A failed self-update never leaves the stick without a working version (A.2 steps 5-8).
- Tool failure: fall back (PC-maker tool to Windows Update drivers), with the reason on the report.
- Repeated failure of one update: hidden for the session after two failures.
- Caps (E.3) stop runaway loops.

## G. Testing

- **Unit tests (Pester 5, mocked), as for the existing engine:**
  - manifest signature verification: good, tampered manifest, tampered file, wrong key, downgrade, minLauncher;
  - atomic `current.txt` switch and rollback;
  - read-only media path;
  - tool trust rules (bad signer, bad host, bad pinned hash);
  - WUA round logic with a fake COM object;
  - PC-maker exit-code mapping;
  - firmware pre-checks and the BitLocker suspend call;
  - startup task registration (captured parameters, as for the resume task);
  - New-PC step ordering and caps.
- **End-to-end tests:**
  - **Self-update:** a test key pair and a fake release served from a local folder. The update source is pluggable: GitHub URL or local path.
  - **New-PC mode:** fake fixes.
- **Real-PC checks (each run approved by the shop owner):**
  - one Dell, one HP business model and one Lenovo, ideally brand new;
  - the Task 12 list: standard user, drive letter change, exFAT stick, OneDrive Downloads, missing `HiberbootEnabled`, spooler restart after taskkill.

## Build order

Each piece gets its own implementation plan, task reviews and final review.

1. **Self-update** (section A), the new layout, and moving `labor-times.json` to `config\`.
2. **Tool cache** (section B).
3. **Microsoft fixes** (section C).
4. **`Vendor.Updates`** (section D).
5. **New-PC mode** (section E).

## Open items (not code)

- The shop owner creates the public GitHub repository and tells the kit its owner/name.
- The shop owner runs `dev\New-SigningKey.ps1` once on their PC and backs up the private key safely (offline).
- Confirm the LSUClient license allows bundling (otherwise use the Gallery download with a pinned hash).
- Test PCs: one Dell, one HP business, one Lenovo.
