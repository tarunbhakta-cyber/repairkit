# RepairKit Plan 4b: Windows Update Repair and App Updates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Two new fixes:
- `WU.Repair` repairs Windows Update and the component store, weakest rung first:
  1. reset the update components;
  2. DISM online;
  3. DISM with a Windows ISO from the kit's `tools` folder;
  4. "Reinstall current version via Windows Update", guided in Settings;
  5. an in-place repair upgrade from the ISO.
- `Update.Apps` updates the apps the technician ticks, one at a time and silently, through winget. It repairs winget first when winget is missing or broken.

**Architecture:**
- `engine\WindowsRepair.psm1` holds the servicing helpers. They are small, mockable functions:
  - pending-reboot markers;
  - DISM health and RestoreHealth;
  - installed OS facts;
  - the CBS.log heuristic;
  - the ISO checks and mounting;
  - the reinstall-option build test;
  - BitLocker status;
  - the `setup.exe` repair upgrade;
  - per-session state in `<session>\wu-repair.json`.
- `engine\WinGet.psm1` holds the winget helpers:
  - finding and repairing winget;
  - listing upgradable apps through the `Microsoft.WinGet.Client` module, in a child process (`engine\WinGetWorker.ps1`) with a timeout;
  - pins, the running-app heuristic, the documented return-code map, and per-app updates;
  - per-session state in `<session>\apps-Update.Apps.json`.
- `FixRunner` learns one new step result, `@{ Declined = $true }`. A step that asks the technician inside its `Run` (per app, or "did it start?") can then end as Declined instead of Completed.
- The fixes are ordinary fix files that call these modules, so their tests mock module functions without `-ModuleName`.

**Tech Stack:** Windows PowerShell 5.1, plus:
- `dism.exe`, `setup.exe` from official Windows ISOs, and the Storage cmdlets (`Mount-DiskImage`, `Get-Volume`);
- `Get-WindowsImage`, and the CIM class `Win32_EncryptableVolume` (status only);
- winget (App Installer) and `Microsoft.WinGet.Client` 1.30.320 from the PowerShell Gallery;
- Pester 5.9.2 (repo-local).

**Spec:**
- `docs/superpowers/specs/2026-12-17-repairkit-updates-and-newpc-design.md`: section C (`WU.Repair`, `Update.Apps`), B.2 (the `ms.appinstaller` row) and B.4.
- Base spec `docs/superpowers/specs/2026-12-16-repairkit-design.md`:
  - the fix file format;
  - safety gates 1, 3 and 5 (DiskHeavy, preconditions, never-do list);
  - the `WU.Repair` and `Update.Apps` bullets;
  - "Offline repair media" (ISO checks, CBS rule, in-place upgrade).

## Global Constraints

- **PowerShell:** Must run on Windows PowerShell 5.1.
  - Do not use `?:`, `??`, `?.` or `&&`/`||` in scripts.
  - Modules start with `Set-StrictMode -Version 2.0`.
  - Read optional properties null-safely: `$o.PSObject.Properties['X']`, or `ContainsKey` on hashtables.
  - Never name a variable `$args`, because it is automatic.
- **Files:** Source files are ASCII-only with LF line endings. `RepairKit.cmd` is CRLF and is not touched here.
  - The Write/Edit tools may save CRLF. Convert with `sed -i 's/\r$//' <file>`.
  - Check with `LC_ALL=C grep -c '[^[:print:][:space:]]' <file>`, which should print 0.
- **Tests:**
  - Pester 5.9.2. Run them from the repo root with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\X.Tests.ps1`.
  - Never name a test helper function `R`, because the alias `r` shadows it.
  - Fix scriptblocks run in the caller's scope, so fix tests mock module functions without `-ModuleName`.
  - Calls made inside a module are mocked with `-ModuleName <Module>`.
  - Tests never touch the network, DISM, setup, COM, winget or real services. Everything is mocked or faked.
- **Read-only checks:** Detect, Precheck and Verify never change the PC. Tests mock the writing commands to throw.
  - Writing the kit's own files (session state, the tool cache, the extracted module in the session folder) is not a PC change.
- **Never-do list:**
  - Never change Windows Update policies; only warn (`Get-WuPolicyNote`).
  - Never touch firmware/BIOS.
  - Never reboot by itself. A step returns `@{ NeedsReboot = $true }` and the engine handles the restart.
  - Never disable or reconfigure the antivirus.
  - Never read, export or handle BitLocker keys. Reading the protection status is allowed.
  - Never delete user files. Cache folders are renamed, never deleted.
  - Never install or uninstall software the technician did not tick.
- **Customer report wording:** `Report` strings are customer-safe. They never mention automation, scripts, `RepairKit`, winget, run times or file paths. Technician detail goes in `Reason`/`Detail`.
- **External commands:** only through `Invoke-Tool` (timeout, exit code, UTF-16 NUL strip). Every service wait is bounded.
- **KitUpdate tests:** they build releases from `git ls-files`, so new files must be committed before the full suite passes. Run the full suite after each task's commit.
- **Commits:** conventional messages, ending with a blank line and `Co-Authored-By: <your model name> <noreply@anthropic.com>`. This plan was written by Claude Opus 5.5, which uses `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **Privacy:** no personal data (names, emails) in any URL, header or file.

## Rulings made while planning

Each ruling has the form: what was decided, why, and the cost if it is wrong.

- **Ruling 1: `WU.Repair` uses the area `Windows Update / corruption`.**
  - Why: the base spec's v1 library lists `WU.Repair` under the heading "Windows Update / corruption". Existing fixes use those headings as their area (`Software updates`, `Malware / drivers / printing`). `Update.Apps` uses `Software updates`.
  - Cost if wrong: a label in the fix list.
- **Ruling 2: `WU.Repair` has `NeedsNet = $true`.**
  - Why: Verify must show that a Windows Update search succeeds (base spec), which needs internet. Offline, Verify could never pass, and the ladder would climb to the in-place upgrade for nothing. DISM online also uses Windows Update as its source.
  - Cost if wrong: offline-only PCs cannot use the ISO rungs. A later plan could add an offline variant.
- **Ruling 3: the pending-reboot check is a shared helper in the new module.**
  - What: `Get-PendingRebootReason` lives in `engine\WindowsRepair.psm1`. It reads `CBS\RebootPending`, `WindowsUpdate\Auto Update\RebootRequired` and a non-empty `Session Manager\PendingFileRenameOperations`.
  - Why: it is generic servicing state that the planned `WU.PendingReboot` fix can reuse. Leaving `Test-WuPrecondition` unchanged keeps `Update.Windows`/`Update.Drivers` behaviour as it is. Only `WU.Repair`'s Precheck adds the pending-reboot check.
  - Cost if wrong: `PendingFileRenameOperations` is often left behind by installers, so the technician may restart once more than needed. A marker that survives every restart blocks `WU.Repair` until it is handled manually.
- **Ruling 4: a disabled `wuauserv`, `bits` or `cryptsvc` service makes the Precheck skip the fix; it is never re-enabled.**
  - Why: someone switched it off on purpose (a tool or the owner). That is the same spirit as the "policies: warn only" rule.
  - Cost if wrong: PCs where malware or a tweak tool disabled Windows Update are not fixed automatically. The technician re-enables the service by hand.
- **Ruling 5: the reset rung requires `wuauserv` and `bits` to stop. `cryptsvc` is best effort.**
  - What: `catroot2` is renamed only when Cryptographic Services stopped. Services that depend on it, such as AppIDSvc, can keep it running.
  - Every wait is bounded, as in `Print.Spooler`, but there is no taskkill, because these are shared svchost services.
  - Cost if wrong: a stale `catroot2` survives the reset. The DISM rungs still run.
- **Ruling 6: renames are undone inside the step if the second rename fails; the fix Snapshot covers only the three services.**
  - Why: `Snapshot.psm1` has no folder item type. Old `.bak-<yyyyMMddHHmmss>` folders are left in place, and nothing is deleted.
  - Cost if wrong: a little disk space used by `.bak` folders.
- **Ruling 7: health is read with `dism.exe /English /Online /Cleanup-Image /CheckHealth`.**
  - Why: it is fast, read-only and language-independent (`/English`). Detect also runs during fix selection in the console, so `/ScanHealth` (10 or more minutes) is not used.
  - Cost if wrong: CheckHealth only reports corruption that a previous scan flagged. The RestoreHealth rung scans anyway.
- **Ruling 8: Detect also applies when the diagnosis recorded failed Windows Update installs.**
  - What: those are finding keys `wu-KB\d+` and `rel-wu`, read from `Ctx.Findings`, null-safe.
  - Triggers: `^wu-KB\d+$`, `^rel-wu$` and `^dism-corrupt$`.
  - The SFC finding is not a trigger. It belongs to the planned `OS.SystemFiles` fix, and a healthy store makes `WU.Repair` NotNeeded anyway.
  - Cost if wrong: one fewer recommendation when SFC fails.
- **Ruling 9: installation media means `tools\*.iso` only; loose WIM/ESD files are not used.**
  - Why: the in-place upgrade needs an ISO anyway, and the base spec's media list is ISOs. A second code path for one rung is not worth it (YAGNI).
  - Both `sources\install.wim` and `sources\install.esd` inside the ISO are supported.
  - Cost if wrong: the shop must keep ISOs, not extracted WIMs.
- **Ruling 10: the ISO "build" check compares the build number (third part), not the UBR.**
  - Why: Windows Setup blocks downgrades by build. A same-build ISO with a lower UBR is the normal repair-install case. For the DISM-source rung, the UBR is covered by the CBS heuristic (Ruling 11).
  - Cost if wrong: Setup rejects the ISO. Setup's exit code is shown.
- **Ruling 11: CBS heuristic.**
  - What it does:
    - It reads the last 8 MB of `%windir%\Logs\CBS\CBS.log`, opened with ReadWrite|Delete sharing.
    - It takes lines containing `CSI Payload Corrupt`, `Corrupt Payload` or `Cannot repair member file`.
    - It extracts versions, either from component identities (`_31bf3856ad364e35_<a.b.c.d>_`) or from `version a.b.c.d`.
    - If any version is greater than the ISO image version, the DISM-with-ISO rung is skipped (its `When` is false). The verdict is recorded so that Verify can explain it.
    - If no corrupt payload line is found, the rung is tried, because it is cheap.
  - Cost if wrong: the rung is tried when it cannot help (one wasted DISM run), or skipped when it might have helped (the ladder moves on to the reinstall and the upgrade).
- **Ruling 12: the "Reinstall current version via Windows Update" rung is offered on build 26100 or later, and on 22621/22631 with UBR >= 3235. It is never offered on Windows 10.**
  - Source: Microsoft says the option needs "Windows 11 with the 2022 annual update" plus "the February 2024 optional update, or a later update". https://support.microsoft.com/en-us/windows/fix-problems-with-your-pc-by-using-windows-update-497ac6da-7cac-4641-82a5-f50398d879a0
  - The February 2024 optional update is KB5034848, builds 22621.3235 and 22631.3235: https://support.microsoft.com/en-us/help/5034848
  - The link from the support page to the KB is an inference from the release date.
  - Managed devices can hide the option. The technician then answers "no", and the rung ends as Declined.
  - There is no documented command line for it, so the kit opens `ms-settings:recovery`.
  - Cost if wrong: the rung is offered on a PC without the option (the technician answers no), or not offered on a PC that has it.
- **Ruling 13: new FixRunner step result `@{ Declined = $true; Detail = '...' }`.**
  - What: the step is recorded as `Declined`, no Verify runs, and the next step runs. If nothing else acted, the fix ends `Skipped / Not approved by technician.`, as with a declined `Confirm`.
  - Why:
    - The engine's `Confirm` is per step, and steps are static, so per-app ticking has to happen inside one step's `Run`.
    - "The reinstall did not start" and "BitLocker key backup not confirmed" are technician refusals, not failures.
    - Under `-Yes`, `Ctx.Confirm` returns `$false`, so nothing is approved and `Update.Apps` ends Skipped.
  - Cost if wrong: a step that made changes must never return Declined. This is the documented contract.
- **Ruling 14: the repair upgrade runs `setup.exe /auto upgrade /eula accept /quiet /noreboot /dynamicupdate disable /compat ignorewarning /copylogs <session>\setup-logs`.**
  - Source: https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/windows-setup-command-line-options
    - `/Auto Upgrade` keeps apps and data.
    - From Windows 11, `/Auto` does not accept the EULA, so `/EULA accept` is required. Without it, `/Quiet` fails with 0xC190010E.
    - `/NoReboot` suppresses only the first reboot after the downlevel phase.
    - `/Compat IgnoreWarning` ignores dismissible warnings.
    - `/CopyLogs` copies logs on failure and runs as SYSTEM.
  - The kit returns `NeedsReboot`, and Setup's later reboots are its own, inside the upgrade the technician confirmed.
  - `/ShowOOBE None` is not added.
  - Exit codes 0 and 3010 count as success (UNVERIFIED for `/noreboot`; see "After the plan").
  - Known failure codes are explained: C1900101, C190010E, C1900208, C1900200, C190020E, C1900204.
  - Cost if wrong: a successful downlevel with an unexpected exit code is reported as failed. The first real-PC run records the code.
- **Ruling 15: the upgrade rung checks AC power and 20 GB free with `Test-WuPrecondition -MinBatteryPercent 100 -MinFreeGB 20`.**
  - Why: any battery that is not on AC is at or below 100%, so it blocks. This reuses tested code. The check runs in the step's `Run`, after the technician confirmed and before anything else.
  - Cost if wrong: the message says "Battery is at N%" instead of "on AC power".
- **Ruling 16: BitLocker status is read from `Win32_EncryptableVolume`.**
  - What: `ProtectionStatus` 1, or `ConversionStatus` not 0, means on. If the status is unknown or unreadable, the kit asks anyway.
  - The kit never reads the key. The technician confirms the key backup through `Ctx.Confirm`; "no" means Declined.
  - Cost if wrong: an extra question on unencrypted PCs.
- **Ruling 17: the media verdict is computed once per session.**
  - What: the `When` of rung 3 or rung 5 mounts the ISO, checks it and dismounts it. The result is cached in `<session>\wu-repair.json`.
  - Why: mounting is not a PC change and is not part of Detect, Precheck or Verify. Verify only reads the cache, and when no ISO matches it adds the exact ISO needed to its Detail.
  - Cost if wrong: an ISO added mid-session is ignored until the next session.
- **Ruling 18: upgradable apps are listed with `Get-WinGetPackage | Where-Object IsUpdateAvailable` from the cached `Microsoft.WinGet.Client` 1.30.320.**
  - Why:
    - The module supports Windows PowerShell 5.1: `CompatiblePSEditions Desktop, Core` and `PowerShellVersion 5.1.0`, with a net48 build. https://www.powershellgallery.com/packages/Microsoft.WinGet.Client
    - `winget upgrade`/`list` have no JSON output, including in 1.29 and 1.30. `winget export` has no available versions. https://learn.microsoft.com/en-us/windows/package-manager/winget/list , https://learn.microsoft.com/en-us/windows/package-manager/winget/upgrade , https://learn.microsoft.com/en-us/windows/package-manager/winget/export
  - The listing runs in a child `powershell.exe` (`engine\WinGetWorker.ps1`) through `Invoke-Tool`, so a hung COM call is bounded by a timeout.
  - `AvailableVersions[0]` is taken as the newest version, for display only.
  - Cost if wrong: a stale "to" version in the prompt.
- **Ruling 19: each ticked app is updated with the winget CLI.**
  - Command: `winget upgrade --id <Id> --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity --source <Source>`
  - Why: `Invoke-Tool` gives a per-app timeout (30 minutes), and the CLI exit codes are the documented list. `--source` comes from the listing, so a Store id and a winget id never collide.
  - Exit codes, from https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md :

    | Code | Outcome |
    | --- | --- |
    | 0 | Updated |
    | 0x8A150109 | Updated, restart needed |
    | 0x8A15010B | Updated, restart started by the installer |
    | 0x8A15002B, 0x8A150061, 0x8A15010D, 0x8A15004F | No update needed |
    | 0x8A150101, 0x8A150111, 0x8A150103 | App in use |
    | 0x8A150102 | Another install is busy |
    | 0x8A15010A | Restart first |
    | 0x8A150068 | Pinned |
    | 0x8A15003A, 0x8A15010F, 0x8A15001B, 0x8A15001C | Blocked by policy |
    | 0x8A150107 | No network |
    | 0x8A150014 | Not found |
    | 0x8A150016 | Several matches |
    | 0x8A15001E | Store install failed |
    | anything else | Failed, shown in hex |

  - An app result that needs a restart makes the step return `NeedsReboot`.
  - Cost if wrong: an unknown code is reported as failed, with its hex value.
- **Ruling 20: pins come from `winget pin list --accept-source-agreements --disable-interactivity`.**
  - Why: `Get-WinGetPackage` has no pin property. A package id is pinned when it appears as a whole whitespace-delimited token in the output, which works in every display language because ids are never localized. https://learn.microsoft.com/en-us/windows/package-manager/winget/pinning
  - If the pin list cannot be read, apps are still offered and the Detail notes it. A Blocking pin then fails with 0x8A150068 (Pinned).
  - Cost if wrong: winget can truncate very long ids in narrow output, so that pin is missed. The technician still ticks each app.
- **Ruling 21: running-app heuristic.**
  - What:
    - Read the uninstall entries (HKLM, WOW6432Node, HKCU) whose `DisplayName` equals the package `Name`.
    - Take their `InstallLocation`, or else the folder of `DisplayIcon`.
    - The app is running when a process path is under one of those folders.
    - Folders equal to or under `%SystemRoot%`, and the bare Program Files, ProgramData and AppData roots, never count.
  - A running app is offered with "close it first". If it is still running after the technician answers yes, it is skipped and listed on the report.
  - Cost if wrong: a running app can be missed (winget then returns "in use", which is reported), or flagged when it is not running (it is still offered).
- **Ruling 22: there is no shop exclusion list (YAGNI).** The technician ticks every app. Cost if wrong: one config key later.
- **Ruling 23: Store apps go through the same per-app path whenever the listing shows them with source `msstore`.**
  - The CIM method `MDM_EnterpriseModernAppManagement_AppManagement01.UpdateScanMethod` is rejected:
    - The WMI bridge says device-scope calls "must be executed under local system user": https://learn.microsoft.com/en-us/windows/client-management/using-powershell-scripting-with-the-wmi-bridge-provider
    - The CSP page does not list the Home edition: https://learn.microsoft.com/en-us/windows/client-management/mdm/enterprisemodernappmanagement-csp
    - It gives no per-app result.
  - Cost if wrong: Store apps that winget cannot correlate are not updated, and the customer can update them from the Store.
- **Ruling 24: spec B.2's single `ms.appinstaller` row becomes two catalog entries, because the cache is one file per entry.**
  - **`ms.appinstaller`:**
    - URL `https://aka.ms/getwinget`, checked 2026-12-18. It redirects 301 to `github.com/microsoft/winget-cli/releases/download/v1.29.290/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle`, then 302 to `release-assets.githubusercontent.com`.
    - Authenticode `Microsoft Corporation`, verified Valid.
    - Hosts include `objects.githubusercontent.com`, GitHub's older asset host.
    - `aka.ms/getwinget` lags the newest release (v1.30.320). That is acceptable for repair.
  - **`ms.winget-client`:**
    - URL `https://www.powershellgallery.com/api/v2/package/Microsoft.WinGet.Client/1.30.320`.
    - SHA-256 `6cffac6e5ddc61d10512e9b03235df2578825327b92a76d9b24ddf43ab33e8d9`, size 22,398,006 bytes.
    - Verified 2026-12-18 by download: the file's SHA-512 matched the Gallery-published `3SK7WDTUusFdrQDGeLAFEms6GlDis8VmLJrdwRf/pndNPOn2/zEgMcZKZdxfmoXQR+pvP2vQ+I/0KHTZQNzDaw==`.
    - Task 6 still has the implementer re-check the pin with `dev\Add-ToolCatalogEntry.ps1`.
  - Dependency packages (VCLibs 14.0.33519.0, VCLibs.UWPDesktop 14.0.33728.0, WindowsAppRuntime 1.8) are not cached (YAGNI).
  - Cost if wrong: `Add-AppxPackage` fails on a PC where those dependencies are also missing. The online `Repair-WinGetPackageManager -Force -Latest` rung installs them, and it needs internet anyway: https://learn.microsoft.com/en-us/windows/package-manager/winget/troubleshooting
- **Ruling 25: App Installer is left installed after a repair.**
  - Why: spec B.4's rule to uninstall what the kit installed is about PC-maker tools. App Installer is a Windows component, and removing it would break the Store and winget.
  - Cost if wrong: none for the customer.
- **Ruling 26: running as SYSTEM makes the Precheck skip with a customer-safe note.**
  - Source: "the WinGet CLI is not supported in the system context": https://learn.microsoft.com/en-us/windows/package-manager/winget/troubleshooting
  - The check is the token SID `S-1-5-18`.
  - An elevated session of a different admin account is not detected.
  - Cost if wrong: in that case, the customer's per-user apps are not listed. Machine-wide apps still are.
- **Ruling 27: Detect may download and extract the module into kit-owned folders (cache and session).**
  - The console's selection-time context gets `GetTool`, `ToolCatalogPath`, `ToolsDir` and `Findings`, so Detect can list apps and read findings.
  - If listing fails, Detect still applies and names the reason, so the fix is not failed at Detect.
  - Cost if wrong: about 22 MB downloaded during selection.
