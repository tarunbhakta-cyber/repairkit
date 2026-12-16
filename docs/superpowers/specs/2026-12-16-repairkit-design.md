# RepairKit: Design Spec

Date: 2026-12-16
Status: Approved 2026-12-16. Customer report shows "Labor" per service plus "Total labor".

## Goal

A standalone program a tech runs from a USB stick on a customer's Windows 10/11 PC. It diagnoses the PC, recommends fixes for software problems, applies the fixes the tech approves, checks each one actually worked, and hands back a before/after report.

## Definition of "bulletproof"

RepairKit can't fix every problem. What it does guarantee:

1. **Never makes the PC worse.** Every change is snapshotted first and undone automatically if it fails. There is also a restore point.
2. **Never lies.** A fix counts as "fixed" only when an objective check after the change passes. Otherwise it reports "partly fixed" or "failed", with the reason and the next step.
3. **Never gives up early.** Each problem has an escalation ladder. When one step fails, the next-strongest step runs, up to an in-place repair of Windows.
4. **Never touches what it must not.** A hard never-do list (below) applies to every fix.
5. **Survives reboots, crashes and power loss.** Progress is written to disk after every step. Reboots are part of the plan, and the session resumes on its own.

## Decisions made

| Topic | Decision |
| --- | --- |
| Autonomy | The tech approves fixes from a pre-ticked checklist. Nothing runs without approval. |
| Interface | A WinForms GUI written in PowerShell 5.1. No compiler, no install, runs from USB. |
| Scope v1 | Windows Update/corruption; slow PC/startup/disk; network/browser; malware/drivers/printing; software updates |
| Customer report | Always written to the signed-in customer's Downloads folder, with standard labor time per service |
| Packaging | A folder plus `RepairKit.cmd`. Scripts are code-signed (signing certificate required before shop rollout). |
| Platform | Windows 10 22H2+ and Windows 11, x64. Windows PowerShell 5.1 (always present). |

## Architecture

```
RepairKit\
  RepairKit.cmd              Double-click entry point. Elevates and starts RepairKit.ps1.
  RepairKit.ps1              GUI: Intake, Scan, Results, Apply, Report, Fix Library tab.
  manifest.json              SHA-256 of every file. Refuses to run if a file is missing or altered.
  engine\
    Collect-RepairDiagnostics.ps1   (existing)
    Analyze-RepairDiagnostics.ps1   (existing; also emits findings.json with fix IDs)
    FixEngine.psm1           Loads fixes, safety gates, plan ordering, run/verify/rollback, logging
    Snapshot.psm1            Saves and restores services, registry keys, files, network config
    Session.psm1             Session state on disk, reboot-resume, ticket folders
    Common.psm1              Run external commands with timeout and exit-code capture, connectivity check
  fixes\                     One file per fix (format below)
  tools\                     Optional: Windows ISO/WIM the tech places here for offline repair
  tests\
    unit\                    Pester tests for every fix's Detect/Verify logic (mocked)
    vm\                      Break scripts plus a Hyper-V harness: break, fix, verify, revert
  output\<ticket>\           Evidence ZIPs, before/after reports, session.json, logs
```

Each unit has one job. The GUI only talks to `FixEngine`; fixes only talk to `Common` and `Snapshot`. A fix can be tested without the GUI.

## Fix file format

Each `fixes\<Area>.<Name>.ps1` returns one object:

```powershell
@{
  Id          = 'WU.Repair'
  Title       = 'Repair Windows Update'
  Area        = 'Windows Update'
  Risk        = 'Medium'                  # Low / Medium / High: shown to the tech
  NeedsNet    = $true
  MayReboot   = $true
  MaxMinutes  = 90
  DependsOn   = @('Net.Reset', 'Time.Sync') # ordering when both are selected
  Triggers    = @('wu-fail', 'dism-corrupt', 'sfc-violation')   # analyzer finding IDs
  Detect      = { ... }   # returns @{ Applies = $true/$false; Why = '...' }: read-only
  Precheck    = { ... }   # preconditions: disk space, AC power, no pending reboot...; read-only
  Snapshot    = { ... }   # declares what Snapshot.psm1 must save before Apply
  Steps       = @(        # escalation ladder, weakest first
      @{ Name = 'Reset update cache';       Run = { ... } },
      @{ Name = 'DISM RestoreHealth (online)'; Run = { ... } },
      @{ Name = 'DISM with local ISO source';  Run = { ... }; Requires = 'tools\*.iso|*.wim' },
      @{ Name = 'In-place repair upgrade';     Run = { ... }; Requires = 'tools\*.iso'; Confirm = $true }
  )
  Verify      = { ... }   # objective test that the problem is gone; read-only
  Undo        = { ... }   # optional custom rollback beyond the snapshot
}
```

Rules every fix follows:

- **Idempotent.** Running it twice is safe; a step that is already done is skipped.
- **Detect, Precheck and Verify are read-only.** This is checked in unit tests with mocks that fail on any write.
- **Verify runs after every step.** The ladder stops at the first step that passes Verify, so the PC gets the least invasive working fix.
- **Rollback.** If a step throws, times out or leaves Verify worse than before, the snapshot is restored for that step.
- **External commands** run through `Invoke-Tool` (Common.psm1). It enforces a timeout, captures stdout/stderr/exit code, decodes the UTF-16 output DISM/SFC produce, and logs everything.

## Safety gates (FixEngine, applied to every run)

1. **Hardware lock.** If the analyzer raised BACK UP DATA NOW or BENCH TEST, all fixes are locked. Override needs the tech to type a reason, which is logged. Storage-heavy fixes (DISM, in-place upgrade, cleanup) stay locked even with an override when the disk is failing.
2. **Restore point required.** It is created before the first change. If it can't be created, the engine stops and asks; the tech can continue only with a typed reason.
3. **Preconditions.** For laptops: on AC power, battery above 30%. At least 10 GB free for WU/in-place repair (cleanup is offered first). No pending reboot (reboot first, then resume). If BitLocker is on, the key is confirmed backed up before any in-place upgrade; the tool **never** handles the key itself.
4. **Ordering.** Dependencies run first: network, then time sync, then Windows Update, then drivers. Fixes that need internet are skipped with a clear message when there is no connection.
5. **Never-do list (enforced by code review and tests):**
   - Never delete user files or profiles. Never empty the Recycle Bin.
   - Never disable or uninstall the antivirus. Never turn off the firewall or UAC.
   - Never touch BitLocker keys, firmware/BIOS, partitions or boot configuration.
   - No "registry cleaners". Registry changes only to named keys, exported first.
   - Never uninstall software the tech did not tick individually.
   - Never reboot without a 60-second on-screen countdown the tech can cancel.

## Session, reboot and crash survival

- `output\<ticket>\session.json` records the plan, every step result and the snapshot paths, written after every step.
- When a step needs a reboot, the engine registers a one-time scheduled task (at logon, elevated) to reopen RepairKit, which resumes at the next step. The task is removed on resume.
- If the program crashes or the power goes out, the next launch detects the unfinished session and offers Resume or Roll back.
- Log files: a PowerShell transcript plus a structured `actions.jsonl` (time, fix, step, command, exit code, duration, result).

## v1 fix library

Each fix uses the format above. Ladders run weakest step first.