- **Ruling 28: if both winget repairs fail, the fix ends Failed, not Skipped.**
  - What: the `Repair winget` step fails with both reasons, and `Choose and update apps` is skipped by its `When`. The fix ends `Failed`, and the customer report recommends further service.
  - Why: the engine cannot end a fix as Skipped from a `Run`, and adding that is not worth it. The base spec's "reports it and skips" is met by the step record.
  - Cost if wrong: the status text "could not be completed" instead of "not performed".
- **Ruling 29: `Update.Windows` and `Update.Drivers` get `DependsOn = @('WU.Repair')`.** This is ordering only, when several of them are selected. It is the base spec's "after `WU.Repair` if it was needed". Cost if wrong: none; unselected dependencies are never added.
- **Ruling 30: `Update.Apps` has no `Triggers` and no `Snapshot`.**
  - Why: no analyzer finding is about outdated apps. App installs cannot be snapshotted, and each one is ticked.
  - Cost if wrong: the technician selects it by hand (`-Fix Update.Apps`).
- **Ruling 31: the reinstall rung returns `NeedsReboot` only when the technician says the reinstall started.**
  - The prompt tells the technician to restart only when Settings asks. Settings can also restart 15 minutes after the install finishes, per the support page in Ruling 12.
  - The resume task continues the session after the restart.
  - Cost if wrong: if the technician restarts too early, the reinstall is lost. Verify then fails, and the upgrade rung is still available.

## File Structure

| File | Responsibility |
| --- | --- |
| `engine\WindowsRepair.psm1` (new) | The Windows servicing helpers: `Get-PendingRebootReason`, `ConvertFrom-DismHealthText`, `Get-DismHealth`, `Invoke-DismRestoreHealth`, `Get-OsImageInfo`, `Get-CbsCorruptPayloadVersion`, `Test-CbsPayloadNewer`, `Test-RepairImage`, `Mount-RepairIso`, `Dismount-RepairIso`, `Find-RepairMedia`, `Read-WuRepairState`, `Save-WuRepairState`, `Resolve-RepairMedia`, `Test-ReinstallViaWuSupported`, `Test-BitLockerOn`, `Invoke-RepairUpgrade`. |
| `engine\WinGet.psm1` (new) | The winget helpers: `Test-RunningAsSystem`, `Find-WinGetExe`, `Get-WinGetResult`, `Invoke-WinGetWorker`, `Get-WinGetUpgradable`, `Get-WinGetClientModulePath`, `Repair-WinGet`, `Get-WinGetPinnedIds`, `Get-ArpEntry`, `Get-RunningAppIds`, `Update-WinGetApp`, `Read-AppsState`, `Save-AppsState`, `Invoke-WinGetAppRound`, `Test-WinGetAppsDone`. |
| `engine\WinGetWorker.ps1` (new) | Child-process entry point: imports the module and runs `List` or `Repair`. It writes UTF-8 JSON `{ ok, data }` or `{ ok:false, error }`. |
| `engine\FixRunner.psm1` (modify) | The step result `@{ Declined = $true; Detail }`. |
| `fixes\WU.Repair.ps1`, `fixes\Update.Apps.ps1` (new) | The fixes. |
| `fixes\Update.Windows.ps1`, `fixes\Update.Drivers.ps1` (modify) | `DependsOn = @('WU.Repair')`. |
| `engine\tool-catalog.json`, `labor-times.json`, `RepairKit-Console.ps1` (modify) | Catalog entries, labor minutes, module imports and selection-time context keys. |
| `tests\unit\WindowsRepair.Tests.ps1`, `FixRunner.Tests.ps1` (modify), `Fix.WU.Repair.Tests.ps1`, `WinGet.Tests.ps1`, `Fix.Update.Apps.Tests.ps1`, `Wiring.RepairAndApps.Tests.ps1` | Tests. |

---

### Task 1: Windows servicing helpers (`engine\WindowsRepair.psm1`)

**Files:**
- Create: `engine\WindowsRepair.psm1`, `tests\unit\WindowsRepair.Tests.ps1`

**Interfaces:**
- Consumes: `Invoke-Tool` from `engine\Common.psm1`, imported as a nested module, the same way `Snapshot.psm1` does it.
- Produces:
  - **Pending reboot.** `Get-PendingRebootReason` emits one tech-readable string per marker that is set. It emits nothing when no marker is set. Callers wrap the result in `@()`.
  - **DISM health:**
    - `ConvertFrom-DismHealthText -Text <string>` returns `'Healthy'|'Repairable'|'NotRepairable'|'Unknown'`.
    - `Get-DismHealth [-TimeoutSec 900]` returns `{ State; ExitCode:int; Detail }`. It runs `dism.exe /English /Online /Cleanup-Image /CheckHealth`.
  - **DISM repair.** `Invoke-DismRestoreHealth [-Source <'WIM:E:\sources\install.wim:6'|'ESD:...'>] [-TimeoutSec 7200]` returns `@{ NeedsReboot = <bool> }`.
    - Exit 3010 means NeedsReboot.
    - It throws `DISM RestoreHealth failed (exit 0xXXXXXXXX): <tail>` on any other non-zero exit, and throws on a timeout.
  - **Installed OS.** `Get-OsImageInfo` returns `{ Build:int; Ubr:int; Version:[version]; EditionId; Architecture:'x64'|'x86'|'arm64'; Language; ProductName; DisplayVersion }`.
  - **CBS heuristic:**
    - `Get-CbsCorruptPayloadVersion [-Path] [-TailBytes 8MB]` emits `[version]` values, each once.
    - `Test-CbsPayloadNewer -ImageVersion <version> [-Path]` returns a bool.
  - **ISO checks:**
    - `Test-RepairImage -ImagePath <wim|esd> -Os <info>` returns `{ Ok:bool; Index:int; Version:string; Reasons:string[] }`.
    - `Mount-RepairIso -Path <iso>` returns `{ Root:'E:\'; MountedByKit:bool }`.
    - `Dismount-RepairIso -Path <iso>`.
    - `Find-RepairMedia [-ToolsDir <dir>] -Os <info>` returns `{ Found:bool; Path; ImageRelative:'sources\install.wim'|'sources\install.esd'; Index:int; ImageVersion:string; Reasons:string[]; Needed:string }`.
  - **Session state:**
    - `Read-WuRepairState -SessionDirectory` returns `@{ media = <obj|null>; cbsNewer = <bool> }`.
    - `Save-WuRepairState -SessionDirectory -State <hashtable>` writes `<session>\wu-repair.json`.
    - `Resolve-RepairMedia -SessionDirectory [-ToolsDir]` returns the cached `media`, or runs `Find-RepairMedia` once and caches the result.
  - **Reinstall option.** `Test-ReinstallViaWuSupported -Os <info>` returns a bool (Ruling 12).
  - **BitLocker.** `Test-BitLockerOn [-Drive C:]` returns `$true`, `$false` or `$null` (unknown).
  - **Repair upgrade.** `Invoke-RepairUpgrade -SetupPath <path> -LogDir <dir> [-TimeoutSec 10800]` returns `{ ExitCode }`. It throws on a failure or a timeout.

- [ ] **Step 1: Write the failing tests**

`tests\unit\WindowsRepair.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsRepair.psm1') -Force
    function New-OsInfo {
        param([int]$Build = 26100, [int]$Ubr = 2605, [string]$Edition = 'Professional', [string]$Arch = 'x64', [string]$Lang = 'en-US')
        [pscustomobject]@{ Build = $Build; Ubr = $Ubr; Version = [version]"10.0.$Build.$Ubr"; EditionId = $Edition; Architecture = $Arch; Language = $Lang; ProductName = 'Windows 11 Pro'; DisplayVersion = '24H2' }
    }
    function New-WimInfo {
        param([int]$Index, [string]$Edition, [object]$Arch = 9, [string]$Version = '10.0.26100.1742', [int]$SPBuild = 1742, [string[]]$Langs = @('en-US'))
        [pscustomobject]@{ ImageIndex = $Index; ImageName = "Windows 11 $Edition"; EditionId = $Edition; Architecture = $Arch; Version = $Version; SPBuild = $SPBuild; Languages = $Langs }
    }
    function Add-Iso {
        param([string]$Name, [string]$Image)
        Set-Content -LiteralPath (Join-Path $script:tools "$Name.iso") -Value 'x' -Encoding ASCII
        $src = Join-Path $script:tools "mnt-$Name\sources"
        New-Item -ItemType Directory -Path $src -Force | Out-Null
        if ($Image) { Set-Content -LiteralPath (Join-Path $src $Image) -Value 'x' -Encoding ASCII }
    }
}

Describe 'Get-PendingRebootReason' {
    It 'is empty when no marker is set' {
        Mock Test-Path -ModuleName WindowsRepair { $false }
        Mock Get-ItemProperty -ModuleName WindowsRepair { $null }
        @(Get-PendingRebootReason).Count | Should -Be 0
    }
    It 'names each marker that is set' {
        Mock Test-Path -ModuleName WindowsRepair { $true }
        Mock Get-ItemProperty -ModuleName WindowsRepair { [pscustomobject]@{ PendingFileRenameOperations = @('\??\C:\x.tmp', '') } }
        $r = @(Get-PendingRebootReason)
        $r.Count | Should -Be 3
        ($r -join ' ') | Should -Match 'RebootPending'
        ($r -join ' ') | Should -Match 'RebootRequired'
        ($r -join ' ') | Should -Match 'PendingFileRenameOperations'
    }
    It 'ignores an empty PendingFileRenameOperations value' {
        Mock Test-Path -ModuleName WindowsRepair { $false }
        Mock Get-ItemProperty -ModuleName WindowsRepair { [pscustomobject]@{ PendingFileRenameOperations = @('') } }
        @(Get-PendingRebootReason).Count | Should -Be 0
    }
}

Describe 'DISM health and repair' {
    It 'parses the CheckHealth verdicts' {
        ConvertFrom-DismHealthText 'No component store corruption detected.' | Should -Be 'Healthy'
        ConvertFrom-DismHealthText 'The component store is repairable.' | Should -Be 'Repairable'
        ConvertFrom-DismHealthText 'The component store cannot be repaired.' | Should -Be 'NotRepairable'
        ConvertFrom-DismHealthText 'Error: 87' | Should -Be 'Unknown'
    }
    It 'runs CheckHealth read-only and in English' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = "Deployment Image Servicing`r`nThe component store is repairable.`r`nThe operation completed successfully."; TimedOut = $false } }
        $h = Get-DismHealth
        $h.State | Should -Be 'Repairable'
        $h.Detail | Should -Match 'can be repaired'
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -Times 1 -ParameterFilter { $FilePath -like '*\System32\dism.exe' -and ($ArgumentList -join ' ') -eq '/English /Online /Cleanup-Image /CheckHealth' }
    }
    It 'reports Unknown with the exit code when DISM gives no verdict' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 87; Output = 'Error: 87'; TimedOut = $false } }
        $h = Get-DismHealth
        $h.State | Should -Be 'Unknown'
        $h.Detail | Should -Match 'exit 87'
    }
    It 'runs RestoreHealth online and needs no restart on success' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = 'The restore operation completed successfully.'; TimedOut = $false } }
        (Invoke-DismRestoreHealth).NeedsReboot | Should -BeFalse
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -ParameterFilter { ($ArgumentList -join ' ') -eq '/English /Online /Cleanup-Image /RestoreHealth' -and $TimeoutSec -eq 7200 }
    }
    It 'adds the source and LimitAccess when a source is given' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        Invoke-DismRestoreHealth -Source 'WIM:E:\sources\install.wim:6' | Out-Null
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -ParameterFilter { ($ArgumentList -join ' ') -eq '/English /Online /Cleanup-Image /RestoreHealth /Source:WIM:E:\sources\install.wim:6 /LimitAccess' }
    }
    It 'asks for a restart on exit 3010' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 3010; Output = ''; TimedOut = $false } }
        (Invoke-DismRestoreHealth).NeedsReboot | Should -BeTrue
    }
    It 'throws with the code and the error lines on failure' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -2146498529; Output = "Error: 0x800f081f`r`n`r`nThe source files could not be found.`r`nUse the Source option to specify the location."; TimedOut = $false } }
        { Invoke-DismRestoreHealth } | Should -Throw '*0x800F081F*source files could not be found*'
    }
    It 'throws on timeout' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        { Invoke-DismRestoreHealth -TimeoutSec 60 } | Should -Throw '*did not finish*'
    }
}

Describe 'Get-OsImageInfo' {
    It 'reads build, UBR and edition from the registry' {
        Mock Get-ItemProperty -ModuleName WindowsRepair { [pscustomobject]@{ CurrentBuildNumber = '22631'; UBR = 3235; EditionID = 'Core'; ProductName = 'Windows 10 Home'; DisplayVersion = '23H2' } }
        $o = Get-OsImageInfo
        $o.Build | Should -Be 22631
        $o.Ubr | Should -Be 3235
        $o.Version | Should -Be ([version]'10.0.22631.3235')
        $o.EditionId | Should -Be 'Core'
        $o.Architecture | Should -BeIn @('x64', 'x86', 'arm64')
        $o.Language | Should -Match '^[a-z]{2,3}(-|$)'
    }
}

Describe 'CBS heuristic' {
    BeforeAll {
        $script:cbs = Join-Path $TestDrive 'CBS.log'
        Set-Content -LiteralPath $script:cbs -Encoding ASCII -Value @(
            '2026-12-10 10:00:01, Info                  CBS    Exec: Processing complete.',
            '2026-12-10 10:00:02, Info                  CSI    00000123 [SR] Cannot repair member file [l:11]''shell32.dll'' of Microsoft-Windows-Shell32, version 10.0.26100.2605, arch amd64',
            "2026-12-10 10:00:03, Info                  CBS    (p)`tCSI Payload Corrupt`t(n)`t`t`tamd64_microsoft-windows-shell32_31bf3856ad364e35_10.0.26100.2605_none_0123456789abcdef\shell32.dll",
            "2026-12-10 10:00:03, Info                  CBS    (p)`tCSI Payload Corrupt`t(n)`t`t`twow64_microsoft-windows-gdi32_31bf3856ad364e35_10.0.26100.1_none_fedcba9876543210\gdi32.dll",
            '2026-12-10 10:00:03, Info                  CBS    Repair failed: Missing replacement payload.'
        )
        $script:clean = Join-Path $TestDrive 'CBS-clean.log'
        Set-Content -LiteralPath $script:clean -Encoding ASCII -Value '2026-12-10 10:00:01, Info CBS Exec: Processing complete. version 10.0.26100.9999'
    }
    It 'extracts each corrupt payload version once' {
        $v = @(Get-CbsCorruptPayloadVersion -Path $script:cbs)
        $v.Count | Should -Be 2
        $v | Should -Contain ([version]'10.0.26100.2605')
        $v | Should -Contain ([version]'10.0.26100.1')
    }
    It 'says the payload is newer when any corrupt version is newer than the image' {
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.1742') -Path $script:cbs | Should -BeTrue
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.3000') -Path $script:cbs | Should -BeFalse
    }
    It 'says not newer when the log has no corrupt payload or is missing' {
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.1742') -Path $script:clean | Should -BeFalse
        Test-CbsPayloadNewer -ImageVersion ([version]'10.0.26100.1742') -Path (Join-Path $TestDrive 'nope.log') | Should -BeFalse
    }
}

Describe 'Test-RepairImage' {
    BeforeEach {
        $script:wims = @{ 1 = (New-WimInfo 1 'Core'); 6 = (New-WimInfo 6 'Professional') }
        Mock Get-WindowsImage -ModuleName WindowsRepair {
            if ($Index) { $script:wims[[int]$Index] }
            else { @($script:wims.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ ImageIndex = $_ } }) }
        }
    }
    It 'returns the index of the installed edition' {
        $t = Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)
        $t.Ok | Should -BeTrue
        $t.Index | Should -Be 6
        $t.Version | Should -Be '10.0.26100.1742'
    }
    It 'accepts the formatted architecture and default-language text' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Arch 'x64' -Langs @('en-US (Default)')
        (Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Ok | Should -BeTrue
    }
    It 'rejects another architecture' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Arch 12
        $t = Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)
        $t.Ok | Should -BeFalse
        ($t.Reasons -join ' ') | Should -Match 'architecture is arm64'
    }
    It 'rejects a language the PC does not use' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Langs @('de-DE')
        ($(Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Reasons -join ' ') | Should -Match 'language is de-DE'
    }
    It 'rejects an older build' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Version '10.0.22631.2861' -SPBuild 2861
        ($(Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Reasons -join ' ') | Should -Match 'build 22631 is older'
    }
    It 'uses SPBuild when the version has three parts' {
        $script:wims[6] = New-WimInfo 6 'Professional' -Version '10.0.26100' -SPBuild 1742
        (Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo)).Version | Should -Be '10.0.26100.1742'
    }
    It 'reports a missing edition' {
        $t = Test-RepairImage -ImagePath 'E:\sources\install.wim' -Os (New-OsInfo -Edition 'Enterprise')
        $t.Ok | Should -BeFalse
        ($t.Reasons -join ' ') | Should -Match 'no image for edition Enterprise'
    }
}

Describe 'Find-RepairMedia' {
    BeforeEach {
        $script:tools = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:tools | Out-Null
        Mock Mount-RepairIso -ModuleName WindowsRepair {
            if ($Path -like '*Bad.iso') { throw 'The file or directory is corrupted and unreadable.' }
            [pscustomobject]@{ Root = (Join-Path $script:tools ('mnt-' + [IO.Path]::GetFileNameWithoutExtension($Path))) + '\'; MountedByKit = $true }
        }
        Mock Dismount-RepairIso -ModuleName WindowsRepair { }
    }
    It 'reports when the tools folder has no ISO, and names the ISO needed' {
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeFalse
        $m.Reasons[0] | Should -Match 'No Windows ISO'
        $m.Needed | Should -Match 'x64.*en-US.*Professional.*26100'
    }
    It 'reports an ISO without install.wim or install.esd and dismounts it' {
        Add-Iso 'Empty' ''
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeFalse
        ($m.Reasons -join ' ') | Should -Match 'Empty\.iso: no sources'
        Should -Invoke Dismount-RepairIso -ModuleName WindowsRepair -Times 1
    }
    It 'returns the first ISO that passes the image checks' {
        Add-Iso 'A-old' 'install.wim'
        Add-Iso 'B-good' 'install.esd'
        Mock Test-RepairImage -ModuleName WindowsRepair {
            if ($ImagePath -like '*mnt-A-old*') { [pscustomobject]@{ Ok = $false; Index = 0; Version = ''; Reasons = @('build 22631 is older than this PC''s build 26100') } }
            else { [pscustomobject]@{ Ok = $true; Index = 6; Version = '10.0.26100.1742'; Reasons = @() } }
        }
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeTrue
        $m.Path | Should -BeLike '*B-good.iso'
        $m.ImageRelative | Should -Be 'sources\install.esd'
        $m.Index | Should -Be 6
        $m.ImageVersion | Should -Be '10.0.26100.1742'
        $m.Reasons[0] | Should -Match 'A-old\.iso: build 22631'
        Should -Invoke Dismount-RepairIso -ModuleName WindowsRepair -Times 2
    }
    It 'reports a mount failure and goes on' {
        Add-Iso 'Bad' 'install.wim'
        $m = Find-RepairMedia -ToolsDir $script:tools -Os (New-OsInfo)
        $m.Found | Should -BeFalse
        ($m.Reasons -join ' ') | Should -Match 'Bad\.iso: The file or directory is corrupted'
    }
}

Describe 'Resolve-RepairMedia' {
    It 'checks the media once per session and caches the verdict' {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $dir | Out-Null
        Mock Get-OsImageInfo -ModuleName WindowsRepair { New-OsInfo }
        Mock Find-RepairMedia -ModuleName WindowsRepair { [pscustomobject]@{ Found = $true; Path = 'D:\t\w.iso'; ImageRelative = 'sources\install.wim'; Index = 6; ImageVersion = '10.0.26100.1742'; Reasons = @(); Needed = 'n' } }
        $a = Resolve-RepairMedia -SessionDirectory $dir -ToolsDir 'D:\t'
        $b = Resolve-RepairMedia -SessionDirectory $dir -ToolsDir 'D:\t'
        $a.Index | Should -Be 6
        $b.Path | Should -Be 'D:\t\w.iso'
        [bool]$b.Found | Should -BeTrue
        Should -Invoke Find-RepairMedia -ModuleName WindowsRepair -Times 1
        (Read-WuRepairState -SessionDirectory $dir).cbsNewer | Should -BeFalse
    }
    It 'round-trips the CBS verdict' {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $dir | Out-Null
        $s = Read-WuRepairState -SessionDirectory $dir
        $s.cbsNewer = $true
        Save-WuRepairState -SessionDirectory $dir -State $s
        (Read-WuRepairState -SessionDirectory $dir).cbsNewer | Should -BeTrue
    }
}

Describe 'Test-ReinstallViaWuSupported' {
    It 'follows the documented builds' {
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 26100 -Ubr 1) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 26200 -Ubr 7000) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 22631 -Ubr 3235) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 22621 -Ubr 3235) | Should -BeTrue
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 22631 -Ubr 3155) | Should -BeFalse
        Test-ReinstallViaWuSupported -Os (New-OsInfo -Build 19045 -Ubr 5247) | Should -BeFalse
    }
}

Describe 'Test-BitLockerOn' {
    It 'is on when protection is on or the volume is encrypted' {
        Mock Get-CimInstance -ModuleName WindowsRepair { [pscustomobject]@{ ProtectionStatus = 1; ConversionStatus = 1 } }
        Test-BitLockerOn | Should -BeTrue
        Mock Get-CimInstance -ModuleName WindowsRepair { [pscustomobject]@{ ProtectionStatus = 0; ConversionStatus = 1 } }
        Test-BitLockerOn | Should -BeTrue
    }
    It 'is off for a fully decrypted, unprotected volume' {
        Mock Get-CimInstance -ModuleName WindowsRepair { [pscustomobject]@{ ProtectionStatus = 0; ConversionStatus = 0 } }
        Test-BitLockerOn | Should -BeFalse
    }
    It 'is unknown when the status cannot be read' {
        Mock Get-CimInstance -ModuleName WindowsRepair { throw 'Invalid namespace' }
        Test-BitLockerOn | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-RepairUpgrade' {
    It 'runs setup unattended with the repair switches and no reboot' {
        $logs = Join-Path $TestDrive 'setup-logs'
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        (Invoke-RepairUpgrade -SetupPath 'E:\setup.exe' -LogDir $logs).ExitCode | Should -Be 0
        Should -Invoke Invoke-Tool -ModuleName WindowsRepair -Times 1 -ParameterFilter {
            $FilePath -eq 'E:\setup.exe' -and $TimeoutSec -eq 10800 -and
            ($ArgumentList -join ' ') -eq "/auto upgrade /eula accept /quiet /noreboot /dynamicupdate disable /compat ignorewarning /copylogs $logs"
        }
        Test-Path -LiteralPath $logs -PathType Container | Should -BeTrue
    }
    It 'explains known setup failure codes' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -1047526904; Output = ''; TimedOut = $false } }
        { Invoke-RepairUpgrade -SetupPath 'E:\setup.exe' -LogDir (Join-Path $TestDrive 'l2') } | Should -Throw '*0xC1900208*blocks the upgrade*'
    }
    It 'throws on timeout' {
        Mock Invoke-Tool -ModuleName WindowsRepair { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        { Invoke-RepairUpgrade -SetupPath 'E:\setup.exe' -LogDir (Join-Path $TestDrive 'l3') -TimeoutSec 60 } | Should -Throw '*did not finish*'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\WindowsRepair.Tests.ps1`
Expected: FAIL (the module is not found).

- [ ] **Step 3: Implement**

`engine\WindowsRepair.psm1`:

```powershell
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Reasons a restart is pending, one per registry marker. Emits nothing when none is set; callers wrap in @().
function Get-PendingRebootReason {
    [CmdletBinding()]
    param()
    if (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') {
        'Windows servicing is waiting for a restart (RebootPending).'
    }
    if (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
        'Windows Update is waiting for a restart (RebootRequired).'
    }
    $sm = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name 'PendingFileRenameOperations' -ErrorAction SilentlyContinue
    if ($sm -and $sm.PSObject.Properties['PendingFileRenameOperations']) {
        $ops = @(@($sm.PendingFileRenameOperations) | Where-Object { $_ })
        if ($ops.Count -gt 0) { 'Files are waiting to be replaced at the next restart (PendingFileRenameOperations).' }
    }
}

# The last non-empty lines of a tool's output, joined, for error messages.
function Get-ToolTail {
    param([AllowEmptyString()][string]$Text, [int]$Lines = 3)
    $l = @(([string]$Text) -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($l.Count -eq 0) { return '' }
    ($l | Select-Object -Last $Lines) -join ' '
}

function ConvertFrom-DismHealthText {
    [CmdletBinding()]
    param([Parameter(Position = 0)][AllowEmptyString()][string]$Text)
    if ($Text -match '(?i)component store cannot be repaired') { return 'NotRepairable' }
    if ($Text -match '(?i)component store is repairable') { return 'Repairable' }
    if ($Text -match '(?i)No component store corruption detected') { return 'Healthy' }
    'Unknown'
}

# Read-only: CheckHealth reports the corruption flag a previous scan or repair left. /English keeps the parse language-independent.
function Get-DismHealth {
    [CmdletBinding()]
    param([int]$TimeoutSec = 900)
    $r = Invoke-Tool -FilePath (Join-Path $env:SystemRoot 'System32\dism.exe') -ArgumentList '/English', '/Online', '/Cleanup-Image', '/CheckHealth' -TimeoutSec $TimeoutSec
    $state = 'Unknown'
    if (-not $r.TimedOut) { $state = ConvertFrom-DismHealthText ([string]$r.Output) }
    $detail = switch ($state) {
        'Healthy' { 'The component store is healthy.' }
        'Repairable' { 'The component store is damaged and can be repaired.' }
        'NotRepairable' { 'The component store is damaged and cannot be repaired by DISM.' }
        default {
            if ($r.TimedOut) { 'DISM /CheckHealth did not finish.' }
            else { "DISM /CheckHealth gave no verdict (exit $([int]$r.ExitCode)): $(Get-ToolTail ([string]$r.Output))" }
        }
    }
    [pscustomobject]@{ State = $state; ExitCode = [int]$r.ExitCode; Detail = $detail }
}

function Invoke-DismRestoreHealth {
    [CmdletBinding()]
    param([string]$Source, [int]$TimeoutSec = 7200)
    $argList = @('/English', '/Online', '/Cleanup-Image', '/RestoreHealth')
    if ($Source) { $argList += @("/Source:$Source", '/LimitAccess') }
    $r = Invoke-Tool -FilePath (Join-Path $env:SystemRoot 'System32\dism.exe') -ArgumentList $argList -TimeoutSec $TimeoutSec
    if ($r.TimedOut) { throw "DISM RestoreHealth did not finish within $([int]($TimeoutSec / 60)) minutes." }
    if ([int]$r.ExitCode -eq 3010) { return @{ NeedsReboot = $true } }
    if ([int]$r.ExitCode -ne 0) { throw ('DISM RestoreHealth failed (exit 0x{0:X8}): {1}' -f [int]$r.ExitCode, (Get-ToolTail ([string]$r.Output))) }
    @{ NeedsReboot = $false }
}

function Get-OsImageInfo {
    [CmdletBinding()]
    param()
    $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    $read = { param([string]$Name) $p = $cv.PSObject.Properties[$Name]; if ($p -and $null -ne $p.Value) { [string]$p.Value } else { '' } }
    $build = 0; [void][int]::TryParse((& $read 'CurrentBuildNumber'), [ref]$build)
    $ubr = 0; [void][int]::TryParse((& $read 'UBR'), [ref]$ubr)
    # A 32-bit process on 64-bit Windows sees x86 in PROCESSOR_ARCHITECTURE and the real value in PROCESSOR_ARCHITEW6432.
    $raw = [string]$env:PROCESSOR_ARCHITEW6432
    if (-not $raw) { $raw = [string]$env:PROCESSOR_ARCHITECTURE }
    $arch = switch ($raw.ToUpperInvariant()) { 'AMD64' { 'x64' } 'ARM64' { 'arm64' } 'X86' { 'x86' } default { $raw.ToLowerInvariant() } }
    [pscustomobject]@{
        Build = $build; Ubr = $ubr; Version = [version]('10.0.{0}.{1}' -f $build, $ubr)
        EditionId = (& $read 'EditionID'); Architecture = $arch; Language = [Globalization.CultureInfo]::InstalledUICulture.Name
        ProductName = (& $read 'ProductName'); DisplayVersion = (& $read 'DisplayVersion')
    }
}

# Versions of the payloads CBS reported as corrupt, from the tail of CBS.log. Each version once.
function Get-CbsCorruptPayloadVersion {
    [CmdletBinding()]
    param([string]$Path = (Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'), [long]$TailBytes = 8MB)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    # TrustedInstaller keeps CBS.log open for writing: share ReadWrite and Delete.
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    $text = ''
    try {
        $start = [Math]::Max([long]0, $fs.Length - $TailBytes)
        [void]$fs.Seek($start, [IO.SeekOrigin]::Begin)
        $buf = New-Object byte[] ([int]($fs.Length - $start))
        $got = 0
        while ($got -lt $buf.Length) {
            $n = $fs.Read($buf, $got, $buf.Length - $got)
            if ($n -le 0) { break }
            $got += $n
        }
        $text = [Text.Encoding]::UTF8.GetString($buf, 0, $got)
    } finally { $fs.Dispose() }
    $seen = @{}
    foreach ($line in ($text -split "`n")) {
        if ($line -notmatch '(?i)CSI Payload Corrupt|Corrupt Payload|Cannot repair member file') { continue }
        $hits = @([regex]::Matches($line, '(?i)_31bf3856ad364e35_(\d+\.\d+\.\d+\.\d+)_')) + @([regex]::Matches($line, '(?i)\bversion (\d+\.\d+\.\d+\.\d+)'))
        foreach ($m in $hits) {
            $v = $m.Groups[1].Value
            if (-not $seen.ContainsKey($v)) { $seen[$v] = $true; [version]$v }
        }
    }
}

# The base-spec CBS rule: an ISO source only helps when the damaged payload is not newer than the ISO.
function Test-CbsPayloadNewer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][version]$ImageVersion, [string]$Path = (Join-Path $env:SystemRoot 'Logs\CBS\CBS.log'))
    foreach ($v in @(Get-CbsCorruptPayloadVersion -Path $Path)) { if ($v -gt $ImageVersion) { return $true } }
    $false
}

function ConvertTo-ImageArchitecture {
    param($Value)
    $t = [string]$Value
    switch ($t) { '0' { 'x86' } '5' { 'arm' } '9' { 'x64' } '12' { 'arm64' } default { $t.ToLowerInvariant() } }
}

# The base-spec ISO checks for one install image: edition index, architecture, language, build not older.
function Test-RepairImage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ImagePath, [Parameter(Mandatory)]$Os)
    $res = [pscustomobject]@{ Ok = $false; Index = 0; Version = ''; Reasons = @() }
    $reasons = @()
    $editionSeen = $false
    foreach ($i in @(Get-WindowsImage -ImagePath $ImagePath -ErrorAction Stop)) {
        if ($null -eq $i) { continue }
        $d = Get-WindowsImage -ImagePath $ImagePath -Index ([int]$i.ImageIndex) -ErrorAction Stop
        if ([string]$d.EditionId -ne [string]$Os.EditionId) { continue }
        $editionSeen = $true
        $why = @()
        $arch = ConvertTo-ImageArchitecture $d.Architecture
        if ($arch -ne [string]$Os.Architecture) { $why += "architecture is $arch, this PC is $($Os.Architecture)" }
        $langs = @(@($d.Languages) | ForEach-Object { ([string]$_ -replace '\s*\(Default\)\s*$', '').Trim() } | Where-Object { $_ })
        if ($langs -notcontains [string]$Os.Language) { $why += "language is $($langs -join ', '), this PC is $($Os.Language)" }
        $v = $null
        if (-not [version]::TryParse([string]$d.Version, [ref]$v)) {
            $why += "image version '$($d.Version)' is not readable"
        } else {
            $sp = $d.PSObject.Properties['SPBuild']
            if ($v.Revision -lt 0 -and $sp -and $null -ne $sp.Value) { $v = [version]('{0}.{1}.{2}.{3}' -f $v.Major, $v.Minor, $v.Build, [int]$sp.Value) }
            if ($v.Build -lt [int]$Os.Build) { $why += "build $($v.Build) is older than this PC's build $($Os.Build)" }
        }
        if ($why.Count -eq 0) {
            $res.Ok = $true; $res.Index = [int]$d.ImageIndex; $res.Version = $v.ToString(); $res.Reasons = @()
            return $res
        }
        $reasons += "index $($d.ImageIndex): $($why -join '; ')"
    }
    if (-not $editionSeen) { $reasons += "no image for edition $($Os.EditionId)" }
    $res.Reasons = $reasons
    $res
}

# Thin wrappers over the Storage cmdlets (checked on a real PC, see "After the plan").
function Mount-RepairIso {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $img = Get-DiskImage -ImagePath $Path -ErrorAction Stop
    $mounted = $false
    if (-not $img.Attached) {
        $img = Mount-DiskImage -ImagePath $Path -StorageType ISO -Access ReadOnly -PassThru -ErrorAction Stop
        $mounted = $true
    }
    $letter = $null
    for ($i = 0; $i -lt 20 -and -not $letter; $i++) {
        $vol = @(Get-Volume -DiskImage $img -ErrorAction SilentlyContinue) | Select-Object -First 1
        if ($vol -and $vol.DriveLetter) { $letter = [string]$vol.DriveLetter } else { Start-Sleep -Milliseconds 250 }
    }
    if (-not $letter) {
        if ($mounted) { Dismount-DiskImage -ImagePath $Path -ErrorAction SilentlyContinue | Out-Null }
        throw "The ISO $Path has no drive letter after mounting."
    }
    [pscustomobject]@{ Root = "${letter}:\"; MountedByKit = $mounted }
}

function Dismount-RepairIso {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    Dismount-DiskImage -ImagePath $Path -ErrorAction SilentlyContinue | Out-Null
}

function Find-RepairMedia {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$ToolsDir = '', [Parameter(Mandatory)]$Os)
    $needed = 'Needed: an official Windows ISO for {0}, language {1}, edition {2}, build {3} or newer, in the tools folder.' -f $Os.Architecture, $Os.Language, $Os.EditionId, $Os.Build
    $res = [ordered]@{ Found = $false; Path = ''; ImageRelative = ''; Index = 0; ImageVersion = ''; Reasons = @(); Needed = $needed }
    $isos = @()
    if ($ToolsDir -and (Test-Path -LiteralPath $ToolsDir -PathType Container)) {
        $isos = @(Get-ChildItem -LiteralPath $ToolsDir -Filter '*.iso' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    }
    if ($isos.Count -eq 0) { $res.Reasons = @('No Windows ISO in the tools folder.'); return [pscustomobject]$res }
    $reasons = @()
    foreach ($f in $isos) {
        $iso = $null
        try {
            $iso = Mount-RepairIso -Path $f.FullName
            $rel = ''
            foreach ($c in 'sources\install.wim', 'sources\install.esd') {
                if (Test-Path -LiteralPath (Join-Path $iso.Root $c) -PathType Leaf) { $rel = $c; break }
            }
            if (-not $rel) { $reasons += "$($f.Name): no sources\install.wim or install.esd."; continue }
            $t = Test-RepairImage -ImagePath (Join-Path $iso.Root $rel) -Os $Os
            if ($t.Ok) {
                $res.Found = $true; $res.Path = $f.FullName; $res.ImageRelative = $rel; $res.Index = [int]$t.Index
                $res.ImageVersion = [string]$t.Version; $res.Reasons = $reasons
                return [pscustomobject]$res
            }
            $reasons += "$($f.Name): $(@($t.Reasons) -join '; ')."
        } catch {
            $reasons += "$($f.Name): $($_.Exception.Message)"
        } finally {
            if ($iso -and $iso.MountedByKit) { Dismount-RepairIso -Path $f.FullName }
        }
    }
    $res.Reasons = $reasons
    [pscustomobject]$res
}

function Read-WuRepairState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    $st = @{ media = $null; cbsNewer = $false }
    $p = Join-Path $SessionDirectory 'wu-repair.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $m = $doc.PSObject.Properties['media']
    if ($m -and $null -ne $m.Value) { $st.media = $m.Value }
    $c = $doc.PSObject.Properties['cbsNewer']
    if ($c) { $st.cbsNewer = [bool]$c.Value }
    $st
}

function Save-WuRepairState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $p = Join-Path $SessionDirectory 'wu-repair.json'
    $doc = [ordered]@{ media = $State.media; cbsNewer = [bool]$State.cbsNewer }
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath "$p.tmp" -Destination $p -Force
}

# The media verdict is computed once per session (mounting is slow) and read back from the session file.
function Resolve-RepairMedia {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [AllowEmptyString()][string]$ToolsDir = '')
    $s = Read-WuRepairState -SessionDirectory $SessionDirectory
    if ($null -ne $s.media) { return $s.media }
    $s.media = Find-RepairMedia -ToolsDir $ToolsDir -Os (Get-OsImageInfo)
    Save-WuRepairState -SessionDirectory $SessionDirectory -State $s
    (Read-WuRepairState -SessionDirectory $SessionDirectory).media
}

# "Fix problems using Windows Update": Windows 11 22H2/23H2 with the February 2024 optional update (UBR 3235) or later, and 24H2+.
function Test-ReinstallViaWuSupported {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Os)
    $b = [int]$Os.Build
    $u = [int]$Os.Ubr
    if ($b -ge 26100) { return $true }
    if (($b -eq 22621 -or $b -eq 22631) -and $u -ge 3235) { return $true }
    $false
}

# Status only, never the key. $null when the status cannot be read: callers then ask the technician anyway.
function Test-BitLockerOn {
    [CmdletBinding()]
    param([string]$Drive = $env:SystemDrive)
    $v = $null
    try {
        $v = @(Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName 'Win32_EncryptableVolume' -Filter "DriveLetter='$Drive'" -ErrorAction Stop) | Where-Object { $null -ne $_ } | Select-Object -First 1
    } catch { return $null }
    if (-not $v) { return $false }
    $ps = $v.PSObject.Properties['ProtectionStatus']
    $cs = $v.PSObject.Properties['ConversionStatus']
    if (-not $ps -or -not $cs -or $null -eq $ps.Value -or $null -eq $cs.Value) { return $null }
    ([int]$ps.Value -eq 1) -or ([int]$cs.Value -ne 0)
}

function Invoke-RepairUpgrade {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SetupPath, [Parameter(Mandatory)][string]$LogDir, [int]$TimeoutSec = 10800)
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    # /noreboot: the kit never restarts by itself; the engine restarts after this step returns NeedsReboot.
    $argList = @('/auto', 'upgrade', '/eula', 'accept', '/quiet', '/noreboot', '/dynamicupdate', 'disable', '/compat', 'ignorewarning', '/copylogs', $LogDir)
    $r = Invoke-Tool -FilePath $SetupPath -ArgumentList $argList -TimeoutSec $TimeoutSec
    if ($r.TimedOut) { throw "Windows Setup did not finish within $([int]($TimeoutSec / 60)) minutes." }
    if (@(0, 3010) -notcontains [int]$r.ExitCode) {
        $hex = '{0:X8}' -f [int]$r.ExitCode
        $known = @{
            'C1900101' = 'a driver stopped the upgrade'
            'C190010E' = 'the license terms were not accepted'
            'C1900208' = 'an app or device blocks the upgrade'
            'C1900200' = 'the PC does not meet the requirements'
            'C190020E' = 'not enough free disk space'
            'C1900204' = 'keeping apps and files is not possible with this ISO (edition or language)'
        }
        $why = ''
        if ($known.ContainsKey($hex)) { $why = ": $($known[$hex])" }
        throw "Windows Setup failed (exit 0x$hex$why). Logs: $LogDir"
    }
    [pscustomobject]@{ ExitCode = [int]$r.ExitCode }
}