**Windows Update / corruption**
- `WU.Repair`: reset services and cache, then DISM online, then DISM with an ISO/WIM in `tools\`, then guided in-place upgrade (`setup.exe /auto upgrade`) with tech confirmation. Verify: CBS reports no corruption and the update search succeeds.
- `OS.SystemFiles`: SFC /scannow after a healthy store. Verify: SFC reports clean.
- `WU.PendingReboot`: detect a pending reboot and schedule it with resume.

**Slow PC / startup / disk**
- `Disk.Cleanup`: temp folders, WU download cache, Delivery Optimization, old crash dumps, component cleanup (DISM StartComponentCleanup). Never user folders. Verify: free space increased.
- `Startup.Review`: lists startup items and scheduled tasks with publisher/signature. The tech ticks which to disable; they are disabled, not deleted.
- `Apps.OutdatedOEM`: known outdated/vulnerable OEM utilities (old SupportAssist, old Dell Command Update, etc.), from a list with versions. The tech ticks each uninstall.
- `Power.FastStartup`: turn off Fast Startup when shutdown never completed. Verify: HiberbootEnabled = 0.
- `Power.Plan`: restore the default plan if corrupted or missing.
- `Services.Orphaned`: services whose program file is gone are set to disabled (not deleted). Built-in services with the wrong start type are set back to the Windows default.

**Network / internet / browser**
- `Net.Reset`: flush DNS, then renew DHCP, then reset Winsock/TCP-IP, then reset the adapter. Verify: DNS lookup and HTTPS reach a known host.
- `Net.Proxy`: remove unexpected WinINET/WinHTTP proxy and PAC settings (snapshotted). Verify: no proxy, connectivity OK.
- `Net.Hosts`: restore the default hosts file if it was hijacked (original saved).
- `Browser.Hijack`: reset policy-forced home page/search/extensions for Edge/Chrome/Firefox (registry policies only). Verify: policy keys gone.
- `Time.Sync`: restart w32time and resync. Verify: clock offset under 5 seconds.

**Malware / drivers / printing**
- `AV.Scan`: Defender signature update, then a quick scan, then a full scan, then a scheduled Defender Offline scan (reboot). Verify: no active threats.
- `Drivers.Missing`: devices with codes 28/1/10, fixed with a rescan, then Windows Update drivers, then a driver in `tools\drivers` if present. Verify: device status OK.
- `Print.Spooler`: stop the spooler, clear stuck jobs, start it. Verify: the service is running and the queue is empty.
- `Store.Apps`: re-register built-in Store/AppX packages. Verify: the Start menu and Store launch.

**Software updates**
- `Update.Apps`: `winget upgrade` lists outdated apps. The tech ticks which to update; each one updates silently and separately. Excluded by default: apps the customer pinned, and apps that are running (offered after closing). If winget is missing or broken, App Installer is repaired/registered first; if that fails, the fix reports it and skips. Verify: winget no longer lists the app as upgradable.
- `Update.Windows`: install pending Windows security/cumulative updates (after `WU.Repair` if it was needed). Verify: update history shows the update succeeded.
- `Update.Drivers`: driver updates offered by Windows Update only, never third-party driver tools. Each one is listed and ticked. Display drivers are offered but not pre-ticked. Verify: the device status is OK and the driver version changed.
- Never: BIOS/firmware updates (never-do list), betas/previews (including Windows Preview updates), or major Windows version upgrades, except as the in-place repair rung.

## Customer completion report (Downloads folder)

Always written, on every run, to the **signed-in customer's** Downloads folder, not the admin account's:
- Find the user from the interactive session (the owner of explorer.exe / `Win32_ComputerSystem.UserName`), then their SID.
- Read the Downloads location from their `User Shell Folders` value `{374DE290-123F-4565-9164-39C4925E467B}`, so OneDrive or other redirection is handled.
- If nobody is signed in, use `C:\Users\Public\Downloads`.

- File: `PC Service Report - <yyyy-MM-dd HHmm>.html` (opens in any browser, prints cleanly), plus a `.txt` copy.
- Written at session start and rewritten after every completed step, so a crash, cancel or power loss still leaves an accurate report. A final rewrite happens at the end, including a cancelled or failed run.
- Written in plain language for the customer:
  - Date, computer name/model, ticket number.
  - What was checked.
  - What was fixed or updated, with the result for each.
  - What still needs attention (e.g. "hard drive showing early signs of failure, replacement recommended").
  - **Labor time per service and total.**
  - No technical log dump. Nothing about who or what performed the work.
- **Labor time** comes from `labor-times.json`: a standard flat-rate minutes value per fix step, plus "Diagnostic scan" (Quick/Full), editable by the shop. Only steps that actually ran are counted. A step that failed or was rolled back counts at its standard time only if the shop setting `chargeFailedAttempts` is true (default false). The report labels these as standard labor times. Actual run time is recorded only in the internal tech log (`actions.jsonl`), never in the customer report.

## GUI screens

1. **Intake:** ticket, symptom, started, pattern, recent changes, tried, tech. Quick/Full scan.
2. **Scan:** progress bar with step text (collector steps), elapsed time, cancel.
3. **Results:**
   - Banner (red/yellow/none), top cause, confidence.
   - Checklist of fixes: pre-ticked when triggered by evidence, with Why, Risk and Time for each.
   - Unticked fixes from the library can be ticked by hand.
4. **Apply:** per-fix and per-step live status (Running / Fixed / Partly fixed / Failed / Skipped and why), Cancel after the current step, log pane.
5. **Report:** before/after comparison (re-scan), fixes applied with results, what still needs attention, buttons to open the report, open the folder, roll back the session.
6. **Fix Library tab:** run any single fix by hand (same safety gates).

## Testing strategy (how bulletproof is proven)

1. **Unit (Pester):** every fix's Detect/Verify/Precheck with mocked system state, including a "write trap" mock to prove they are read-only, plus FixEngine ordering, gates, rollback and resume logic.
2. **Break scripts:** for every fix, `tests\vm\break\<FixId>.ps1` reproduces the problem on a test VM (corrupt the WU cache, set a hijack proxy, stop the spooler with stuck jobs, remove a driver, etc.).
3. **VM harness:** Hyper-V checkpoint, break, run the fix headless, assert that Verify passes and no unrelated state changed (services/registry/files diff), revert. This runs for every fix on Windows 10 22H2 and Windows 11 current.
4. **Chaos cases:** kill the process mid-step, cut the network mid-download, reboot mid-ladder. Each must resume or roll back cleanly.
5. **Real-PC pilot:** run on shop machines in tech-approves mode and review every `actions.jsonl` before wider rollout.

## Out of scope (v1)

- Hardware repair or testing beyond what the diagnosis already reports.
- Data recovery, file backup tooling.
- Deep malware removal beyond Defender (rootkits, ransomware recovery).
- Remote/unattended operation, a central dashboard, auto-update of RepairKit itself.
- Windows 7/8, ARM64, Windows Server.

## Offline repair media (no server required)

RepairKit runs fully standalone from USB. A server is optional and post-v1 (shared ISO store, central reports).

- `tools\` holds official Microsoft ISOs: Windows 11 current and Windows 10 22H2, x64, plus extra languages only if needed. Use a 64 GB USB stick.
- Before using an ISO, the engine checks:
  - It mounts cleanly.
  - `install.wim`/`install.esd` is present.
  - Architecture matches.
  - Language matches the installed UI language.
  - ISO build is the same as or newer than the installed version. Windows blocks downgrades.
  - The edition index for the installed edition is found.

  A failed check is reported to the tech, with the exact ISO needed.
- **DISM `/Source` from the ISO only helps when the damaged file is the original release version.** If CBS.log shows the corrupt payload's version is newer than the ISO's build (the usual case after monthly updates), the engine skips that rung and goes straight to the in-place repair upgrade.
- The in-place repair upgrade (`setup.exe /auto upgrade /dynamicupdate disable /eula accept`, keep files and apps) is the guaranteed final rung for component-store corruption. Before it runs:
  - The tech confirms.
  - The BitLocker key backup is confirmed.
  - AC power and 20 GB free space are checked.

## Open items for rollout (not code)

- A code-signing certificate (OV is enough; EV avoids SmartScreen reputation build-up).
- A spare PC or Hyper-V host for the VM test harness.
- A Windows ISO for each supported version in `tools\` for the offline repair rungs.