Export-ModuleMember -Function Get-PendingRebootReason, ConvertFrom-DismHealthText, Get-DismHealth, Invoke-DismRestoreHealth, Get-OsImageInfo, Get-CbsCorruptPayloadVersion, Test-CbsPayloadNewer, Test-RepairImage, Mount-RepairIso, Dismount-RepairIso, Find-RepairMedia, Read-WuRepairState, Save-WuRepairState, Resolve-RepairMedia, Test-ReinstallViaWuSupported, Test-BitLockerOn, Invoke-RepairUpgrade
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command.
Expected: all PASS.
Then check the file: `sed -i 's/\r$//' engine/WindowsRepair.psm1 tests/unit/WindowsRepair.Tests.ps1`, then `LC_ALL=C grep -c '[^[:print:][:space:]]' engine/WindowsRepair.psm1`, which should print 0.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add engine/WindowsRepair.psm1 tests/unit/WindowsRepair.Tests.ps1
git commit -m "feat(engine): Windows servicing helpers for WU.Repair (pending reboot, DISM, ISO checks, CBS rule, repair upgrade)"
```

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS. If anything fails, fix it and make a follow-up commit.

---

### Task 2: FixRunner step result `Declined`

**Files:**
- Modify: `engine\FixRunner.psm1`, inside `Invoke-Fix`, in the step loop right after `$out = @(& $step.Run $Context)` succeeds and before the `'Completed'` record.
- Test: `tests\unit\FixRunner.Tests.ps1`. Add three `It` blocks inside `Describe 'Invoke-Fix'`, after the test `'still fails when a step was declined but another ran without fixing it'`.

**Interfaces:**
- Produces a step contract that Tasks 3 and 5 rely on:
  - A step `Run` may return `@{ Declined = $true; Detail = '<technician reason>' }`, only when it made no change.
  - The step is then recorded as `Declined`, with that Detail, or `Not approved by technician.` when Detail is empty.
  - Verify does not run after it, and NeedsReboot in the same output is ignored.
  - The ladder goes on to the next step.
  - The existing end rule applies: if no step acted (Completed/Failed/PendingReboot) and at least one was Declined, the fix ends `Skipped` with the message `Not approved by technician.`

- [ ] **Step 1: Write the failing tests**

Add to `Describe 'Invoke-Fix'` in `tests\unit\FixRunner.Tests.ps1`:

```powershell
    It 'records a step that returns Declined, skips Verify for it and goes on' {
        $script:verifies = 0
        $fix = New-Fix -Steps @(
            @{ Name = 'ask'; Run = { $script:ran.Add('ask'); @{ Declined = $true; Detail = 'Nothing was chosen.' } } },
            @{ Name = 'next'; Run = { $script:ran.Add('next') } }
        ) -Verify { $script:verifies++; @{ Passed = $true; Detail = 'ok' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Steps[0].Status | Should -Be 'Declined'
        $r.Steps[0].Detail | Should -Be 'Nothing was chosen.'
        @($script:ran) | Should -Be @('ask', 'next')
        $script:verifies | Should -Be 1
        $r.Status | Should -Be 'Fixed'
        @($script:logs | Where-Object { $_.status -eq 'Declined' -and $_.step -eq 'ask' }).Count | Should -Be 1
    }
    It 'finishes Skipped when the only step that ran returned Declined' {
        $fix = New-Fix -Steps @(@{ Name = 'ask'; Run = { @{ Declined = $true; NeedsReboot = $true } } }) -Verify { @{ Passed = $false; Detail = 'no' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Not approved by technician.'
        $r.Steps[0].Detail | Should -Be 'Not approved by technician.'
        $r.NextStep | Should -Be 0
    }
    It 'treats Declined = $false as a normal completed step' {
        $fix = New-Fix -Steps @(@{ Name = 'a'; Run = { @{ Declined = $false } } }) -Verify { @{ Passed = $true; Detail = 'ok' } }
        $r = Invoke-Fix -Fix $fix -Context (New-Ctx)
        $r.Steps[0].Status | Should -Be 'Completed'
        $r.Status | Should -Be 'Fixed'
    }
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\FixRunner.Tests.ps1`
Expected: the first two new tests FAIL. Their step status is `Completed`, not `Declined`.

- [ ] **Step 3: Implement**

In `engine\FixRunner.psm1`, find this existing line, which follows the `try { $out = @(& $step.Run $Context) } catch { ... }` block:

```powershell
        & $record (New-StepRecord $name 'Completed' '' $false $sw.Elapsed.TotalSeconds) @{ fix = $Fix.Id; step = $name; status = 'Completed'; seconds = $sw.Elapsed.TotalSeconds }
```

Insert immediately before it:

```powershell
        # A step that asked the technician inside its Run and got no approval made no change: record it like a declined Confirm.
        $declinedOut = $null
        foreach ($o in $out) { if ($o -is [hashtable] -and $o['Declined'] -is [bool] -and $o['Declined']) { $declinedOut = $o } }
        if ($null -ne $declinedOut) {
            $detail = 'Not approved by technician.'
            if ($declinedOut.ContainsKey('Detail') -and $null -ne $declinedOut['Detail'] -and ([string]$declinedOut['Detail']).Trim()) { $detail = ([string]$declinedOut['Detail']).Trim() }
            & $record (New-StepRecord $name 'Declined' $detail $false $sw.Elapsed.TotalSeconds) @{ fix = $Fix.Id; step = $name; status = 'Declined'; detail = $detail }
            continue
        }
```

Nothing else changes. The end-of-ladder rule already counts `Declined` steps.

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command.
Expected: all PASS, including the existing tests.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add engine/FixRunner.psm1 tests/unit/FixRunner.Tests.ps1
git commit -m "feat(engine): a step can report Declined when the technician approved nothing inside it"
```

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 3: `WU.Repair` fix

**Files:**
- Create: `fixes\WU.Repair.ps1`, `tests\unit\Fix.WU.Repair.Tests.ps1`

**Interfaces:**
- Consumes:
  - From Task 1, all of `WindowsRepair.psm1`: `Get-PendingRebootReason`, `Get-DismHealth`, `Invoke-DismRestoreHealth`, `Get-OsImageInfo`, `Test-CbsPayloadNewer`, `Mount-RepairIso`, `Dismount-RepairIso`, `Read-WuRepairState`, `Save-WuRepairState`, `Resolve-RepairMedia`, `Test-ReinstallViaWuSupported`, `Test-BitLockerOn`, `Invoke-RepairUpgrade`.
  - From `WindowsUpdate.psm1`: `Invoke-WuaWorker -Action Search -Type Software -TimeoutSec`, `Test-WuPrecondition [-MinBatteryPercent] [-MinFreeGB]`, `Get-WuPolicyNote`.
  - `Invoke-Tool` (Common).
  - The `Declined` step result (Task 2).
  - Context keys: `TestInternet`, `Confirm`, `SessionDirectory`, `ToolsDir`, `Findings`, and the test-only `ServiceWaitMs` and `ServicePollMs`.
- Produces the fix `WU.Repair`:
  - Settings: `Area = 'Windows Update / corruption'`, `Risk = 'Medium'`, `NeedsNet = $true`, `MayReboot = $true`, `DiskHeavy = $true`, `MaxMinutes = 240`.
  - Triggers: `^wu-KB\d+$`, `^rel-wu$`, `^dism-corrupt$`.
  - Steps, in this exact order. Task 6 uses these names as labor keys:
    1. `Reset Windows Update components`
    2. `Repair the component store online`
    3. `Repair the component store from installation media` (`When` = an ISO matches and the CBS payload is not newer)
    4. `Reinstall Windows through Windows Update` (`Confirm`; `When` = the build supports it)
    5. `In-place repair upgrade from installation media` (`Confirm`; `When` = an ISO matches)
  - Verify: DISM CheckHealth is `Healthy` AND a Windows Update search succeeds.
  - Under `-Yes`, rungs 4 and 5 are declined by the engine, because `Ctx.Confirm` returns `$false`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Fix.WU.Repair.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsUpdate.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WindowsRepair.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\WU.Repair.ps1'))
    function Get-Step { param([string]$Name) @($script:fix.Steps | Where-Object { $_.Name -eq $Name })[0] }
    function New-Media {
        param([bool]$Found = $true, [string]$Rel = 'sources\install.wim')
        [pscustomobject]@{
            Found = $Found; Path = 'D:\kit\tools\Win11_24H2_x64.iso'; ImageRelative = $Rel; Index = 6; ImageVersion = '10.0.26100.1742'
            Reasons = @('Win10.iso: build 19045 is older than this PC''s build 26100.')
            Needed = 'Needed: an official Windows ISO for x64, language en-US, edition Professional, build 26100 or newer, in the tools folder.'
        }
    }
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    $script:healthy = [pscustomobject]@{ State = 'Healthy'; ExitCode = 0; Detail = 'The component store is healthy.' }
    $script:repairable = [pscustomobject]@{ State = 'Repairable'; ExitCode = 0; Detail = 'The component store is damaged and can be repaired.' }
}

Describe 'WU.Repair definition' {
    It 'is a disk-heavy, online, restart-capable fix with five rungs, weakest first' {
        $script:fix.Area | Should -Be 'Windows Update / corruption'
        $script:fix.DiskHeavy | Should -BeTrue
        $script:fix.NeedsNet | Should -BeTrue
        $script:fix.MayReboot | Should -BeTrue
        @($script:fix.Steps | ForEach-Object { $_.Name }) | Should -Be @(
            'Reset Windows Update components',
            'Repair the component store online',
            'Repair the component store from installation media',
            'Reinstall Windows through Windows Update',
            'In-place repair upgrade from installation media'
        )
        (Get-Step 'Reinstall Windows through Windows Update').Confirm | Should -BeTrue
        (Get-Step 'In-place repair upgrade from installation media').Confirm | Should -BeTrue
    }
    It 'is recommended for Windows Update failures and component store corruption only' {
        foreach ($k in 'wu-KB5034441', 'rel-wu', 'dism-corrupt') { @(Get-RecommendedFixIds -Library @($script:fix) -FindingKeys @($k)) | Should -Be @('WU.Repair') }
        @(Get-RecommendedFixIds -Library @($script:fix) -FindingKeys @('tdr', 'SFC /verifyonly found integrity violations in Windows system files.')).Count | Should -Be 0
    }
}

Describe 'WU.Repair checks are read-only' {
    BeforeEach {
        Mock Rename-Item { throw 'write: Rename-Item' }
        Mock Start-Process { throw 'write: Start-Process' }
        Mock Set-ItemProperty { throw 'write: Set-ItemProperty' }
        Mock Invoke-DismRestoreHealth { throw 'write: RestoreHealth' }
        Mock Invoke-RepairUpgrade { throw 'write: setup' }
        Mock Mount-RepairIso { throw 'write: mount' }
        Mock Invoke-Tool { throw 'no external command in a check' }
        Mock Get-WuPolicyNote { '' }
        $script:ctx = @{ SessionDirectory = (New-Dir); TestInternet = { $true }; Findings = @() }
    }
    Context 'Detect' {
        It 'applies offline without checking, so the engine reports no internet' {
            Mock Get-DismHealth { throw 'must not run offline' }
            $script:ctx.TestInternet = { $false }
            (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
            Should -Invoke Get-DismHealth -Times 0
        }
        It 'does not apply when the store is healthy and the search works' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeFalse
            $d.Why | Should -Match 'healthy'
            Should -Invoke Invoke-WuaWorker -ParameterFilter { $Action -eq 'Search' -and $Type -eq 'Software' }
        }
        It 'applies when the component store is damaged' {
            Mock Get-DismHealth { $script:repairable }
            Mock Invoke-WuaWorker { @() }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'can be repaired'
        }
        It 'applies when the Windows Update search fails' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { throw 'Windows Update error (Search): 0x80244022' }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match '0x80244022'
        }
        It 'applies when the diagnosis recorded failed update installs' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $script:ctx.Findings = @([pscustomobject]@{ Key = 'wu-KB5034441' }, [pscustomobject]@{ Key = 'tdr' })
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'failed Windows Update installs \(1\)'
        }
        It 'works with a context that has no Findings key' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $script:ctx.Remove('Findings')
            (& $script:fix.Detect $script:ctx).Applies | Should -BeFalse
        }
    }
    Context 'Precheck' {
        BeforeEach {
            Mock Test-WuPrecondition { @{ Ok = $true; Reason = '' } }
            Mock Get-PendingRebootReason { }
            Mock Get-Service { [pscustomobject]@{ Name = [string]$Name; Status = 'Stopped'; StartType = 'Manual' } }
        }
        It 'passes when nothing blocks' {
            (& $script:fix.Precheck $script:ctx).Ok | Should -BeTrue
        }
        It 'passes the battery or disk reason through' {
            Mock Test-WuPrecondition { @{ Ok = $false; Reason = 'Battery is at 12%. Connect the charger before installing updates.' } }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'Battery'
        }
        It 'asks for a restart first when one is pending, with a customer-safe note' {
            Mock Get-PendingRebootReason { 'Windows Update is waiting for a restart (RebootRequired).' }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'Restart the PC first'
            $p.Reason | Should -Match 'RebootRequired'
            $p.Report | Should -Match 'restart'
            $p.Report | Should -Not -Match '(?i)RepairKit|automat|script'
        }
        It 'never re-enables a disabled update service' {
            Mock Get-Service { [pscustomobject]@{ Name = [string]$Name; Status = 'Stopped'; StartType = $(if ([string]$Name -eq 'wuauserv') { 'Disabled' } else { 'Manual' }) } }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'wuauserv'
            $p.Report | Should -Not -Match '(?i)RepairKit|automat|script'
        }
    }
    Context 'Verify' {
        It 'passes when the store is healthy and the search works' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { @() }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeTrue
            $v.Detail | Should -Match 'search succeeded'
        }
        It 'fails with the DISM detail while corruption remains' {
            Mock Get-DismHealth { $script:repairable }
            Mock Invoke-WuaWorker { @() }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match 'can be repaired'
        }
        It 'fails when the search fails' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { throw 'Windows Update error (Search): 0x80070422' }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match '0x80070422'
        }
        It 'fails offline without searching' {
            Mock Get-DismHealth { $script:healthy }
            Mock Invoke-WuaWorker { throw 'must not search offline' }
            $script:ctx.TestInternet = { $false }
            (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
            Should -Invoke Invoke-WuaWorker -Times 0
        }
        It 'names the ISO needed and leaves a customer-safe note when no media matched' {
            Mock Get-DismHealth { $script:repairable }
            Mock Invoke-WuaWorker { @() }
            $s = Read-WuRepairState -SessionDirectory $script:ctx.SessionDirectory
            $s.media = New-Media -Found $false
            $s.cbsNewer = $true
            Save-WuRepairState -SessionDirectory $script:ctx.SessionDirectory -State $s
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match 'Needed: an official Windows ISO'
            $v.Detail | Should -Match 'newer than the Windows ISO'
            $v.Report | Should -Match 'reinstall that keeps files and apps'
            $v.Report | Should -Not -Match '(?i)RepairKit|automat|script|tools folder|ISO'
        }
    }
}

Describe 'WU.Repair rungs' {
    Context 'reset' {
        BeforeEach {
            $script:ctx = @{ SessionDirectory = (New-Dir); ServiceWaitMs = 200; ServicePollMs = 10 }
            $script:svc = @{ wuauserv = 'Running'; bits = 'Running'; cryptsvc = 'Running' }
            $script:stopTo = @{ wuauserv = 'Stopped'; bits = 'Stopped'; cryptsvc = 'Stopped' }
            $script:startTo = @{ wuauserv = 'Running'; bits = 'Running'; cryptsvc = 'Running' }
            $script:sc = New-Object System.Collections.Generic.List[string]
            $script:renamed = New-Object System.Collections.Generic.List[string]
            $script:failRename = ''
            Mock Get-Service { [pscustomobject]@{ Name = [string]$Name; Status = $script:svc[[string]$Name]; StartType = 'Manual' } }
            Mock Invoke-Tool {
                $a = @($ArgumentList)
                $script:sc.Add(($a -join ' '))
                if ($a[0] -eq 'stop') { $script:svc[$a[1]] = $script:stopTo[$a[1]] }
                if ($a[0] -eq 'start') { $script:svc[$a[1]] = $script:startTo[$a[1]] }
                [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false }
            }
            Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*\SoftwareDistribution' -or $LiteralPath -like '*\catroot2' }
            Mock Rename-Item {
                if ($script:failRename -and $LiteralPath -like "*\$($script:failRename)") { throw 'The process cannot access the file because it is being used by another process.' }
                $script:renamed.Add("$(Split-Path -Leaf $LiteralPath) -> $NewName")
            }
            Mock Remove-Item { throw 'nothing is ever deleted' }
            Mock Stop-Service { throw 'unbounded Stop-Service must not be used' }
            Mock Start-Service { throw 'unbounded Start-Service must not be used' }
            $script:run = (Get-Step 'Reset Windows Update components').Run
        }
        It 'stops the services, renames both caches with a timestamp and starts the services' {
            & $script:run $script:ctx
            @($script:sc) | Should -Be @('stop wuauserv', 'stop bits', 'stop cryptsvc', 'start cryptsvc', 'start bits', 'start wuauserv')
            $script:renamed.Count | Should -Be 2
            $script:renamed[0] | Should -Match '^SoftwareDistribution -> SoftwareDistribution\.bak-\d{14}$'
            $script:renamed[1] | Should -Match '^catroot2 -> catroot2\.bak-\d{14}$'
        }
        It 'keeps catroot2 when Cryptographic Services will not stop' {
            $script:stopTo.cryptsvc = 'Running'
            & $script:run $script:ctx
            $script:renamed.Count | Should -Be 1
            $script:renamed[0] | Should -Match '^SoftwareDistribution -> '
        }
        It 'renames nothing when Windows Update will not stop' {
            $script:stopTo.wuauserv = 'StopPending'
            { & $script:run $script:ctx } | Should -Throw '*wuauserv service did not stop*'
            $script:renamed.Count | Should -Be 0
        }
        It 'puts SoftwareDistribution back when catroot2 cannot be renamed' {
            $script:failRename = 'catroot2'
            { & $script:run $script:ctx } | Should -Throw '*Could not rename the update cache folders*'
            $script:renamed.Count | Should -Be 2
            $script:renamed[0] | Should -Match '^SoftwareDistribution -> SoftwareDistribution\.bak-\d{14}$'
            $script:renamed[1] | Should -Match '^SoftwareDistribution\.bak-\d{14} -> SoftwareDistribution$'
        }
        It 'fails when a service does not start again' {
            $script:startTo.wuauserv = 'Stopped'
            { & $script:run $script:ctx } | Should -Throw '*wuauserv service did not start*'
        }
        It 'snapshots the three services' {
            $items = @(& $script:fix.Snapshot $script:ctx)
            @($items | ForEach-Object { $_.Type }) | Should -Be @('Service', 'Service', 'Service')
            @($items | ForEach-Object { $_.Name }) | Should -Be @('wuauserv', 'bits', 'cryptsvc')
        }
    }
    Context 'DISM rungs' {
        BeforeEach {
            $script:ctx = @{ SessionDirectory = (New-Dir); ToolsDir = 'D:\kit\tools' }
            Mock Mount-RepairIso { [pscustomobject]@{ Root = 'E:\'; MountedByKit = $true } }
            Mock Dismount-RepairIso { }
        }
        It 'repairs online through Windows Update' {
            Mock Invoke-DismRestoreHealth { @{ NeedsReboot = $false } }
            $out = & (Get-Step 'Repair the component store online').Run $script:ctx
            $out.NeedsReboot | Should -BeFalse
            Should -Invoke Invoke-DismRestoreHealth -Times 1 -ParameterFilter { -not $Source -and $TimeoutSec -eq 7200 }
        }
        It 'passes a DISM restart request on' {
            Mock Invoke-DismRestoreHealth { @{ NeedsReboot = $true } }
            (& (Get-Step 'Repair the component store online').Run $script:ctx).NeedsReboot | Should -BeTrue
        }
        It 'skips the media rung when no matching ISO is found' {
            Mock Resolve-RepairMedia { New-Media -Found $false }
            Mock Test-CbsPayloadNewer { throw 'not needed without media' }
            (& (Get-Step 'Repair the component store from installation media').When $script:ctx) | Should -BeFalse
            Should -Invoke Resolve-RepairMedia -ParameterFilter { $ToolsDir -eq 'D:\kit\tools' }
        }
        It 'skips the media rung when the damaged files are newer than the ISO, and records it' {
            Mock Resolve-RepairMedia { New-Media }
            Mock Test-CbsPayloadNewer { $true }
            (& (Get-Step 'Repair the component store from installation media').When $script:ctx) | Should -BeFalse
            (Read-WuRepairState -SessionDirectory $script:ctx.SessionDirectory).cbsNewer | Should -BeTrue
            Should -Invoke Test-CbsPayloadNewer -ParameterFilter { $ImageVersion -eq [version]'10.0.26100.1742' }
        }
        It 'uses the ISO as a WIM source and dismounts it' {
            Mock Resolve-RepairMedia { New-Media }
            Mock Test-CbsPayloadNewer { $false }
            Mock Invoke-DismRestoreHealth { @{ NeedsReboot = $false } }
            $step = Get-Step 'Repair the component store from installation media'
            (& $step.When $script:ctx) | Should -BeTrue
            & $step.Run $script:ctx | Out-Null
            Should -Invoke Invoke-DismRestoreHealth -Times 1 -ParameterFilter { $Source -eq 'WIM:E:\sources\install.wim:6' }
            Should -Invoke Dismount-RepairIso -Times 1 -ParameterFilter { $Path -eq 'D:\kit\tools\Win11_24H2_x64.iso' }
        }
        It 'uses ESD syntax for install.esd and dismounts after a failure' {
            Mock Resolve-RepairMedia { New-Media -Rel 'sources\install.esd' }
            Mock Invoke-DismRestoreHealth { throw 'DISM RestoreHealth failed (exit 0x800F081F): The source files could not be found.' }
            { & (Get-Step 'Repair the component store from installation media').Run $script:ctx } | Should -Throw '*0x800F081F*'
            Should -Invoke Invoke-DismRestoreHealth -ParameterFilter { $Source -eq 'ESD:E:\sources\install.esd:6' }
            Should -Invoke Dismount-RepairIso -Times 1
        }
    }
    Context 'reinstall through Windows Update' {
        BeforeEach {
            $script:asked = New-Object System.Collections.Generic.List[string]
            $script:answer = $true
            $script:ctx = @{ SessionDirectory = (New-Dir); Confirm = { param($m) $script:asked.Add($m); $script:answer } }
            Mock Start-Process { }
            Mock Get-OsImageInfo { [pscustomobject]@{ Build = 26100; Ubr = 2605 } }
            $script:step = Get-Step 'Reinstall Windows through Windows Update'
        }
        It 'is offered only where Windows has the option' {
            Mock Test-ReinstallViaWuSupported { $false }
            (& $script:step.When $script:ctx) | Should -BeFalse
            Mock Test-ReinstallViaWuSupported { $true }
            (& $script:step.When $script:ctx) | Should -BeTrue
        }
        It 'opens Recovery settings, says what to click and waits for the restart when it started' {
            $out = & $script:step.Run $script:ctx
            $out.NeedsReboot | Should -BeTrue
            Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'ms-settings:recovery' }
            $script:asked.Count | Should -Be 1
            $script:asked[0] | Should -Match 'Fix problems using Windows Update'
            $script:asked[0] | Should -Match 'Reinstall now'
        }
        It 'is declined when the reinstall was not started' {
            $script:answer = $false
            $out = & $script:step.Run $script:ctx
            $out.Declined | Should -BeTrue
            $out.Detail | Should -Match 'not started'
            $out.ContainsKey('NeedsReboot') | Should -BeFalse
        }
    }
    Context 'in-place repair upgrade' {
        BeforeEach {
            $script:asked = New-Object System.Collections.Generic.List[string]
            $script:answer = $true
            $script:ctx = @{ SessionDirectory = (New-Dir); ToolsDir = 'D:\kit\tools'; Confirm = { param($m) $script:asked.Add($m); $script:answer } }
            Mock Test-WuPrecondition { @{ Ok = $true; Reason = '' } }
            Mock Test-BitLockerOn { $false }
            Mock Resolve-RepairMedia { New-Media }
            Mock Mount-RepairIso { [pscustomobject]@{ Root = 'E:\'; MountedByKit = $true } }
            Mock Dismount-RepairIso { }
            Mock Invoke-RepairUpgrade { [pscustomobject]@{ ExitCode = 0 } }
            $script:step = Get-Step 'In-place repair upgrade from installation media'
        }
        It 'needs matching installation media' {
            (& $script:step.When $script:ctx) | Should -BeTrue
            Mock Resolve-RepairMedia { New-Media -Found $false }
            (& $script:step.When $script:ctx) | Should -BeFalse
        }
        It 'checks AC power and 20 GB free before anything else' {
            Mock Test-WuPrecondition { @{ Ok = $false; Reason = 'Battery is at 100%. Connect the charger before installing updates.' } }
            { & $script:step.Run $script:ctx } | Should -Throw '*Connect the charger*'
            Should -Invoke Test-WuPrecondition -ParameterFilter { $MinBatteryPercent -eq 100 -and $MinFreeGB -eq 20 }
            Should -Invoke Mount-RepairIso -Times 0
            Should -Invoke Invoke-RepairUpgrade -Times 0
        }
        It 'asks for the BitLocker key backup and stops when it is not confirmed' {
            Mock Test-BitLockerOn { $true }
            $script:answer = $false
            $out = & $script:step.Run $script:ctx
            $out.Declined | Should -BeTrue
            $out.Detail | Should -Match 'recovery key'
            $script:asked[0] | Should -Match 'recovery key'
            Should -Invoke Mount-RepairIso -Times 0
            Should -Invoke Invoke-RepairUpgrade -Times 0
        }
        It 'asks about BitLocker when its status is unknown' {
            Mock Test-BitLockerOn { $null }
            (& $script:step.Run $script:ctx).NeedsReboot | Should -BeTrue
            $script:asked.Count | Should -Be 1
        }
        It 'runs setup from the ISO, keeps it mounted and asks for a restart' {
            (& $script:step.Run $script:ctx).NeedsReboot | Should -BeTrue
            Should -Invoke Invoke-RepairUpgrade -Times 1 -ParameterFilter { $SetupPath -eq 'E:\setup.exe' -and $LogDir -like '*\setup-logs' }
            Should -Invoke Dismount-RepairIso -Times 0
            $script:asked.Count | Should -Be 0
        }
        It 'dismounts the ISO when setup fails' {
            Mock Invoke-RepairUpgrade { throw 'Windows Setup failed (exit 0xC1900208: an app or device blocks the upgrade).' }
            { & $script:step.Run $script:ctx } | Should -Throw '*0xC1900208*'
            Should -Invoke Dismount-RepairIso -Times 1
        }
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.WU.Repair.Tests.ps1`
Expected: FAIL (the fix file is not found).

- [ ] **Step 3: Implement**

`fixes\WU.Repair.ps1`:

```powershell
@{
    Id = 'WU.Repair'
    Title = 'Repair Windows Update'
    Summary = 'Repaired Windows Update and the Windows component store.'
    Area = 'Windows Update / corruption'
    Risk = 'Medium'
    NeedsNet = $true
    MayReboot = $true
    DiskHeavy = $true
    MaxMinutes = 240
    Triggers = @('^wu-KB\d+$', '^rel-wu$', '^dism-corrupt$')
    Detect = { param($Ctx)
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check Windows Update without internet.' } }
        $why = @()
        $h = Get-DismHealth
        if ([string]$h.State -ne 'Healthy') { $why += [string]$h.Detail }
        try { $null = @(Invoke-WuaWorker -Action Search -Type Software -TimeoutSec 900) } catch { $why += "Windows Update search failed: $($_.Exception.Message)" }
        $keys = @()
        if ($Ctx -is [hashtable] -and $Ctx.ContainsKey('Findings')) {
            $keys = @(@($Ctx['Findings']) | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Key'] } | ForEach-Object { [string]$_.Key })
        }
        $failed = @($keys | Where-Object { $_ -match '^wu-KB\d+$' -or $_ -eq 'rel-wu' })
        if ($failed.Count -gt 0) { $why += "The diagnosis recorded failed Windows Update installs ($($failed.Count))." }
        $note = Get-WuPolicyNote
        if ($why.Count -eq 0) { return @{ Applies = $false; Why = (@('Windows Update and the component store are healthy.', $note) | Where-Object { $_ }) -join ' ' } }
        @{ Applies = $true; Why = ((@($why) + @($note)) | Where-Object { $_ }) -join ' ' }
    }
    Precheck = { param($Ctx)
        $p = Test-WuPrecondition
        if (-not $p.Ok) { return $p }
        $pending = @(Get-PendingRebootReason)
        if ($pending.Count -gt 0) {
            return @{ Ok = $false; Reason = "Restart the PC first, then run this repair again. $($pending -join ' ')"; Report = 'Windows needs to restart before Windows Update can be repaired.' }
        }
        # A disabled update service was switched off on purpose: report it, never re-enable it.
        $disabled = @(foreach ($n in 'wuauserv', 'bits', 'cryptsvc') {
            $s = Get-Service -Name $n -ErrorAction SilentlyContinue
            if ($s -and [string]$s.StartType -eq 'Disabled') { $n }
        })
        if ($disabled.Count -gt 0) {
            return @{ Ok = $false; Reason = "Disabled service(s): $($disabled -join ', '). They are not re-enabled automatically; check with the customer why they were turned off."; Report = 'Windows Update is turned off on this PC and was left as it is.' }
        }
        @{ Ok = $true; Reason = '' }
    }
    Snapshot = { param($Ctx) @(@{ Type = 'Service'; Name = 'wuauserv' }, @{ Type = 'Service'; Name = 'bits' }, @{ Type = 'Service'; Name = 'cryptsvc' }) }
    Steps = @(
        @{ Name = 'Reset Windows Update components'; Run = { param($Ctx)
            # Every service action is bounded: sc.exe returns at once and Get-Service is polled to a deadline.
            $waitMs = 60000; $pollMs = 500
            if ($Ctx -is [hashtable]) {
                if ($Ctx['ServiceWaitMs'] -is [int]) { $waitMs = $Ctx['ServiceWaitMs'] }
                if ($Ctx['ServicePollMs'] -is [int]) { $pollMs = $Ctx['ServicePollMs'] }
            }
            $secs = [math]::Round($waitMs / 1000, 1)
            $waitFor = { param([string]$Name, [string]$Want)
                $deadline = (Get-Date).AddMilliseconds($waitMs)
                while ($true) {
                    $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
                    if ($s -and [string]$s.Status -eq $Want) { return $true }
                    if ((Get-Date) -ge $deadline) { return $false }
                    Start-Sleep -Milliseconds $pollMs
                }
            }
            $stop = { param([string]$Name)
                $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
                if (-not $s) { throw "The $Name service is missing." }
                if ([string]$s.Status -eq 'Stopped') { return $true }
                $null = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'stop', $Name -TimeoutSec 60
                & $waitFor $Name 'Stopped'
            }
            foreach ($n in 'wuauserv', 'bits') {
                if (-not (& $stop $n)) { throw "The $n service did not stop within $secs s." }
            }
            # catroot2 is renamed only when Cryptographic Services stops; services that depend on it can keep it running.
            $cryptStopped = [bool](& $stop 'cryptsvc')
            $stamp = Get-Date -Format 'yyyyMMddHHmmss'
            $dirs = @(Join-Path $env:SystemRoot 'SoftwareDistribution')
            if ($cryptStopped) { $dirs += (Join-Path $env:SystemRoot 'System32\catroot2') }
            $done = @()
            try {
                foreach ($d in $dirs) {
                    if (-not (Test-Path -LiteralPath $d -PathType Container)) { continue }
                    $leaf = (Split-Path -Leaf $d) + '.bak-' + $stamp
                    Rename-Item -LiteralPath $d -NewName $leaf -ErrorAction Stop
                    $done += , @($d, (Join-Path (Split-Path -Parent $d) $leaf))
                }
            } catch {
                $err = $_.Exception.Message
                # Never leave half a reset: put back what was renamed. Nothing is ever deleted.
                foreach ($pair in $done) { try { Rename-Item -LiteralPath $pair[1] -NewName (Split-Path -Leaf $pair[0]) -ErrorAction Stop } catch { } }
                throw "Could not rename the update cache folders: $err"
            }
            foreach ($n in 'cryptsvc', 'bits', 'wuauserv') {
                $st = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'start', $n -TimeoutSec 60
                if (-not (& $waitFor $n 'Running')) { throw "The $n service did not start within $secs s (sc start exit $($st.ExitCode): $(([string]$st.Output).Trim()))." }
            }
        } },
        @{ Name = 'Repair the component store online'; Run = { param($Ctx) Invoke-DismRestoreHealth -TimeoutSec 7200 } },
        @{
            Name = 'Repair the component store from installation media'
            When = { param($Ctx)
                $m = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])
                if (-not [bool]$m.Found) { return $false }
                # Base-spec rule: an ISO source only helps when the damaged payload is not newer than the ISO.
                $newer = [bool](Test-CbsPayloadNewer -ImageVersion ([version][string]$m.ImageVersion))
                $s = Read-WuRepairState -SessionDirectory $Ctx.SessionDirectory
                $s.cbsNewer = $newer
                Save-WuRepairState -SessionDirectory $Ctx.SessionDirectory -State $s
                -not $newer
            }
            Run = { param($Ctx)
                $m = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])
                $iso = Mount-RepairIso -Path ([string]$m.Path)
                try {
                    $kind = 'WIM'
                    if ([string]$m.ImageRelative -like '*.esd') { $kind = 'ESD' }
                    Invoke-DismRestoreHealth -Source ('{0}:{1}{2}:{3}' -f $kind, $iso.Root, $m.ImageRelative, [int]$m.Index) -TimeoutSec 7200
                } finally {
                    if ($iso.MountedByKit) { Dismount-RepairIso -Path ([string]$m.Path) }
                }
            }
        },
        @{
            Name = 'Reinstall Windows through Windows Update'
            Confirm = $true
            When = { param($Ctx) Test-ReinstallViaWuSupported -Os (Get-OsImageInfo) }
            Run = { param($Ctx)
                # There is no command line for this option: open Settings and let the technician start it.
                Start-Process -FilePath 'ms-settings:recovery'
                $q = 'In Settings > System > Recovery, next to "Fix problems using Windows Update", click "Reinstall now" and confirm. Leave the PC on and restart only when Settings asks. If the option is not shown, answer no. Did the reinstall start?'
                $ok = $false
                try { $ok = [bool](& $Ctx.Confirm $q) } catch { $ok = $false }
                if (-not $ok) { return @{ Declined = $true; Detail = 'The reinstall through Windows Update was not started.' } }
                @{ NeedsReboot = $true }
            }
        },
        @{
            Name = 'In-place repair upgrade from installation media'
            Confirm = $true
            When = { param($Ctx) [bool](Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])).Found }
            Run = { param($Ctx)
                # Base spec: AC power and 20 GB free before an in-place upgrade. Any battery not on AC is at or below 100%.
                $p = Test-WuPrecondition -MinBatteryPercent 100 -MinFreeGB 20
                if (-not $p.Ok) { throw ([string]$p.Reason) }
                # The key itself is never read: the technician confirms the customer has it backed up.
                if ((Test-BitLockerOn) -ne $false) {
                    $q = 'BitLocker or device encryption may be on, and the repair upgrade can ask for the recovery key. Has the customer confirmed that their BitLocker recovery key is backed up (for example in their Microsoft account)?'
                    $ok = $false
                    try { $ok = [bool](& $Ctx.Confirm $q) } catch { $ok = $false }
                    if (-not $ok) { return @{ Declined = $true; Detail = 'The BitLocker recovery key backup was not confirmed, so the repair upgrade was not started.' } }
                }
                $m = Resolve-RepairMedia -SessionDirectory $Ctx.SessionDirectory -ToolsDir ([string]$Ctx['ToolsDir'])
                if (-not [bool]$m.Found) { throw 'No matching Windows ISO is available.' }
                $iso = Mount-RepairIso -Path ([string]$m.Path)
                try {
                    $null = Invoke-RepairUpgrade -SetupPath (Join-Path $iso.Root 'setup.exe') -LogDir (Join-Path $Ctx.SessionDirectory 'setup-logs')
                } catch {
                    if ($iso.MountedByKit) { Dismount-RepairIso -Path ([string]$m.Path) }
                    throw
                }
                # Setup has staged the upgrade; the ISO is released by the restart.
                @{ NeedsReboot = $true }
            }
        }
    )
    Verify = { param($Ctx)
        $ok = $true
        $parts = @()
        $h = Get-DismHealth
        $parts += [string]$h.Detail
        if ([string]$h.State -ne 'Healthy') { $ok = $false }
        if (-not (& $Ctx.TestInternet)) {
            $ok = $false
            $parts += 'No internet connection; the Windows Update search could not run.'
        } else {
            try {
                $null = @(Invoke-WuaWorker -Action Search -Type Software -TimeoutSec 900)
                $parts += 'Windows Update search succeeded.'
            } catch {
                $ok = $false
                $parts += "Windows Update search failed: $($_.Exception.Message)"
            }
        }
        $report = ''
        if (-not $ok) {
            $note = Get-WuPolicyNote
            if ($note) { $parts += $note }
            $s = Read-WuRepairState -SessionDirectory $Ctx.SessionDirectory
            if ($s.cbsNewer) { $parts += 'The damaged files are newer than the Windows ISO, so it was not used as a repair source.' }
            if ($null -ne $s.media -and -not [bool]$s.media.Found) {
                $parts += "Windows ISO: $(@($s.media.Reasons) -join ' ') $($s.media.Needed)"
                $report = 'A Windows reinstall that keeps files and apps is recommended to finish this repair.'
            }
        }
        @{ Passed = $ok; Detail = (@($parts | Where-Object { $_ }) -join ' '); Report = $report }
    }
}
```

Note: do not add `.GetNewClosure()` to any scriptblock. The `$waitFor` and `$stop` helpers must stay bound to the step's scope, so that `$waitMs`, `Get-Service` and the test mocks resolve.

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command.
Expected: all PASS.
Then run `sed -i 's/\r$//' fixes/WU.Repair.ps1 tests/unit/Fix.WU.Repair.Tests.ps1` and the ASCII check.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add fixes/WU.Repair.ps1 tests/unit/Fix.WU.Repair.Tests.ps1
git commit -m "feat(fixes): WU.Repair ladder from cache reset to in-place repair upgrade"
```

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 4: winget helpers (`engine\WinGet.psm1`, `engine\WinGetWorker.ps1`)

**Files:**
- Create: `engine\WinGet.psm1`, `engine\WinGetWorker.ps1`, `tests\unit\WinGet.Tests.ps1`

**Interfaces:**
- Consumes:
  - `Invoke-Tool` and `Get-InteractiveUser` (Common, nested import).
  - `Import-KitToolModule` and `Copy-KitToolForUse` (ToolCache). The console imports ToolCache globally, and the tests import it first.
- Produces:
  - **Finding winget:**
    - `Test-RunningAsSystem` returns a bool (token SID `S-1-5-18`).
    - `Find-WinGetExe` returns `{ Path; Version }` for the first candidate whose `--version` exits 0 and prints `v<digits>`, or `$null`.
    - The candidates, in order: `Get-Command winget.exe`; `$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe`; the interactive user's `AppData\Local\Microsoft\WindowsApps\winget.exe`; the newest `Microsoft.DesktopAppInstaller` InstallLocation `\winget.exe`.
  - **Return codes.** `Get-WinGetResult -ExitCode <int>` returns `{ Outcome:'Updated'|'UpdatedRestart'|'NotApplicable'|'InUse'|'Busy'|'RestartFirst'|'Pinned'|'Blocked'|'Failed'; Ok:bool; Reboot:bool; Text; Hex }` (Ruling 19).
  - **Worker and listing:**
    - `Invoke-WinGetWorker -Action List|Repair -ModulePath <psd1> [-TimeoutSec 600] [-WorkerPath]` returns the worker's `data`. It throws on a timeout, a missing output file or `ok=false`.
    - `Get-WinGetUpgradable -ModulePath <psd1> [-TimeoutSec 600]` emits `{ Id; Name; InstalledVersion; AvailableVersion; Source }`.
    - `Get-WinGetClientModulePath -GetTool <scriptblock> -Destination <dir>` returns `<dir>\Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1`. It extracts the verified `ms.winget-client` package once per process and destination.
  - **Repair.** `Repair-WinGet -GetTool <scriptblock> -SessionDirectory <dir> -CatalogPath <json>` returns `{ Path; Version; Method }`.
    - It tries `Repair-WinGetPackageManager -Force -Latest` in the worker first.
    - Then it tries the cached `ms.appinstaller` msixbundle (`Copy-KitToolForUse`, then `Add-AppxPackage`).
    - It throws `winget could not be repaired. <both reasons>`.
  - **Exclusions:**
    - `Get-WinGetPinnedIds -Exe <path> -Ids <string[]>` emits the ids found pinned. It throws when `winget pin list` fails.
    - `Get-ArpEntry` (internal, mockable) emits `{ DisplayName; InstallLocation; DisplayIcon }`.
    - `Get-RunningAppIds -Packages <records>` emits the ids of apps that are running (Ruling 21).
  - **Per-app update.** `Update-WinGetApp -Exe -Id [-Source] [-TimeoutSec 1800]` returns `{ Id; ExitCode; Outcome; Ok; Reboot; Text }`.
  - **Session state:**
    - `Read-AppsState -SessionDirectory` returns `@{ asked:bool; approved:string[]; titles:@{id=name}; results:@{id={outcome,text,code}}; excluded:@{id='pinned'|'not chosen'|'still running'}; notes:string[] }`.
    - `Save-AppsState -SessionDirectory -State` writes `<session>\apps-Update.Apps.json`.
  - **The round.** `Invoke-WinGetAppRound -Exe -ModulePath -SessionDirectory -Confirm <scriptblock> [-TimeoutSec 1800]` returns `@{ NeedsReboot; Updated }`, or `@{ Declined = $true; Detail }`.
    - It asks `& $Confirm "Update app: <Name> <from> -> <to> (<Id>)?"` per app, adding "It is open now: close it first, then answer yes." for running apps.
    - Pinned apps are never offered.
  - **Verify helper.** `Test-WinGetAppsDone -ModulePath -SessionDirectory` returns `@{ Passed; Detail; Report }`.
- `engine\WinGetWorker.ps1 -Action List|Repair -ModulePath <psd1> -OutFile <json>`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\WinGet.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WinGet.psm1') -Force
    function New-Pkg { param([string]$Id, [string]$Name = $Id, [string]$Source = 'winget') [pscustomobject]@{ Id = $Id; Name = $Name; InstalledVersion = '1.0'; AvailableVersion = '2.0'; Source = $Source } }
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
}

Describe 'Get-WinGetResult' {
    It 'maps the documented return codes' {
        $cases = @(
            @(0, 'Updated', $true, $false),
            @(-1978334967, 'UpdatedRestart', $true, $true),
            @(-1978335189, 'NotApplicable', $true, $false),
            @(-1978334975, 'InUse', $false, $false),
            @(-1978334966, 'RestartFirst', $false, $false),
            @(-1978335128, 'Pinned', $false, $false),
            @(-1978335174, 'Blocked', $false, $false)
        )
        foreach ($c in $cases) {
            $r = Get-WinGetResult -ExitCode $c[0]
            $r.Outcome | Should -Be $c[1]
            $r.Ok | Should -Be $c[2]
            $r.Reboot | Should -Be $c[3]
        }
        (Get-WinGetResult -ExitCode -1978335189).Hex | Should -Be '0x8A15002B'
    }
    It 'reports unknown codes in hex' {
        $r = Get-WinGetResult -ExitCode -2147024891
        $r.Outcome | Should -Be 'Failed'
        $r.Text | Should -Match '0x80070005'
    }
}

Describe 'Test-RunningAsSystem' {
    It 'is false in a normal test session' { Test-RunningAsSystem | Should -BeFalse }
}

Describe 'Find-WinGetExe' {
    BeforeEach {
        Mock Get-Command -ModuleName WinGet { $null }
        Mock Get-InteractiveUser -ModuleName WinGet { $null }
        Mock Get-AppxPackage -ModuleName WinGet { @() }
        Mock Test-Path -ModuleName WinGet { $true }
    }
    It 'returns the first candidate that answers --version' {
        Mock Get-Command -ModuleName WinGet { [pscustomobject]@{ Source = 'C:\broken\winget.exe' } }
        Mock Invoke-Tool -ModuleName WinGet {
            if ($FilePath -like 'C:\broken\*') { [pscustomobject]@{ ExitCode = -1; Output = 'Failed to start'; TimedOut = $false } }
            else { [pscustomobject]@{ ExitCode = 0; Output = "v1.29.290`r`n"; TimedOut = $false } }
        }
        $w = Find-WinGetExe
        $w.Path | Should -Be (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe')
        $w.Version | Should -Be 'v1.29.290'
        Should -Invoke Invoke-Tool -ModuleName WinGet -ParameterFilter { ($ArgumentList -join ' ') -eq '--version' -and $TimeoutSec -eq 60 }
    }
    It 'falls back to the App Installer folder' {
        Mock Test-Path -ModuleName WinGet { $LiteralPath -like 'C:\Program Files\WindowsApps\*' }
        Mock Get-AppxPackage -ModuleName WinGet { @([pscustomobject]@{ Version = '1.29.290.0'; InstallLocation = 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_1.29.290.0_x64__8wekyb3d8bbwe' }) }
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 0; Output = 'v1.29.290'; TimedOut = $false } }
        (Find-WinGetExe).Path | Should -Be 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_1.29.290.0_x64__8wekyb3d8bbwe\winget.exe'
    }
    It 'returns nothing when no candidate runs' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 1; Output = ''; TimedOut = $false } }
        Find-WinGetExe | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-WinGetWorker and Get-WinGetUpgradable' {
    BeforeAll {
        $script:fake = Join-Path $TestDrive 'fake-winget-worker.ps1'
        Set-Content -LiteralPath $script:fake -Encoding ASCII -Value @'
param([string]$Action, [string]$ModulePath, [string]$OutFile)
if ($Action -eq 'Repair') { [IO.File]::WriteAllText($OutFile, '{"ok":false,"error":"repair blocked"}'); exit 0 }
$data = @(@{ Id = 'Git.Git'; Name = 'Git'; InstalledVersion = '2.40.0'; AvailableVersion = '2.47.1'; Source = 'winget' }, @{ Id = $ModulePath; Name = 'echo'; InstalledVersion = '1'; AvailableVersion = '2'; Source = 'winget' })
[IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $true; data = $data } -Depth 4))
'@
    }
    It 'runs the worker in a child process and returns its data' {
        $r = @(Invoke-WinGetWorker -Action List -ModulePath 'C:\m\x.psd1' -WorkerPath $script:fake -TimeoutSec 60)
        $r.Count | Should -Be 2
        $r[0].Id | Should -Be 'Git.Git'
        $r[1].Id | Should -Be 'C:\m\x.psd1'
    }
    It 'throws the worker error' {
        { Invoke-WinGetWorker -Action Repair -ModulePath 'x' -WorkerPath $script:fake -TimeoutSec 60 } | Should -Throw '*repair blocked*'
    }
    It 'throws when the worker writes nothing' {
        $bad = Join-Path $TestDrive 'bad-winget-worker.ps1'
        Set-Content -LiteralPath $bad -Value 'exit 4' -Encoding ASCII
        { Invoke-WinGetWorker -Action List -ModulePath 'x' -WorkerPath $bad -TimeoutSec 60 } | Should -Throw '*exit 4*'
    }
    It 'turns worker rows into records and drops rows without an id' {
        Mock Invoke-WinGetWorker -ModuleName WinGet { @([pscustomobject]@{ Id = 'A.A'; Name = 'A'; InstalledVersion = '1'; AvailableVersion = '2'; Source = 'winget' }, [pscustomobject]@{ Id = ''; Name = 'x'; InstalledVersion = ''; AvailableVersion = ''; Source = '' }) }
        $r = @(Get-WinGetUpgradable -ModulePath 'm')
        $r.Count | Should -Be 1
        $r[0].Id | Should -Be 'A.A'
        Should -Invoke Invoke-WinGetWorker -ModuleName WinGet -ParameterFilter { $Action -eq 'List' -and $ModulePath -eq 'm' }
    }
    It 'the real worker parses' {
        $errs = $null
        [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\..\engine\WinGetWorker.ps1'), [ref]$null, [ref]$errs)
        @($errs).Count | Should -Be 0
    }
}

Describe 'Get-WinGetClientModulePath' {
    It 'extracts the verified module once per destination and reuses it' {
        $dest = Join-Path (New-Dir) 'modules'
        Mock Import-KitToolModule -ModuleName WinGet { [pscustomobject]@{ ModuleBase = 'x' } }
        $get = { param($Id) [pscustomobject]@{ Id = $Id; Available = $true; Path = 'p'; Sha256 = 's'; Reason = '' } }
        $want = Join-Path $dest 'Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1'
        Get-WinGetClientModulePath -GetTool $get -Destination $dest | Should -Be $want
        Get-WinGetClientModulePath -GetTool $get -Destination $dest | Should -Be $want
        Should -Invoke Import-KitToolModule -ModuleName WinGet -Times 1 -ParameterFilter { $ModuleName -eq 'Microsoft.WinGet.Client' -and $Destination -eq $dest -and $Tool.Id -eq 'ms.winget-client' }
    }
    It 'throws when the module is not available' {
        { Get-WinGetClientModulePath -GetTool { param($Id) [pscustomobject]@{ Id = $Id; Available = $false; Reason = 'not cached' } } -Destination (Join-Path (New-Dir) 'm') } | Should -Throw '*not available*not cached*'
    }
}

Describe 'Repair-WinGet' {
    BeforeEach {
        $script:dir = New-Dir
        $script:findCalls = 0
        $script:okAfter = 1
        $script:get = { param($Id) [pscustomobject]@{ Id = $Id; Available = $true; Path = "C:\cache\$Id"; Sha256 = 'x'; Reason = '' } }
        Mock Find-WinGetExe -ModuleName WinGet { $script:findCalls++; if ($script:findCalls -ge $script:okAfter) { [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320' } } }
        Mock Get-WinGetClientModulePath -ModuleName WinGet { 'C:\m\Microsoft.WinGet.Client.psd1' }
        Mock Invoke-WinGetWorker -ModuleName WinGet { @() }
        Mock Copy-KitToolForUse -ModuleName WinGet { 'C:\s\tools\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle' }
        Mock Add-AppxPackage -ModuleName WinGet { }
    }
    It 'repairs with Repair-WinGetPackageManager first' {
        $w = Repair-WinGet -GetTool $script:get -SessionDirectory $script:dir -CatalogPath 'c.json'
        $w.Method | Should -Be 'Repair-WinGetPackageManager'
        $w.Path | Should -Be 'C:\w\winget.exe'
        Should -Invoke Invoke-WinGetWorker -ModuleName WinGet -Times 1 -ParameterFilter { $Action -eq 'Repair' -and $ModulePath -eq 'C:\m\Microsoft.WinGet.Client.psd1' }
        Should -Invoke Add-AppxPackage -ModuleName WinGet -Times 0
    }
    It 'falls back to the verified App Installer package' {
        Mock Invoke-WinGetWorker -ModuleName WinGet { throw 'winget error (Repair): no internet' }
        $w = Repair-WinGet -GetTool $script:get -SessionDirectory $script:dir -CatalogPath 'c.json'
        $w.Method | Should -Be 'App Installer package'
        Should -Invoke Copy-KitToolForUse -ModuleName WinGet -ParameterFilter { $Tool.Id -eq 'ms.appinstaller' -and $Destination -eq (Join-Path $script:dir 'tools') -and $CatalogPath -eq 'c.json' }
        Should -Invoke Add-AppxPackage -ModuleName WinGet -Times 1 -ParameterFilter { $Path -like '*.msixbundle' }
    }
    It 'throws with both reasons when neither works' {
        $script:okAfter = 99
        Mock Invoke-WinGetWorker -ModuleName WinGet { throw 'winget error (Repair): no internet' }
        $none = { param($Id) [pscustomobject]@{ Id = $Id; Available = $false; Path = $null; Sha256 = $null; Reason = 'The tool is not available offline.' } }
        Mock Get-WinGetClientModulePath -ModuleName WinGet { throw 'The Microsoft.WinGet.Client module is not available.' }
        { Repair-WinGet -GetTool $none -SessionDirectory $script:dir -CatalogPath 'c.json' } | Should -Throw '*could not be repaired*Microsoft.WinGet.Client module is not available*not available offline*'
        Should -Invoke Add-AppxPackage -ModuleName WinGet -Times 0
    }
}

Describe 'Get-WinGetPinnedIds' {
    It 'finds pinned ids as whole words in the pin list, whatever the language' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = "Name      ID               Version  Quelle  Pin-Typ`r`n-----------------------------------------------`r`nGit       Git.Git          2.40.0   winget  Pinning`r`n7-Zip     7zip.7zip        23.01    winget  Blocking`r`n" } }
        $r = @(Get-WinGetPinnedIds -Exe 'C:\w\winget.exe' -Ids @('Git.Git', '7zip.7zip', 'Mozilla.Firefox', 'Git.Gi'))
        $r | Should -Be @('Git.Git', '7zip.7zip')
        Should -Invoke Invoke-Tool -ModuleName WinGet -ParameterFilter { $FilePath -eq 'C:\w\winget.exe' -and ($ArgumentList -join ' ') -eq 'pin list --accept-source-agreements --disable-interactivity' }
    }
    It 'throws when the pin list cannot be read' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = 1; TimedOut = $false; Output = 'error' } }
        { Get-WinGetPinnedIds -Exe 'w.exe' -Ids @('A.A') } | Should -Throw '*pin list*'
    }
}

Describe 'Get-RunningAppIds' {
    BeforeEach {
        Mock Get-ArpEntry -ModuleName WinGet { @(
            [pscustomobject]@{ DisplayName = 'Google Chrome'; InstallLocation = 'C:\Program Files\Google\Chrome\Application'; DisplayIcon = '' },
            [pscustomobject]@{ DisplayName = 'Notepad++ (64-bit x64)'; InstallLocation = ''; DisplayIcon = '"C:\Program Files\Notepad++\notepad++.exe",0' },
            [pscustomobject]@{ DisplayName = 'Bad Icon App'; InstallLocation = ''; DisplayIcon = (Join-Path $env:SystemRoot 'System32\msiexec.exe') }
        ) }
        Mock Get-Process -ModuleName WinGet { @(
            [pscustomobject]@{ Path = 'C:\Program Files\Google\Chrome\Application\chrome.exe' },
            [pscustomobject]@{ Path = (Join-Path $env:SystemRoot 'System32\svchost.exe') }
        ) }
    }
    It 'flags an app whose process runs from its install folder' {
        $r = @(Get-RunningAppIds -Packages @((New-Pkg 'Google.Chrome' 'Google Chrome'), (New-Pkg 'Notepad++.Notepad++' 'Notepad++ (64-bit x64)')))
        $r.Count | Should -Be 1
        $r[0] | Should -Be 'Google.Chrome'
    }
    It 'uses the folder of the display icon when there is no install location' {
        Mock Get-Process -ModuleName WinGet { @([pscustomobject]@{ Path = 'C:\Program Files\Notepad++\notepad++.exe' }) }
        @(Get-RunningAppIds -Packages @(New-Pkg 'Notepad++.Notepad++' 'Notepad++ (64-bit x64)')) | Should -Be @('Notepad++.Notepad++')
    }
    It 'never matches on Windows folders' {
        @(Get-RunningAppIds -Packages @(New-Pkg 'Bad.App' 'Bad Icon App')).Count | Should -Be 0
    }
    It 'ignores apps with no uninstall entry' {
        @(Get-RunningAppIds -Packages @(New-Pkg 'X.Y' 'Unknown')).Count | Should -Be 0
    }
}

Describe 'Update-WinGetApp' {
    It 'updates one app silently by exact id from its source' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = -1978334967; Output = ''; TimedOut = $false } }
        $r = Update-WinGetApp -Exe 'C:\w\winget.exe' -Id 'Git.Git' -Source 'winget'
        $r.Outcome | Should -Be 'UpdatedRestart'
        $r.Reboot | Should -BeTrue
        Should -Invoke Invoke-Tool -ModuleName WinGet -ParameterFilter {
            $FilePath -eq 'C:\w\winget.exe' -and $TimeoutSec -eq 1800 -and
            ($ArgumentList -join ' ') -eq 'upgrade --id Git.Git --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity --source winget'
        }
    }
    It 'reports a timeout as a failure' {
        Mock Invoke-Tool -ModuleName WinGet { [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true } }
        $r = Update-WinGetApp -Exe 'w.exe' -Id 'A.A' -TimeoutSec 60
        $r.Outcome | Should -Be 'Failed'
        $r.Ok | Should -BeFalse
        $r.Text | Should -Match 'did not finish'
    }
}

Describe 'Invoke-WinGetAppRound' {
    BeforeEach {
        $script:dir = New-Dir
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:yes = @('Git.Git', 'Google.Chrome')
        $script:confirm = { param($m) $script:asked.Add($m); foreach ($y in $script:yes) { if ($m -like "*($y)*") { return $true } }; $false }
        Mock Get-WinGetUpgradable -ModuleName WinGet { @((New-Pkg 'Git.Git' 'Git'), (New-Pkg 'Google.Chrome' 'Google Chrome'), (New-Pkg '7zip.7zip' '7-Zip'), (New-Pkg 'Mozilla.Firefox' 'Mozilla Firefox')) }
        Mock Get-WinGetPinnedIds -ModuleName WinGet { @('7zip.7zip') }
        Mock Get-RunningAppIds -ModuleName WinGet { @() }
        Mock Update-WinGetApp -ModuleName WinGet { [pscustomobject]@{ Id = $Id; ExitCode = 0; Outcome = 'Updated'; Ok = $true; Reboot = $false; Text = 'updated' } }
    }
    It 'asks per app, never offers pinned apps and updates only the approved ones' {
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $script:asked.Count | Should -Be 3
        ($script:asked -join ' ') | Should -Not -Match '7zip'
        $script:asked[0] | Should -Be 'Update app: Git 1.0 -> 2.0 (Git.Git)?'
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 2
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 1 -ParameterFilter { $Id -eq 'Git.Git' -and $Source -eq 'winget' -and $Exe -eq 'w.exe' }
        $r.NeedsReboot | Should -BeFalse
        $r.Updated | Should -Be 2
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.asked | Should -BeTrue
        @($s.approved) | Should -Be @('Git.Git', 'Google.Chrome')
        $s.excluded['7zip.7zip'] | Should -Be 'pinned'
        $s.excluded['Mozilla.Firefox'] | Should -Be 'not chosen'
        $s.results['Git.Git'].outcome | Should -Be 'Updated'
        $s.titles['Google.Chrome'] | Should -Be 'Google Chrome'
    }
    It 'returns Declined when the technician approves nothing' {
        $script:yes = @()
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Declined | Should -BeTrue
        $r.Detail | Should -Match 'No app was chosen'
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 0
    }
    It 'tells the technician to close a running app and skips it while it is still open' {
        Mock Get-RunningAppIds -ModuleName WinGet { @('Google.Chrome') }
        Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null
        @($script:asked | Where-Object { $_ -like '*(Google.Chrome)*' })[0] | Should -Match 'close it first'
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 1 -ParameterFilter { $Id -eq 'Git.Git' }
        Should -Invoke Update-WinGetApp -ModuleName WinGet -Times 0 -ParameterFilter { $Id -eq 'Google.Chrome' }
        (Read-AppsState -SessionDirectory $script:dir).excluded['Google.Chrome'] | Should -Be 'still running'
    }
    It 'asks for a restart when an update needs one' {
        Mock Update-WinGetApp -ModuleName WinGet { [pscustomobject]@{ Id = $Id; ExitCode = -1978334967; Outcome = 'UpdatedRestart'; Ok = $true; Reboot = ($Id -eq 'Git.Git'); Text = 'updated; a restart finishes the install' } }
        (Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm).NeedsReboot | Should -BeTrue
    }
    It 'still offers every app when pins cannot be read, and notes it' {
        Mock Get-WinGetPinnedIds -ModuleName WinGet { throw 'winget pin list failed (exit 1).' }
        Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm | Out-Null
        $script:asked.Count | Should -Be 4
        ((Read-AppsState -SessionDirectory $script:dir).notes -join ' ') | Should -Match 'Pins could not be read'
    }
    It 'returns normally when every app is up to date' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { @() }
        $r = Invoke-WinGetAppRound -Exe 'w.exe' -ModulePath 'm' -SessionDirectory $script:dir -Confirm $script:confirm
        $r.ContainsKey('Declined') | Should -BeFalse
        $r.Updated | Should -Be 0
        (Read-AppsState -SessionDirectory $script:dir).asked | Should -BeTrue
    }
}

Describe 'Test-WinGetAppsDone' {
    BeforeEach {
        $script:dir = New-Dir
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.asked = $true
        $s.approved = @('Git.Git')
        $s.titles['Git.Git'] = 'Git'
        $s.titles['Google.Chrome'] = 'Google Chrome'
        $s.results['Git.Git'] = @{ outcome = 'InUse'; text = 'the app is in use; close it and try again'; code = -1978334975 }
        Save-AppsState -SessionDirectory $script:dir -State $s
    }
    It 'passes when no approved app is still upgradable' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { @(New-Pkg 'Mozilla.Firefox') }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Detail | Should -Match 'Updated 1 of 1 chosen app'
    }
    It 'fails and names the apps still outdated, with a customer note' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { @(New-Pkg 'Git.Git' 'Git') }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'Still outdated: Git \(the app is in use'
        $v.Report | Should -Be 'App updates that could not be installed: Git.'
    }
    It 'tells the customer which apps were left because they were open' {
        $s = Read-AppsState -SessionDirectory $script:dir
        $s.excluded['Google.Chrome'] = 'still running'
        Save-AppsState -SessionDirectory $script:dir -State $s
        Mock Get-WinGetUpgradable -ModuleName WinGet { @() }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Report | Should -Match 'not updated because they were in use: Google Chrome'
        $v.Report | Should -Not -Match '(?i)winget|RepairKit|automat|script'
    }
    It 'fails before the apps were reviewed, without listing' {
        Mock Get-WinGetUpgradable -ModuleName WinGet { throw 'must not list' }
        $v = Test-WinGetAppsDone -ModulePath 'm' -SessionDirectory (New-Dir)
        $v.Passed | Should -BeFalse
        $v.Detail | Should -Match 'not been reviewed'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\WinGet.Tests.ps1`
Expected: FAIL (the module is not found).

- [ ] **Step 3: Implement**

`engine\WinGetWorker.ps1`:

```powershell
<#
.SYNOPSIS
    Child-process entry point for the Microsoft.WinGet.Client module, so a hung COM call is bounded by the caller's timeout.
    List: upgradable installed packages. Repair: Repair-WinGetPackageManager -Force -Latest (needs internet).
    Writes UTF-8 JSON (no BOM): { ok:true, data } or { ok:false, error }.
#>
param(
    [Parameter(Mandatory)][ValidateSet('List', 'Repair')][string]$Action,
    [Parameter(Mandatory)][string]$ModulePath,
    [Parameter(Mandatory)][string]$OutFile
)
$ErrorActionPreference = 'Stop'
$enc = New-Object Text.UTF8Encoding $false
try {
    Import-Module $ModulePath -Force
    $data = @()
    if ($Action -eq 'List') {
        $data = @(Get-WinGetPackage | Where-Object { $_.IsUpdateAvailable } | ForEach-Object {
            $avail = @($_.AvailableVersions)
            $latest = ''
            if ($avail.Count -gt 0) { $latest = [string]$avail[0] }
            [ordered]@{ Id = [string]$_.Id; Name = [string]$_.Name; InstalledVersion = [string]$_.InstalledVersion; AvailableVersion = $latest; Source = [string]$_.Source }
        })
    } else {
        Repair-WinGetPackageManager -Force -Latest | Out-Null
    }
    [IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $true; data = $data } -Depth 4), $enc)
} catch {
    [IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject @{ ok = $false; error = $_.Exception.Message } -Depth 3), $enc)
}
```

`engine\WinGet.psm1`:

```powershell
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Extracted Microsoft.WinGet.Client per destination in this process: a loaded module's DLLs cannot be re-extracted.
$script:ClientPaths = @{}

# The winget CLI is not supported as SYSTEM (learn.microsoft.com winget troubleshooting).
function Test-RunningAsSystem {
    [CmdletBinding()]
    param()
    [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18'
}

function Find-WinGetExe {
    [CmdletBinding()]
    param()
    $cands = New-Object System.Collections.Generic.List[string]
    $cmd = Get-Command -Name 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd -and $cmd.PSObject.Properties['Source'] -and $cmd.Source) { $cands.Add([string]$cmd.Source) }
    if ($env:LOCALAPPDATA) { $cands.Add((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe')) }
    $u = Get-InteractiveUser
    if ($u -and $u.ProfilePath) { $cands.Add((Join-Path $u.ProfilePath 'AppData\Local\Microsoft\WindowsApps\winget.exe')) }
    $pkg = @(Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction SilentlyContinue) | Where-Object { $_ -and $_.InstallLocation } |
        Sort-Object { [version][string]$_.Version } -Descending | Select-Object -First 1
    if ($pkg) { $cands.Add((Join-Path ([string]$pkg.InstallLocation) 'winget.exe')) }
    foreach ($c in @($cands | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $c -PathType Leaf)) { continue }
        $r = Invoke-Tool -FilePath $c -ArgumentList '--version' -TimeoutSec 60
        $out = ([string]$r.Output).Trim()
        if (-not $r.TimedOut -and [int]$r.ExitCode -eq 0 -and $out -match '^v?\d+\.\d+') { return [pscustomobject]@{ Path = $c; Version = $out } }
    }
    $null
}

# winget return codes: https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md
function Get-WinGetResult {
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ExitCode)
    $hex = '{0:X8}' -f $ExitCode
    $map = @{
        '00000000' = @('Updated', $true, $false, 'updated')
        '8A150109' = @('UpdatedRestart', $true, $true, 'updated; a restart finishes the install')
        '8A15010B' = @('UpdatedRestart', $true, $true, 'updated; the installer started a restart')
        '8A15002B' = @('NotApplicable', $true, $false, 'no applicable update was found')
        '8A150061' = @('NotApplicable', $true, $false, 'already installed')
        '8A15010D' = @('NotApplicable', $true, $false, 'already installed')
        '8A15004F' = @('NotApplicable', $true, $false, 'the available version is not newer')
        '8A150101' = @('InUse', $false, $false, 'the app is in use; close it and try again')
        '8A150111' = @('InUse', $false, $false, 'the app is in use; close it and try again')
        '8A150103' = @('InUse', $false, $false, 'a file is in use; close the app and try again')
        '8A150102' = @('Busy', $false, $false, 'another installation is in progress')
        '8A15010A' = @('RestartFirst', $false, $false, 'restart the PC, then update this app again')
        '8A150068' = @('Pinned', $false, $false, 'the app is pinned to its current version')
        '8A15003A' = @('Blocked', $false, $false, 'blocked by policy')
        '8A15010F' = @('Blocked', $false, $false, 'blocked by policy')
        '8A15001B' = @('Blocked', $false, $false, 'Microsoft Store blocked by policy')
        '8A15001C' = @('Blocked', $false, $false, 'Microsoft Store app blocked by policy')
        '8A150107' = @('Failed', $false, $false, 'no network connection')
        '8A150014' = @('Failed', $false, $false, 'the app was not found in the source')
        '8A150016' = @('Failed', $false, $false, 'more than one app matched')
        '8A15001E' = @('Failed', $false, $false, 'the Microsoft Store install failed')
    }
    if ($map.ContainsKey($hex)) {
        $m = $map[$hex]
        return [pscustomobject]@{ Outcome = $m[0]; Ok = [bool]$m[1]; Reboot = [bool]$m[2]; Text = $m[3]; Hex = "0x$hex" }
    }
    [pscustomobject]@{ Outcome = 'Failed'; Ok = $false; Reboot = $false; Text = "failed (exit 0x$hex)"; Hex = "0x$hex" }
}

# Callers must wrap the result in @(): a single record or empty data is unrolled by the pipeline.
function Invoke-WinGetWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('List', 'Repair')][string]$Action,
        [Parameter(Mandatory)][string]$ModulePath,
        [int]$TimeoutSec = 600,
        [string]$WorkerPath = (Join-Path $PSScriptRoot 'WinGetWorker.ps1')
    )
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('rk-winget-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $out = Join-Path $dir 'out.json'
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $WorkerPath, '-Action', $Action, '-ModulePath', $ModulePath, '-OutFile', $out)
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $r = Invoke-Tool -FilePath $ps -ArgumentList $argList -TimeoutSec $TimeoutSec
        if ($r.TimedOut) { throw "winget did not answer within $([int][Math]::Ceiling($TimeoutSec / 60)) minute(s) ($Action)." }
        if (-not (Test-Path -LiteralPath $out -PathType Leaf)) { throw "The winget worker failed ($Action, exit $($r.ExitCode)): $(([string]$r.Output).Trim())" }
        $doc = [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if (-not $doc.ok) { throw "winget error ($Action): $($doc.error)" }
        $doc.data
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-WinGetUpgradable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ModulePath, [int]$TimeoutSec = 600)
    foreach ($p in @(Invoke-WinGetWorker -Action List -ModulePath $ModulePath -TimeoutSec $TimeoutSec)) {
        if ($null -eq $p -or -not $p.PSObject.Properties['Id'] -or -not [string]$p.Id) { continue }
        $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { [string]$x.Value } else { '' } }
        [pscustomobject]@{ Id = [string]$p.Id; Name = (& $get 'Name'); InstalledVersion = (& $get 'InstalledVersion'); AvailableVersion = (& $get 'AvailableVersion'); Source = (& $get 'Source') }
    }
}

function Get-WinGetClientModulePath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$GetTool, [Parameter(Mandatory)][string]$Destination)
    $psd1 = Join-Path $Destination 'Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1'
    if ($script:ClientPaths.ContainsKey($Destination)) { return $psd1 }
    $t = & $GetTool 'ms.winget-client'
    if (-not $t -or -not $t.Available) {
        $why = ''
        if ($t -and $t.PSObject.Properties['Reason']) { $why = [string]$t.Reason }
        throw "The Microsoft.WinGet.Client module is not available: $why"
    }
    # Import-KitToolModule hashes and extracts the same bytes, so a swapped package is never loaded.
    $null = Import-KitToolModule -Tool $t -ModuleName 'Microsoft.WinGet.Client' -Destination $Destination
    $script:ClientPaths[$Destination] = $true
    $psd1
}

function Repair-WinGet {
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$GetTool, [Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$CatalogPath)
    $errors = @()
    try {
        $psd1 = Get-WinGetClientModulePath -GetTool $GetTool -Destination (Join-Path $SessionDirectory 'modules')
        $null = Invoke-WinGetWorker -Action Repair -ModulePath $psd1 -TimeoutSec 1800
        $w = Find-WinGetExe
        if ($w) { return [pscustomobject]@{ Path = $w.Path; Version = $w.Version; Method = 'Repair-WinGetPackageManager' } }
        $errors += 'Repair-WinGetPackageManager finished, but winget still does not run.'
    } catch { $errors += "Repair-WinGetPackageManager: $($_.Exception.Message)" }
    try {
        $t = & $GetTool 'ms.appinstaller'
        if (-not $t -or -not $t.Available) {
            $why = ''
            if ($t -and $t.PSObject.Properties['Reason']) { $why = [string]$t.Reason }
            throw "the App Installer package is not available: $why"
        }
        $copy = Copy-KitToolForUse -Tool $t -Destination (Join-Path $SessionDirectory 'tools') -CatalogPath $CatalogPath
        Add-AppxPackage -Path $copy -ForceApplicationShutdown -ErrorAction Stop
        $w = Find-WinGetExe
        if ($w) { return [pscustomobject]@{ Path = $w.Path; Version = $w.Version; Method = 'App Installer package' } }
        $errors += 'App Installer was installed, but winget still does not run.'
    } catch { $errors += "App Installer: $($_.Exception.Message)" }
    throw "winget could not be repaired. $($errors -join ' ')"
}

# Ids are never localized, so a whole-token match works whatever the display language of the table.
function Get-WinGetPinnedIds {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Ids)
    $r = Invoke-Tool -FilePath $Exe -ArgumentList 'pin', 'list', '--accept-source-agreements', '--disable-interactivity' -TimeoutSec 120
    if ($r.TimedOut -or [int]$r.ExitCode -ne 0) { throw "winget pin list failed (exit $($r.ExitCode))." }
    $text = [string]$r.Output
    foreach ($id in @($Ids | Where-Object { $_ })) {
        if ($text -match ('(?m)(^|\s)' + [regex]::Escape($id) + '(\s|$)')) { $id }
    }
}

function Get-ArpEntry {
    [CmdletBinding()]
    param()
    foreach ($root in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
        foreach ($k in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p) { continue }
            $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { [string]$x.Value } else { '' } }
            $dn = & $get 'DisplayName'
            if (-not $dn) { continue }
            [pscustomobject]@{ DisplayName = $dn; InstallLocation = (& $get 'InstallLocation'); DisplayIcon = (& $get 'DisplayIcon') }
        }
    }
}

# Heuristic: an app is running when a process runs from the folder its uninstall entry names.
function Get-RunningAppIds {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Packages)
    if (@($Packages).Count -eq 0) { return }
    $arp = @(Get-ArpEntry)
    $procs = @(foreach ($pr in @(Get-Process -ErrorAction SilentlyContinue)) {
        $x = $null
        try { $x = [string]$pr.Path } catch { $x = $null }
        if ($x) { $x }
    })
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    $deny = @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:LOCALAPPDATA, $env:APPDATA, $sysRoot) | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') })
    foreach ($pkg in @($Packages)) {
        if ($null -eq $pkg) { continue }
        $dirs = @()
        foreach ($a in $arp) {
            if ([string]$a.DisplayName -ne [string]$pkg.Name) { continue }
            if ($a.InstallLocation) { $dirs += ([string]$a.InstallLocation).Trim().Trim('"').TrimEnd('\') }
            if ($a.DisplayIcon) {
                $icon = (([string]$a.DisplayIcon) -replace ',\s*-?\d+\s*$', '').Trim().Trim('"')
                $parent = Split-Path -Parent $icon
                if ($parent) { $dirs += $parent.TrimEnd('\') }
            }
        }
        $hit = $false
        foreach ($d in @($dirs | Where-Object { $_ -and $_.Length -gt 3 } | Select-Object -Unique)) {
            if ($deny -contains $d) { continue }
            if ($sysRoot -and $d.StartsWith($sysRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
            foreach ($p in $procs) { if ($p.StartsWith($d + '\', [StringComparison]::OrdinalIgnoreCase)) { $hit = $true; break } }
            if ($hit) { break }
        }
        if ($hit) { [string]$pkg.Id }
    }
}

function Update-WinGetApp {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Exe, [Parameter(Mandatory)][string]$Id, [string]$Source, [int]$TimeoutSec = 1800)
    $argList = @('upgrade', '--id', $Id, '--exact', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($Source) { $argList += @('--source', $Source) }
    $r = Invoke-Tool -FilePath $Exe -ArgumentList $argList -TimeoutSec $TimeoutSec
    if ($r.TimedOut) {
        return [pscustomobject]@{ Id = $Id; ExitCode = -1; Outcome = 'Failed'; Ok = $false; Reboot = $false; Text = "did not finish within $([int]($TimeoutSec / 60)) minutes" }
    }
    $m = Get-WinGetResult -ExitCode ([int]$r.ExitCode)
    [pscustomobject]@{ Id = $Id; ExitCode = [int]$r.ExitCode; Outcome = $m.Outcome; Ok = $m.Ok; Reboot = $m.Reboot; Text = $m.Text }
}

function Read-AppsState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    $st = @{ asked = $false; approved = @(); titles = @{}; results = @{}; excluded = @{}; notes = @() }
    $p = Join-Path $SessionDirectory 'apps-Update.Apps.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $o = $doc.PSObject.Properties['asked']
    if ($o) { $st.asked = [bool]$o.Value }
    foreach ($k in 'approved', 'notes') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { $st[$k] = @($o.Value | ForEach-Object { [string]$_ }) }
    }
    foreach ($k in 'titles', 'results', 'excluded') {
        $o = $doc.PSObject.Properties[$k]
        if ($o -and $o.Value) { foreach ($q in $o.Value.PSObject.Properties) { $st[$k][$q.Name] = $q.Value } }
    }
    $st
}

function Save-AppsState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $p = Join-Path $SessionDirectory 'apps-Update.Apps.json'
    $doc = [ordered]@{
        asked = [bool]$State.asked; approved = @($State.approved); titles = $State.titles
        results = $State.results; excluded = $State.excluded; notes = @($State.notes)
    }
    [IO.File]::WriteAllText("$p.tmp", (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath "$p.tmp" -Destination $p -Force
}

# One pass: list, drop pinned apps, ask per app, update each approved app separately.
function Invoke-WinGetAppRound {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string]$ModulePath,
        [Parameter(Mandatory)][string]$SessionDirectory,
        [Parameter(Mandatory)][scriptblock]$Confirm,
        [int]$TimeoutSec = 1800
    )
    $state = Read-AppsState -SessionDirectory $SessionDirectory
    $list = @(Get-WinGetUpgradable -ModulePath $ModulePath)
    $pinned = @()
    try { $pinned = @(Get-WinGetPinnedIds -Exe $Exe -Ids @($list | ForEach-Object { [string]$_.Id })) } catch { $state.notes = @(@($state.notes) + "Pins could not be read: $($_.Exception.Message)") }
    $running = @(Get-RunningAppIds -Packages $list)
    $state.asked = $true
    $chosen = @()
    foreach ($p in $list) {
        $id = [string]$p.Id
        $state.titles[$id] = [string]$p.Name
        if ($pinned -contains $id) { $state.excluded[$id] = 'pinned'; continue }
        $q = 'Update app: {0} {1} -> {2} ({3})?' -f $p.Name, $p.InstalledVersion, $p.AvailableVersion, $id
        if ($running -contains $id) { $q = "$q It is open now: close it first, then answer yes." }
        $ok = $false
        try { $ok = [bool](& $Confirm $q) } catch { $ok = $false }
        if (-not $ok) { $state.excluded[$id] = 'not chosen'; continue }
        if ($running -contains $id -and @(Get-RunningAppIds -Packages @($p)).Count -gt 0) { $state.excluded[$id] = 'still running'; continue }
        $chosen += $p
    }
    $state.approved = @(@(@($state.approved) + @($chosen | ForEach-Object { [string]$_.Id })) | Where-Object { $_ } | Select-Object -Unique)
    Save-AppsState -SessionDirectory $SessionDirectory -State $state
    $offered = @($list | Where-Object { $state.excluded[[string]$_.Id] -ne 'pinned' })
    if ($chosen.Count -eq 0 -and $offered.Count -gt 0) {
        $detail = 'No app was chosen for update.'
        if (@($offered | Where-Object { $state.excluded[[string]$_.Id] -eq 'still running' }).Count -gt 0) { $detail = 'No app was updated: the chosen apps were still open.' }
        return @{ Declined = $true; Detail = $detail }
    }
    $reboot = $false
    $updated = 0
    foreach ($p in $chosen) {
        $r = Update-WinGetApp -Exe $Exe -Id ([string]$p.Id) -Source ([string]$p.Source) -TimeoutSec $TimeoutSec
        $state.results[[string]$p.Id] = @{ outcome = [string]$r.Outcome; text = [string]$r.Text; code = [int]$r.ExitCode }
        if ($r.Reboot) { $reboot = $true }
        if (@('Updated', 'UpdatedRestart') -contains [string]$r.Outcome) { $updated++ }
        Save-AppsState -SessionDirectory $SessionDirectory -State $state
    }
    @{ NeedsReboot = $reboot; Updated = $updated }
}

function Test-WinGetAppsDone {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ModulePath, [Parameter(Mandatory)][string]$SessionDirectory)
    $state = Read-AppsState -SessionDirectory $SessionDirectory
    if (-not $state.asked) { return @{ Passed = $false; Detail = 'App updates have not been reviewed yet.'; Report = '' } }
    $nameOf = { param($id) if ($state.titles.ContainsKey($id) -and [string]$state.titles[$id]) { [string]$state.titles[$id] } else { $id } }
    $ids = @(@(Get-WinGetUpgradable -ModulePath $ModulePath) | ForEach-Object { [string]$_.Id })
    $approved = @($state.approved | Where-Object { $_ })
    $left = @($approved | Where-Object { $ids -contains $_ })
    $parts = @("Updated $($approved.Count - $left.Count) of $($approved.Count) chosen app(s).")
    if ($left.Count -gt 0) {
        $why = @($left | ForEach-Object {
            $t = ''
            if ($state.results.ContainsKey($_) -and $state.results[$_].PSObject.Properties['text']) { $t = [string]$state.results[$_].text }
            if ($t) { "$(& $nameOf $_) ($t)" } else { & $nameOf $_ }
        })
        $parts += "Still outdated: $($why -join '; ')."
    }
    $inUse = @($state.excluded.Keys | Where-Object { $state.excluded[$_] -eq 'still running' } | Sort-Object)
    $pins = @($state.excluded.Keys | Where-Object { $state.excluded[$_] -eq 'pinned' } | Sort-Object)
    if ($inUse.Count -gt 0) { $parts += "Left because they were open: $(@($inUse | ForEach-Object { & $nameOf $_ }) -join '; ')." }
    if ($pins.Count -gt 0) { $parts += "Pinned, not offered: $(@($pins | ForEach-Object { & $nameOf $_ }) -join '; ')." }
    $parts += @($state.notes)
    $report = @()
    if ($left.Count -gt 0) { $report += "App updates that could not be installed: $(@($left | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    if ($inUse.Count -gt 0) { $report += "Apps not updated because they were in use: $(@($inUse | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    @{ Passed = ($left.Count -eq 0); Detail = (@($parts | Where-Object { $_ }) -join ' '); Report = ($report -join ' ') }
}

Export-ModuleMember -Function Test-RunningAsSystem, Find-WinGetExe, Get-WinGetResult, Invoke-WinGetWorker, Get-WinGetUpgradable, Get-WinGetClientModulePath, Repair-WinGet, Get-WinGetPinnedIds, Get-ArpEntry, Get-RunningAppIds, Update-WinGetApp, Read-AppsState, Save-AppsState, Invoke-WinGetAppRound, Test-WinGetAppsDone
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command.
Expected: all PASS.
Then run `sed -i 's/\r$//' engine/WinGet.psm1 engine/WinGetWorker.ps1 tests/unit/WinGet.Tests.ps1` and the ASCII check.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add engine/WinGet.psm1 engine/WinGetWorker.ps1 tests/unit/WinGet.Tests.ps1
git commit -m "feat(engine): winget helpers (find/repair, listing via Microsoft.WinGet.Client, pins, running apps, return codes)"
```

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 5: `Update.Apps` fix

**Files:**
- Create: `fixes\Update.Apps.ps1`, `tests\unit\Fix.Update.Apps.Tests.ps1`

**Interfaces:**
- Consumes:
  - From Task 4: `Test-RunningAsSystem`, `Find-WinGetExe`, `Get-WinGetClientModulePath`, `Get-WinGetUpgradable`, `Repair-WinGet`, `Invoke-WinGetAppRound`, `Read-AppsState`, `Test-WinGetAppsDone`.
  - From Task 2: the `Declined` step result.
  - Context keys: `TestInternet`, `Confirm`, `SessionDirectory`, `GetTool`, `ToolCatalogPath`.
- Produces the fix `Update.Apps`:
  - Settings: `Area = 'Software updates'`, `Risk = 'Low'`, `NeedsNet = $true`, `MayReboot = $true`, `MaxMinutes = 120`. It has no Triggers and no Snapshot.
  - Steps (Task 6 uses these names as labor keys):
    1. `Repair winget` (`When` = winget does not run)
    2. `Choose and update apps` (`When` = winget runs)
  - Precheck: skip as SYSTEM, with the customer note `App updates need a signed-in user and were not installed.`
  - Verify: every approved app is no longer upgradable (`Test-WinGetAppsDone`).

- [ ] **Step 1: Write the failing tests**

`tests\unit\Fix.Update.Apps.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\WinGet.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Update.Apps.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    $script:exe = [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320' }
    $script:psd1 = 'C:\s\modules\Microsoft.WinGet.Client\Microsoft.WinGet.Client.psd1'
}

Describe 'Update.Apps definition' {
    It 'is an online, restart-capable software update fix with two steps and no step-level prompt' {
        $script:fix.Area | Should -Be 'Software updates'
        $script:fix.NeedsNet | Should -BeTrue
        $script:fix.MayReboot | Should -BeTrue
        @($script:fix.Steps | ForEach-Object { $_.Name }) | Should -Be @('Repair winget', 'Choose and update apps')
        @($script:fix.Steps | Where-Object { $_.ContainsKey('Confirm') -and $_.Confirm }).Count | Should -Be 0
        $script:fix.ContainsKey('Snapshot') | Should -BeFalse
    }
}

Describe 'Update.Apps checks are read-only' {
    BeforeEach {
        Mock Invoke-Tool { throw 'no external command in a check' }
        Mock Repair-WinGet { throw 'write: repair' }
        Mock Invoke-WinGetAppRound { throw 'write: update round' }
        Mock Update-WinGetApp { throw 'write: update' }
        Mock Add-AppxPackage { throw 'write: Add-AppxPackage' }
        Mock Test-RunningAsSystem { $false }
        Mock Find-WinGetExe { $script:exe }
        Mock Get-WinGetClientModulePath { $script:psd1 }
        $script:ctx = @{ SessionDirectory = (New-Dir); TestInternet = { $true }; GetTool = { param($Id) throw 'mocked away' }; ToolCatalogPath = 'c.json' }
    }
    Context 'Detect' {
        It 'applies as SYSTEM so the precheck can skip with the reason' {
            Mock Test-RunningAsSystem { $true }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'SYSTEM'
        }
        It 'applies offline without checking' {
            $script:ctx.TestInternet = { $false }
            (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
            Should -Invoke Find-WinGetExe -Times 0
        }
        It 'applies when winget is missing, so it is repaired first' {
            Mock Find-WinGetExe { $null }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'repaired first'
        }
        It 'does not apply when no app has an update' {
            Mock Get-WinGetUpgradable { @() }
            (& $script:fix.Detect $script:ctx).Applies | Should -BeFalse
        }
        It 'lists the apps with updates' {
            Mock Get-WinGetUpgradable { @([pscustomobject]@{ Id = 'Git.Git'; Name = 'Git'; InstalledVersion = '2.40.0'; AvailableVersion = '2.47.1'; Source = 'winget' }) }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match '1 app update\(s\) available: Git'
            Should -Invoke Get-WinGetUpgradable -ParameterFilter { $ModulePath -eq $script:psd1 }
        }
        It 'still applies, with the reason, when the apps cannot be listed' {
            Mock Get-WinGetClientModulePath { throw 'The Microsoft.WinGet.Client module is not available: offline' }
            $d = & $script:fix.Detect $script:ctx
            $d.Applies | Should -BeTrue
            $d.Why | Should -Match 'could not be listed'
        }
        It 'applies without listing when the context has no tool access' {
            $script:ctx.Remove('GetTool')
            (& $script:fix.Detect $script:ctx).Applies | Should -BeTrue
            Should -Invoke Get-WinGetClientModulePath -Times 0
        }
    }
    Context 'Precheck' {
        It 'skips as SYSTEM with a customer-safe note' {
            Mock Test-RunningAsSystem { $true }
            $p = & $script:fix.Precheck $script:ctx
            $p.Ok | Should -BeFalse
            $p.Reason | Should -Match 'SYSTEM'
            $p.Report | Should -Be 'App updates need a signed-in user and were not installed.'
        }
        It 'passes in the user session' {
            (& $script:fix.Precheck $script:ctx).Ok | Should -BeTrue
        }
    }
    Context 'Verify' {
        It 'fails before the apps were reviewed, without listing' {
            Mock Test-WinGetAppsDone { throw 'must not list' }
            $v = & $script:fix.Verify $script:ctx
            $v.Passed | Should -BeFalse
            $v.Detail | Should -Match 'not been reviewed'
        }
        It 'checks the approved apps with the cached module' {
            $s = Read-AppsState -SessionDirectory $script:ctx.SessionDirectory
            $s.asked = $true
            Save-AppsState -SessionDirectory $script:ctx.SessionDirectory -State $s
            Mock Test-WinGetAppsDone { @{ Passed = $true; Detail = 'Updated 1 of 1 chosen app(s).'; Report = '' } }
            (& $script:fix.Verify $script:ctx).Passed | Should -BeTrue
            Should -Invoke Test-WinGetAppsDone -ParameterFilter { $ModulePath -eq $script:psd1 -and $SessionDirectory -eq $script:ctx.SessionDirectory }
        }
        It 'fails offline' {
            $s = Read-AppsState -SessionDirectory $script:ctx.SessionDirectory
            $s.asked = $true
            Save-AppsState -SessionDirectory $script:ctx.SessionDirectory -State $s
            $script:ctx.TestInternet = { $false }
            Mock Test-WinGetAppsDone { throw 'must not list offline' }
            (& $script:fix.Verify $script:ctx).Passed | Should -BeFalse
        }
    }
}

Describe 'Update.Apps steps' {
    BeforeEach {
        $script:ctx = @{ SessionDirectory = (New-Dir); TestInternet = { $true }; GetTool = { param($Id) $null }; ToolCatalogPath = 'C:\kit\engine\tool-catalog.json'; Confirm = { param($m) $false } }
        Mock Get-WinGetClientModulePath { $script:psd1 }
    }
    It 'repairs winget only when it does not run' {
        Mock Find-WinGetExe { $null }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeTrue
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeFalse
        Mock Find-WinGetExe { $script:exe }
        (& $script:fix.Steps[0].When $script:ctx) | Should -BeFalse
        (& $script:fix.Steps[1].When $script:ctx) | Should -BeTrue
    }
    It 'repairs with the verified cached tools' {
        Mock Repair-WinGet { [pscustomobject]@{ Path = 'C:\w\winget.exe'; Version = 'v1.30.320'; Method = 'App Installer package' } }
        & $script:fix.Steps[0].Run $script:ctx | Out-Null
        Should -Invoke Repair-WinGet -Times 1 -ParameterFilter { $SessionDirectory -eq $script:ctx.SessionDirectory -and $CatalogPath -eq 'C:\kit\engine\tool-catalog.json' -and $null -ne $GetTool }
    }
    It 'fails the repair step with the reasons when winget cannot be repaired' {
        Mock Repair-WinGet { throw 'winget could not be repaired. Repair-WinGetPackageManager: no internet App Installer: not cached' }
        { & $script:fix.Steps[0].Run $script:ctx } | Should -Throw '*could not be repaired*'
    }
    It 'updates the apps through the per-app round with the technician prompt' {
        Mock Find-WinGetExe { $script:exe }
        Mock Invoke-WinGetAppRound { @{ NeedsReboot = $true; Updated = 1 } }
        $out = & $script:fix.Steps[1].Run $script:ctx
        $out.NeedsReboot | Should -BeTrue
        Should -Invoke Invoke-WinGetAppRound -Times 1 -ParameterFilter { $Exe -eq 'C:\w\winget.exe' -and $ModulePath -eq $script:psd1 -and $SessionDirectory -eq $script:ctx.SessionDirectory -and $null -ne $Confirm }
    }
    It 'passes a Declined round on to the engine' {
        Mock Find-WinGetExe { $script:exe }
        Mock Invoke-WinGetAppRound { @{ Declined = $true; Detail = 'No app was chosen for update.' } }
        (& $script:fix.Steps[1].Run $script:ctx).Declined | Should -BeTrue
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.Update.Apps.Tests.ps1`
Expected: FAIL (the fix file is not found).

- [ ] **Step 3: Implement**

`fixes\Update.Apps.ps1`:

```powershell
@{
    Id = 'Update.Apps'
    Title = 'Update installed apps'
    Summary = 'Updated the chosen apps to their latest versions.'
    Area = 'Software updates'
    Risk = 'Low'
    NeedsNet = $true
    MayReboot = $true
    MaxMinutes = 120
    Detect = { param($Ctx)
        # Not 'no problem found' as SYSTEM: the Precheck skips the fix with the reason.
        if (Test-RunningAsSystem) { return @{ Applies = $true; Why = 'Running as SYSTEM; app updates need the signed-in user.' } }
        if (-not (& $Ctx.TestInternet)) { return @{ Applies = $true; Why = 'Cannot check app updates without internet.' } }
        if (-not (Find-WinGetExe)) { return @{ Applies = $true; Why = 'winget is missing or does not run; it is repaired first.' } }
        if (-not ($Ctx -is [hashtable] -and $Ctx['GetTool'] -is [scriptblock] -and $Ctx['SessionDirectory'])) {
            return @{ Applies = $true; Why = 'App updates are listed when the fix runs.' }
        }
        $list = @()
        try {
            $psd1 = Get-WinGetClientModulePath -GetTool $Ctx['GetTool'] -Destination (Join-Path ([string]$Ctx['SessionDirectory']) 'modules')
            $list = @(Get-WinGetUpgradable -ModulePath $psd1)
        } catch {
            return @{ Applies = $true; Why = "App updates could not be listed yet: $($_.Exception.Message)" }
        }
        if ($list.Count -eq 0) { return @{ Applies = $false; Why = 'All apps are up to date.' } }
        $names = @($list | Select-Object -First 8 | ForEach-Object { $_.Name }) -join '; '
        @{ Applies = $true; Why = "$($list.Count) app update(s) available: $names" }
    }
    Precheck = { param($Ctx)
        if (Test-RunningAsSystem) {
            return @{ Ok = $false; Reason = 'Running as SYSTEM: winget needs the signed-in user. Run the kit from the customer''s signed-in session.'; Report = 'App updates need a signed-in user and were not installed.' }
        }
        @{ Ok = $true; Reason = '' }
    }
    Steps = @(
        @{
            Name = 'Repair winget'
            When = { param($Ctx) $null -eq (Find-WinGetExe) }
            Run = { param($Ctx)
                $null = Repair-WinGet -GetTool $Ctx.GetTool -SessionDirectory $Ctx.SessionDirectory -CatalogPath $Ctx.ToolCatalogPath
            }
        },
        @{
            Name = 'Choose and update apps'
            When = { param($Ctx) $null -ne (Find-WinGetExe) }
            Run = { param($Ctx)
                $exe = Find-WinGetExe
                if (-not $exe) { throw 'winget does not run on this PC.' }
                $psd1 = Get-WinGetClientModulePath -GetTool $Ctx.GetTool -Destination (Join-Path $Ctx.SessionDirectory 'modules')
                # The technician ticks each app here; under -Yes Confirm returns false, so the round comes back Declined.
                Invoke-WinGetAppRound -Exe ([string]$exe.Path) -ModulePath $psd1 -SessionDirectory $Ctx.SessionDirectory -Confirm $Ctx.Confirm
            }
        }
    )
    Verify = { param($Ctx)
        $s = Read-AppsState -SessionDirectory $Ctx.SessionDirectory
        if (-not $s.asked) { return @{ Passed = $false; Detail = 'App updates have not been reviewed yet.' } }
        if (-not (& $Ctx.TestInternet)) { return @{ Passed = $false; Detail = 'No internet connection; app updates could not be checked.' } }
        $psd1 = Get-WinGetClientModulePath -GetTool $Ctx.GetTool -Destination (Join-Path $Ctx.SessionDirectory 'modules')
        Test-WinGetAppsDone -ModulePath $psd1 -SessionDirectory $Ctx.SessionDirectory
    }
}
```

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command.
Expected: all PASS.
Then run `sed -i 's/\r$//' fixes/Update.Apps.ps1 tests/unit/Fix.Update.Apps.Tests.ps1` and the ASCII check.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add fixes/Update.Apps.ps1 tests/unit/Fix.Update.Apps.Tests.ps1
git commit -m "feat(fixes): Update.Apps updates the apps the technician ticks, repairing winget first"
```

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 6: Catalog entries, labor, console wiring and ordering

**Files:**
- Modify:
  - `engine\tool-catalog.json`: add two entries.
  - `labor-times.json`: add two fix blocks.
  - `RepairKit-Console.ps1`: the module import list, and the selection-time `$detectContext`.
  - `fixes\Update.Windows.ps1` and `fixes\Update.Drivers.ps1`: add `DependsOn`.
- Create: `tests\unit\Wiring.RepairAndApps.Tests.ps1`

**Interfaces:**
- Consumes:
  - The step names from Tasks 3 and 5.
  - The tool ids `ms.winget-client` and `ms.appinstaller` used in Task 4.
  - `Read-ToolCatalog`, `Get-FixLibrary`, `Resolve-FixPlan`, `Get-RecommendedFixIds`.
- Produces: a kit where both fixes are selectable, recommended (`WU.Repair`), ordered before the update fixes, and have their tools in `-RefreshCache`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\Wiring.RepairAndApps.Tests.ps1`:

```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ToolCache.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    $script:root = Join-Path $PSScriptRoot '..\..'
    $script:lib = @(Get-FixLibrary -Path (Join-Path $script:root 'fixes'))
}

Describe 'Tool catalog entries for Update.Apps' {
    BeforeAll { $script:cat = Read-ToolCatalog -Path (Join-Path $script:root 'engine\tool-catalog.json') }
    It 'pins the Microsoft.WinGet.Client package by SHA-256' {
        $e = Get-ToolEntry -Catalog $script:cat -Id 'ms.winget-client'
        $e.url | Should -Be 'https://www.powershellgallery.com/api/v2/package/Microsoft.WinGet.Client/1.30.320'
        $e.verify.type | Should -Be 'sha256'
        $e.verify.sha256 | Should -Be '6cffac6e5ddc61d10512e9b03235df2578825327b92a76d9b24ddf43ab33e8d9'
        $e.version | Should -Be '1.30.320'
        @($e.hosts) | Should -Contain 'www.powershellgallery.com'
    }
    It 'takes App Installer from Microsoft, signed by Microsoft Corporation' {
        $e = Get-ToolEntry -Catalog $script:cat -Id 'ms.appinstaller'
        $e.url | Should -Be 'https://aka.ms/getwinget'
        $e.verify.type | Should -Be 'authenticode'
        $e.verify.publisher | Should -Be 'Microsoft Corporation'
        $e.fileName | Should -Be 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle'
        foreach ($h in 'aka.ms', 'github.com', 'release-assets.githubusercontent.com') { @($e.hosts) | Should -Contain $h }
    }
}

Describe 'Labor minutes' {
    It 'has minutes for every step of the new fixes' {
        $l = Get-Content -LiteralPath (Join-Path $script:root 'labor-times.json') -Raw | ConvertFrom-Json
        foreach ($id in 'WU.Repair', 'Update.Apps') {
            $f = $script:lib | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            foreach ($s in @($f.Steps)) { $l.fixes.$id.($s.Name) | Should -BeGreaterThan 0 }
        }
    }
}

Describe 'Plan order and recommendations' {
    It 'runs WU.Repair before the update fixes when they are selected together' {
        $ids = @((Resolve-FixPlan -Library $script:lib -SelectedIds 'Update.Windows', 'Update.Drivers', 'WU.Repair') | ForEach-Object { $_.Id })
        $ids[0] | Should -Be 'WU.Repair'
        $ids.Count | Should -Be 3
    }
    It 'does not add WU.Repair when it was not selected' {
        @((Resolve-FixPlan -Library $script:lib -SelectedIds 'Update.Windows') | ForEach-Object { $_.Id }) | Should -Be @('Update.Windows')
    }
    It 'recommends WU.Repair from the analyzer findings' {
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('wu-KB5034441')) | Should -Contain 'WU.Repair'
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('dism-corrupt')) | Should -Contain 'WU.Repair'
    }
}

Describe 'Console wiring' {
    BeforeAll { $script:c = Get-Content -LiteralPath (Join-Path $script:root 'RepairKit-Console.ps1') -Raw }
    It 'imports the new modules' {
        $script:c | Should -Match "'WindowsRepair'"
        $script:c | Should -Match "'WinGet'"
    }
    It 'gives Detect the findings, the tools folder and tool access during selection' {
        $m = [regex]::Match($script:c, '(?s)\$detectContext = @\{(.*?)\n        \}')
        $m.Success | Should -BeTrue
        $m.Groups[1].Value | Should -Match 'Findings = \$findings'
        $m.Groups[1].Value | Should -Match 'ToolsDir = '
        $m.Groups[1].Value | Should -Match 'ToolCatalogPath = \$toolCatalog'
        $m.Groups[1].Value | Should -Match 'GetTool = \{ param\(\$Id\) Get-KitTool'
    }
}
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Wiring.RepairAndApps.Tests.ps1`
Expected: FAIL (unknown tool `ms.winget-client`, missing labor keys, wrong plan order, console patterns not found).

- [ ] **Step 3: Implement**

`engine\tool-catalog.json`: append these two objects to the `tools` array, after `lenovo.lsuclient`. Keep the file LF and ASCII.

```json
    {
      "id": "ms.appinstaller",
      "title": "App Installer (winget) for Windows",
      "url": "https://aka.ms/getwinget",
      "fileName": "Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle",
      "hosts": [ "aka.ms", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com" ],
      "verify": { "type": "authenticode", "publisher": "Microsoft Corporation" },
      "version": null,
      "maxAgeHours": 168
    },
    {
      "id": "ms.winget-client",
      "title": "Microsoft.WinGet.Client PowerShell module",
      "url": "https://www.powershellgallery.com/api/v2/package/Microsoft.WinGet.Client/1.30.320",
      "fileName": "microsoft.winget.client.1.30.320.nupkg",
      "hosts": [ "www.powershellgallery.com", "cdn.powershellgallery.com" ],
      "verify": { "type": "sha256", "sha256": "6cffac6e5ddc61d10512e9b03235df2578825327b92a76d9b24ddf43ab33e8d9" },
      "version": "1.30.320",
      "maxAgeHours": 168
    }
```

(Remember the comma after the closing `}` of the `lenovo.lsuclient` entry.)

Re-verify the pin with the publisher helper. This needs internet, and it writes to a temporary copy, so the real catalog keeps its order:

```powershell
Copy-Item engine\tool-catalog.json $env:TEMP\rk-catalog-check.json
powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Add-ToolCatalogEntry.ps1 -Id ms.winget-client -Title 'Microsoft.WinGet.Client PowerShell module' -Url 'https://www.powershellgallery.com/api/v2/package/Microsoft.WinGet.Client/1.30.320' -FileName microsoft.winget.client.1.30.320.nupkg -Hosts www.powershellgallery.com,cdn.powershellgallery.com -PinSha256 -Version 1.30.320 -MaxAgeHours 168 -CatalogPath $env:TEMP\rk-catalog-check.json
```

Expected output includes `SHA-256: 6cffac6e5ddc61d10512e9b03235df2578825327b92a76d9b24ddf43ab33e8d9`.
- If the hash differs, stop and report it. The Gallery never changes a published version, so a different hash means the download is not genuine.
- If there is no internet, say so in the task report and continue. The hash was verified on 2026-12-18 against the Gallery's published SHA-512 (Ruling 24).

`labor-times.json`: under `fixes`, after `"AV.Scan"`, add:

```json
    "WU.Repair": {
      "Reset Windows Update components": 20,
      "Repair the component store online": 30,
      "Repair the component store from installation media": 30,
      "Reinstall Windows through Windows Update": 30,
      "In-place repair upgrade from installation media": 60
    },
    "Update.Apps": {
      "Repair winget": 15,
      "Choose and update apps": 20
    }
```

(Add the comma after the closing `}` of `"AV.Scan"`.)

`RepairKit-Console.ps1`:
- Change the import loop list to:

```powershell
foreach ($m in 'Common', 'Snapshot', 'Session', 'FixLibrary', 'FixRunner', 'Safety', 'CustomerReport', 'ToolCache', 'WindowsUpdate', 'Defender', 'WindowsRepair', 'WinGet') {
```

- Replace the `$detectContext` hashtable in the "Choose fixes" block with:

```powershell
        $detectContext = @{
            TestInternet = { Test-Internet }
            Mode = 'Repair'
            IncludeFeatureUpdates = $false
            SessionDirectory = $session.Directory
            Findings = $findings
            ToolsDir = (Join-Path $here 'tools')
            ToolCatalogPath = $toolCatalog
            GetTool = { param($Id) Get-KitTool -Id $Id -CacheRoot $CacheRoot -CatalogPath $toolCatalog -Offline:(-not (Test-Internet)) }
        }
```

`fixes\Update.Windows.ps1` and `fixes\Update.Drivers.ps1`: add this line right after the `MaxMinutes = ...` line in each:

```powershell
    DependsOn = @('WU.Repair')
```

Some existing tests hard-code the set of shipped fixes or catalog tools. Search them with `Select-String -Path tests\unit\*.ps1 -Pattern 'lenovo.lsuclient','AV.Scan'`. Update any assertion that lists every shipped fix or tool, so it includes the new ones. Do not loosen other assertions.

- [ ] **Step 4: Run the tests and confirm they pass**

Run the Step 2 command, then `tests\unit\Fix.Update.Windows.Tests.ps1`, `tests\unit\Fix.Update.Drivers.Tests.ps1`, `tests\unit\ToolCache.Catalog.Tests.ps1` and `tests\unit\Console.Tests.ps1`.
Expected: all PASS.
Then run `sed -i 's/\r$//'` on every changed file, and the ASCII check.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add engine/tool-catalog.json labor-times.json RepairKit-Console.ps1 fixes/Update.Windows.ps1 fixes/Update.Drivers.ps1 tests/unit/Wiring.RepairAndApps.Tests.ps1
git commit -m "feat(kit): wire WU.Repair and Update.Apps (tool catalog, labor, console context, ordering)"
```

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS. The KitUpdate tests now see the committed new files.

---

## After the plan (not tasks for subagents)

Real-PC checks, each approved by the shop owner first, on a test PC or VM, never a customer PC:
- **`WU.Repair` rungs 1-2:** run them on a VM, and confirm that the `.bak-<stamp>` folders appear and Windows Update searches afterwards.
- **ISO checks:** mount a real Windows 11 ISO with `Mount-RepairIso`. Confirm that `Get-WindowsImage -Index` exposes `EditionId`, `Architecture`, `Languages` and `Version` as `Test-RepairImage` reads them. A 4-part `Version`, or a 3-part one plus `SPBuild`, are both handled.
- **Setup exit code:** run the in-place repair upgrade once on a VM, and record `setup.exe`'s exit code after a successful downlevel phase with `/noreboot`. If it is not 0 or 3010, add it to `Invoke-RepairUpgrade` (Ruling 14).
- **Reinstall rung:** check it on a 24H2 VM, and that the resume task fires after Settings restarts.
- **`Update.Apps`:**
  - run on a PC with a few outdated apps;
  - check `winget pin list` output in a redirected (no console) process, for truncated long ids (Ruling 20);
  - run `Repair-WinGetPackageManager -Force -Latest` through the worker;
  - check `Add-AppxPackage` of the cached msixbundle on a PC with App Installer removed.
- **Existing sticks** keep their `config\labor-times.json`. The console merges the kit's own labor entries for fixes the shop table lacks, so the new steps get kit minutes.
- **Tool cache size:** `RepairKit.cmd -RefreshCache` now downloads the App Installer bundle (about 217 MB) and the module (about 22 MB).

## Self-review

- **Spec coverage:**
  - Base-spec `WU.Repair`: reset, DISM online, DISM with the ISO (with the ISO checks and the CBS rule), and the guided in-place upgrade with confirmation, BitLocker confirmation, AC power and 20 GB. Tasks 1 and 3.
  - Spec C's new reinstall rung, skipped where unsupported. Tasks 1 and 3.
  - Verify = CBS/DISM clean plus the update search. Task 3.
  - Preconditions including no pending reboot (Ruling 3) and DiskHeavy. Task 3.
  - `Update.Apps`: signed-in user, find and repair winget (module, then App Installer, then report), per-app ticking, silent separate updates, pins and running exclusions, Store apps, and Verify. Tasks 4 and 5.
  - B.2 catalog entries, B.4 (Ruling 25), labor, console, and the analyzer triggers. Tasks 3 and 6.
- **Placeholder scan:** every code step has complete code. The sha256 is real and verified (Ruling 24). Task 6 re-checks it with the helper rather than leaving a blank.
- **Type consistency:** these names are used identically across tasks:
  - step names, between Tasks 3/5 and the labor keys in Task 6;
  - tool ids `ms.winget-client` and `ms.appinstaller`, in Tasks 4 and 6;
  - the media fields `Found`/`Path`/`ImageRelative`/`Index`/`ImageVersion`/`Reasons`/`Needed`, in Tasks 1 and 3;
  - the state keys `asked`/`approved`/`titles`/`results`/`excluded`/`notes`, in Tasks 4 and 5;
  - the `Declined` contract, in Tasks 2, 3 and 4.
