# RepairKit Plan 7: Remote-Access and Scam Check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Find remote-control software and other tech-support-scam leftovers on the PC in front of the technician, show them with evidence at session start, and offer two fixes:
- `Security.RemoteAccess` removes each remote tool the technician ticks, one at a time. Installed tools are stopped and uninstalled silently. Portable copies are moved to quarantine.
- `Security.ScamCheck` undoes specific scam changes the technician ticks, each one separately:
  - disable a recently added administrator;
  - turn off Remote Desktop or Remote Assistance;
  - remove a proxy, a hosts-file redirect or a firewall opening;
  - quarantine a fake-support file.

  Everything else is report-only.

The customer report gets a "Remote access check" section with the plain scam warning from spec E.

**Architecture:**
- `engine\remote-tools.json` is the signed catalog: one entry per tool, plus a known-good signer list and well-known ports.
- `engine\RemoteAccess.psm1` holds the catalog reader and validator, plus small, mockable read-only source functions:
  - uninstall entries;
  - services;
  - processes;
  - scheduled tasks;
  - startup entries;
  - portable candidates;
  - file facts.

  It also holds the matcher, the per-tool summary, and the removal round with its session state.
- `engine\ScamSigns.psm1` holds one function per section C rule. Each emits sign records with evidence. It also holds the session-start scan (`Invoke-ScamScan`: JSON + technician text + banner), the ScamCheck action round and its Verify.
- The two fixes are thin fix files that call these modules.
- `CustomerReport.psm1` reads the session's `scam-scan.json`, `remote-access.json` and `scam-check.json` directly, so the section appears even when a fix was declined or the run was unattended.
- `Get-ArpEntry` moves from `WinGet.psm1` to `Common.psm1` and learns `-AllUsers`, so there is one uninstall-entry reader.

**Tech Stack:**
- Windows PowerShell 5.1;
- CIM (`Win32_Service`, `Win32_EncryptableVolume` status only);
- `Get-AuthenticodeSignature` and `System.Diagnostics.FileVersionInfo`;
- the ScheduledTasks, NetSecurity and LocalAccounts modules;
- Pester 5.9.2 (repo-local).

**Spec:**
- `docs/superpowers/specs/2026-12-18-repairkit-scam-check-design.md` (binding: sections A-G).
- Base spec `docs/superpowers/specs/2026-12-16-repairkit-design.md`:
  - the fix file format;
  - the never-do list;
  - the customer report rules;
  - `actions.jsonl` as the technician log.

## Global Constraints

- **PowerShell:** Must run on Windows PowerShell 5.1.
  - Do not use `?:`, `??`, `?.` or `&&`/`||` in scripts.
  - Modules start with `Set-StrictMode -Version 2.0`.
  - Read optional properties null-safely: `$o.PSObject.Properties['X']`, or `ContainsKey` on hashtables.
  - Never name a variable `$args`, because it is automatic.
- **Files:** Source files are ASCII-only with LF line endings. `RepairKit.cmd` is CRLF and is not touched here.
  - The Write/Edit tools may save CRLF. Convert with `sed -i 's/\r$//' <file>`.
  - Check with `LC_ALL=C grep -c '[^[:print:][:space:]]' <file>`, which should print 0.
  - The catalog JSON is ASCII too.
- **Tests:**
  - Pester 5.9.2. Run one file per run from the repo root: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\X.Tests.ps1`.
  - Never name a test helper function `R`, because the alias `r` shadows it.
  - Fix scriptblocks run in the caller's scope, so fix tests mock module functions without `-ModuleName`.
  - Calls made inside a module are mocked with `-ModuleName <Module>`.
  - Tests never touch real accounts, services, processes, the registry, the firewall, the hosts file, the network, or files outside `TestDrive`. Every source function is mocked.
  - Writing commands are mocked to throw where a test proves they are not called.
- **Lint:** `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path a,b` must pass for every changed `.ps1`/`.psm1`.
- **Read-only checks:** Detect, Precheck, Verify, `Invoke-ScamScan` and every `Get-Ra*`/`Get-Scam*` function never change the PC.
  - Writing the kit's own files is not a PC change. These are `<session>\scam-scan.json`, `scam-check.md`, `remote-access.json` and `scam-check.json`.
- **Never-do list:**
  - Never delete user files. Portable tools and fake-support files are moved to `<session>\quarantine\` with a manifest.
  - Never delete accounts; disable only, and only when ticked.
  - Never uninstall software the technician did not tick individually.
  - Never offer a trusted (Kaseya) tool for removal.
  - Never read, export or change BitLocker keys. Reading `ProtectionStatus` and event times is allowed.
  - Never disable the antivirus or the firewall. Only specific inbound rules for a flagged tool are removed, when ticked.
  - Never reboot by itself. A step returns `@{ NeedsReboot = $true }` and the engine handles the restart.
  - Never install or run a remote-access tool, in code or in tests.
- **Customer report wording:** `Report` strings and every customer text never mention:
  - automation, scripts or `RepairKit`;
  - run times;
  - file paths.

  Technician detail goes in `Detail`/`Why`/`Evidence`.
- **External commands:** only through `Invoke-Tool` (timeout, exit code, UTF-16 NUL strip). Every wait is bounded.
- **KitUpdate tests:** they build releases from `git ls-files`, so new files must be committed before the full suite passes. Run the full suite after each task's commit.
- **Commits:** conventional messages, ending with a blank line and `Co-Authored-By: <your model name> <noreply@anthropic.com>`. This plan was written by Claude Opus 5.5, which uses `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **Privacy:** no personal data (names, emails) in any URL, header or file. Tests use made-up SIDs, paths and names.

## Rulings made while planning

Each ruling has the form: what was decided, why, and the cost if it is wrong.

### Research conclusions (catalog facts)

- **Ruling 1: the catalog's identifiers come from LOLRMM, with attribution.**
  - LOLRMM is Apache-2.0 (https://raw.githubusercontent.com/magicsword-io/LOLRMM/main/LICENSE). Facts and data may be reused with attribution and a note that they were changed. The catalog's `source` field says so.
  - Per-tool YAML: `https://github.com/magicsword-io/LOLRMM/blob/main/yaml/<tool>.yaml`. The file names used are:

    | Tool | LOLRMM file |
    | --- | --- |
    | AnyDesk | `anydesk.yaml` |
    | TeamViewer | `teamviewer.yaml` |
    | UltraViewer | `ultraviewer.yaml` |
    | ScreenConnect | `screenconnect.yaml` |
    | Supremo | `supremo.yaml` |
    | RustDesk | `rustdesk.yaml` |
    | LogMeIn | `logmein.yaml` |
    | LogMeIn Rescue | `logmein_rescue.yaml` |
    | GoTo Resolve / GoToAssist | `gotoassist_(goto_resolve).yaml`, `gotoassist.yaml` |
    | Splashtop | `splashtop.yaml` |
    | AeroAdmin | `aeroadmin.yaml` |
    | Ammyy Admin | `ammyyadmin.yml` |
    | RemotePC | `remotepc.yaml` |
    | Zoho Assist | `zohoassist.yaml` |
    | DWService | `dw_service.yaml` |
    | HopToDesk | `hoptodesk.yaml` |
    | Iperius Remote | `iperius_remote.yaml` |
    | ISL Light | `isl_light.yaml` |
    | NinjaOne | `ninjaone_(formerly_ninjarmm).yaml`, `ninjarmm.yaml` |
    | Atera | `atera.yaml` |
    | Action1 | `action1.yaml` |
    | Chrome Remote Desktop | `chrome_remote_desktop.yaml` |
    | RealVNC | `realvnc.yaml` |
    | TightVNC | `tightvnc.yaml` |
    | UltraVNC | `ultravnc.yaml` |
    | TigerVNC | `tigervnc.yaml` |
    | Remote Utilities | `remote_utilities.yaml` |
    | NetSupport Manager | `netsupport_manager.yaml` |
    | Radmin | `radmin.yaml` |
    | Kaseya | `kaseya.yaml` |
  - Cost if wrong: a wrong identifier is a missed or false flag. Every flag is "check this", and every removal is ticked.
- **Ruling 2: signer names (Authenticode subject O, else CN), as LOLRMM lists them:**

  | Tool | Signer |
  | --- | --- |
  | AnyDesk | `AnyDesk Software GmbH` |
  | TeamViewer | `TeamViewer Germany GmbH`, `TeamViewer GmbH` |
  | UltraViewer | `DUC FABULOUS CO.,LTD` |
  | ScreenConnect | `ConnectWise, LLC` |
  | Supremo | `Nanosystems S.r.l.` |
  | Splashtop | `Splashtop Inc.` |
  | AeroAdmin | `Aeroadmin LLC` |
  | DWService | `DWSNET srl` |
  | HopToDesk | `Begonia Holdings LLC` |
  | ISL Light | `ISL Online Ltd.` |
  | NinjaOne | `NinjaOne LLC` |
  | Atera | `Atera Networks Ltd` |
  | Action1 | `Action1 Corporation` |
  | Remote Utilities | `REMOTE UTILITIES PTE. LTD.` |
  | NetSupport | `NetSupport Ltd` (also `NETSUPPORT LTD.`; matching is case-insensitive) |
  | Radmin | `Famatech Corp.` |

  - Cost if wrong: renamed copies of that tool are caught only by product or original file name.
- **Ruling 3: some signers are left out on purpose, because they also sign ordinary software. A renamed copy of these tools is caught by version-info product name or original file name instead.**

  | Signer | Also signs | Left out of |
  | --- | --- | --- |
  | `GoTo Technologies USA, LLC` / `LogMeIn, Inc.` | GoTo Meeting | LogMeIn, Rescue, GoTo |
  | `IDrive, Inc.` | IDrive backup | RemotePC |
  | `ZOHO Corporation Private Limited` | other Zoho apps | Zoho Assist |
  | `ENTER S.R.L.` | Iperius Backup | Iperius Remote |
  | `Google LLC` | Chrome | Chrome Remote Desktop |

  - TightVNC: LOLRMM's signer is a Shenzhen company's certificate, which is almost certainly a repackaged sample, so it is not used.
  - RustDesk: no signer is listed, and RustDesk builds are often unsigned.
  - A test enforces that no tool's signer pattern matches a known-good signer.
  - Cost if wrong: a renamed copy of these tools with a changed product name is missed.
- **Ruling 4: uninstall DisplayNames.**
  - LOLRMM lists Uninstall keys only for AnyDesk, TeamViewer, RustDesk, HopToDesk and Splashtop. Every other DisplayName pattern is inferred from the product name and marked UNVERIFIED in the entry's `notes`.
  - Patterns are `-like` wildcards, case-insensitive, matched against DisplayName. The uninstall Publisher is matched against the tool's signer patterns.
  - Cost if wrong: an installed tool is still caught by its service, process or files.
- **Ruling 5: service names.**
  - Verified from LOLRMM:

    | Tool | Service |
    | --- | --- |
    | AnyDesk | `AnyDesk*` |
    | TeamViewer | `TeamViewer` |
    | ScreenConnect | `ScreenConnect Client (*)` |
    | RustDesk | `RustDesk` |
    | Splashtop | `SplashtopRemoteService`, `Splashtop Software Updater Service` |
    | Ammyy Admin | `Ammyy Admin` |
    | GoTo Resolve | `GoToResolve_*` |
    | Atera | `AteraAgent` |
    | Action1 | `A1Agent` |
  - These are UNVERIFIED: `UltraViewService`, `Supremo*`, `LMIGuardianSvc`, `chromoting`, `vncserver`, `tvnserver`, `uvnc_service`, `RManService`, `RServer3`, `NinjaRMMAgent`, `Client32`, `Kaseya Agent*`.
  - Service patterns are matched against both the service name and its display name.
  - Cost if wrong: that tool is still caught by its process, file and signer.
- **Ruling 6: silent uninstall.**
  - The order is:
    1. an MSI product code in the uninstall string becomes `msiexec.exe /x {code} /qn /norestart`;
    2. otherwise the entry's own `QuietUninstallString`;
    3. otherwise the uninstall string's exe with the catalog's `silentArgs`;
    4. otherwise there is no silent removal, and the technician is told to use Settings > Apps.
  - Catalog `silentArgs`:

    | Tool | `silentArgs` | Source |
    | --- | --- | --- |
    | AnyDesk | `--remove` | vendor: "Uninstalls AnyDesk silently without any prompt or UI", https://support.anydesk.com/docs/command-line-interface-for-windows |
    | UltraViewer | `/VERYSILENT /NORESTART` | Inno Setup standard, https://jrsoftware.org/ishelp/topic_uninstcmdline.htm and https://silentinstallhq.com/ultraviewer-silent-uninstall-powershell/ |
    | RustDesk | `--uninstall` | third party, https://silentinstallhq.com/rustdesk-silent-uninstall-powershell/ |
    | TeamViewer | `/S` | community only: https://community.teamviewer.com/English/discussion/comment/146078/ . TeamViewer staff say uninstall.exe takes no parameters, so `/S` is marked UNVERIFIED. |
  - ScreenConnect and Splashtop are MSI installs. Splashtop documents `msiexec /qn /x {ProductCode}` at https://support-splashtopbusiness.splashtop.com/hc/en-us/articles/360039523631 . ScreenConnect's MSI removal is community-sourced: https://gist.github.com/realslacker/29ce1818cf8bd423281362ddec57deb5 . Both go through rule 1.
  - Supremo has no installer to remove (https://www.supremocontrol.com/how-to-uninstall-supremo/), so it is handled as a portable copy (quarantine).
  - Cost if wrong: the uninstaller fails or shows a window and times out (bounded at 10 minutes). The tool is reported "could not be removed" with the exit code.
- **Ruling 7: Kaseya is the only trusted entry, and trust needs proof.**
  - Kaseya VSA identifiers: processes `AgentMon.exe`, `KaUpdHlp.exe`, `KaUsrTsk.exe`; folders `Program Files (x86)\Kaseya\<id>\` and `ProgramData\Kaseya\` (https://github.com/magicsword-io/LOLRMM/blob/main/yaml/kaseya.yaml). The signer `Kaseya*` and the service/display name `Kaseya Agent*` are UNVERIFIED.
  - A Kaseya hit is trusted when it is an uninstall entry or a service, or a file under Program Files/ProgramData, or a file validly signed by a Kaseya signer.
  - A Kaseya-named file elsewhere (for example `Downloads\AgentMon.exe`, unsigned) becomes a separate, non-trusted tool `kaseya-lookalike`.
  - The validator refuses `trusted: true` for any id not starting with `kaseya`. This is the shop's decision.
  - Cost if wrong: a renamed scam tool cannot hide behind the shop tool's name. If the shop's agent lives somewhere unusual, it is offered for removal, and the technician declines.
- **Ruling 8: CISA AA23-025A shapes detection.** It describes scams that use *portable* AnyDesk and ScreenConnect, and advises auditing for portable RMM executables (https://www.cisa.gov/news-events/cybersecurity-advisories/aa23-025a). So detection reads processes, signers and user-folder files, not only installed programs. Cost if wrong: none; this is extra coverage.
- **Ruling 9: version-info product names are inferred.** Each tool's `products` patterns are its product name with a trailing `*`, and are UNVERIFIED as a set. The original file name from version info is matched against the tool's exe patterns, which catches a renamed copy whose version info still says `AnyDesk.exe`. Cost if wrong: one fewer way to catch a renamed copy; the signer still catches most.
- **Ruling 10: well-known listening ports (report only).**
  - The ports are 5900-5903 (VNC), 4899 (Radmin), 5650 (Remote Utilities), 5405 (NetSupport) and 5938 (TeamViewer), plus 7070 (AnyDesk) and 21115-21119 (RustDesk). They are vendor defaults from general knowledge and UNVERIFIED.
  - An inbound allow rule on one of these ports is shown to the technician and is never removed.
  - Cost if wrong: an extra or missed line for the technician.
- **Ruling 11: the Quick Assist check uses its embedded browser's history file. It is report-only and positive-only.**
  - Quick Assist leaves `%LOCALAPPDATA%\Temp\QuickAssist\EBWebView\Default\History`, and does not clean it up (https://hackuponthegale.github.io/blog/dfir/QuickAssist1 ; also collected by https://kb.binalyze.com/air/features/acquisition/supported-evidence/windows-collections-detail/quick-assist).
  - The kit reads only that file's last-write time in each profile. It does not parse the SQLite file.
  - A write in the last 30 days is reported as "Quick Assist session evidence, last at <time>". The absence of the file is never reported as "not used", because a cleaner can delete it.
  - The package `LocalState` folder is not used: no source shows that it holds session data.
  - Cost if wrong: a launch without a session can show as "evidence", and the technician asks the customer.
- **Ruling 12: the SYSKEY/startup-password check is dropped.**
  - Microsoft removed syskey.exe in Windows 10 1709 and Server 2016 1709, because "it was known to be used by hackers as part of ransomware scams". Systems encrypted with it cannot upgrade to 1709 or later (https://learn.microsoft.com/en-us/troubleshoot/windows-server/identity/syskey-exe-utility-is-no-longer-supported).
  - No Microsoft-documented registry indicator exists. The `Lsa\SecureBoot` value is folklore.
  - Spec C.2 says "where detectable", and it is not detectable here.
  - Cost if wrong: a PC still on Windows 10 1703 or earlier with a SYSKEY lock is not flagged. Such a PC would ask for the startup password at boot anyway, which is visible to the technician.
- **Ruling 13: "BitLocker turned on recently" = protection on now, plus any event in the `Microsoft-Windows-BitLocker/BitLocker Management` log in the last 30 days.**
  - The log channel is documented (https://learn.microsoft.com/en-us/troubleshoot/mem/intune/device-protection/troubleshoot-bitlocker-policies).
  - The meanings of event IDs 768/775/796 could not be verified, so the evidence shows the raw event id and time, and no meaning is hard-coded.
  - Microsoft notes that sometimes nothing is logged (https://techcommunity.microsoft.com/blog/intunecustomersuccess/troubleshooting-bitlocker-policies-from-the-client-side/2223190).
  - Only `Win32_EncryptableVolume.ProtectionStatus` is read; keys and protectors are never read.
  - It is report-only.
  - Cost if wrong: a missed hint or an extra hint. The technician confirms with the customer.
- **Ruling 14: "created in the last 30 days" for administrators comes from Security events 4720 (user created) and 4732 (member added to a local group, here Administrators).**
  - Both are in "Audit User Account Management" / "Audit Security Group Management". Microsoft lists Success auditing as the default for these on client Windows: https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/audit-user-account-management and https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/audit-security-group-management .
  - When the Security log cannot be read, the fallback is an enabled admin with `PasswordLastSet` in the window and no `LastLogon`.
  - Cost if wrong: a scam account created more than 30 days ago, or with auditing off and a sign-in already done, is not flagged.
- **Ruling 15: password hints are not checked.** Windows 10+ keeps them in the SAM (`UserPasswordHint`), which only SYSTEM can read. The kit runs as Administrator and does not escalate to SYSTEM. Cost if wrong: a phone number placed in a hint is missed. The legal-notice check covers the common sign-in-screen trick.

### Design rulings

- **Ruling 16: `Get-ArpEntry` moves to `Common.psm1` and gains `-AllUsers` plus more fields.**
  - The new fields are `Publisher`, `DisplayVersion`, `InstallDate`, `UninstallString`, `QuietUninstallString`, `KeyPath`, `KeyName` and `Scope`.
  - Without the switch it reads the same three roots as before, so `Get-RunningAppIds` behaves the same. `WinGet.psm1` imports Common already, and its tests mock `Get-ArpEntry -ModuleName WinGet`, which still intercepts the call.
  - `-AllUsers` replaces HKCU with every loaded `HKEY_USERS\S-1-5-21-*` hive. Hives of signed-out users are not loaded: `reg load` would lock the profile, and their portable files and services are still scanned.
  - Cost if wrong: a per-user install of a signed-out user is found only through its files.
- **Ruling 17: the session-start scan runs only when a diagnostic scan runs (`-Scan Quick|Full`).**
  - With `-Scan None` (scripted and test runs) it is skipped, so console tests stay independent of the developer's PC.
  - Spec D says "after diagnostics", which this matches.
  - A scan error prints a yellow line and never stops the session.
  - Cost if wrong: a technician who skips diagnostics gets no banner. They can still run `-Fix Security.RemoteAccess`, whose Detect scans live.
- **Ruling 18: the banner is raised by any non-trusted tool or any `Warn` sign. `Info` signs are listed without a banner.**
  - `Info` covers Remote Assistance enabled (the Windows default) and browser policy values with no support-like text.
  - Cost if wrong: a scam that used only Remote Assistance raises no banner. It is still listed, and ScamCheck still offers to turn it off.
- **Ruling 19: both fixes are recommended through finding keys.**
  - The scan adds `scam-remote-<id>` per non-trusted tool and `scam-sign-<rule>` per `Warn` sign to the console's finding keys.
  - The fixes trigger on `^scam-remote-` and `^scam-sign-`.
  - The console puts `Security.*` ids first, so remote tools go before any update fix.
  - `Security.ScamCheck` has `DependsOn = @('Security.RemoteAccess')`, so a firewall rule is reviewed after its tool is gone.
  - Cost if wrong: an ordering detail only.
- **Ruling 20: one Confirm per tool and per action, inside the step `Run`.**
  - This is the same pattern as `Invoke-WinGetAppRound`.
  - Under `-Yes`, the context carries `Unattended = $true`. The round then does not ask at all, and records `not-asked`.
  - The step returns `@{ Declined = $true }`, so the fix ends `Skipped / Not approved by technician.`
  - The customer report shows such tools as "Not removed". "Kept at your request" is only for a technician "no".
  - Cost if wrong: a wording difference on unattended runs.
- **Ruling 21: the "Remote access check" section and its warning are built by `CustomerReport` from the session's state files, not from `ReportNote`.**
  - Why: the section must appear even when the fix was declined, unattended or never selected. `ReportNote` exists only after a Verify.
  - Verify's `Report` carries only follow-ups ("could not be removed ... further service is recommended").
  - Report-only scam signs with customer text are added under Recommendations from `scam-scan.json`.
  - Cost if wrong: the state file formats are a contract between the writer and `CustomerReport`. They are fixed in Task 3 and Task 6, and tested.
- **Ruling 22: per-tool removal order is:**
  1. stop its processes (bounded 10 s);
  2. stop its services (bounded wait), then set them to disabled;
  3. uninstall each entry (bounded 10 minutes each);
  4. quarantine portable files;
  5. re-scan that tool.

  - Disabling first means a failed uninstall leaves the service off. The fix Snapshot covers these services (spec D).
  - Per-tool errors are caught and recorded, so `Run` throws only on an unexpected error. Only then does the engine roll the services back.
  - Cost if wrong: after such a crash, the services are as they were before the fix, which is no worse.
- **Ruling 23: exit codes 0 and 1605 (product already gone) count as success, and 3010 and 1641 as success with a restart.**
  - A restart is returned as `NeedsReboot` once every ticked tool has been handled. The engine then resumes with Verify.
  - Other codes are failures, and the exit code is named in `Detail`.
  - Cost if wrong: a misread exit code. Verify re-scans anyway.
- **Ruling 24: "still present" means uninstall entries, services, running processes and portable files.** A leftover scheduled task or Run entry whose exe is gone is listed in `Detail`, not as a failure. Cost if wrong: harmless leftovers stay; the technician sees them.
- **Ruling 25: quarantine.**
  - The file is moved to `<session>\quarantine\<8 hex>-<name>.quarantine`, so it cannot be double-clicked.
  - The manifest is `<session>\quarantine\manifest.json`: an array of `{ original, quarantined, sha256, size, reason, movedAt }`.
  - A move across volumes is a copy then delete of the original, which is a move, not a deletion.
  - Cost if wrong: the antivirus may also flag the quarantined copy. That is fine.
- **Ruling 26: portable-file scan bounds.**
  - Roots: each profile's Downloads, Desktop and `AppData\Local\Temp`, and the Public Desktop and Downloads.
  - Each root is scanned at the top level plus at most 200 direct subfolders that are not reparse points.
  - Only `*.exe`, at most 300 per folder and 1000 in total, each at most 200 MB.
  - File facts are cached in the module by path + size + last-write time, so repeated scans (Detect, Run, Verify) do not re-check signatures.
  - Cost if wrong: a tool deeper in a folder tree, or past the caps, is caught only when it runs or is installed.
- **Ruling 27: processes, services and tasks under `%SystemRoot%` are matched by name only, without file facts.** Windows binaries are numerous and slow to check. The catalog still names Action1 (`C:\Windows\Action1\`) and Radmin (`SysWOW64\rserver30\`) by exe name. Cost if wrong: a renamed tool hidden in the Windows folder is caught only by its service or uninstall entry.
- **Ruling 28: Startup-folder shortcuts (`.lnk`) are not resolved (that needs COM).** Run-key commands and `.exe` files in Startup folders are matched. Cost if wrong: a tool started only by a shortcut is still caught by its process and file.
- **Ruling 29: Remote Desktop.**
  - RDP enabled = `fDenyTSConnections = 0`. On Home editions (EditionID `Core*`) it is ignored, because Home cannot host RDP.
  - If the policy key forces it on, the sign is report-only: undoing a policy is not a "safe, specific action".
  - Remote Assistance enabled is `Info` (Ruling 18), but turning it off is still offered.
  - Cost if wrong: managed PCs keep their policy.
- **Ruling 30: the hosts entry is commented out, not deleted.** The line becomes `# Disabled <date> (possible scam redirect): <line>`. The file is snapshotted (a `File` snapshot item) and written in the system ANSI code page it was read with. Cost if wrong: none; the entry is inert and visible.
- **Ruling 31: a firewall rule is removed only when its program is a non-trusted catalog tool.**
  - It is ticked on its own, inside ScamCheck.
  - Built-in rules (`Group` starts with `@`) are never offered.
  - The rule's properties are saved first to `<session>\quarantine\firewall-rules.json`.
  - Port-only matches are report-only (Ruling 10).
  - Cost if wrong: the technician re-creates a rule from the saved properties.
- **Ruling 32: admin accounts that are never offered for disabling:**
  - the built-in Administrator (RID 500);
  - the account running the kit;
  - the signed-in interactive user;
  - the last enabled administrator.

  Such an account is still shown, with the reason it was not offered. Cost if wrong: the technician handles it by hand.
- **Ruling 33: recent installs.**
  - They are uninstall entries with `InstallDate` in the last 30 days, non-Windows services whose binary was created in the window, and tasks outside `\Microsoft\` registered in the window.
  - Each is flagged when its exe is unsigned or invalid, or its signer is not on `knownGoodSigners` (from the signed catalog) or the PC maker (`Win32_ComputerSystem.Manufacturer`).
  - Entries already matched as remote tools are skipped.
  - When there is no exe to check, the Publisher is compared instead.
  - They are tech-only, with no customer text: the customer may have installed them.
  - Cost if wrong: noise for the technician, or a missed unknown program.
- **Ruling 34: browser start pages, search defaults and forced extensions are read from policy keys only.**
  - The keys are Chrome and Edge, under HKLM and each loaded user hive.
  - Reading browser profile files is out of scope.
  - The existing evidence package has no browser-policy data, so nothing is reused. The proxy finding in `Analyze-RepairDiagnostics.ps1` reads only the admin's HKCU, so the live check reads every loaded hive and leaves the analyzer as it is.
  - It is report-only. It is `Warn` when the value looks support-like or holds a phone number, otherwise `Info`.
  - Cost if wrong: a hijacked start page set without a policy is missed.
- **Ruling 35: phone numbers are matched with two patterns.**
  - The first is North American style: `(?<!\d)(?:\+?1[\s.\-]?)?\(?[2-9]\d{2}\)?[\s.\-]?\d{3}[\s.\-]?\d{4}(?!\d)`.
  - The second is international numbers that start with `+`.
  - Cost if wrong: other local formats are missed; long order numbers may look like a phone number.
- **Ruling 36: the technician report is `<session>\scam-check.md` plus `actions.jsonl` records.**
  - `scam-check.md` lists every tool and sign with its evidence, at session start.
  - `actions.jsonl` gets `type = 'scam-scan'` and the per-step records.
  - `analysis.md` comes from the evidence package and is not live, so it is not changed.
  - Under `-Yes`, both the customer report and `scam-check.md` still show the findings.
  - Cost if wrong: the technician opens one more file. The console banner shows the same list.
- **Ruling 37: a re-scan after each tool's removal is a full scan, with cached file facts.** This is simpler than a per-tool scanner, and the facts cache keeps it to seconds. Cost if wrong: a few extra seconds per removed tool.
- **Ruling 38: area `Security / scam recovery`, risk `Medium`, for both fixes.** Medium, because uninstalls and account changes cannot all be rolled back by the engine. Cost if wrong: a label.

## File Structure

| File | Responsibility |
| --- | --- |
| `engine\remote-tools.json` (new) | The signed catalog: `schema`, `source`, `knownGoodSigners`, `ports`, `tools[]`. |
| `engine\RemoteAccess.psm1` (new) | Catalog: `Get-RemoteToolCatalogPath`, `Read-RemoteToolCatalog`. Matching: `Test-RaLike`, `Get-RaSignerName`, `Find-RemoteToolMatch`, `Split-RaCommandLine`. Sources: `Get-RaService`, `Get-RaProcess`, `Get-RaScheduledTask`, `Get-RaStartupEntry`, `Get-RaUserProfile`, `Get-RaUserFolder`, `Get-RaPortableCandidate`, `Get-RaFileFacts`, `Get-RaCachedFacts`, `Clear-RaFactsCache`. Detection: `Find-RemoteAccessHit`, `Get-RemoteAccessTool`, `Format-RemoteAccessTool`. Removal: `Read-RemoteAccessState`, `Save-RemoteAccessState`, `Move-ItemToQuarantine`, `ConvertTo-RaArgumentList`, `Get-RaUninstallCommand`, `Stop-RaToolProcess`, `Stop-RaToolService`, `Remove-RemoteTool`, `Invoke-RemoteToolRemoval`, `Test-RemoteToolsRemoved`. |
| `engine\ScamSigns.psm1` (new) | Rules: `Get-ScamRecentAdmin`, `Get-ScamRemoteSetting`, `Get-ScamFirewallRule`, `Get-ScamBitLocker`, `Get-ScamLegalNotice`, `Get-ScamSupportFile`, `Get-ScamBrowserPolicy`, `Get-ScamHostsEntry`, `Get-ScamProxy`, `Get-ScamRecentInstall`, `Get-ScamQuickAssist`. Their sources are the `Get-Scam*Data` functions. Also `Get-ScamSign`, `Invoke-ScamScan`, `Format-ScamBanner`, and ScamCheck: `Get-ScamSnapshotItem`, `Read-ScamCheckState`, `Save-ScamCheckState`, `Get-ScamActionQuestion`, `Disable-ScamHostsLine`, `Get-ScamFirewallRuleDetail`, `Remove-ScamFirewallRule`, `Invoke-ScamAction`, `Invoke-ScamSignAction`, `Test-ScamSignsResolved`. |
| `engine\Common.psm1` (modify) | `Get-ArpEntry` (moved, `-AllUsers`), `Get-LoadedUserSid`, and `Get-ShellFolderValue -Name`. |
| `engine\WinGet.psm1` (modify) | Drop its own `Get-ArpEntry` (now from Common). |
| `fixes\Security.RemoteAccess.ps1`, `fixes\Security.ScamCheck.ps1` (new) | The fixes. |
| `engine\CustomerReport.psm1` (modify) | The "Remote access check" section and report-only scam recommendations. |
| `RepairKit-Console.ps1`, `labor-times.json` (modify) | Imports, session-start scan and banner, finding keys, `Security.*` first, `Unattended`, labor. |
| Tests | `tests\unit\RemoteAccess.Catalog.Tests.ps1`, `RemoteAccess.Detect.Tests.ps1`, `RemoteAccess.Remove.Tests.ps1`, `Fix.Security.RemoteAccess.E2E.Tests.ps1`, `ScamSigns.Tests.ps1`, `ScamSigns.Actions.Tests.ps1`, `Fix.Security.ScamCheck.E2E.Tests.ps1`, `Wiring.ScamCheck.Tests.ps1`; modified `Common.Tests.ps1`, `BuildRelease.Tests.ps1`, `CustomerReport.Tests.ps1`. |

### Session file contracts (written by the engine modules, read by `CustomerReport`)

- `<session>\scam-scan.json`:
  ```
  { at, tools: [ { id, name, trusted, kinds[], installDate, running, signer, evidence[] } ],
    signs: [ { key, rule, category, severity, title, evidence, action, reportText, doneText } ] }
  ```
- `<session>\remote-access.json`:
  ```
  { asked, unattended, tools: { <id>: { name, kinds[], installDate, running, decision, outcome, text } } }
  ```
  - `decision`: `approved` | `declined` | `not-asked`.
  - `outcome`: `Removed` | `Failed` | `Kept` | `NotRemoved`.
- `<session>\scam-check.json`:
  ```
  { asked, unattended, items: { <key>: { rule, title, action, decision, outcome, text, doneText, reportText } } }
  ```
  - `decision`: `approved` | `declined` | `not-asked` | `report`.
  - `outcome`: `Done` | `Failed` | `Kept` | `ReportOnly`.

---

### Task 1: Remote-tool catalog, validator and the shared uninstall-entry reader

**Files:**
- Create: `engine\remote-tools.json`, `engine\RemoteAccess.psm1`, `tests\unit\RemoteAccess.Catalog.Tests.ps1`
- Modify: `engine\Common.psm1` (add `Get-LoadedUserSid`, move in `Get-ArpEntry` with `-AllUsers`, add `-Name` to `Get-ShellFolderValue`, exports)
- Modify: `engine\WinGet.psm1:183-195` (delete `Get-ArpEntry`) and its `Export-ModuleMember` line (drop `Get-ArpEntry`)
- Modify: `tests\unit\Common.Tests.ps1` (append), `tests\unit\BuildRelease.Tests.ps1` (the packaged-files list)

**Interfaces:**
- Consumes: nothing new.
- Produces:
  - **Common.**
    - `Get-LoadedUserSid` emits the `S-1-5-21-*` SIDs loaded under `HKEY_USERS`.
    - `Get-ArpEntry [-AllUsers]` emits `{ DisplayName, InstallLocation, DisplayIcon, Publisher, DisplayVersion, InstallDate, UninstallString, QuietUninstallString, KeyPath, KeyName, Scope }`. `Scope` is `Machine` | `Machine32` | `User` | `User:<sid>`.
    - `Get-ShellFolderValue -Sid <sid> [-Name <value name>]`. The default name is the Downloads GUID, as before.
  - **Catalog.**
    - `Get-RemoteToolCatalogPath` returns the path of `engine\remote-tools.json`.
    - `Read-RemoteToolCatalog [-Path]` returns `{ KnownGoodSigners:string[]; Ports:int[]; Tools:object[] }`. Each tool is `{ Id; Name; Trusted:bool; DisplayNames[]; Signers[]; Products[]; Services[]; Exes[]; SilentArgs:string }`, where `Exes` = processes plus files. It throws `Remote tool catalog is invalid: <reason>`.
  - **Matching.**
    - `Test-RaLike -Value <string> -Patterns <string[]>` returns a bool (case-insensitive `-like`; an empty value is `$false`).
    - `Get-RaSignerName -Subject <cert subject>` returns O=, else CN=, else `''`.
    - `Find-RemoteToolMatch -Catalog [-DisplayName] [-Publisher] [-ServiceName] [-ServiceDisplayName] [-FileName] [-Facts { Signer; Product; OriginalName }]` returns `{ Tool; Matched:string }` or `$null`. The first tool in catalog order wins.
    - `Split-RaCommandLine -CommandLine <string>` returns `{ Exe; Rest }`. `Exe` is env-expanded.

- [ ] **Step 1: Write the failing tests**

`tests\unit\RemoteAccess.Catalog.Tests.ps1`:
```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    function New-CatalogFile {
        param([object[]]$Tools, [int]$Schema = 1)
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        $doc = [ordered]@{ schema = $Schema; knownGoodSigners = @('Microsoft Corporation'); ports = @(5900); tools = $Tools }
        [IO.File]::WriteAllText($p, (ConvertTo-Json -InputObject $doc -Depth 6))
        $p
    }
    function New-ToolDef { param([string]$Id = 'sample-tool', [bool]$Trusted = $false)
        [ordered]@{ id = $Id; name = 'Sample Tool'; trusted = $Trusted; displayNames = @('Sample Tool*'); processes = @('SampleTool.exe') }
    }
}

Describe 'The shipped catalog' {
    It 'covers every tool named in the spec' {
        $ids = @($script:cat.Tools | ForEach-Object { $_.Id })
        foreach ($id in 'anydesk', 'teamviewer', 'ultraviewer', 'screenconnect', 'supremo', 'rustdesk', 'logmein-rescue', 'logmein', 'goto-resolve',
            'splashtop', 'aeroadmin', 'ammyy-admin', 'remotepc', 'zoho-assist', 'dwservice', 'hoptodesk', 'iperius-remote', 'isl-light', 'ninjaone',
            'atera', 'action1', 'chrome-remote-desktop', 'realvnc', 'tightvnc', 'ultravnc', 'tigervnc', 'remote-utilities', 'netsupport', 'radmin', 'kaseya') {
            $ids | Should -Contain $id
        }
    }
    It 'trusts Kaseya only' {
        @($script:cat.Tools | Where-Object { $_.Trusted } | ForEach-Object { $_.Id }) | Should -Be @('kaseya')
        $k = $script:cat.Tools | Where-Object { $_.Id -eq 'kaseya' }
        $k.Exes | Should -Contain 'AgentMon.exe'
    }
    It 'lists LogMeIn Rescue before LogMeIn so the narrower entry wins' {
        $ids = @($script:cat.Tools | ForEach-Object { $_.Id })
        [array]::IndexOf($ids, 'logmein-rescue') | Should -BeLessThan ([array]::IndexOf($ids, 'logmein'))
    }
    It 'never uses a signer pattern that matches a known-good signer' {
        foreach ($t in $script:cat.Tools) {
            foreach ($p in $t.Signers) {
                foreach ($k in @($script:cat.KnownGoodSigners) + 'Microsoft Corporation', 'Google LLC', 'GoTo Technologies USA, LLC', 'IDrive, Inc.') {
                    ($k -like $p) | Should -BeFalse -Because "$($t.Id) signer '$p' vs '$k'"
                }
            }
        }
    }
    It 'carries the documented silent uninstall switches' {
        ($script:cat.Tools | Where-Object { $_.Id -eq 'anydesk' }).SilentArgs | Should -Be '--remove'
        ($script:cat.Tools | Where-Object { $_.Id -eq 'ultraviewer' }).SilentArgs | Should -Be '/VERYSILENT /NORESTART'
        ($script:cat.Tools | Where-Object { $_.Id -eq 'rustdesk' }).SilentArgs | Should -Be '--uninstall'
    }
    It 'has known-good signers and remote-control ports' {
        $script:cat.KnownGoodSigners | Should -Contain 'Microsoft Corporation'
        $script:cat.Ports | Should -Contain 5900
    }
    It 'is pure ASCII' {
        $bytes = [IO.File]::ReadAllBytes((Get-RemoteToolCatalogPath))
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe 'Read-RemoteToolCatalog validation' {
    It 'reads a minimal valid catalog and merges processes and files into Exes' {
        $t = New-ToolDef; $t['files'] = @('SampleTool*.exe')
        $c = Read-RemoteToolCatalog -Path (New-CatalogFile @($t))
        $c.Tools[0].Exes | Should -Be @('SampleTool.exe', 'SampleTool*.exe')
        $c.Tools[0].Signers.Count | Should -Be 0
    }
    It 'rejects <Case>' -ForEach @(
        @{ Case = 'an unknown schema'; Make = { New-CatalogFile @(New-ToolDef) -Schema 2 }; Msg = '*unsupported schema*' }
        @{ Case = 'a duplicate id'; Make = { New-CatalogFile @((New-ToolDef), (New-ToolDef)) }; Msg = '*duplicate id*' }
        @{ Case = 'a trusted tool that is not Kaseya'; Make = { New-CatalogFile @(New-ToolDef -Trusted $true) }; Msg = '*only the shop tool*' }
        @{ Case = 'a pattern that matches almost anything'; Make = { $t = New-ToolDef; $t['displayNames'] = @('*'); New-CatalogFile @($t) }; Msg = '*too broad*' }
        @{ Case = 'an exe pattern without .exe'; Make = { $t = New-ToolDef; $t['processes'] = @('SampleTool'); New-CatalogFile @($t) }; Msg = '*must end in .exe*' }
        @{ Case = 'a tool with nothing to match on'; Make = { New-CatalogFile @([ordered]@{ id = 'empty-tool'; name = 'Empty'; trusted = $false; services = @('EmptySvc') }) }; Msg = '*nothing to match on*' }
        @{ Case = 'a bad id'; Make = { $t = New-ToolDef -Id 'Bad_Id'; New-CatalogFile @($t) }; Msg = "*bad id*" }
    ) {
        { Read-RemoteToolCatalog -Path (& $Make) } | Should -Throw $Msg
    }
}

Describe 'Matching helpers' {
    It 'matches wildcards case-insensitively and never matches an empty value' {
        Test-RaLike -Value 'anydesk.EXE' -Patterns @('AnyDesk*.exe') | Should -BeTrue
        Test-RaLike -Value '' -Patterns @('AnyDesk*') | Should -BeFalse
        Test-RaLike -Value 'chrome.exe' -Patterns @('AnyDesk*.exe') | Should -BeFalse
    }
    It 'reads the organisation from a quoted certificate subject' {
        Get-RaSignerName -Subject 'CN="ConnectWise, LLC", O="ConnectWise, LLC", L=Tampa, S=Florida, C=US' | Should -Be 'ConnectWise, LLC'
        Get-RaSignerName -Subject 'CN=Only Common Name' | Should -Be 'Only Common Name'
        Get-RaSignerName -Subject '' | Should -Be ''
    }
    It 'finds a tool by display name, publisher, service, file name, signer, product and original name' {
        (Find-RemoteToolMatch -Catalog $script:cat -DisplayName 'AnyDesk').Tool.Id | Should -Be 'anydesk'
        (Find-RemoteToolMatch -Catalog $script:cat -DisplayName 'Some App' -Publisher 'TeamViewer Germany GmbH').Tool.Id | Should -Be 'teamviewer'
        (Find-RemoteToolMatch -Catalog $script:cat -ServiceName 'ScreenConnect Client (0123456789abcdef)').Tool.Id | Should -Be 'screenconnect'
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'AnyDesk.exe').Matched | Should -Be "file name 'AnyDesk.exe'"
        $renamed = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; Product = ''; OriginalName = '' }
        $m = Find-RemoteToolMatch -Catalog $script:cat -FileName 'invoice.exe' -Facts $renamed
        $m.Tool.Id | Should -Be 'anydesk'
        $m.Matched | Should -Be "signed by 'AnyDesk Software GmbH'"
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'x.exe' -Facts ([pscustomobject]@{ Signer = ''; Product = 'RustDesk'; OriginalName = '' })).Tool.Id | Should -Be 'rustdesk'
        (Find-RemoteToolMatch -Catalog $script:cat -FileName 'x.exe' -Facts ([pscustomobject]@{ Signer = ''; Product = ''; OriginalName = 'AnyDesk.exe' })).Tool.Id | Should -Be 'anydesk'
    }
    It 'does not match ordinary software' {
        Find-RemoteToolMatch -Catalog $script:cat -FileName 'chrome.exe' -Facts ([pscustomobject]@{ Signer = 'Google LLC'; Product = 'Google Chrome'; OriginalName = 'chrome.exe' }) | Should -BeNullOrEmpty
        Find-RemoteToolMatch -Catalog $script:cat -DisplayName 'Microsoft Edge' -Publisher 'Microsoft Corporation' | Should -BeNullOrEmpty
    }
    It 'splits command lines with and without quotes' {
        $a = Split-RaCommandLine -CommandLine '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall'
        $a.Exe | Should -Be 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'
        $a.Rest | Should -Be '--uninstall'
        $b = Split-RaCommandLine -CommandLine 'C:\Program Files\Tool\unins000.exe /SILENT'
        $b.Exe | Should -Be 'C:\Program Files\Tool\unins000.exe'
        $b.Rest | Should -Be '/SILENT'
        (Split-RaCommandLine -CommandLine 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}').Exe | Should -Be 'MsiExec.exe'
        (Split-RaCommandLine -CommandLine '%SystemRoot%\x.exe').Exe | Should -Be (Join-Path $env:SystemRoot 'x.exe')
    }
}
```

Append to `tests\unit\Common.Tests.ps1`:
```powershell
Describe 'Get-ArpEntry' {
    BeforeEach {
        $script:sid = 'S-1-5-21-1000-2000-3000-1001'
        Mock Get-LoadedUserSid -ModuleName Common { $script:sid }
        Mock Get-ChildItem -ModuleName Common {
            if ($LiteralPath -eq "Registry::HKEY_USERS\$script:sid\Software\Microsoft\Windows\CurrentVersion\Uninstall") {
                return @([pscustomobject]@{ PSPath = 'fake:user'; Name = "HKEY_USERS\$script:sid\Software\Microsoft\Windows\CurrentVersion\Uninstall\AnyDesk"; PSChildName = 'AnyDesk' })
            }
            if ($LiteralPath -eq 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
                return @([pscustomobject]@{ PSPath = 'fake:hkcu'; Name = 'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Uninstall\Admin'; PSChildName = 'Admin' })
            }
            if ($LiteralPath -eq 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall') {
                return @([pscustomobject]@{ PSPath = 'fake:machine'; Name = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\NoName'; PSChildName = 'NoName' })
            }
            @()
        }
        Mock Get-ItemProperty -ModuleName Common {
            switch ($LiteralPath) {
                'fake:user' { [pscustomobject]@{ DisplayName = 'AnyDesk'; Publisher = 'AnyDesk Software GmbH'; InstallDate = '20261210'; UninstallString = '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall' } }
                'fake:hkcu' { [pscustomobject]@{ DisplayName = 'Admin Tool' } }
                'fake:machine' { [pscustomobject]@{ Publisher = 'Nobody' } }
            }
        }
    }
    It 'reads every loaded user hive instead of HKCU with -AllUsers and returns the uninstall fields' {
        $e = @(Get-ArpEntry -AllUsers)
        $e.Count | Should -Be 1
        $e[0].DisplayName | Should -Be 'AnyDesk'
        $e[0].Publisher | Should -Be 'AnyDesk Software GmbH'
        $e[0].InstallDate | Should -Be '20261210'
        $e[0].QuietUninstallString | Should -Be ''
        $e[0].Scope | Should -Be "User:$script:sid"
        $e[0].KeyName | Should -Be 'AnyDesk'
    }
    It 'keeps reading HKCU without the switch' {
        @(Get-ArpEntry | ForEach-Object { $_.DisplayName }) | Should -Be @('Admin Tool')
    }
}

Describe 'Get-ShellFolderValue -Name' {
    It 'reads the named value from the user hive' {
        Mock Get-ItemProperty -ModuleName Common { [pscustomobject]@{ Desktop = '%USERPROFILE%\Desktop' } } -ParameterFilter { $Name -eq 'Desktop' }
        Get-ShellFolderValue -Sid 'S-1-5-21-1-2-3-1001' -Name 'Desktop' | Should -Be '%USERPROFILE%\Desktop'
    }
}
```

In `tests\unit\BuildRelease.Tests.ps1`, in the `It 'packages the kit and leaves out tests, docs and dev tools'` block, change the first `foreach` list to also contain the catalog:
```powershell
        foreach ($f in 'RepairKit-Console.ps1', 'RepairKit.cmd', 'engine\FixRunner.psm1', 'fixes\Print.Spooler.ps1', 'launcher\KitUpdate.psm1', 'labor-times.json', 'engine\remote-tools.json') {
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Catalog.Tests.ps1`
Expected: FAIL (`RemoteAccess.psm1` does not exist).

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Common.Tests.ps1`
Expected: FAIL in `Get-ArpEntry` (`Get-LoadedUserSid` is not defined) and `Get-ShellFolderValue -Name` (no such parameter).

- [ ] **Step 3: Move and extend `Get-ArpEntry` in `engine\Common.psm1`**

Delete the whole `function Get-ArpEntry { ... }` block from `engine\WinGet.psm1` (currently lines 183-195). In WinGet's `Export-ModuleMember` line, remove `Get-ArpEntry, `. `Get-RunningAppIds` keeps calling `Get-ArpEntry`, which now comes from the nested `Common.psm1` import at the top of `WinGet.psm1`.

In `engine\Common.psm1`, replace `Get-ShellFolderValue` with:
```powershell
function Get-ShellFolderValue {
    param(
        [Parameter(Mandatory)][string]$Sid,
        # Default: the Downloads folder GUID. 'Desktop' reads the desktop folder.
        [string]$Name = '{374DE290-123F-4565-9164-39C4925E467B}'
    )
    $key = "Registry::HKEY_USERS\$Sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
    $item = Get-ItemProperty -LiteralPath $key -Name $Name -ErrorAction SilentlyContinue
    if ($item -and $item.PSObject.Properties[$Name]) { return [string]$item.PSObject.Properties[$Name].Value }
    return $null
}
```

Add before the `Export-ModuleMember` line:
```powershell
# User hives loaded right now (signed-in users and services running as them). Signed-out users' hives are not loaded.
function Get-LoadedUserSid {
    [CmdletBinding()]
    param()
    @(Get-ChildItem -LiteralPath 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue |
        ForEach-Object { [string]$_.PSChildName } |
        Where-Object { $_ -match '^S-1-5-21-[\d-]+$' })
}

# Uninstall entries. Default: machine (64/32-bit) and the current user. -AllUsers: machine and every loaded user hive.
function Get-ArpEntry {
    [CmdletBinding()]
    param([switch]$AllUsers)
    $roots = @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'; Scope = 'Machine' },
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; Scope = 'Machine32' }
    )
    if ($AllUsers) {
        foreach ($sid in @(Get-LoadedUserSid)) {
            $roots += @{ Path = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Uninstall"; Scope = "User:$sid" }
        }
    } else {
        $roots += @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'; Scope = 'User' }
    }
    foreach ($root in $roots) {
        foreach ($k in @(Get-ChildItem -LiteralPath $root.Path -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p) { continue }
            $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { [string]$x.Value } else { '' } }
            $dn = & $get 'DisplayName'
            if (-not $dn) { continue }
            [pscustomobject]@{
                DisplayName = $dn; InstallLocation = (& $get 'InstallLocation'); DisplayIcon = (& $get 'DisplayIcon')
                Publisher = (& $get 'Publisher'); DisplayVersion = (& $get 'DisplayVersion'); InstallDate = (& $get 'InstallDate')
                UninstallString = (& $get 'UninstallString'); QuietUninstallString = (& $get 'QuietUninstallString')
                KeyPath = [string]$k.Name; KeyName = [string]$k.PSChildName; Scope = [string]$root.Scope
            }
        }
    }
}
```
Change the export line to:
```powershell
Export-ModuleMember -Function Invoke-Tool, ConvertFrom-ToolOutput, Test-Internet, Get-InteractiveUser, Get-ShellFolderValue, Get-UserDownloadsFolder, Get-LoadedUserSid, Get-ArpEntry
```

- [ ] **Step 4: Write the catalog `engine\remote-tools.json`**

```json
{
  "schema": 1,
  "source": "Identifiers derived from LOLRMM (https://github.com/magicsword-io/LOLRMM, Apache-2.0), changed and extended. Entries marked UNVERIFIED in notes are inferred.",
  "knownGoodSigners": [
    "Microsoft Corporation", "Microsoft Windows", "Microsoft Windows Publisher", "Google LLC", "Mozilla Corporation",
    "Apple Inc.", "Opera Norway AS", "Brave Software, Inc.", "Intel Corporation", "Advanced Micro Devices, Inc.",
    "NVIDIA Corporation", "Realtek Semiconductor Corp.", "Dell Inc*", "Dell Technologies Inc.", "HP Inc.",
    "Lenovo*", "ASUSTeK COMPUTER INC.", "Acer Incorporated"
  ],
  "ports": [4899, 5405, 5650, 5900, 5901, 5902, 5903, 5938, 7070, 21115, 21116, 21117, 21118, 21119],
  "tools": [
    { "id": "anydesk", "name": "AnyDesk", "trusted": false,
      "displayNames": ["AnyDesk*"], "signers": ["AnyDesk Software GmbH"], "products": ["AnyDesk*"],
      "services": ["AnyDesk*"], "processes": ["AnyDesk*.exe"], "files": ["AnyDesk*.exe"], "silentArgs": "--remove",
      "notes": "LOLRMM anydesk.yaml; --remove per support.anydesk.com CLI docs." },
    { "id": "teamviewer", "name": "TeamViewer", "trusted": false,
      "displayNames": ["TeamViewer*"], "signers": ["TeamViewer Germany GmbH", "TeamViewer GmbH"], "products": ["TeamViewer*"],
      "services": ["TeamViewer*"], "processes": ["TeamViewer*.exe"], "files": ["TeamViewer*.exe", "TeamViewerQS*.exe"], "silentArgs": "/S",
      "notes": "LOLRMM teamviewer.yaml. /S community-sourced (UNVERIFIED). QuickSupport file name UNVERIFIED." },
    { "id": "ultraviewer", "name": "UltraViewer", "trusted": false,
      "displayNames": ["UltraViewer*"], "signers": ["DUC FABULOUS CO.,LTD"], "products": ["UltraViewer*"],
      "services": ["UltraViewService*", "UltraViewer*"], "processes": ["UltraViewer*.exe"], "files": ["UltraViewer*.exe"], "silentArgs": "/VERYSILENT /NORESTART",
      "notes": "LOLRMM ultraviewer.yaml. DisplayName and service UNVERIFIED. Inno Setup uninstaller." },
    { "id": "screenconnect", "name": "ConnectWise ScreenConnect", "trusted": false,
      "displayNames": ["ScreenConnect Client*", "ConnectWise Control Client*"], "signers": ["ConnectWise, LLC", "ConnectWise, Inc*"], "products": ["ScreenConnect*"],
      "services": ["ScreenConnect Client (*)"], "processes": ["ScreenConnect.*.exe", "Remote Workforce Client.exe"], "files": ["ScreenConnect*.exe", "ConnectWiseControl*.exe"],
      "notes": "LOLRMM screenconnect.yaml. MSI install. ConnectWise Control names and ConnectWise, Inc UNVERIFIED." },
    { "id": "supremo", "name": "Supremo", "trusted": false,
      "displayNames": ["Supremo*"], "signers": ["Nanosystems S.r.l*"], "products": ["Supremo*"],
      "services": ["Supremo*"], "processes": ["Supremo*.exe"], "files": ["Supremo*.exe"],
      "notes": "LOLRMM supremo.yaml. No installer (supremocontrol.com). DisplayName and service UNVERIFIED." },
    { "id": "rustdesk", "name": "RustDesk", "trusted": false,
      "displayNames": ["RustDesk*"], "products": ["RustDesk*"],
      "services": ["RustDesk*"], "processes": ["rustdesk*.exe"], "files": ["rustdesk*.exe"], "silentArgs": "--uninstall",
      "notes": "LOLRMM rustdesk.yaml. Often unsigned. --uninstall third-party sourced (UNVERIFIED)." },
    { "id": "logmein-rescue", "name": "LogMeIn Rescue", "trusted": false,
      "products": ["LogMeIn Rescue*"],
      "processes": ["lmi_rescue*.exe", "Support-LogMeInRescue*.exe"], "files": ["Support-LogMeInRescue*.exe", "lmi_rescue*.exe"],
      "notes": "LOLRMM logmein_rescue.yaml. Portable applet. Signer shared with GoTo Meeting, not used." },
    { "id": "logmein", "name": "LogMeIn", "trusted": false,
      "displayNames": ["LogMeIn", "LogMeIn Client*"], "products": ["LogMeIn"],
      "services": ["LMIGuardianSvc", "LogMeIn"], "processes": ["LogMeIn*.exe", "LMIGuardianSvc.exe", "LMIIgnition.exe"], "files": ["LogMeIn*.exe"],
      "notes": "LOLRMM logmein.yaml. DisplayName and services UNVERIFIED. Signer shared, not used." },
    { "id": "goto-resolve", "name": "GoTo Resolve / GoToAssist", "trusted": false,
      "displayNames": ["GoTo Resolve*", "GoToAssist*"], "products": ["GoTo Resolve*", "GoToAssist*"],
      "services": ["GoToResolve*", "GoToAssist*"], "processes": ["GoToResolve*.exe", "gotoassist*.exe", "GoTo Assist Opener.exe"], "files": ["GoToResolve*.exe", "GoToAssist*.exe"],
      "notes": "LOLRMM gotoassist_(goto_resolve).yaml and gotoassist.yaml. DisplayNames UNVERIFIED. Signer shared, not used." },
    { "id": "splashtop", "name": "Splashtop", "trusted": false,
      "displayNames": ["Splashtop*"], "signers": ["Splashtop Inc*"], "products": ["Splashtop*"],
      "services": ["SplashtopRemoteService", "Splashtop*"], "processes": ["SRService.exe", "SSUService.exe", "strwinclt.exe", "Splashtop*.exe"], "files": ["Splashtop*.exe"],
      "notes": "LOLRMM splashtop.yaml. MSI install (vendor documents msiexec /qn /x). SOS file name UNVERIFIED." },
    { "id": "aeroadmin", "name": "AeroAdmin", "trusted": false,
      "displayNames": ["AeroAdmin*"], "signers": ["Aeroadmin LLC"], "products": ["AeroAdmin*"],
      "processes": ["AeroAdmin*.exe"], "files": ["AeroAdmin*.exe"],
      "notes": "LOLRMM aeroadmin.yaml. Portable." },
    { "id": "ammyy-admin", "name": "Ammyy Admin", "trusted": false,
      "displayNames": ["Ammyy*"], "products": ["Ammyy*"],
      "services": ["Ammyy Admin*"], "processes": ["AA_v*.exe", "AMMYY*.exe"], "files": ["AA_v*.exe", "AMMYY*.exe"],
      "notes": "LOLRMM ammyyadmin.yml. Portable. No signer listed." },
    { "id": "remotepc", "name": "RemotePC", "trusted": false,
      "displayNames": ["RemotePC*"], "products": ["RemotePC*"],
      "services": ["RemotePC*"], "processes": ["RemotePC*.exe"], "files": ["RemotePC*.exe"],
      "notes": "LOLRMM remotepc.yaml. DisplayName and service UNVERIFIED. Signer IDrive shared, not used." },
    { "id": "zoho-assist", "name": "Zoho Assist", "trusted": false,
      "displayNames": ["Zoho Assist*"], "products": ["Zoho Assist*"],
      "services": ["Zoho Assist*", "ZohoAssist*"], "processes": ["ZAService.exe", "ZohoURSService.exe", "Zohours.exe", "ZMAgent.exe", "ZohoMeeting.exe"], "files": ["ZohoAssist*.exe", "ZA_Connect*.exe"],
      "notes": "LOLRMM zohoassist.yaml. DisplayName, services and file names UNVERIFIED. Signer shared, not used." },
    { "id": "dwservice", "name": "DWService", "trusted": false,
      "displayNames": ["DWAgent*"], "signers": ["DWSNET srl"], "products": ["DWAgent*", "DWService*"],
      "services": ["DWAgent*"], "processes": ["dwagent*.exe", "dwagsvc.exe", "dwaglnc.exe"], "files": ["dwagent*.exe"],
      "notes": "LOLRMM dw_service.yaml. DisplayName and service UNVERIFIED." },
    { "id": "hoptodesk", "name": "HopToDesk", "trusted": false,
      "displayNames": ["HopToDesk*"], "signers": ["Begonia Holdings LLC"], "products": ["HopToDesk*"],
      "services": ["HopToDesk*"], "processes": ["HopToDesk*.exe"], "files": ["HopToDesk*.exe"],
      "notes": "LOLRMM hoptodesk.yaml. Service UNVERIFIED." },
    { "id": "iperius-remote", "name": "Iperius Remote", "trusted": false,
      "displayNames": ["Iperius Remote*"], "products": ["Iperius Remote*"],
      "processes": ["IperiusRemote*.exe"], "files": ["IperiusRemote*.exe"],
      "notes": "LOLRMM iperius_remote.yaml. Signer ENTER S.R.L. also signs Iperius Backup, not used." },
    { "id": "isl-light", "name": "ISL Light", "trusted": false,
      "displayNames": ["ISL Light*", "ISL AlwaysOn*"], "signers": ["ISL Online Ltd*"], "products": ["ISL Light*", "ISL AlwaysOn*"],
      "services": ["ISLLight*", "ISLAlwaysOn*"], "processes": ["ISLLight*.exe", "ISLAlwaysOn*.exe"], "files": ["ISLLight*.exe"],
      "notes": "LOLRMM isl_light.yaml. DisplayNames and services UNVERIFIED. PDQ.com signer in LOLRMM not used." },
    { "id": "ninjaone", "name": "NinjaOne agent", "trusted": false,
      "displayNames": ["NinjaRMMAgent*"], "signers": ["NinjaOne LLC", "NinjaRMM LLC"], "products": ["NinjaRMM*", "NinjaOne*"],
      "services": ["NinjaRMMAgent*"], "processes": ["NinjaRMMAgent*.exe"], "files": ["NinjaOne*.exe", "NinjaRMM*.exe"],
      "notes": "LOLRMM ninjaone_(formerly_ninjarmm).yaml, ninjarmm.yaml. DisplayName, service, NinjaRMM LLC UNVERIFIED." },
    { "id": "atera", "name": "Atera agent", "trusted": false,
      "displayNames": ["AteraAgent*"], "signers": ["Atera Networks Ltd*"], "products": ["AteraAgent*"],
      "services": ["AteraAgent*"], "processes": ["AteraAgent*.exe", "AgentPackage*.exe"], "files": ["AteraAgent*.exe"],
      "notes": "LOLRMM atera.yaml. DisplayName UNVERIFIED." },
    { "id": "action1", "name": "Action1 agent", "trusted": false,
      "displayNames": ["Action1*"], "signers": ["Action1 Corporation"], "products": ["Action1*"],
      "services": ["A1Agent"], "processes": ["action1_*.exe"], "files": ["action1_*.exe"],
      "notes": "LOLRMM action1.yaml. Lives in C:\\Windows\\Action1. DisplayName UNVERIFIED." },
    { "id": "chrome-remote-desktop", "name": "Chrome Remote Desktop", "trusted": false,
      "displayNames": ["Chrome Remote Desktop Host*"], "products": ["Chrome Remote Desktop*"],
      "services": ["chromoting"], "processes": ["remoting_host.exe"],
      "notes": "LOLRMM chrome_remote_desktop.yaml. DisplayName and service UNVERIFIED. Google signer shared with Chrome, not used." },
    { "id": "realvnc", "name": "RealVNC Server", "trusted": false,
      "displayNames": ["VNC Server*", "RealVNC*"], "signers": ["RealVNC Ltd*"], "products": ["VNC Server*", "RealVNC*"],
      "services": ["vncserver*"], "processes": ["vncserver*.exe"], "files": ["VNC-Server*.exe"],
      "notes": "LOLRMM realvnc.yaml is empty; every identifier UNVERIFIED." },
    { "id": "tightvnc", "name": "TightVNC Server", "trusted": false,
      "displayNames": ["TightVNC*"], "products": ["TightVNC*"],
      "services": ["tvnserver"], "processes": ["tvnserver.exe"], "files": ["tvnserver*.exe", "tightvnc*.exe"],
      "notes": "LOLRMM tightvnc.yaml signer looks like a repackaged sample, not used. Service UNVERIFIED." },
    { "id": "ultravnc", "name": "UltraVNC Server", "trusted": false,
      "displayNames": ["UltraVNC*"], "products": ["UltraVNC*"],
      "services": ["uvnc_service"], "processes": ["winvnc.exe", "UltraVNC*.exe"], "files": ["UltraVNC*.exe", "winvnc.exe"],
      "notes": "LOLRMM ultravnc.yaml is sparse; winvnc.exe and uvnc_service UNVERIFIED." },
    { "id": "tigervnc", "name": "TigerVNC Server", "trusted": false,
      "displayNames": ["TigerVNC*"], "products": ["TigerVNC*"],
      "services": ["TigerVNC*"], "processes": ["winvnc4.exe", "tigervnc*.exe"], "files": ["tigervnc*.exe"],
      "notes": "LOLRMM tigervnc.yaml is sparse; service UNVERIFIED." },
    { "id": "remote-utilities", "name": "Remote Utilities Host", "trusted": false,
      "displayNames": ["Remote Utilities*"], "signers": ["REMOTE UTILITIES PTE. LTD*"], "products": ["Remote Utilities*"],
      "services": ["RManService"], "processes": ["rutserv.exe", "rfusclient.exe"], "files": ["host*-ru*.exe", "rutserv.exe"],
      "notes": "LOLRMM remote_utilities.yaml. DisplayName, service, rfusclient.exe and host file name UNVERIFIED." },
    { "id": "netsupport", "name": "NetSupport Manager", "trusted": false,
      "displayNames": ["NetSupport*"], "signers": ["NetSupport Ltd*"], "products": ["NetSupport*"],
      "services": ["Client32"], "processes": ["client32.exe", "pcictlui.exe", "remcmdstub.exe"], "files": ["client32.exe"],
      "notes": "LOLRMM netsupport_manager.yaml. Often abused as a RAT. DisplayName and service UNVERIFIED." },
    { "id": "radmin", "name": "Radmin Server", "trusted": false,
      "displayNames": ["Radmin Server*"], "signers": ["Famatech*"], "products": ["Radmin Server*"],
      "services": ["RServer3"], "processes": ["rserver3.exe"], "files": ["rserver3.exe"],
      "notes": "LOLRMM radmin.yaml. Lives in SysWOW64\\rserver30. DisplayName and service UNVERIFIED. Radmin Viewer is the controlling side and is not listed." },
    { "id": "kaseya", "name": "Kaseya agent", "trusted": true,
      "displayNames": ["Kaseya Agent*"], "signers": ["Kaseya*"], "products": ["Kaseya*"],
      "services": ["Kaseya Agent*"], "processes": ["AgentMon.exe", "KaUpdHlp.exe", "KaUsrTsk.exe"],
      "notes": "LOLRMM kaseya.yaml (processes, folders). Signer, DisplayName and service UNVERIFIED. Trusted: the shop's own tool." }
  ]
}
```

- [ ] **Step 5: Write the catalog part of `engine\RemoteAccess.psm1`**

```powershell
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Null-safe property read for hashtables and objects.
function Get-RaProp {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [hashtable]) {
        if ($Object.ContainsKey($Name)) { return $Object[$Name] }
        return $null
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    $null
}

function Get-RemoteToolCatalogPath {
    [CmdletBinding()]
    param()
    Join-Path $PSScriptRoot 'remote-tools.json'
}

function Read-RemoteToolCatalog {
    [CmdletBinding()]
    param([string]$Path = (Join-Path $PSScriptRoot 'remote-tools.json'))
    $bad = { param($Reason) throw "Remote tool catalog is invalid: $Reason" }
    $c = $null
    try { $c = [IO.File]::ReadAllText($Path) | ConvertFrom-Json } catch { & $bad "cannot read ${Path}: $($_.Exception.Message)" }
    if ($null -eq $c) { & $bad 'the file is empty' }
    if ((Get-RaProp $c 'schema') -ne 1) { & $bad 'unsupported schema' }
    # Emits the patterns of one field; a pattern needs 3 or more literal characters so it cannot match everything.
    $readList = { param($Entry, [string]$Field, [string]$Id)
        foreach ($x in @(Get-RaProp $Entry $Field | Where-Object { $null -ne $_ })) {
            if (-not ($x -is [string]) -or -not $x.Trim()) { & $bad "$Id has an empty or non-text entry in $Field" }
            if (($x -replace '[*?]', '').Trim().Length -lt 3) { & $bad "$Id pattern '$x' in $Field is too broad" }
            $x
        }
    }
    $known = @()
    foreach ($k in @(Get-RaProp $c 'knownGoodSigners' | Where-Object { $null -ne $_ })) {
        if (-not ($k -is [string]) -or -not $k.Trim()) { & $bad 'knownGoodSigners has an empty entry' }
        $known += $k
    }
    $ports = @()
    foreach ($p in @(Get-RaProp $c 'ports' | Where-Object { $null -ne $_ })) {
        if (-not (($p -is [int]) -or ($p -is [long])) -or $p -lt 1 -or $p -gt 65535) { & $bad "bad port '$p'" }
        $ports += [int]$p
    }
    $tools = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($t in @(Get-RaProp $c 'tools' | Where-Object { $null -ne $_ })) {
        $id = [string](Get-RaProp $t 'id')
        if ($id -cnotmatch '^[a-z0-9]+(-[a-z0-9]+)*$') { & $bad "bad id '$id'" }
        if ($seen.ContainsKey($id)) { & $bad "duplicate id '$id'" }
        $seen[$id] = $true
        $name = [string](Get-RaProp $t 'name')
        if (-not $name.Trim()) { & $bad "$id has no name" }
        $trusted = Get-RaProp $t 'trusted'
        if (-not ($trusted -is [bool])) { & $bad "${id}: trusted must be true or false" }
        # Shop decision: Kaseya is the only trusted remote tool.
        if ($trusted -and $id -notmatch '^kaseya') { & $bad "${id}: only the shop tool (Kaseya) may be trusted" }
        $displayNames = @(& $readList $t 'displayNames' $id)
        $signers = @(& $readList $t 'signers' $id)
        $products = @(& $readList $t 'products' $id)
        $services = @(& $readList $t 'services' $id)
        $processes = @(& $readList $t 'processes' $id)
        $files = @(& $readList $t 'files' $id)
        foreach ($x in @($processes + $files)) { if ($x -notlike '*.exe') { & $bad "$id exe pattern '$x' must end in .exe" } }
        if (($displayNames.Count + $signers.Count + $products.Count + $processes.Count + $files.Count) -eq 0) { & $bad "$id has nothing to match on" }
        $silent = Get-RaProp $t 'silentArgs'
        if ($null -ne $silent -and -not ($silent -is [string])) { & $bad "${id}: silentArgs must be text" }
        $exes = @()
        foreach ($x in @($processes + $files)) { if ($exes -notcontains $x) { $exes += $x } }
        $tools.Add([pscustomobject]@{
            Id = $id; Name = $name; Trusted = [bool]$trusted
            DisplayNames = $displayNames; Signers = $signers; Products = $products; Services = $services; Exes = $exes
            SilentArgs = [string]$silent
        })
    }
    if ($tools.Count -eq 0) { & $bad 'no tools' }
    [pscustomobject]@{ KnownGoodSigners = $known; Ports = $ports; Tools = $tools.ToArray() }
}

function Test-RaLike {
    param([AllowEmptyString()][AllowNull()][string]$Value, [AllowEmptyCollection()][AllowNull()][string[]]$Patterns)
    if (-not $Value) { return $false }
    foreach ($p in @($Patterns)) { if ($p -and $Value -like $p) { return $true } }
    $false
}

# The signer's organisation (O=), else its common name (CN=). Quoted values may contain commas.
function Get-RaSignerName {
    param([AllowEmptyString()][AllowNull()][string]$Subject)
    if (-not $Subject) { return '' }
    foreach ($attr in 'O', 'CN') {
        $m = [regex]::Match($Subject, ('(?:^|,\s*){0}=(?:"(?<v>[^"]*)"|(?<v>[^,]*))' -f $attr))
        if ($m.Success -and $m.Groups['v'].Value.Trim()) { return $m.Groups['v'].Value.Trim() }
    }
    ''
}

# First catalog tool that matches any of the given facts, with a technician-readable reason.
function Find-RemoteToolMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Catalog,
        [string]$DisplayName = '',
        [string]$Publisher = '',
        [string]$ServiceName = '',
        [string]$ServiceDisplayName = '',
        [string]$FileName = '',
        $Facts = $null
    )
    $signer = [string](Get-RaProp $Facts 'Signer')
    $product = [string](Get-RaProp $Facts 'Product')
    $original = [string](Get-RaProp $Facts 'OriginalName')
    foreach ($t in @($Catalog.Tools)) {
        $why = ''
        if (Test-RaLike $DisplayName $t.DisplayNames) { $why = "display name '$DisplayName'" }
        elseif (Test-RaLike $Publisher $t.Signers) { $why = "publisher '$Publisher'" }
        elseif ((Test-RaLike $ServiceName $t.Services) -or (Test-RaLike $ServiceDisplayName $t.Services)) { $why = "service '$ServiceName'" }
        elseif (Test-RaLike $FileName $t.Exes) { $why = "file name '$FileName'" }
        elseif (Test-RaLike $signer $t.Signers) { $why = "signed by '$signer'" }
        elseif (Test-RaLike $product $t.Products) { $why = "product name '$product'" }
        elseif (Test-RaLike $original $t.Exes) { $why = "original file name '$original'" }
        if ($why) { return [pscustomobject]@{ Tool = $t; Matched = $why } }
    }
    $null
}

# Splits a command line into the program and the rest; the program path is environment-expanded.
function Split-RaCommandLine {
    param([AllowEmptyString()][AllowNull()][string]$CommandLine)
    $t = ([string]$CommandLine).Trim()
    $exe = ''
    $rest = ''
    if ($t.StartsWith('"')) {
        $end = $t.IndexOf('"', 1)
        if ($end -gt 0) { $exe = $t.Substring(1, $end - 1); $rest = $t.Substring($end + 1) } else { $exe = $t.Trim('"') }
    } else {
        $m = [regex]::Match($t, '(?i)^(.+?\.exe)(?=\s|$)')
        if ($m.Success) {
            $exe = $m.Groups[1].Value
            $rest = $t.Substring($m.Groups[1].Length)
        } else {
            $parts = $t -split '\s+', 2
            $exe = $parts[0]
            if ($parts.Count -gt 1) { $rest = $parts[1] }
        }
    }
    [pscustomobject]@{ Exe = [Environment]::ExpandEnvironmentVariables($exe); Rest = $rest.Trim() }
}

Export-ModuleMember -Function Get-RemoteToolCatalogPath, Read-RemoteToolCatalog, Test-RaLike, Get-RaSignerName, Find-RemoteToolMatch, Split-RaCommandLine
```
Later tasks add functions to this file and extend this `Export-ModuleMember` line. The line always stays the last line of the file.

- [ ] **Step 6: Normalize line endings and check ASCII**

Run: `sed -i 's/\r$//' engine/remote-tools.json engine/RemoteAccess.psm1 engine/Common.psm1 engine/WinGet.psm1 tests/unit/RemoteAccess.Catalog.Tests.ps1 tests/unit/Common.Tests.ps1 tests/unit/BuildRelease.Tests.ps1 && LC_ALL=C grep -c '[^[:print:][:space:]]' engine/remote-tools.json engine/RemoteAccess.psm1`
Expected: `0` for each file.

- [ ] **Step 7: Run the tests to verify they pass**

Run each, one per run:
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Catalog.Tests.ps1`
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Common.Tests.ps1`
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\WinGet.Tests.ps1` (`Get-RunningAppIds` still passes with the moved reader)

Expected: all PASS.

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path engine\RemoteAccess.psm1,engine\Common.psm1,engine\WinGet.psm1`
Expected: no findings.

- [ ] **Step 8: Commit, then run the full suite**

```bash
git add engine/remote-tools.json engine/RemoteAccess.psm1 engine/Common.psm1 engine/WinGet.psm1 tests/unit/RemoteAccess.Catalog.Tests.ps1 tests/unit/Common.Tests.ps1 tests/unit/BuildRelease.Tests.ps1
git commit -m "feat(remote): remote-tool catalog with validator; shared uninstall-entry reader for all user hives

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS. `BuildRelease.Tests.ps1` now finds `engine\remote-tools.json` in the package, because it is tracked.

---

### Task 2: Remote-access detection (read-only)

**Files:**
- Modify: `engine\RemoteAccess.psm1` (add the functions below; extend `Export-ModuleMember`)
- Create: `tests\unit\RemoteAccess.Detect.Tests.ps1`

**Interfaces:**
- Consumes: Task 1, `Read-RemoteToolCatalog`, `Find-RemoteToolMatch` and `Split-RaCommandLine`. From Common: `Get-ArpEntry -AllUsers`, `Get-LoadedUserSid`, `Get-ShellFolderValue -Name`, `Get-UserDownloadsFolder`.
- Produces:
  - **Sources.** All are read-only, and each emits plain objects:
    - `Get-RaService` emits `{ Name; DisplayName; State; StartMode; Path }`.
    - `Get-RaProcess` emits `{ Id:int; Name:'x.exe'; Path }`.
    - `Get-RaScheduledTask` emits `{ Name:'\path\name'; TaskPath; Exe; Date; Author }`.
    - `Get-RaStartupEntry` emits `{ Location; Name; Command; Exe }`.
    - `Get-RaUserProfile` emits `{ Sid; Path }`.
    - `Get-RaUserFolder [-Kind All|DesktopDownloads]` emits unique, existing folder paths.
    - `Get-RaPortableCandidate -Roots <string[]> [-MaxSubfolders 200] [-MaxPerFolder 300] [-MaxTotal 1000] [-MaxBytes 200MB]` emits `{ Path; Name; Length; Created; Modified }`.
  - **File facts.**
    - `Get-RaFileFacts -Path` returns `{ Product; OriginalName; Signer; SignatureStatus }`.
    - `Get-RaCachedFacts -Path` returns the same, cached by path + size + last write. It returns `$null` for a missing file.
    - `Clear-RaFactsCache` empties the cache.
  - **Hits.** `Find-RemoteAccessHit -Catalog` emits hits:
    ```
    { ToolId; ToolName; Trusted:bool; Kind:'Installed'|'Service'|'Process'|'Portable'|'Task'|'Startup';
      Source; Matched; Path; InstallDate:'yyyy-MM-dd'|''; Running:bool; Signer; SignatureStatus;
      <extras> }
    ```
    The extras depend on the kind:
    - Installed: `DisplayName`, `UninstallString`, `QuietUninstallString`, `Scope`, `InstallLocation`;
    - Service: `ServiceName`, `StartMode`;
    - Process: `ProcessId`;
    - Task: `TaskName`;
    - Startup: `StartupName`, `StartupLocation`;
    - Portable: `Size`.
  - **Tool summaries.** `Get-RemoteAccessTool -Catalog [-Hits <hits>]` emits one summary per tool:
    ```
    { Id; Name; Trusted; Kinds:string[]; InstallDate; Running; Signer;
      Entries:hits[]; Services:string[]; ProcessIds:int[]; PortableFiles:string[]; Evidence:string[]; Hits:hits[] }
    ```
    A Kaseya look-alike gets `Id = 'kaseya-lookalike'`, `Name = 'Unknown program named like Kaseya agent'` and `Trusted = $false`.
  - **Formatting.** `Format-RemoteAccessTool -Tool` returns `'<Name> (<kinds>); since <date>; running now|not running; signed by <signer>'`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\RemoteAccess.Detect.Tests.ps1`:
```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    $script:pf86 = ${env:ProgramFiles(x86)}
    if (-not $script:pf86) { $script:pf86 = $env:ProgramFiles }
    $script:dl = 'C:\Users\Someone\Downloads'
}

Describe 'Find-RemoteAccessHit and Get-RemoteAccessTool' {
    BeforeEach {
        $script:arp = @(); $script:svc = @(); $script:proc = @(); $script:task = @(); $script:startup = @(); $script:files = @(); $script:facts = @{}
        Mock Get-ArpEntry -ModuleName RemoteAccess { @($script:arp) }
        Mock Get-RaService -ModuleName RemoteAccess { @($script:svc) }
        Mock Get-RaProcess -ModuleName RemoteAccess { @($script:proc) }
        Mock Get-RaScheduledTask -ModuleName RemoteAccess { @($script:task) }
        Mock Get-RaStartupEntry -ModuleName RemoteAccess { @($script:startup) }
        Mock Get-RaUserFolder -ModuleName RemoteAccess { @($script:dl) }
        Mock Get-RaPortableCandidate -ModuleName RemoteAccess { @($script:files) }
        Mock Get-RaCachedFacts -ModuleName RemoteAccess {
            if ($Path -and $script:facts.ContainsKey($Path)) { return $script:facts[$Path] }
            [pscustomobject]@{ Signer = ''; SignatureStatus = 'NotSigned'; Product = ''; OriginalName = '' }
        }
    }

    It 'reports an installed, running AnyDesk with its entry, service, process and install date' {
        $dir = Join-Path $script:pf86 'AnyDesk'
        $script:arp = @([pscustomobject]@{ DisplayName = 'AnyDesk'; Publisher = 'AnyDesk Software GmbH'; InstallDate = '20261210'; InstallLocation = "`"$dir`"";
            UninstallString = "`"$dir\AnyDesk.exe`" --uninstall"; QuietUninstallString = ''; KeyPath = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\AnyDesk'; Scope = 'Machine32' })
        $script:svc = @([pscustomobject]@{ Name = 'AnyDesk'; DisplayName = 'AnyDesk Service'; State = 'Running'; StartMode = 'Auto'; Path = "$dir\AnyDesk.exe" })
        $script:proc = @([pscustomobject]@{ Id = 4242; Name = 'AnyDesk.exe'; Path = "$dir\AnyDesk.exe" })
        $script:facts["$dir\AnyDesk.exe"] = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid'; Product = 'AnyDesk'; OriginalName = 'AnyDesk.exe' }
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        $tools.Count | Should -Be 1
        $t = $tools[0]
        $t.Id | Should -Be 'anydesk'
        $t.Trusted | Should -BeFalse
        $t.Kinds | Should -Be @('Installed', 'Service', 'Process')
        $t.Running | Should -BeTrue
        $t.InstallDate | Should -Be '2026-12-10'
        $t.Signer | Should -Be 'AnyDesk Software GmbH'
        @($t.Entries).Count | Should -Be 1
        $t.Entries[0].UninstallString | Should -Match '--uninstall'
        $t.Services | Should -Be @('AnyDesk')
        $t.ProcessIds | Should -Be @(4242)
        @($t.PortableFiles).Count | Should -Be 0
        ($t.Evidence -join "`n") | Should -Match "Uninstall entry: display name 'AnyDesk'"
    }
    It 'catches a renamed portable copy in Downloads by its signer' {
        $p = "$script:dl\invoice.exe"
        $script:files = @([pscustomobject]@{ Path = $p; Name = 'invoice.exe'; Length = 5000000; Created = [datetime]'2026-12-11'; Modified = [datetime]'2026-12-11' })
        $script:facts[$p] = [pscustomobject]@{ Signer = 'AnyDesk Software GmbH'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'anydesk'
        $t.Kinds | Should -Be @('Portable')
        $t.PortableFiles | Should -Be @($p)
        $t.InstallDate | Should -Be '2026-12-11'
        $t.Running | Should -BeFalse
        $t.Hits[0].Matched | Should -Be "signed by 'AnyDesk Software GmbH'"
    }
    It 'marks a portable copy that is running from Downloads, once' {
        $p = "$script:dl\support.exe"
        $script:files = @([pscustomobject]@{ Path = $p; Name = 'support.exe'; Length = 100; Created = [datetime]'2026-12-11'; Modified = [datetime]'2026-12-11' })
        $script:proc = @([pscustomobject]@{ Id = 77; Name = 'support.exe'; Path = $p })
        $script:facts[$p] = [pscustomobject]@{ Signer = ''; SignatureStatus = 'NotSigned'; Product = 'RustDesk'; OriginalName = 'rustdesk.exe' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'rustdesk'
        $t.Kinds | Should -Be @('Portable')
        $t.Running | Should -BeTrue
        $t.ProcessIds | Should -Be @(77)
        $t.PortableFiles | Should -Be @($p)
    }
    It 'treats the installed Kaseya agent as the trusted shop tool' {
        $dir = Join-Path $script:pf86 'Kaseya\ABC123'
        $script:arp = @([pscustomobject]@{ DisplayName = 'Kaseya Agent'; Publisher = 'Kaseya'; InstallDate = '20250101'; InstallLocation = $dir; UninstallString = "$dir\KASetup.exe"; QuietUninstallString = ''; KeyPath = 'HKLM\x'; Scope = 'Machine32' })
        $script:proc = @([pscustomobject]@{ Id = 5; Name = 'AgentMon.exe'; Path = "$dir\AgentMon.exe" })
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        $tools.Count | Should -Be 1
        $tools[0].Id | Should -Be 'kaseya'
        $tools[0].Trusted | Should -BeTrue
    }
    It 'does not trust an unsigned file named like the Kaseya agent in Downloads' {
        $p = "$script:dl\AgentMon.exe"
        $script:files = @([pscustomobject]@{ Path = $p; Name = 'AgentMon.exe'; Length = 100; Created = [datetime]'2026-12-11'; Modified = [datetime]'2026-12-11' })
        $t = @(Get-RemoteAccessTool -Catalog $script:cat)[0]
        $t.Id | Should -Be 'kaseya-lookalike'
        $t.Trusted | Should -BeFalse
        $t.Name | Should -Be 'Unknown program named like Kaseya agent'
        $t.Hits[0].Matched | Should -Match 'not installed or signed like it'
    }
    It 'finds a scheduled task and a startup entry, and ignores Microsoft tasks' {
        $script:task = @(
            [pscustomobject]@{ Name = '\Updater'; TaskPath = '\'; Exe = "$script:dl\rustdesk.exe"; Date = '2026-12-12T10:00:00'; Author = '' },
            [pscustomobject]@{ Name = '\Microsoft\Windows\X'; TaskPath = '\Microsoft\Windows\'; Exe = 'C:\Tools\AnyDesk.exe'; Date = ''; Author = '' }
        )
        $script:startup = @([pscustomobject]@{ Location = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Name = 'Help'; Command = '"C:\Tools\TeamViewer.exe" --minimize'; Exe = 'C:\Tools\TeamViewer.exe' })
        $tools = @(Get-RemoteAccessTool -Catalog $script:cat)
        @($tools | ForEach-Object { $_.Id }) | Should -Be @('rustdesk', 'teamviewer')
        $tools[0].Kinds | Should -Be @('Task')
        $tools[0].InstallDate | Should -Be '2026-12-12'
        $tools[1].Kinds | Should -Be @('Startup')
    }
    It 'reports nothing for ordinary software and never checks Windows binaries' {
        $script:proc = @(
            [pscustomobject]@{ Id = 1; Name = 'chrome.exe'; Path = 'C:\Program Files\Google\Chrome\Application\chrome.exe' },
            [pscustomobject]@{ Id = 2; Name = 'svchost.exe'; Path = (Join-Path $env:SystemRoot 'System32\svchost.exe') }
        )
        $script:facts['C:\Program Files\Google\Chrome\Application\chrome.exe'] = [pscustomobject]@{ Signer = 'Google LLC'; SignatureStatus = 'Valid'; Product = 'Google Chrome'; OriginalName = 'chrome.exe' }
        $script:svc = @([pscustomobject]@{ Name = 'Spooler'; DisplayName = 'Print Spooler'; State = 'Running'; StartMode = 'Auto'; Path = (Join-Path $env:SystemRoot 'System32\spoolsv.exe') })
        @(Get-RemoteAccessTool -Catalog $script:cat).Count | Should -Be 0
        Should -Invoke Get-RaCachedFacts -ModuleName RemoteAccess -Times 0 -ParameterFilter { $Path -like "$env:SystemRoot\*" }
    }
    It 'groups hits passed in with -Hits without scanning again' {
        $hit = [pscustomobject]@{ ToolId = 'aeroadmin'; ToolName = 'AeroAdmin'; Trusted = $false; Kind = 'Portable'; Source = 'File in a user folder'; Matched = "file name 'AeroAdmin.exe'"; Path = 'C:\d\AeroAdmin.exe'; InstallDate = ''; Running = $false; Signer = ''; SignatureStatus = '' }
        $t = @(Get-RemoteAccessTool -Catalog $script:cat -Hits @($hit))
        $t[0].Id | Should -Be 'aeroadmin'
        Should -Invoke Get-RaProcess -ModuleName RemoteAccess -Times 0
    }
    It 'formats a tool for the technician' {
        $t = [pscustomobject]@{ Name = 'AnyDesk'; Kinds = @('Installed', 'Service'); InstallDate = '2026-12-10'; Running = $true; Signer = 'AnyDesk Software GmbH' }
        Format-RemoteAccessTool -Tool $t | Should -Be 'AnyDesk (Installed, Service); since 2026-12-10; running now; signed by AnyDesk Software GmbH'
    }
}

Describe 'Get-RaPortableCandidate' {
    BeforeAll {
        $script:root = Join-Path $TestDrive 'Downloads'
        New-Item -ItemType Directory -Path (Join-Path $script:root 'sub\deeper') -Force | Out-Null
        foreach ($f in 'a.exe', 'b.txt', 'sub\c.exe', 'sub\deeper\d.exe') { Set-Content -LiteralPath (Join-Path $script:root $f) -Value 'x' }
    }
    It 'lists executables at the top level and in direct subfolders only' {
        $names = @(Get-RaPortableCandidate -Roots @($script:root) | ForEach-Object { $_.Name } | Sort-Object)
        $names | Should -Be @('a.exe', 'c.exe')
    }
    It 'stops at the total cap and skips files over the size cap' {
        @(Get-RaPortableCandidate -Roots @($script:root) -MaxTotal 1).Count | Should -Be 1
        @(Get-RaPortableCandidate -Roots @($script:root) -MaxBytes 1).Count | Should -Be 0
    }
}

Describe 'Get-RaCachedFacts' {
    BeforeEach {
        Clear-RaFactsCache
        Mock Get-RaFileFacts -ModuleName RemoteAccess { [pscustomobject]@{ Signer = 'S'; SignatureStatus = 'Valid'; Product = 'P'; OriginalName = 'O' } }
        $script:file = Join-Path $TestDrive 'tool.exe'
        Set-Content -LiteralPath $script:file -Value 'one'
    }
    It 'checks a file once until it changes' {
        $null = Get-RaCachedFacts -Path $script:file
        (Get-RaCachedFacts -Path $script:file).Signer | Should -Be 'S'
        Should -Invoke Get-RaFileFacts -ModuleName RemoteAccess -Times 1 -Exactly
        Set-Content -LiteralPath $script:file -Value 'a longer content'
        $null = Get-RaCachedFacts -Path $script:file
        Should -Invoke Get-RaFileFacts -ModuleName RemoteAccess -Times 2 -Exactly
    }
    It 'returns null for a missing file' {
        Get-RaCachedFacts -Path (Join-Path $TestDrive 'missing.exe') | Should -BeNullOrEmpty
    }
}

Describe 'Get-RaUserFolder' {
    It 'returns each profile''s Downloads, Desktop and Temp folders once' {
        $script:prof = Join-Path $TestDrive 'Users\Someone'
        foreach ($d in 'Downloads', 'Desktop', 'AppData\Local\Temp') { New-Item -ItemType Directory -Path (Join-Path $script:prof $d) -Force | Out-Null }
        Mock Get-RaUserProfile -ModuleName RemoteAccess { [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Path = $script:prof } }
        Mock Get-ShellFolderValue -ModuleName RemoteAccess { $null }
        Mock Get-UserDownloadsFolder -ModuleName RemoteAccess { Join-Path $script:prof 'Downloads' }
        $f = @(Get-RaUserFolder)
        foreach ($d in 'Downloads', 'Desktop', 'AppData\Local\Temp') { $f | Should -Contain (Join-Path $script:prof $d) }
        @($f | Where-Object { $_ -eq (Join-Path $script:prof 'Downloads') }).Count | Should -Be 1
        @(Get-RaUserFolder -Kind DesktopDownloads) | Should -Not -Contain (Join-Path $script:prof 'AppData\Local\Temp')
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Detect.Tests.ps1`
Expected: FAIL (`Get-RaService` and the other functions are not defined).

- [ ] **Step 3: Implement the detection functions**

Add to `engine\RemoteAccess.psm1`, above `Export-ModuleMember`:
```powershell
# ---- Detection (read-only) ----

# Signature checks are slow: facts are cached by path, size and last write for the life of the module.
$script:FactsCache = @{}

function Clear-RaFactsCache {
    [CmdletBinding()]
    param()
    $script:FactsCache = @{}
}

function Get-RaFileFacts {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $product = ''; $original = ''; $signer = ''; $status = 'Unknown'
    try {
        $vi = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        if ($vi.ProductName) { $product = ([string]$vi.ProductName).Trim() }
        if ($vi.OriginalFilename) { $original = ([string]$vi.OriginalFilename).Trim() }
    } catch { }
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        $status = [string]$sig.Status
        if ($sig.SignerCertificate) { $signer = Get-RaSignerName -Subject ([string]$sig.SignerCertificate.Subject) }
    } catch { }
    [pscustomobject]@{ Product = $product; OriginalName = $original; Signer = $signer; SignatureStatus = $status }
}

function Get-RaCachedFacts {
    [CmdletBinding()]
    param([AllowEmptyString()][AllowNull()][string]$Path)
    if (-not $Path) { return $null }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item -or $item.PSIsContainer) { return $null }
    $key = '{0}|{1}|{2}' -f $item.FullName.ToLowerInvariant(), $item.Length, $item.LastWriteTimeUtc.Ticks
    if (-not $script:FactsCache.ContainsKey($key)) { $script:FactsCache[$key] = Get-RaFileFacts -Path $item.FullName }
    $script:FactsCache[$key]
}

function Test-RaUnder {
    param([AllowEmptyString()][AllowNull()][string]$Path, [AllowEmptyCollection()][string[]]$Roots)
    if (-not $Path) { return $false }
    foreach ($r in @($Roots | Where-Object { $_ })) {
        if ($Path.StartsWith(([string]$r).TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    $false
}

# Where installed programs live (a trusted tool's files must be here or validly signed).
function Get-RaInstallRoot {
    @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData) | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') } | Select-Object -Unique)
}

function ConvertTo-RaDate {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if (-not $Text) { return '' }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($Text -match '^\d{8}$') {
        try { return [datetime]::ParseExact($Text, 'yyyyMMdd', $inv).ToString('yyyy-MM-dd') } catch { return '' }
    }
    $d = [datetime]::MinValue
    if ([datetime]::TryParse($Text, $inv, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d.ToString('yyyy-MM-dd') }
    ''
}

function Get-RaService {
    [CmdletBinding()]
    param()
    foreach ($s in @(Get-CimInstance -ClassName Win32_Service -ErrorAction SilentlyContinue)) {
        [pscustomobject]@{
            Name = [string]$s.Name; DisplayName = [string]$s.DisplayName; State = [string]$s.State; StartMode = [string]$s.StartMode
            Path = (Split-RaCommandLine -CommandLine ([string]$s.PathName)).Exe
        }
    }
}

function Get-RaProcess {
    [CmdletBinding()]
    param()
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        $path = ''
        try { $path = [string]$p.Path } catch { $path = '' }
        $name = "$($p.ProcessName).exe"
        if ($path) { $name = Split-Path -Leaf $path }
        [pscustomobject]@{ Id = [int]$p.Id; Name = $name; Path = $path }
    }
}

function Get-RaScheduledTask {
    [CmdletBinding()]
    param()
    foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue)) {
        $exe = ''
        foreach ($a in @($t.Actions)) {
            if ($a -and $a.PSObject.Properties['Execute'] -and $a.Execute) { $exe = [Environment]::ExpandEnvironmentVariables(([string]$a.Execute).Trim().Trim('"')); break }
        }
        $date = ''; $author = ''
        if ($t.PSObject.Properties['Date'] -and $t.Date) { $date = [string]$t.Date }
        if ($t.PSObject.Properties['Author'] -and $t.Author) { $author = [string]$t.Author }
        [pscustomobject]@{ Name = "$($t.TaskPath)$($t.TaskName)"; TaskPath = [string]$t.TaskPath; Exe = $exe; Date = $date; Author = $author }
    }
}

# Run keys (machine and every loaded user hive) and .exe files in Startup folders. Shortcuts are not resolved.
function Get-RaStartupEntry {
    [CmdletBinding()]
    param()
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run')
    foreach ($sid in @(Get-LoadedUserSid)) { $keys += "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Run" }
    foreach ($k in $keys) {
        $item = Get-Item -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $item) { continue }
        foreach ($n in @($item.GetValueNames())) {
            if (-not $n) { continue }
            $cmd = [string]$item.GetValue($n)
            [pscustomobject]@{ Location = $k; Name = $n; Command = $cmd; Exe = (Split-RaCommandLine -CommandLine $cmd).Exe }
        }
    }
    $folders = @()
    if ($env:ProgramData) { $folders += Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\StartUp' }
    foreach ($pr in @(Get-RaUserProfile)) { $folders += Join-Path $pr.Path 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup' }
    foreach ($f in $folders) {
        foreach ($file in @(Get-ChildItem -LiteralPath $f -File -Filter '*.exe' -Force -ErrorAction SilentlyContinue)) {
            [pscustomobject]@{ Location = $f; Name = $file.Name; Command = $file.FullName; Exe = $file.FullName }
        }
    }
}

function Get-RaUserProfile {
    [CmdletBinding()]
    param()
    foreach ($k in @(Get-ChildItem -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue)) {
        $sid = [string]$k.PSChildName
        if ($sid -notmatch '^S-1-5-21-[\d-]+$') { continue }
        $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
        $x = $null
        if ($p) { $x = $p.PSObject.Properties['ProfileImagePath'] }
        if (-not $x -or -not $x.Value) { continue }
        $path = [Environment]::ExpandEnvironmentVariables([string]$x.Value)
        if (Test-Path -LiteralPath $path -PathType Container) { [pscustomobject]@{ Sid = $sid; Path = $path } }
    }
}

# Downloads and Desktop of every profile (and Temp with -Kind All), plus the Public Desktop and Downloads.
function Get-RaUserFolder {
    [CmdletBinding()]
    param([ValidateSet('All', 'DesktopDownloads')][string]$Kind = 'All')
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($pr in @(Get-RaUserProfile)) {
        $dl = Get-UserDownloadsFolder -User ([pscustomobject]@{ Sid = $pr.Sid; ProfilePath = $pr.Path })
        if ($dl) { $out.Add([string]$dl) }
        $desk = $null
        $raw = Get-ShellFolderValue -Sid $pr.Sid -Name 'Desktop'
        if ($raw) { $desk = [Environment]::ExpandEnvironmentVariables(([string]$raw -replace '%USERPROFILE%', ([string]$pr.Path).Replace('$', '$$'))) }
        if (-not $desk -or -not (Test-Path -LiteralPath $desk -PathType Container)) { $desk = Join-Path $pr.Path 'Desktop' }
        $out.Add($desk)
        if ($Kind -eq 'All') { $out.Add((Join-Path $pr.Path 'AppData\Local\Temp')) }
    }
    if ($env:PUBLIC) {
        $out.Add((Join-Path $env:PUBLIC 'Desktop'))
        $out.Add((Join-Path $env:PUBLIC 'Downloads'))
    }
    $seen = @{}
    foreach ($d in $out) {
        if (-not $d) { continue }
        $norm = $d.TrimEnd('\')
        $k = $norm.ToLowerInvariant()
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        if (Test-Path -LiteralPath $norm -PathType Container) { $norm }
    }
}

# Executables in each root and its direct subfolders (no deeper), with hard caps.
function Get-RaPortableCandidate {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][string[]]$Roots = @(),
        [int]$MaxSubfolders = 200,
        [int]$MaxPerFolder = 300,
        [int]$MaxTotal = 1000,
        [long]$MaxBytes = 209715200
    )
    $total = 0
    foreach ($r in @($Roots | Where-Object { $_ })) {
        $dirs = @($r)
        $dirs += @(Get-ChildItem -LiteralPath $r -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
            Select-Object -First $MaxSubfolders | ForEach-Object { $_.FullName })
        foreach ($d in $dirs) {
            foreach ($f in @(Get-ChildItem -LiteralPath $d -File -Filter '*.exe' -Force -ErrorAction SilentlyContinue | Select-Object -First $MaxPerFolder)) {
                if ($total -ge $MaxTotal) { return }
                if ($f.Length -gt $MaxBytes) { continue }
                $total++
                [pscustomobject]@{ Path = $f.FullName; Name = $f.Name; Length = [long]$f.Length; Created = $f.CreationTime; Modified = $f.LastWriteTime }
            }
        }
    }
}

# One evidence record. A trusted tool's file outside the install folders that is not validly signed
# by the tool's signer is a look-alike: never trusted.
function New-RaHit {
    param(
        $Match, [string]$Kind, [string]$Source, [string]$Path = '', [string]$InstallDate = '', [bool]$Running = $false,
        $Facts = $null, [hashtable]$Extra = @{}, [AllowEmptyCollection()][string[]]$InstallRoots = @()
    )
    $tool = $Match.Tool
    $signer = [string](Get-RaProp $Facts 'Signer')
    $status = [string](Get-RaProp $Facts 'SignatureStatus')
    $id = [string]$tool.Id; $name = [string]$tool.Name; $trusted = [bool]$tool.Trusted
    $matched = [string]$Match.Matched
    if ($trusted -and @('Installed', 'Service') -notcontains $Kind) {
        $inPlace = Test-RaUnder $Path $InstallRoots
        $signed = ($status -eq 'Valid') -and (Test-RaLike $signer $tool.Signers)
        if (-not $inPlace -and -not $signed) {
            $id = "$($tool.Id)-lookalike"
            $name = "Unknown program named like $($tool.Name)"
            $trusted = $false
            $matched = "$matched (named like the shop tool, but not installed or signed like it)"
        }
    }
    $h = [ordered]@{
        ToolId = $id; ToolName = $name; Trusted = $trusted; Kind = $Kind; Source = $Source; Matched = $matched
        Path = $Path; InstallDate = $InstallDate; Running = $Running; Signer = $signer; SignatureStatus = $status
    }
    foreach ($k in @($Extra.Keys)) { $h[$k] = $Extra[$k] }
    [pscustomobject]$h
}

function Find-RemoteAccessHit {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog)
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    $installRoots = @(Get-RaInstallRoot)
    $hits = New-Object System.Collections.Generic.List[object]
    $procs = @(Get-RaProcess)
    $running = @{}
    foreach ($p in $procs) { if ($p.Path) { $running[([string]$p.Path).ToLowerInvariant()] = $true } }
    # Windows binaries are matched by name only (no signature check).
    $factsFor = { param([string]$Path)
        if (-not $Path -or (Test-RaUnder $Path @($sysRoot))) { return $null }
        Get-RaCachedFacts -Path $Path
    }
    $leaf = { param([string]$Path) if ($Path) { Split-Path -Leaf $Path } else { '' } }
    $add = { param($Match, [string]$Kind, [string]$Source, [string]$Path, [string]$InstallDate, [bool]$IsRunning, $Facts, [hashtable]$Extra)
        $hits.Add((New-RaHit -Match $Match -Kind $Kind -Source $Source -Path $Path -InstallDate $InstallDate -Running $IsRunning -Facts $Facts -Extra $Extra -InstallRoots $installRoots))
    }

    foreach ($e in @(Get-ArpEntry -AllUsers)) {
        $m = Find-RemoteToolMatch -Catalog $Catalog -DisplayName ([string]$e.DisplayName) -Publisher ([string](Get-RaProp $e 'Publisher'))
        if (-not $m) { continue }
        $loc = ([string](Get-RaProp $e 'InstallLocation')).Trim().Trim('"').TrimEnd('\')
        $isRunning = $false
        if ($loc.Length -gt 3) {
            foreach ($rp in @($running.Keys)) { if ($rp.StartsWith($loc.ToLowerInvariant() + '\')) { $isRunning = $true; break } }
        }
        & $add $m 'Installed' 'Uninstall entry' ([string](Get-RaProp $e 'KeyPath')) (ConvertTo-RaDate ([string](Get-RaProp $e 'InstallDate'))) $isRunning $null @{
            DisplayName = [string]$e.DisplayName; UninstallString = [string](Get-RaProp $e 'UninstallString')
            QuietUninstallString = [string](Get-RaProp $e 'QuietUninstallString'); Scope = [string](Get-RaProp $e 'Scope'); InstallLocation = $loc
        }
    }
    foreach ($s in @(Get-RaService)) {
        $facts = & $factsFor ([string]$s.Path)
        $m = Find-RemoteToolMatch -Catalog $Catalog -ServiceName ([string]$s.Name) -ServiceDisplayName ([string]$s.DisplayName) -FileName (& $leaf ([string]$s.Path)) -Facts $facts
        if (-not $m) { continue }
        & $add $m 'Service' 'Service' ([string]$s.Path) '' ([string]$s.State -eq 'Running') $facts @{ ServiceName = [string]$s.Name; StartMode = [string]$s.StartMode }
    }
    foreach ($p in $procs) {
        $path = [string]$p.Path
        $facts = & $factsFor $path
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName ([string]$p.Name) -Facts $facts
        if (-not $m) { continue }
        $kind = 'Process'
        if ($path -and -not (Test-RaUnder $path (@($installRoots) + @($sysRoot)))) { $kind = 'Portable' }
        & $add $m $kind 'Running process' $path '' $true $facts @{ ProcessId = [int]$p.Id }
    }
    foreach ($t in @(Get-RaScheduledTask)) {
        if ([string]$t.TaskPath -like '\Microsoft\*') { continue }
        $facts = & $factsFor ([string]$t.Exe)
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName (& $leaf ([string]$t.Exe)) -Facts $facts
        if (-not $m) { continue }
        & $add $m 'Task' 'Scheduled task' ([string]$t.Exe) (ConvertTo-RaDate ([string]$t.Date)) $false $facts @{ TaskName = [string]$t.Name }
    }
    foreach ($s in @(Get-RaStartupEntry)) {
        $facts = & $factsFor ([string]$s.Exe)
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName (& $leaf ([string]$s.Exe)) -Facts $facts
        if (-not $m) { continue }
        & $add $m 'Startup' 'Startup entry' ([string]$s.Exe) '' $false $facts @{ StartupName = [string]$s.Name; StartupLocation = [string]$s.Location }
    }
    foreach ($f in @(Get-RaPortableCandidate -Roots @(Get-RaUserFolder))) {
        $facts = Get-RaCachedFacts -Path ([string]$f.Path)
        $m = Find-RemoteToolMatch -Catalog $Catalog -FileName ([string]$f.Name) -Facts $facts
        if (-not $m) { continue }
        $created = ''
        if ($f.Created -is [datetime]) { $created = $f.Created.ToString('yyyy-MM-dd') }
        & $add $m 'Portable' 'File in a user folder' ([string]$f.Path) $created ($running.ContainsKey(([string]$f.Path).ToLowerInvariant())) $facts @{ Size = [long]$f.Length }
    }
    $hits.ToArray()
}

function Get-RemoteAccessTool {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [AllowEmptyCollection()][object[]]$Hits = @())
    if (-not $PSBoundParameters.ContainsKey('Hits')) { $Hits = @(Find-RemoteAccessHit -Catalog $Catalog) }
    $order = New-Object System.Collections.Generic.List[string]
    $groups = @{}
    foreach ($h in @($Hits | Where-Object { $_ })) {
        $id = [string]$h.ToolId
        if (-not $groups.ContainsKey($id)) { $groups[$id] = New-Object System.Collections.Generic.List[object]; $order.Add($id) }
        $groups[$id].Add($h)
    }
    foreach ($id in $order) {
        $g = @($groups[$id].ToArray())
        $kinds = @()
        foreach ($x in $g) { if ($kinds -notcontains [string]$x.Kind) { $kinds += [string]$x.Kind } }
        $dates = @($g | ForEach-Object { [string]$_.InstallDate } | Where-Object { $_ } | Sort-Object)
        $evidence = @($g | ForEach-Object {
            $where = 'no path'
            if ($_.Path) { $where = [string]$_.Path }
            '{0}: {1} ({2})' -f $_.Source, $_.Matched, $where
        })
        [pscustomobject]@{
            Id = $id; Name = [string]$g[0].ToolName; Trusted = [bool]$g[0].Trusted
            Kinds = $kinds
            InstallDate = [string](@($dates) | Select-Object -First 1)
            Running = (@($g | Where-Object { $_.Running }).Count -gt 0)
            Signer = [string](@($g | ForEach-Object { [string]$_.Signer } | Where-Object { $_ }) | Select-Object -First 1)
            Entries = @($g | Where-Object { $_.Kind -eq 'Installed' })
            Services = @(@($g | Where-Object { $_.Kind -eq 'Service' } | ForEach-Object { [string]$_.ServiceName }) | Select-Object -Unique)
            ProcessIds = @(@($g | Where-Object { $_.PSObject.Properties['ProcessId'] } | ForEach-Object { [int]$_.ProcessId }) | Select-Object -Unique)
            PortableFiles = @(@($g | Where-Object { $_.Kind -eq 'Portable' -and $_.Path } | ForEach-Object { [string]$_.Path }) | Select-Object -Unique)
            Evidence = $evidence
            Hits = $g
        }
    }
}

function Format-RemoteAccessTool {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Tool)
    $parts = @("$($Tool.Name) ($(@($Tool.Kinds) -join ', '))")
    if ($Tool.InstallDate) { $parts += "since $($Tool.InstallDate)" }
    if ($Tool.Running) { $parts += 'running now' } else { $parts += 'not running' }
    if ($Tool.Signer) { $parts += "signed by $($Tool.Signer)" }
    $parts -join '; '
}
```
Replace the `Export-ModuleMember` line with:
```powershell
Export-ModuleMember -Function Get-RemoteToolCatalogPath, Read-RemoteToolCatalog, Test-RaLike, Get-RaSignerName, Find-RemoteToolMatch, Split-RaCommandLine, Clear-RaFactsCache, Get-RaFileFacts, Get-RaCachedFacts, Get-RaService, Get-RaProcess, Get-RaScheduledTask, Get-RaStartupEntry, Get-RaUserProfile, Get-RaUserFolder, Get-RaPortableCandidate, Find-RemoteAccessHit, Get-RemoteAccessTool, Format-RemoteAccessTool
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `sed -i 's/\r$//' engine/RemoteAccess.psm1 engine/remote-tools.json tests/unit/RemoteAccess.Detect.Tests.ps1`
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Detect.Tests.ps1`
Expected: PASS.
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Catalog.Tests.ps1`
Expected: PASS.
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path engine\RemoteAccess.psm1`
Expected: no findings.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add engine/RemoteAccess.psm1 engine/remote-tools.json tests/unit/RemoteAccess.Detect.Tests.ps1
git commit -m "feat(remote): detect remote-control tools by uninstall entry, service, process, task, startup and portable file

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 3: Removal round, quarantine and Verify (`engine\RemoteAccess.psm1`)

**Files:**
- Modify: `engine\RemoteAccess.psm1` (add the functions below; extend `Export-ModuleMember`)
- Create: `tests\unit\RemoteAccess.Remove.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 1-2 (`Get-RemoteAccessTool`, `Format-RemoteAccessTool`, `Split-RaCommandLine`, `Get-RaProp`), and `Invoke-Tool` from Common.
- Produces:
  - **State.**
    - `Read-RemoteAccessState -SessionDirectory` returns `@{ asked:bool; unattended:bool; tools = @{ <id> = @{ name; kinds; installDate; running; decision; outcome; text } } }`.
    - `Save-RemoteAccessState -SessionDirectory -State` writes `<session>\remote-access.json` (the contract in File Structure).
  - **Quarantine.** `Move-ItemToQuarantine -SessionDirectory -Path [-Reason]` returns `{ original; quarantined; sha256; size; reason; movedAt }` and appends it to `<session>\quarantine\manifest.json`. It throws if the file is missing.
  - **Uninstall command.**
    - `ConvertTo-RaArgumentList -Text` emits tokens (double quotes group).
    - `Get-RaUninstallCommand -Entry <Installed hit> [-Tool <catalog tool>]` returns `{ FilePath; Arguments:string[]; Source:'msi'|'quiet'|'catalog' }` or `$null` (Ruling 6).
  - **Stopping.**
    - `Stop-RaToolProcess -ProcessIds [-WaitMs 10000] [-PollMs 250]` emits the ids still running.
    - `Stop-RaToolService -Name [-WaitMs 30000] [-PollMs 500]` returns `$true` when the service is stopped or gone. It always sets the service to disabled.
  - **Removal.**
    - `Remove-RemoteTool -Tool <summary> -Catalog -SessionDirectory [-TimeoutSec 600] [-WaitMs] [-PollMs]` returns `{ Outcome:'Removed'|'Failed'; Text; Reboot:bool }`.
    - `Invoke-RemoteToolRemoval -Catalog -SessionDirectory -Confirm <scriptblock> [-Unattended] [-TimeoutSec] [-WaitMs] [-PollMs]` returns one of:
      - `@{ Declined = $true; Detail }`;
      - `@{ NeedsReboot = <bool>; Removed = <int> }`;
      - `@{ Removed = 0 }`, when no non-trusted tool is present.
  - **Verify.** `Test-RemoteToolsRemoved -Catalog -SessionDirectory` returns `@{ Passed; Detail; Report }`. `Report` is `''`, or `Remote-control software that could not be removed: <names>. Further service is recommended.`

- [ ] **Step 1: Write the failing tests**

`tests\unit\RemoteAccess.Remove.Tests.ps1`:
```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    $script:anydeskTool = $script:cat.Tools | Where-Object { $_.Id -eq 'anydesk' }
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function New-ToolSummary {
        param([string]$Id = 'anydesk', [string]$Name = 'AnyDesk', [bool]$Trusted = $false, [object[]]$Entries = @(), [string[]]$Services = @(), [int[]]$ProcessIds = @(), [string[]]$Portable = @())
        $kinds = @(); $hits = @()
        if ($Entries.Count) { $kinds += 'Installed'; foreach ($e in $Entries) { $hits += $e } }
        if ($Services.Count) { $kinds += 'Service'; foreach ($s in $Services) { $hits += [pscustomobject]@{ Kind = 'Service'; Source = 'Service'; Path = 'C:\p\svc.exe'; ServiceName = $s } } }
        if ($Portable.Count) { $kinds += 'Portable'; foreach ($p in $Portable) { $hits += [pscustomobject]@{ Kind = 'Portable'; Source = 'File in a user folder'; Path = $p } } }
        [pscustomobject]@{ Id = $Id; Name = $Name; Trusted = $Trusted; Kinds = $kinds; InstallDate = '2026-12-10'; Running = $false; Signer = ''
            Entries = $Entries; Services = $Services; ProcessIds = $ProcessIds; PortableFiles = $Portable; Evidence = @(); Hits = $hits }
    }
    $script:entry = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\AnyDesk'
        DisplayName = 'AnyDesk'; UninstallString = '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall'; QuietUninstallString = '' }
}

Describe 'Get-RaUninstallCommand' {
    It 'turns an MSI uninstall string into a quiet msiexec /x' {
        $e = [pscustomobject]@{ UninstallString = 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'; QuietUninstallString = '' }
        $c = Get-RaUninstallCommand -Entry $e
        $c.FilePath | Should -Be 'msiexec.exe'
        $c.Arguments | Should -Be @('/x', '{11111111-2222-3333-4444-555555555555}', '/qn', '/norestart')
        $c.Source | Should -Be 'msi'
    }
    It 'uses the entry''s own quiet uninstall string' {
        $e = [pscustomobject]@{ UninstallString = '"C:\p\unins000.exe"'; QuietUninstallString = '"C:\p\unins000.exe" /VERYSILENT /SUPPRESSMSGBOXES' }
        $c = Get-RaUninstallCommand -Entry $e
        $c.FilePath | Should -Be 'C:\p\unins000.exe'
        $c.Arguments | Should -Be @('/VERYSILENT', '/SUPPRESSMSGBOXES')
        $c.Source | Should -Be 'quiet'
    }
    It 'falls back to the catalog switch with the uninstaller from the entry' {
        $c = Get-RaUninstallCommand -Entry $script:entry -Tool $script:anydeskTool
        $c.FilePath | Should -Be 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'
        $c.Arguments | Should -Be @('--remove')
        $c.Source | Should -Be 'catalog'
    }
    It 'returns nothing when there is no silent way' {
        Get-RaUninstallCommand -Entry ([pscustomobject]@{ UninstallString = '"C:\p\setup.exe" /uninstall'; QuietUninstallString = '' }) -Tool ([pscustomobject]@{ SilentArgs = '' }) | Should -BeNullOrEmpty
    }
    It 'keeps quoted arguments together' {
        @(ConvertTo-RaArgumentList '"a b" c') | Should -Be @('a b', 'c')
    }
}

Describe 'Move-ItemToQuarantine' {
    It 'moves the file into the session quarantine, records it in the manifest and never deletes' {
        Mock Remove-Item -ModuleName RemoteAccess { throw 'nothing is deleted' }
        $s = New-Dir
        $src = Join-Path (New-Dir) 'AnyDesk.exe'
        Set-Content -LiteralPath $src -Value 'fake tool'
        $hash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash.ToLowerInvariant()
        $r = Move-ItemToQuarantine -SessionDirectory $s -Path $src -Reason 'Remote-control program: AnyDesk'
        Test-Path -LiteralPath $src | Should -BeFalse
        Test-Path -LiteralPath $r.quarantined | Should -BeTrue
        $r.quarantined | Should -BeLike (Join-Path $s 'quarantine\*-AnyDesk.exe.quarantine')
        $r.sha256 | Should -Be $hash
        $src2 = Join-Path (New-Dir) 'second.exe'
        Set-Content -LiteralPath $src2 -Value 'x'
        $null = Move-ItemToQuarantine -SessionDirectory $s -Path $src2
        $m = @([IO.File]::ReadAllText((Join-Path $s 'quarantine\manifest.json')) | ConvertFrom-Json | ForEach-Object { $_ })
        $m.Count | Should -Be 2
        $m[0].original | Should -Be $src
    }
    It 'throws for a missing file' {
        { Move-ItemToQuarantine -SessionDirectory (New-Dir) -Path (Join-Path $TestDrive 'none.exe') } | Should -Throw '*not found*'
    }
}

Describe 'Stopping a tool' {
    It 'stops and disables a service within the wait' {
        $script:state = 'Running'
        $script:calls = New-Object System.Collections.Generic.List[string]
        Mock Get-Service -ModuleName RemoteAccess { [pscustomobject]@{ Name = $Name; Status = $script:state } }
        Mock Invoke-Tool -ModuleName RemoteAccess { $script:calls.Add((@($ArgumentList) -join ' ')); if (@($ArgumentList)[0] -eq 'stop') { $script:state = 'Stopped' }; [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        Stop-RaToolService -Name 'AnyDesk' -WaitMs 200 -PollMs 10 | Should -BeTrue
        @($script:calls) | Should -Be @('stop AnyDesk', 'config AnyDesk start= disabled')
    }
    It 'reports a service that does not stop, and still disables it' {
        $script:calls = New-Object System.Collections.Generic.List[string]
        Mock Get-Service -ModuleName RemoteAccess { [pscustomobject]@{ Name = $Name; Status = 'StopPending' } }
        Mock Invoke-Tool -ModuleName RemoteAccess { $script:calls.Add((@($ArgumentList) -join ' ')); [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false } }
        Stop-RaToolService -Name 'AnyDesk' -WaitMs 50 -PollMs 10 | Should -BeFalse
        @($script:calls)[-1] | Should -Be 'config AnyDesk start= disabled'
    }
    It 'ends processes and returns the ones still running' {
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Get-Process -ModuleName RemoteAccess { if ($Id -eq 2) { [pscustomobject]@{ Id = 2 } } }
        @(Stop-RaToolProcess -ProcessIds @(1, 2) -WaitMs 50 -PollMs 10) | Should -Be @(2)
        Should -Invoke Stop-Process -ModuleName RemoteAccess -Times 2 -Exactly
    }
}

Describe 'Invoke-RemoteToolRemoval and Test-RemoteToolsRemoved' {
    BeforeEach {
        $script:dir = New-Dir
        $script:present = $true
        $script:tool = New-ToolSummary -Entries @($script:entry) -Services @('AnyDesk') -ProcessIds @(4242)
        $script:shop = $null
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = $true
        $script:exit = 0
        $script:confirm = { param($m) $script:asked.Add($m); $script:answer }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { $list = @(); if ($script:present) { $list += $script:tool }; if ($script:shop) { $list += $script:shop }; $list }
        Mock Stop-RaToolProcess -ModuleName RemoteAccess { }
        Mock Stop-RaToolService -ModuleName RemoteAccess { $true }
        $script:run = New-Object System.Collections.Generic.List[string]
        Mock Invoke-Tool -ModuleName RemoteAccess {
            $script:run.Add("$FilePath $(@($ArgumentList) -join ' ')")
            if (@(0, 3010) -contains $script:exit) { if ($script:exit -eq 0) { $script:present = $false } }
            [pscustomobject]@{ ExitCode = $script:exit; Output = ''; TimedOut = $false }
        }
    }
    It 'asks once per tool, stops it, uninstalls it silently and records it as removed' {
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Removed | Should -Be 1
        $r.NeedsReboot | Should -BeFalse
        $script:asked.Count | Should -Be 1
        $script:asked[0] | Should -Match '^Remove remote-control program: AnyDesk \(Installed, Service\); since 2026-12-10'
        $script:asked[0] | Should -Match 'cannot be undone'
        @($script:run) | Should -Be @('C:\Program Files (x86)\AnyDesk\AnyDesk.exe --remove')
        Should -Invoke Stop-RaToolProcess -ModuleName RemoteAccess -Times 1 -ParameterFilter { @($ProcessIds) -contains 4242 }
        Should -Invoke Stop-RaToolService -ModuleName RemoteAccess -Times 1 -ParameterFilter { $Name -eq 'AnyDesk' }
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].decision | Should -Be 'approved'
        $s.tools['anydesk'].outcome | Should -Be 'Removed'
        $v = Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Report | Should -Be ''
    }
    It 'keeps a declined tool and returns Declined without changing anything' {
        $script:answer = $false
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Declined | Should -BeTrue
        $script:run.Count | Should -Be 0
        Should -Invoke Stop-RaToolService -ModuleName RemoteAccess -Times 0
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].decision | Should -Be 'declined'
        $s.tools['anydesk'].outcome | Should -Be 'Kept'
    }
    It 'does not ask at all when unattended' {
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm -Unattended
        $r.Declined | Should -BeTrue
        $script:asked.Count | Should -Be 0
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.unattended | Should -BeTrue
        $s.tools['anydesk'].decision | Should -Be 'not-asked'
        $s.tools['anydesk'].outcome | Should -Be 'NotRemoved'
    }
    It 'never offers the trusted shop tool' {
        $script:present = $false
        $script:shop = New-ToolSummary -Id 'kaseya' -Name 'Kaseya agent' -Trusted $true -Services @('Kaseya Agent')
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Removed | Should -Be 0
        $script:asked.Count | Should -Be 0
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools.Count | Should -Be 0
        $v = Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
    }
    It 'records a failing uninstaller and Verify names the tool for the customer' {
        $script:exit = 1603
        $null = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $s = Read-RemoteAccessState -SessionDirectory $script:dir
        $s.tools['anydesk'].outcome | Should -Be 'Failed'
        $s.tools['anydesk'].text | Should -Match 'exit code 1603'
        $s.tools['anydesk'].text | Should -Match 'Still present'
        $v = Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Report | Should -Be 'Remote-control software that could not be removed: AnyDesk. Further service is recommended.'
        $v.Detail | Should -Match 'Removed 0 of 1'
    }
    It 'asks for a restart when the uninstaller needs one' {
        $script:exit = 3010
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.NeedsReboot | Should -BeTrue
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].text | Should -Match 'A restart finishes the removal'
    }
    It 'moves a portable copy to quarantine' {
        $p = Join-Path (New-Dir) 'AnyDesk.exe'
        Set-Content -LiteralPath $p -Value 'portable'
        $script:tool = New-ToolSummary -Portable @($p)
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { if (Test-Path -LiteralPath $script:tool.PortableFiles[0]) { @($script:tool) } }
        $r = Invoke-RemoteToolRemoval -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Removed | Should -Be 1
        Test-Path -LiteralPath $p | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Join-Path $script:dir 'quarantine') -Filter '*.quarantine').Count | Should -Be 1
        $script:run.Count | Should -Be 0
    }
    It 'Verify fails before the review happened' {
        (Test-RemoteToolsRemoved -Catalog $script:cat -SessionDirectory $script:dir).Passed | Should -BeFalse
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Remove.Tests.ps1`
Expected: FAIL (`Get-RaUninstallCommand` is not defined).

- [ ] **Step 3: Implement removal**

Add to `engine\RemoteAccess.psm1`, above `Export-ModuleMember`:
```powershell
# ---- Removal (changes the PC; only tools the technician ticked) ----

function Read-RemoteAccessState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    $st = @{ asked = $false; unattended = $false; tools = @{} }
    $p = Join-Path $SessionDirectory 'remote-access.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $st.asked = [bool](Get-RaProp $doc 'asked')
    $st.unattended = [bool](Get-RaProp $doc 'unattended')
    $tools = Get-RaProp $doc 'tools'
    if ($tools) {
        foreach ($q in $tools.PSObject.Properties) {
            $v = $q.Value
            $st.tools[$q.Name] = @{
                name = [string](Get-RaProp $v 'name')
                kinds = @(@(Get-RaProp $v 'kinds') | Where-Object { $_ } | ForEach-Object { [string]$_ })
                installDate = [string](Get-RaProp $v 'installDate'); running = [bool](Get-RaProp $v 'running')
                decision = [string](Get-RaProp $v 'decision'); outcome = [string](Get-RaProp $v 'outcome'); text = [string](Get-RaProp $v 'text')
            }
        }
    }
    $st
}

function Save-RemoteAccessState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $doc = [ordered]@{ asked = [bool]$State.asked; unattended = [bool]$State.unattended; tools = $State.tools }
    [IO.File]::WriteAllText((Join-Path $SessionDirectory 'remote-access.json'), (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
}

# Never deletes: the file is moved (renamed so it cannot be started) and recorded with its hash.
function Move-ItemToQuarantine {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][string]$Path, [string]$Reason = '')
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "File not found: $Path" }
    $dir = Join-Path $SessionDirectory 'quarantine'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $item = Get-Item -LiteralPath $Path -Force
    $hash = ''
    try { $hash = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant() } catch { $hash = '' }
    $dest = Join-Path $dir ('{0}-{1}.quarantine' -f [guid]::NewGuid().ToString('N').Substring(0, 8), $item.Name)
    Move-Item -LiteralPath $item.FullName -Destination $dest -ErrorAction Stop
    $entry = [pscustomobject]([ordered]@{ original = $item.FullName; quarantined = $dest; sha256 = $hash; size = [long]$item.Length; reason = $Reason; movedAt = (Get-Date).ToString('o') })
    $manifest = Join-Path $dir 'manifest.json'
    $list = @()
    if (Test-Path -LiteralPath $manifest -PathType Leaf) {
        try { $list = @([IO.File]::ReadAllText($manifest, [Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ }) } catch { $list = @() }
    }
    $list += $entry
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject @($list) -Depth 4), (New-Object Text.UTF8Encoding $false))
    $entry
}

function ConvertTo-RaArgumentList {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    foreach ($m in [regex]::Matches([string]$Text, '"([^"]*)"|(\S+)')) {
        if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
    }
}

# Ruling 6: MSI product code, then the entry's quiet string, then the catalog switch; otherwise none.
function Get-RaUninstallCommand {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Entry, $Tool = $null)
    $quiet = [string](Get-RaProp $Entry 'QuietUninstallString')
    $plain = [string](Get-RaProp $Entry 'UninstallString')
    $msi = [regex]::Match("$quiet $plain", '(?i)msiexec(?:\.exe)?"?\s+.*?/[xi]\s*"?(\{[0-9A-F-]{36}\})')
    if ($msi.Success) {
        return [pscustomobject]@{ FilePath = 'msiexec.exe'; Arguments = @('/x', $msi.Groups[1].Value, '/qn', '/norestart'); Source = 'msi' }
    }
    if ($quiet.Trim()) {
        $s = Split-RaCommandLine -CommandLine $quiet
        return [pscustomobject]@{ FilePath = $s.Exe; Arguments = @(ConvertTo-RaArgumentList $s.Rest); Source = 'quiet' }
    }
    $silent = [string](Get-RaProp $Tool 'SilentArgs')
    if ($plain.Trim() -and $silent.Trim()) {
        $s = Split-RaCommandLine -CommandLine $plain
        return [pscustomobject]@{ FilePath = $s.Exe; Arguments = @(ConvertTo-RaArgumentList $silent); Source = 'catalog' }
    }
    $null
}

function Stop-RaToolProcess {
    [CmdletBinding()]
    param([AllowEmptyCollection()][int[]]$ProcessIds = @(), [int]$WaitMs = 10000, [int]$PollMs = 250)
    foreach ($id in @($ProcessIds)) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
    $deadline = (Get-Date).AddMilliseconds($WaitMs)
    while ($true) {
        $left = @(@($ProcessIds) | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
        if ($left.Count -eq 0 -or (Get-Date) -ge $deadline) { return $left }
        Start-Sleep -Milliseconds $PollMs
    }
}

# sc.exe returns at once; the bounded poll decides. Disabled in every case, so a failed uninstall
# does not leave the tool starting again at the next boot.
function Stop-RaToolService {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [int]$WaitMs = 30000, [int]$PollMs = 500)
    if (-not (Get-Service -Name $Name -ErrorAction SilentlyContinue)) { return $true }
    $null = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'stop', $Name -TimeoutSec 60
    $deadline = (Get-Date).AddMilliseconds($WaitMs)
    $stopped = $false
    while ($true) {
        $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
        if (-not $s -or [string]$s.Status -eq 'Stopped') { $stopped = $true; break }
        if ((Get-Date) -ge $deadline) { break }
        Start-Sleep -Milliseconds $PollMs
    }
    $null = Invoke-Tool -FilePath 'sc.exe' -ArgumentList 'config', $Name, 'start=', 'disabled' -TimeoutSec 60
    $stopped
}

function Remove-RemoteTool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Tool, [Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory,
        [int]$TimeoutSec = 600, [int]$WaitMs = 30000, [int]$PollMs = 500
    )
    $notes = New-Object System.Collections.Generic.List[string]
    $reboot = $false
    $baseId = ([string]$Tool.Id) -replace '-lookalike$', ''
    $catTool = @($Catalog.Tools | Where-Object { $_.Id -eq $baseId }) | Select-Object -First 1
    $left = @(Stop-RaToolProcess -ProcessIds @($Tool.ProcessIds) -WaitMs ([math]::Min($WaitMs, 10000)) -PollMs ([math]::Min($PollMs, 250)))
    if ($left.Count -gt 0) { $notes.Add("Still running after stop: process id(s) $($left -join ', ').") }
    foreach ($s in @($Tool.Services)) {
        if (-not (Stop-RaToolService -Name $s -WaitMs $WaitMs -PollMs $PollMs)) { $notes.Add("Service '$s' did not stop; it was set to disabled.") }
    }
    foreach ($e in @($Tool.Entries)) {
        $label = [string](Get-RaProp $e 'DisplayName')
        $cmd = Get-RaUninstallCommand -Entry $e -Tool $catTool
        if (-not $cmd) { $notes.Add("'$label' has no silent uninstaller; remove it in Settings > Apps."); continue }
        $r = Invoke-Tool -FilePath $cmd.FilePath -ArgumentList @($cmd.Arguments) -TimeoutSec $TimeoutSec
        if ($r.TimedOut) { $notes.Add("The uninstaller for '$label' did not finish within $([int]($TimeoutSec / 60)) minutes."); continue }
        $code = [int]$r.ExitCode
        if (@(3010, 1641) -contains $code) { $reboot = $true }
        elseif (@(0, 1605) -notcontains $code) { $notes.Add("The uninstaller for '$label' ended with exit code $code.") }
    }
    foreach ($p in @($Tool.PortableFiles)) {
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try { $null = Move-ItemToQuarantine -SessionDirectory $SessionDirectory -Path $p -Reason "Remote-control program: $($Tool.Name)" }
        catch { $notes.Add("Could not move '$p' to quarantine: $($_.Exception.Message)") }
    }
    # Ruling 24: entries, services, processes and portable files count; leftover tasks and Run entries are listed.
    $still = @(Get-RemoteAccessTool -Catalog $Catalog | Where-Object { $_.Id -eq $Tool.Id })
    $active = @()
    if ($still.Count -gt 0) {
        $active = @($still[0].Hits | Where-Object { @('Installed', 'Service', 'Process', 'Portable') -contains [string]$_.Kind })
        foreach ($l in @($still[0].Hits | Where-Object { @('Task', 'Startup') -contains [string]$_.Kind })) { $notes.Add("Leftover $(([string]$l.Source).ToLower()): $($l.Path).") }
    }
    $outcome = 'Removed'
    if ($active.Count -gt 0) {
        if ($reboot) { $notes.Add('A restart finishes the removal.') }
        else {
            $outcome = 'Failed'
            $notes.Add("Still present: $(@($active | Select-Object -First 3 | ForEach-Object { "$($_.Source) $($_.Path)" }) -join '; ').")
        }
    }
    [pscustomobject]@{ Outcome = $outcome; Text = ($notes -join ' '); Reboot = $reboot }
}

function Invoke-RemoteToolRemoval {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][scriptblock]$Confirm,
        [switch]$Unattended, [int]$TimeoutSec = 600, [int]$WaitMs = 30000, [int]$PollMs = 500
    )
    $state = Read-RemoteAccessState -SessionDirectory $SessionDirectory
    $state.asked = $true
    $state.unattended = [bool]$Unattended
    # Trusted (shop) tools are never offered.
    $tools = @(Get-RemoteAccessTool -Catalog $Catalog | Where-Object { -not $_.Trusted })
    $chosen = @()
    foreach ($t in $tools) {
        $rec = @{ name = [string]$t.Name; kinds = @($t.Kinds); installDate = [string]$t.InstallDate; running = [bool]$t.Running; decision = 'declined'; outcome = 'Kept'; text = '' }
        if ($Unattended) {
            $rec.decision = 'not-asked'
            $rec.outcome = 'NotRemoved'
        } else {
            $q = 'Remove remote-control program: {0}? Uninstalling cannot be undone; portable copies are moved to quarantine.' -f (Format-RemoteAccessTool -Tool $t)
            $ok = $false
            try { $ok = [bool](& $Confirm $q) } catch { $ok = $false }
            if ($ok) { $rec.decision = 'approved'; $rec.outcome = ''; $chosen += $t }
        }
        $state.tools[[string]$t.Id] = $rec
    }
    Save-RemoteAccessState -SessionDirectory $SessionDirectory -State $state
    if ($chosen.Count -eq 0) {
        if ($tools.Count -eq 0) { return @{ Removed = 0 } }
        return @{ Declined = $true; Detail = 'No remote-control program was chosen for removal.' }
    }
    $reboot = $false
    $removed = 0
    foreach ($t in $chosen) {
        $r = $null
        try { $r = Remove-RemoteTool -Tool $t -Catalog $Catalog -SessionDirectory $SessionDirectory -TimeoutSec $TimeoutSec -WaitMs $WaitMs -PollMs $PollMs }
        catch { $r = [pscustomobject]@{ Outcome = 'Failed'; Text = "Removal error: $($_.Exception.Message)"; Reboot = $false } }
        $state.tools[[string]$t.Id].outcome = [string]$r.Outcome
        $state.tools[[string]$t.Id].text = [string]$r.Text
        if ($r.Reboot) { $reboot = $true }
        if ($r.Outcome -eq 'Removed') { $removed++ }
        Save-RemoteAccessState -SessionDirectory $SessionDirectory -State $state
    }
    @{ NeedsReboot = $reboot; Removed = $removed }
}

function Test-RemoteToolsRemoved {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory)
    $state = Read-RemoteAccessState -SessionDirectory $SessionDirectory
    if (-not $state.asked) { return @{ Passed = $false; Detail = 'Remote-control programs have not been reviewed yet.'; Report = '' } }
    $ids = @($state.tools.Keys | Sort-Object)
    if ($ids.Count -eq 0) { return @{ Passed = $true; Detail = 'No remote-control program was found.'; Report = '' } }
    $now = @(Get-RemoteAccessTool -Catalog $Catalog)
    $approved = @($ids | Where-Object { $state.tools[$_].decision -eq 'approved' })
    $left = @()
    foreach ($id in $approved) {
        $t = @($now | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
        $active = @()
        if ($t) { $active = @($t.Hits | Where-Object { @('Installed', 'Service', 'Process', 'Portable') -contains [string]$_.Kind }) }
        if ($active.Count -gt 0) { $left += $id; $state.tools[$id].outcome = 'Failed' } else { $state.tools[$id].outcome = 'Removed' }
    }
    Save-RemoteAccessState -SessionDirectory $SessionDirectory -State $state
    $nameOf = { param($Id) [string]$state.tools[$Id].name }
    $kept = @($ids | Where-Object { $state.tools[$_].decision -eq 'declined' })
    $notAsked = @($ids | Where-Object { $state.tools[$_].decision -eq 'not-asked' })
    $shop = @($now | Where-Object { $_.Trusted } | ForEach-Object { [string]$_.Name })
    $parts = @()
    if ($approved.Count -eq 0) { $parts += 'No remote-control program was chosen for removal.' }
    else { $parts += "Removed $($approved.Count - $left.Count) of $($approved.Count) chosen program(s)." }
    if ($left.Count -gt 0) { $parts += "Still present: $(@($left | ForEach-Object { "$(& $nameOf $_) ($($state.tools[$_].text))" }) -join '; ')." }
    if ($kept.Count -gt 0) { $parts += "Kept at the technician's choice: $(@($kept | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    if ($notAsked.Count -gt 0) { $parts += "Not reviewed (unattended run): $(@($notAsked | ForEach-Object { & $nameOf $_ }) -join ', ')." }
    if ($shop.Count -gt 0) { $parts += "Shop tool left in place: $($shop -join ', ')." }
    $report = ''
    if ($left.Count -gt 0) { $report = "Remote-control software that could not be removed: $(@($left | ForEach-Object { & $nameOf $_ }) -join ', '). Further service is recommended." }
    @{ Passed = ($approved.Count -gt 0 -and $left.Count -eq 0); Detail = ($parts -join ' '); Report = $report }
}
```
Replace the `Export-ModuleMember` line with:
```powershell
Export-ModuleMember -Function Get-RemoteToolCatalogPath, Read-RemoteToolCatalog, Test-RaLike, Get-RaSignerName, Find-RemoteToolMatch, Split-RaCommandLine, Clear-RaFactsCache, Get-RaFileFacts, Get-RaCachedFacts, Get-RaService, Get-RaProcess, Get-RaScheduledTask, Get-RaStartupEntry, Get-RaUserProfile, Get-RaUserFolder, Get-RaPortableCandidate, Find-RemoteAccessHit, Get-RemoteAccessTool, Format-RemoteAccessTool, Read-RemoteAccessState, Save-RemoteAccessState, Move-ItemToQuarantine, ConvertTo-RaArgumentList, Get-RaUninstallCommand, Stop-RaToolProcess, Stop-RaToolService, Remove-RemoteTool, Invoke-RemoteToolRemoval, Test-RemoteToolsRemoved
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `sed -i 's/\r$//' engine/RemoteAccess.psm1 tests/unit/RemoteAccess.Remove.Tests.ps1`
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Remove.Tests.ps1`
Expected: PASS.
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\RemoteAccess.Detect.Tests.ps1`
Expected: PASS.
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path engine\RemoteAccess.psm1`
Expected: no findings.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add engine/RemoteAccess.psm1 tests/unit/RemoteAccess.Remove.Tests.ps1
git commit -m "feat(remote): per-tool removal round with bounded stops, silent uninstall, quarantine and Verify

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 4: The `Security.RemoteAccess` fix

**Files:**
- Create: `fixes\Security.RemoteAccess.ps1`, `tests\unit\Fix.Security.RemoteAccess.E2E.Tests.ps1`
- Modify: `labor-times.json` (add the fix's step)

**Interfaces:**
- Consumes:
  - from Tasks 1-3: `Read-RemoteToolCatalog`, `Get-RemoteAccessTool`, `Format-RemoteAccessTool`, `Invoke-RemoteToolRemoval`, `Test-RemoteToolsRemoved`;
  - from the engine: `Invoke-Fix`.
  - Context keys: `SessionDirectory`, `Confirm`, optional `Unattended:bool`, optional `ServiceWaitMs`/`ServicePollMs:int`.
- Produces:
  - fix id `Security.RemoteAccess`, area `Security / scam recovery`;
  - the step name `Choose and remove remote-control programs` (the labor key);
  - the trigger `^scam-remote-`.

- [ ] **Step 1: Write the failing end-to-end tests**

`tests\unit\Fix.Security.RemoteAccess.E2E.Tests.ps1`:
```powershell
# End to end: the real Security.RemoteAccess fix under the real Invoke-Fix. No remote tool is ever run:
# the scan, uninstallers and services are mocked.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Security.RemoteAccess.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function Get-StatusText { param($Result) & (Get-Module CustomerReport) { param($x) Get-CustomerStatusText $x } $Result }
    $script:entry = [pscustomobject]@{ Kind = 'Installed'; Source = 'Uninstall entry'; Path = 'HKLM\x\AnyDesk'; DisplayName = 'AnyDesk'
        UninstallString = '"C:\Program Files (x86)\AnyDesk\AnyDesk.exe" --uninstall'; QuietUninstallString = '' }
    $script:anydesk = [pscustomobject]@{ Id = 'anydesk'; Name = 'AnyDesk'; Trusted = $false; Kinds = @('Installed', 'Service'); InstallDate = '2026-12-10'; Running = $true
        Signer = 'AnyDesk Software GmbH'; Entries = @($script:entry); Services = @('AnyDesk'); ProcessIds = @(); PortableFiles = @(); Evidence = @('Uninstall entry: display name ''AnyDesk'' (HKLM\x\AnyDesk)')
        Hits = @($script:entry, [pscustomobject]@{ Kind = 'Service'; Source = 'Service'; Path = 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'; ServiceName = 'AnyDesk' }) }
    $script:kaseya = [pscustomobject]@{ Id = 'kaseya'; Name = 'Kaseya agent'; Trusted = $true; Kinds = @('Service'); InstallDate = ''; Running = $true; Signer = ''
        Entries = @(); Services = @('Kaseya Agent'); ProcessIds = @(); PortableFiles = @(); Evidence = @(); Hits = @([pscustomobject]@{ Kind = 'Service'; Source = 'Service'; Path = 'C:\k\AgentMon.exe'; ServiceName = 'Kaseya Agent' }) }
}

Describe 'Security.RemoteAccess under Invoke-Fix' {
    BeforeEach {
        $script:dir = New-Dir
        $script:present = $true
        $script:exit = 0
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = $true
        $script:ctx = @{
            SessionDirectory = $script:dir; TestInternet = { $true }; Unattended = $false
            Confirm = { param($m) $script:asked.Add($m); $script:answer }
            ServiceWaitMs = 200; ServicePollMs = 10
        }
        $script:scan = { $list = @($script:kaseya); if ($script:present) { $list += $script:anydesk }; $list }
        # Detect and Snapshot (caller scope) and the removal round and Verify (inside the module) see the same PC.
        Mock Get-RemoteAccessTool { & $script:scan }
        Mock Get-RemoteAccessTool -ModuleName RemoteAccess { & $script:scan }
        Mock New-Snapshot -ModuleName FixRunner { Join-Path $TestDrive 'manifest.json' }
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $true; Errors = @() } }
        Mock Get-Service -ModuleName RemoteAccess { [pscustomobject]@{ Name = $Name; Status = 'Stopped' } }
        Mock Invoke-Tool -ModuleName RemoteAccess {
            if ($FilePath -like '*AnyDesk.exe' -and $script:exit -eq 0) { $script:present = $false }
            [pscustomobject]@{ ExitCode = $script:exit; Output = ''; TimedOut = $false }
        }
        Mock Invoke-Tool { throw 'nothing runs outside the module' }
        Mock Stop-Process -ModuleName RemoteAccess { }
        Mock Move-Item -ModuleName RemoteAccess { throw 'no portable copy in these scenarios' }
    }

    It 'removes an approved tool and ends Fixed; the shop tool is never asked about' {
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Fixed'
        @($r.Steps | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Should -Be @('Choose and remove remote-control programs=Completed')
        $script:asked.Count | Should -Be 1
        $script:asked[0] | Should -Match 'AnyDesk'
        $script:asked[0] | Should -Not -Match 'Kaseya'
        $r.Message | Should -Match 'Removed 1 of 1'
        $r.Message | Should -Match 'Shop tool left in place: Kaseya agent'
        Get-StatusText $r | Should -Be 'Completed'
        Should -Invoke New-Snapshot -ModuleName FixRunner -Times 1 -ParameterFilter { @($Items | ForEach-Object { $_.Name }) -contains 'AnyDesk' -and @($Items | ForEach-Object { $_.Name }) -notcontains 'Kaseya Agent' }
    }
    It 'ends declined when the technician keeps the tool' {
        $script:answer = $false
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        $r.Message | Should -Be 'Not approved by technician.'
        Get-StatusText $r | Should -Be 'Not performed - declined by technician'
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].outcome | Should -Be 'Kept'
    }
    It 'asks nothing and changes nothing under -Yes' {
        $script:ctx.Unattended = $true
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        $script:asked.Count | Should -Be 0
        Should -Invoke Invoke-Tool -ModuleName RemoteAccess -Times 0
        (Read-RemoteAccessState -SessionDirectory $script:dir).tools['anydesk'].decision | Should -Be 'not-asked'
    }
    It 'fails with a customer note when the uninstaller fails' {
        $script:exit = 1603
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $r.ReportNote | Should -Be 'Remote-control software that could not be removed: AnyDesk. Further service is recommended.'
        $r.Message | Should -Match 'exit code 1603'
        Get-StatusText $r | Should -Be 'Could not be completed - see recommendations below'
    }
    It 'is not needed when only the shop tool is present' {
        $script:present = $false
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Match 'Shop tool left in place: Kaseya agent'
        $script:asked.Count | Should -Be 0
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.Security.RemoteAccess.E2E.Tests.ps1`
Expected: FAIL (the fix file does not exist).

- [ ] **Step 3: Write `fixes\Security.RemoteAccess.ps1`**

```powershell
@{
    Id = 'Security.RemoteAccess'
    Title = 'Remove remote-control programs'
    Summary = 'Checked for remote-control programs and removed the ones that were not wanted.'
    Area = 'Security / scam recovery'
    Risk = 'Medium'
    MayReboot = $true
    MaxMinutes = 60
    Triggers = @('^scam-remote-')
    Detect = { param($Ctx)
        $all = @(Get-RemoteAccessTool -Catalog (Read-RemoteToolCatalog))
        $flagged = @($all | Where-Object { -not $_.Trusted })
        $shop = @($all | Where-Object { $_.Trusted } | ForEach-Object { [string]$_.Name })
        $note = ''
        if ($shop.Count -gt 0) { $note = " Shop tool left in place: $($shop -join ', ')." }
        if ($flagged.Count -eq 0) { return @{ Applies = $false; Why = "No remote-control program found.$note" } }
        @{ Applies = $true; Why = "Remote-control program(s) found: $(@($flagged | ForEach-Object { Format-RemoteAccessTool -Tool $_ }) -join ' | ').$note" }
    }
    # Spec D: snapshots cover the flagged tools' services (never the shop tool's).
    Snapshot = { param($Ctx)
        $names = @(Get-RemoteAccessTool -Catalog (Read-RemoteToolCatalog) | Where-Object { -not $_.Trusted } | ForEach-Object { @($_.Services) } | Where-Object { $_ } | Select-Object -Unique)
        @($names | ForEach-Object { @{ Type = 'Service'; Name = [string]$_ } })
    }
    Steps = @(
        @{
            Name = 'Choose and remove remote-control programs'
            Run = { param($Ctx)
                $waitMs = 30000; $pollMs = 500; $unattended = $false
                if ($Ctx -is [hashtable]) {
                    if ($Ctx['ServiceWaitMs'] -is [int]) { $waitMs = $Ctx['ServiceWaitMs'] }
                    if ($Ctx['ServicePollMs'] -is [int]) { $pollMs = $Ctx['ServicePollMs'] }
                    if ($Ctx['Unattended'] -is [bool]) { $unattended = $Ctx['Unattended'] }
                }
                # One question per tool; under -Yes nothing is asked and the step comes back Declined.
                Invoke-RemoteToolRemoval -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory -Confirm $Ctx.Confirm -Unattended:$unattended -WaitMs $waitMs -PollMs $pollMs
            }
        }
    )
    Verify = { param($Ctx)
        Test-RemoteToolsRemoved -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory
    }
}
```

In `labor-times.json`, add inside `"fixes"` (after the `"Update.Apps"` entry, with a comma after its closing brace):
```json
    "Security.RemoteAccess": {
      "Choose and remove remote-control programs": 20
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `sed -i 's/\r$//' fixes/Security.RemoteAccess.ps1 labor-times.json tests/unit/Fix.Security.RemoteAccess.E2E.Tests.ps1`
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.Security.RemoteAccess.E2E.Tests.ps1`
Expected: PASS.
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\FixLibrary.Tests.ps1`
Expected: PASS. The library loads the new file, and its name matches its id.
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path fixes\Security.RemoteAccess.ps1`
Expected: no findings.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add fixes/Security.RemoteAccess.ps1 labor-times.json tests/unit/Fix.Security.RemoteAccess.E2E.Tests.ps1
git commit -m "feat(fix): Security.RemoteAccess removes ticked remote-control programs, one question per tool

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 5: Scam signs and the session-start scan (`engine\ScamSigns.psm1`)

**Files:**
- Create: `engine\ScamSigns.psm1`, `tests\unit\ScamSigns.Tests.ps1`

**Interfaces:**
- Consumes:
  - from `RemoteAccess.psm1` (nested import): `Read-RemoteToolCatalog`, `Find-RemoteToolMatch`, `Get-RemoteAccessTool`, `Format-RemoteAccessTool`, `Get-RaService`, `Get-RaScheduledTask`, `Get-RaUserProfile`, `Get-RaUserFolder`, `Get-RaCachedFacts`, `Test-RaLike`;
  - from Common: `Get-ArpEntry`, `Get-LoadedUserSid`, `Get-InteractiveUser`.
- Produces:
  - **Sign record.** Every rule emits records shaped like this:
    ```
    { Key:'<rule>|<target>'; Rule; Category:'Accounts'|'LockOut'|'FakeSupport'|'RecentInstall'|'Info';
      Severity:'Warn'|'Info'; Title; Evidence; Action; Target; ReportText; DoneText }
    ```
    - `Action` is one of `DisableAccount`, `DisableRdp`, `DisableRemoteAssistance`, `RemoveProxy`, `RemoveHostsEntry`, `QuarantineFile`, `RemoveFirewallRule`, or `''` for report-only.
    - `ReportText` is customer text for report-only items (`''` = technician only).
    - `DoneText` is customer text once the action is done.
  - **Rule ids** (the `Rule` field, and finding keys `scam-sign-<rule>`): `recent-admin`, `rdp`, `rdp-policy`, `remote-assistance`, `remote-assistance-policy`, `firewall-rule`, `firewall-port`, `bitlocker-recent`, `legal-notice`, `support-file`, `browser-policy`, `hosts`, `proxy`, `recent-install`, `quick-assist`, `check-error`.
  - **Data sources.** Each is read-only and mockable:
    - `Get-ScamAdminData` emits `{ Name; Sid; Enabled; PasswordLastSet; LastLogon }`.
    - `Get-ScamAccountEventData [-Days]` returns `{ Readable:bool; Events:@({ Id; Sid; Time }) }`.
    - `Get-ScamRemoteSettingData` returns `{ DenyTs; DenyTsPolicy; AllowHelp; AllowHelpPolicy; EditionId }` (ints or `$null`).
    - `Get-ScamFirewallData` emits `{ Name; DisplayName; Group; Program; LocalPorts:string[] }`.
    - `Get-ScamBitLockerData [-Days]` returns `{ ProtectedDrives:string[]; FirstEvent:{ Id; Time }|$null }`.
    - `Get-ScamLegalNoticeData` emits `{ Location; Name; Text }`.
    - `Get-ScamSupportFileData` emits `{ Path; Name; Text }`.
    - `Get-ScamBrowserPolicyData` emits `{ Scope; Browser; Name; Value; Path }`.
    - `Get-ScamHostsPath` returns the hosts file path.
    - `Get-ScamHostsData` emits the hosts lines.
    - `Get-ScamProxyData` emits `{ Sid; KeyPath; ProxyEnable; ProxyServer; AutoConfigURL }`.
    - `Get-ScamQuickAssistData` emits `{ Sid; Path; LastWrite }`.
    - `Get-ScamMakerName` returns the first word of the PC maker, or `''`.
  - **Rules:** `Get-ScamRecentAdmin [-Days 30]`, `Get-ScamRemoteSetting`, `Get-ScamFirewallRule -Catalog`, `Get-ScamBitLocker [-Days]`, `Get-ScamLegalNotice`, `Get-ScamSupportFile`, `Get-ScamBrowserPolicy`, `Get-ScamHostsEntry`, `Get-ScamProxy`, `Get-ScamRecentInstall -Catalog [-Days]`, `Get-ScamQuickAssist [-Days]`.
  - **Helpers.**
    - `Test-ScamPhone -Text` returns a bool (Ruling 35).
    - `Get-ScamSign -Catalog [-Days 30]` runs every rule. A rule that throws becomes one `check-error` `Info` sign.
    - `Format-ScamBanner -Tools -Signs` emits banner lines. It emits nothing when there is no non-trusted tool and no `Warn` sign.
  - **Scan.** `Invoke-ScamScan -SessionDirectory [-Catalog] [-Days 30]`:
    - writes `<session>\scam-scan.json` (the contract in File Structure) and `<session>\scam-check.md`;
    - returns `{ Tools; Signs; Alert:bool; FindingKeys:string[]; Banner:string[] }`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ScamSigns.Tests.ps1`:
```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
}

Describe 'Scam sign rules' {
    BeforeEach {
        # Every data source starts empty: no rule touches this PC.
        Mock Get-ScamAdminData -ModuleName ScamSigns { }
        Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $true; Events = @() } }
        Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 1; DenyTsPolicy = $null; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'Professional' } }
        Mock Get-ScamFirewallData -ModuleName ScamSigns { }
        Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @(); FirstEvent = $null } }
        Mock Get-ScamLegalNoticeData -ModuleName ScamSigns { }
        Mock Get-ScamSupportFileData -ModuleName ScamSigns { }
        Mock Get-ScamBrowserPolicyData -ModuleName ScamSigns { }
        Mock Get-ScamHostsData -ModuleName ScamSigns { }
        Mock Get-ScamProxyData -ModuleName ScamSigns { }
        Mock Get-ScamQuickAssistData -ModuleName ScamSigns { }
        Mock Get-ScamMakerName -ModuleName ScamSigns { 'Dell' }
        Mock Get-ArpEntry -ModuleName ScamSigns { }
        Mock Get-RaService -ModuleName ScamSigns { }
        Mock Get-RaScheduledTask -ModuleName ScamSigns { }
        Mock Get-RaCachedFacts -ModuleName ScamSigns { $null }
        Mock Get-InteractiveUser -ModuleName ScamSigns { [pscustomobject]@{ UserName = 'PC\Owner'; Sid = 'S-1-5-21-9-9-9-1001'; ProfilePath = 'C:\Users\Owner' } }
    }

    It 'returns nothing on a clean PC' {
        @(Get-ScamSign -Catalog $script:cat).Count | Should -Be 0
    }

    Context 'accounts and access' {
        It 'flags an administrator created in the last 30 days and offers to disable it' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date).AddYears(-1); LastLogon = (Get-Date) },
                [pscustomobject]@{ Name = 'helpdesk'; Sid = 'S-1-5-21-9-9-9-1005'; Enabled = $true; PasswordLastSet = (Get-Date).AddDays(-3); LastLogon = $null }) }
            Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $true; Events = @([pscustomobject]@{ Id = 4720; Sid = 'S-1-5-21-9-9-9-1005'; Time = (Get-Date).AddDays(-3) }) } }
            $s = @(Get-ScamRecentAdmin)
            $s.Count | Should -Be 1
            $s[0].Rule | Should -Be 'recent-admin'
            $s[0].Action | Should -Be 'DisableAccount'
            $s[0].Target | Should -Be 'S-1-5-21-9-9-9-1005'
            $s[0].Evidence | Should -Match 'created'
            $s[0].DoneText | Should -Be 'Turned off a recently added administrator account.'
        }
        It 'shows but never offers the signed-in user or the only enabled administrator' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @([pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date); LastLogon = (Get-Date) }) }
            Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $true; Events = @([pscustomobject]@{ Id = 4732; Sid = 'S-1-5-21-9-9-9-1001'; Time = (Get-Date).AddDays(-1) }) } }
            $s = @(Get-ScamRecentAdmin)
            $s[0].Action | Should -Be ''
            $s[0].Evidence | Should -Match 'Not offered for disabling: the signed-in user'
        }
        It 'falls back to a new password and no sign-in when the Security log cannot be read' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date).AddYears(-1); LastLogon = (Get-Date) },
                [pscustomobject]@{ Name = 'support'; Sid = 'S-1-5-21-9-9-9-1006'; Enabled = $true; PasswordLastSet = (Get-Date).AddDays(-2); LastLogon = $null }) }
            Mock Get-ScamAccountEventData -ModuleName ScamSigns { [pscustomobject]@{ Readable = $false; Events = @() } }
            @(Get-ScamRecentAdmin | ForEach-Object { $_.Target }) | Should -Be @('S-1-5-21-9-9-9-1006')
        }
        It 'does not flag administrators with no recent creation event' {
            Mock Get-ScamAdminData -ModuleName ScamSigns { @([pscustomobject]@{ Name = 'Owner'; Sid = 'S-1-5-21-9-9-9-1001'; Enabled = $true; PasswordLastSet = (Get-Date).AddDays(-2); LastLogon = (Get-Date) }) }
            @(Get-ScamRecentAdmin).Count | Should -Be 0
        }
        It 'offers to turn off Remote Desktop (Warn) and Remote Assistance (Info)' {
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = $null; AllowHelp = 1; AllowHelpPolicy = $null; EditionId = 'Professional' } }
            $s = @(Get-ScamRemoteSetting)
            @($s | ForEach-Object { "$($_.Rule)/$($_.Severity)/$($_.Action)" }) | Should -Be @('rdp/Warn/DisableRdp', 'remote-assistance/Info/DisableRemoteAssistance')
        }
        It 'reports a policy-forced Remote Desktop without an action, and ignores RDP on Home' {
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = 0; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'Professional' } }
            $s = @(Get-ScamRemoteSetting)
            $s[0].Rule | Should -Be 'rdp-policy'
            $s[0].Action | Should -Be ''
            Mock Get-ScamRemoteSettingData -ModuleName ScamSigns { [pscustomobject]@{ DenyTs = 0; DenyTsPolicy = $null; AllowHelp = 0; AllowHelpPolicy = $null; EditionId = 'Core' } }
            @(Get-ScamRemoteSetting).Count | Should -Be 0
        }
        It 'flags firewall rules for catalog programs and remote-control ports, and skips built-in and shop rules' {
            Mock Get-ScamFirewallData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Name = 'R1'; DisplayName = 'AnyDesk'; Group = ''; Program = 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'; LocalPorts = @('Any') },
                [pscustomobject]@{ Name = 'R2'; DisplayName = 'VNC'; Group = ''; Program = ''; LocalPorts = @('5900') },
                [pscustomobject]@{ Name = 'R3'; DisplayName = 'Remote Desktop'; Group = '@FirewallAPI.dll,-28752'; Program = 'C:\x\AnyDesk.exe'; LocalPorts = @('3389') },
                [pscustomobject]@{ Name = 'R4'; DisplayName = 'Kaseya'; Group = ''; Program = 'C:\k\AgentMon.exe'; LocalPorts = @('Any') },
                [pscustomobject]@{ Name = 'R5'; DisplayName = 'Game'; Group = ''; Program = 'C:\g\game.exe'; LocalPorts = @('27015') }) }
            $s = @(Get-ScamFirewallRule -Catalog $script:cat)
            @($s | ForEach-Object { "$($_.Rule)/$($_.Target)/$($_.Action)" }) | Should -Be @('firewall-rule/R1/RemoveFirewallRule', 'firewall-port/R2/')
        }
    }

    Context 'lock-out tricks' {
        It 'reports BitLocker turned on recently, without an action and with customer text' {
            Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @('C:'); FirstEvent = [pscustomobject]@{ Id = 775; Time = (Get-Date).AddDays(-4) } } }
            $s = @(Get-ScamBitLocker)
            $s.Count | Should -Be 1
            $s[0].Severity | Should -Be 'Warn'
            $s[0].Action | Should -Be ''
            $s[0].Evidence | Should -Match 'id 775'
            $s[0].Evidence | Should -Match 'Keys were not read'
            $s[0].ReportText | Should -Match 'recovery key'
        }
        It 'does not report BitLocker without a recent event or without protection' {
            Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @('C:'); FirstEvent = $null } }
            @(Get-ScamBitLocker).Count | Should -Be 0
            Mock Get-ScamBitLockerData -ModuleName ScamSigns { [pscustomobject]@{ ProtectedDrives = @(); FirstEvent = [pscustomobject]@{ Id = 775; Time = (Get-Date) } } }
            @(Get-ScamBitLocker).Count | Should -Be 0
        }
        It 'reports a sign-in notice with a phone number, and ignores one without' {
            Mock Get-ScamLegalNoticeData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Location = 'HKLM:\x'; Name = 'LegalNoticeText'; Text = 'Your PC is locked. Call Microsoft Support at 1-888-555-0123.' },
                [pscustomobject]@{ Location = 'HKLM:\x'; Name = 'LegalNoticeCaption'; Text = 'Company policy' }) }
            $s = @(Get-ScamLegalNotice)
            $s.Count | Should -Be 1
            $s[0].ReportText | Should -Match 'phone number'
        }
    }

    Context 'fake-support traces' {
        It 'flags a support shortcut with a phone number and offers quarantine' {
            Mock Get-ScamSupportFileData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Path = 'C:\Users\Owner\Desktop\Microsoft Support.url'; Name = 'Microsoft Support.url'; Text = "[InternetShortcut]`r`nURL=https://help.example/ Call (844) 555-0199" },
                [pscustomobject]@{ Path = 'C:\Users\Owner\Desktop\notes.txt'; Name = 'notes.txt'; Text = 'Windows update notes, build 10.0.19045.1234' },
                [pscustomobject]@{ Path = 'C:\Users\Owner\Desktop\pizza.txt'; Name = 'pizza.txt'; Text = 'Pizza 212-555-0100' }) }
            $s = @(Get-ScamSupportFile)
            $s.Count | Should -Be 1
            $s[0].Action | Should -Be 'QuarantineFile'
            $s[0].Target | Should -Be 'C:\Users\Owner\Desktop\Microsoft Support.url'
        }
        It 'flags hosts lines that redirect Microsoft, bank or antivirus names, and nothing else' {
            Mock Get-ScamHostsData -ModuleName ScamSigns { @('# 1.2.3.4 microsoft.com', '127.0.0.1 localhost', '0.0.0.0 www.malwarebytes.com', '10.1.1.1 login.mybank.com  # x', '192.168.1.5 nas.home') }
            $s = @(Get-ScamHostsEntry)
            @($s | ForEach-Object { $_.Target }) | Should -Be @('0.0.0.0 www.malwarebytes.com', '10.1.1.1 login.mybank.com  # x')
            $s[0].Action | Should -Be 'RemoveHostsEntry'
            $s[0].DoneText | Should -Be 'Removed a redirect to a fake support website.'
        }
        It 'flags a manual proxy or proxy script per user hive' {
            Mock Get-ScamProxyData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1001'; KeyPath = 'Registry::HKEY_USERS\S-1-5-21-9-9-9-1001\Software\Microsoft\Windows\CurrentVersion\Internet Settings'; ProxyEnable = 1; ProxyServer = '10.9.9.9:8080'; AutoConfigURL = '' },
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1002'; KeyPath = 'k2'; ProxyEnable = 0; ProxyServer = 'old:1'; AutoConfigURL = '' }) }
            $s = @(Get-ScamProxy)
            $s.Count | Should -Be 1
            $s[0].Action | Should -Be 'RemoveProxy'
            $s[0].Evidence | Should -Match '10.9.9.9:8080'
        }
        It 'grades browser policy values: support-like is Warn, others Info' {
            Mock Get-ScamBrowserPolicyData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Chrome'; Name = 'HomepageLocation'; Value = 'http://windows-help-desk.example'; Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome' },
                [pscustomobject]@{ Scope = 'Machine'; Browser = 'Edge'; Name = 'ExtensionInstallForcelist'; Value = 'abcdefghijklmnopabcdefghijklmnop;https://edge.example/update'; Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist' }) }
            $s = @(Get-ScamBrowserPolicy)
            @($s | ForEach-Object { $_.Severity }) | Should -Be @('Warn', 'Info')
            @($s | ForEach-Object { $_.Action }) | Should -Be @('', '')
            $s[0].ReportText | Should -Not -BeNullOrEmpty
            $s[1].ReportText | Should -Be ''
        }
        It 'reports recent Quick Assist evidence only' {
            Mock Get-ScamQuickAssistData -ModuleName ScamSigns { @(
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1001'; Path = 'C:\Users\Owner\AppData\Local\Temp\QuickAssist\EBWebView\Default\History'; LastWrite = (Get-Date).AddDays(-2) },
                [pscustomobject]@{ Sid = 'S-1-5-21-9-9-9-1002'; Path = 'C:\Users\Other\AppData\Local\Temp\QuickAssist\EBWebView\Default\History'; LastWrite = (Get-Date).AddDays(-90) }) }
            $s = @(Get-ScamQuickAssist)
            $s.Count | Should -Be 1
            $s[0].Rule | Should -Be 'quick-assist'
            $s[0].Action | Should -Be ''
        }
    }

    Context 'recent installs' {
        It 'flags recent unsigned or unknown programs, services and tasks, and skips known publishers, old items and remote tools' {
            $recent = (Get-Date).AddDays(-5).ToString('yyyyMMdd')
            Mock Get-ArpEntry -ModuleName ScamSigns { @(
                [pscustomobject]@{ DisplayName = 'PC Speed Booster'; Publisher = 'Unknown Ltd'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\a' },
                [pscustomobject]@{ DisplayName = 'Microsoft Edge'; Publisher = 'Microsoft Corporation'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\b' },
                [pscustomobject]@{ DisplayName = 'Old App'; Publisher = 'Unknown Ltd'; InstallDate = '20200101'; DisplayIcon = ''; KeyPath = 'HKLM\c' },
                [pscustomobject]@{ DisplayName = 'AnyDesk'; Publisher = 'AnyDesk Software GmbH'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\d' },
                [pscustomobject]@{ DisplayName = 'Dell SupportAssist'; Publisher = 'Dell Inc.'; InstallDate = $recent; DisplayIcon = ''; KeyPath = 'HKLM\e' }) }
            Mock Get-RaScheduledTask -ModuleName ScamSigns { @([pscustomobject]@{ Name = '\Cleaner'; TaskPath = '\'; Exe = ''; Date = (Get-Date).AddDays(-2).ToString('s'); Author = '' }) }
            $s = @(Get-ScamRecentInstall -Catalog $script:cat)
            @($s | ForEach-Object { $_.Title }) | Should -Be @('Recently installed: PC Speed Booster', 'Recently added scheduled task: \Cleaner')
            $s[0].Category | Should -Be 'RecentInstall'
            $s[0].ReportText | Should -Be ''
        }
        It 'uses the program file signature when there is one' {
            $recent = (Get-Date).AddDays(-5).ToString('yyyyMMdd')
            $icon = Join-Path $TestDrive 'tool.exe'
            Set-Content -LiteralPath $icon -Value 'x'
            Mock Get-ArpEntry -ModuleName ScamSigns { @([pscustomobject]@{ DisplayName = 'Signed Tool'; Publisher = 'Microsoft Corporation'; InstallDate = $recent; DisplayIcon = "$icon,0"; KeyPath = 'HKLM\f' }) }
            Mock Get-RaCachedFacts -ModuleName ScamSigns { [pscustomobject]@{ Signer = 'Shady Ltd'; SignatureStatus = 'Valid'; Product = ''; OriginalName = '' } }
            (@(Get-ScamRecentInstall -Catalog $script:cat))[0].Evidence | Should -Match "signed by 'Shady Ltd'"
        }
    }

    It 'turns a failing rule into one check-error note' {
        Mock Get-ScamHostsData -ModuleName ScamSigns { throw 'access denied' }
        $s = @(Get-ScamSign -Catalog $script:cat)
        $s.Count | Should -Be 1
        $s[0].Rule | Should -Be 'check-error'
        $s[0].Severity | Should -Be 'Info'
    }
}

Describe 'Test-ScamPhone' {
    It 'recognises <Text> as <Expected>' -ForEach @(
        @{ Text = 'Call 1-888-555-0123 now'; Expected = $true }
        @{ Text = '(844) 555 0199'; Expected = $true }
        @{ Text = 'UK +44 20 7946 0958'; Expected = $true }
        @{ Text = 'Version 10.0.19045.1234'; Expected = $false }
        @{ Text = 'KB5034441'; Expected = $false }
        @{ Text = 'no number here'; Expected = $false }
    ) {
        Test-ScamPhone -Text $Text | Should -Be $Expected
    }
}

Describe 'Invoke-ScamScan' {
    BeforeEach {
        $script:dir = New-Dir
        $script:anydesk = [pscustomobject]@{ Id = 'anydesk'; Name = 'AnyDesk'; Trusted = $false; Kinds = @('Portable'); InstallDate = '2026-12-11'; Running = $true; Signer = 'AnyDesk Software GmbH'
            Entries = @(); Services = @(); ProcessIds = @(1); PortableFiles = @('C:\Users\Owner\Downloads\AnyDesk.exe'); Evidence = @("File in a user folder: file name 'AnyDesk.exe' (C:\Users\Owner\Downloads\AnyDesk.exe)"); Hits = @() }
        $script:kaseya = [pscustomobject]@{ Id = 'kaseya'; Name = 'Kaseya agent'; Trusted = $true; Kinds = @('Service'); InstallDate = ''; Running = $true; Signer = ''
            Entries = @(); Services = @('Kaseya Agent'); ProcessIds = @(); PortableFiles = @(); Evidence = @('Service: x'); Hits = @() }
        $script:signs = @()
        Mock Get-RemoteAccessTool -ModuleName ScamSigns { @($script:kaseya, $script:anydesk) }
        Mock Get-ScamSign -ModuleName ScamSigns { @($script:signs) }
    }
    It 'writes the scan file and the technician report, raises the alert and returns finding keys and a banner' {
        $script:signs = @([pscustomobject]@{ Key = 'rdp|rdp'; Rule = 'rdp'; Category = 'Accounts'; Severity = 'Warn'; Title = 'Remote Desktop is turned on'; Evidence = 'fDenyTSConnections = 0.'; Action = 'DisableRdp'; Target = 'rdp'; ReportText = ''; DoneText = 'Turned off Remote Desktop.' })
        $r = Invoke-ScamScan -SessionDirectory $script:dir -Catalog $script:cat
        $r.Alert | Should -BeTrue
        $r.FindingKeys | Should -Be @('scam-remote-anydesk', 'scam-sign-rdp')
        ($r.Banner -join "`n") | Should -Match 'POSSIBLE SCAM / REMOTE ACCESS'
        ($r.Banner -join "`n") | Should -Match 'Remote-control program: AnyDesk \(Portable\)'
        ($r.Banner -join "`n") | Should -Match 'Shop tool \(left in place\): Kaseya agent'
        $doc = [IO.File]::ReadAllText((Join-Path $script:dir 'scam-scan.json')) | ConvertFrom-Json
        @($doc.tools | ForEach-Object { "$($_.id)=$($_.trusted)" }) | Should -Be @('kaseya=True', 'anydesk=False')
        @($doc.signs)[0].doneText | Should -Be 'Turned off Remote Desktop.'
        Get-Content -LiteralPath (Join-Path $script:dir 'scam-check.md') -Raw | Should -Match 'AnyDesk'
    }
    It 'stays quiet with only the shop tool and Info notes' {
        Mock Get-RemoteAccessTool -ModuleName ScamSigns { @($script:kaseya) }
        $script:signs = @([pscustomobject]@{ Key = 'remote-assistance|ra'; Rule = 'remote-assistance'; Category = 'Accounts'; Severity = 'Info'; Title = 'Remote Assistance is turned on'; Evidence = 'x'; Action = 'DisableRemoteAssistance'; Target = 'ra'; ReportText = ''; DoneText = 'Turned off Remote Assistance.' })
        $r = Invoke-ScamScan -SessionDirectory $script:dir -Catalog $script:cat
        $r.Alert | Should -BeFalse
        @($r.Banner).Count | Should -Be 0
        @($r.FindingKeys).Count | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:dir 'scam-scan.json') | Should -BeTrue
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ScamSigns.Tests.ps1`
Expected: FAIL (`ScamSigns.psm1` does not exist).

- [ ] **Step 3: Write `engine\ScamSigns.psm1` (rules, scan and banner)**

```powershell
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'RemoteAccess.psm1')

# Ruling 35: North American numbers, and international numbers that start with +.
$script:PhonePattern = '(?<!\d)(?:\+?1[\s.\-]?)?\(?[2-9]\d{2}\)?[\s.\-]?\d{3}[\s.\-]?\d{4}(?!\d)|(?<![\w+])\+\d{1,3}[\s.\-]?\(?\d{1,4}\)?(?:[\s.\-]?\d{2,4}){2,4}(?!\d)'

# Customer text once an action is done (spec E: plain words).
$script:DoneText = @{
    DisableAccount = 'Turned off a recently added administrator account.'
    DisableRdp = 'Turned off Remote Desktop.'
    DisableRemoteAssistance = 'Turned off Remote Assistance.'
    RemoveProxy = 'Removed a proxy setting that could redirect web traffic.'
    RemoveHostsEntry = 'Removed a redirect to a fake support website.'
    QuarantineFile = 'Removed a fake support shortcut or note.'
    RemoveFirewallRule = 'Closed a firewall opening used by a remote-control program.'
}

function Test-ScamPhone {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if (-not $Text) { return $false }
    [bool]($Text -match $script:PhonePattern)
}

function New-ScamSign {
    param(
        [Parameter(Mandatory)][string]$Rule, [Parameter(Mandatory)][string]$Category, [Parameter(Mandatory)][ValidateSet('Warn', 'Info')][string]$Severity,
        [Parameter(Mandatory)][string]$Title, [string]$Evidence = '', [string]$Action = '', [string]$Target = '', [string]$ReportText = ''
    )
    $done = ''
    if ($Action -and $script:DoneText.ContainsKey($Action)) { $done = $script:DoneText[$Action] }
    [pscustomobject]@{
        Key = "$Rule|$Target"; Rule = $Rule; Category = $Category; Severity = $Severity; Title = $Title; Evidence = $Evidence
        Action = $Action; Target = $Target; ReportText = $ReportText; DoneText = $done
    }
}

function ConvertTo-ScamDate {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if (-not $Text) { return $null }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($Text -match '^\d{8}$') { try { return [datetime]::ParseExact($Text, 'yyyyMMdd', $inv) } catch { return $null } }
    $d = [datetime]::MinValue
    if ([datetime]::TryParse($Text, $inv, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $d }
    $null
}

# ---- Data sources (read-only) ----

function Get-ScamAdminData {
    [CmdletBinding()]
    param()
    $members = @()
    try { $members = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop) } catch { $members = @() }
    foreach ($m in $members) {
        if ([string]$m.PrincipalSource -ne 'Local' -or [string]$m.ObjectClass -ne 'User') { continue }
        $sid = [string]$m.SID
        $u = $null
        try { $u = Get-LocalUser -SID $sid -ErrorAction Stop } catch { continue }
        [pscustomobject]@{ Name = [string]$u.Name; Sid = $sid; Enabled = [bool]$u.Enabled; PasswordLastSet = $u.PasswordLastSet; LastLogon = $u.LastLogon }
    }
}

# Security 4720 (user created) and 4732 (added to a local group; only Administrators is kept). Ruling 14.
function Get-ScamAccountEventData {
    [CmdletBinding()]
    param([int]$Days = 30)
    $events = @()
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4720, 4732; StartTime = (Get-Date).AddDays(-$Days) } -MaxEvents 500 -ErrorAction Stop)
    } catch {
        if ([string]$_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return [pscustomobject]@{ Readable = $true; Events = @() } }
        return [pscustomobject]@{ Readable = $false; Events = @() }
    }
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($e in $events) {
        $data = @{}
        try {
            $x = [xml]$e.ToXml()
            foreach ($d in @($x.Event.EventData.Data)) { $data[[string]$d.Name] = [string]$d.'#text' }
        } catch { continue }
        $sid = ''
        if ([int]$e.Id -eq 4720) { $sid = [string]$data['TargetSid'] }
        elseif ([string]$data['TargetSid'] -eq 'S-1-5-32-544') { $sid = [string]$data['MemberSid'] }
        if ($sid) { $list.Add([pscustomobject]@{ Id = [int]$e.Id; Sid = $sid; Time = $e.TimeCreated }) }
    }
    [pscustomobject]@{ Readable = $true; Events = $list.ToArray() }
}

function Get-ScamRegistryValue {
    param([string]$Path, [string]$Name)
    $p = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
    if ($p -and $p.PSObject.Properties[$Name]) { return $p.PSObject.Properties[$Name].Value }
    $null
}

function Get-ScamRemoteSettingData {
    [CmdletBinding()]
    param()
    $toInt = { param($v) if ($null -eq $v) { $null } else { [int]$v } }
    $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
    [pscustomobject]@{
        DenyTs = & $toInt (Get-ScamRegistryValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' 'fDenyTSConnections')
        DenyTsPolicy = & $toInt (Get-ScamRegistryValue $pol 'fDenyTSConnections')
        AllowHelp = & $toInt (Get-ScamRegistryValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance' 'fAllowToGetHelp')
        AllowHelpPolicy = & $toInt (Get-ScamRegistryValue $pol 'fAllowToGetHelp')
        EditionId = [string](Get-ScamRegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' 'EditionID')
    }
}

function Get-ScamFirewallData {
    [CmdletBinding()]
    param()
    $rules = @(Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True -ErrorAction SilentlyContinue)
    if ($rules.Count -eq 0) { return }
    $apps = @{}
    foreach ($a in @(Get-NetFirewallApplicationFilter -All -ErrorAction SilentlyContinue)) { $apps[[string]$a.InstanceID] = [string]$a.Program }
    $ports = @{}
    foreach ($p in @(Get-NetFirewallPortFilter -All -ErrorAction SilentlyContinue)) { $ports[[string]$p.InstanceID] = @(@($p.LocalPort) | ForEach-Object { [string]$_ }) }
    foreach ($r in $rules) {
        $id = [string]$r.Name
        $prog = ''
        if ($apps.ContainsKey($id) -and $apps[$id] -and $apps[$id] -ne 'Any') { $prog = [Environment]::ExpandEnvironmentVariables($apps[$id]) }
        $lp = @()
        if ($ports.ContainsKey($id)) { $lp = @($ports[$id]) }
        [pscustomobject]@{ Name = $id; DisplayName = [string]$r.DisplayName; Group = [string]$r.Group; Program = $prog; LocalPorts = $lp }
    }
}

# Status and event time only: keys and protectors are never read (Ruling 13).
function Get-ScamBitLockerData {
    [CmdletBinding()]
    param([int]$Days = 30)
    $on = @()
    try {
        foreach ($v in @(Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -ErrorAction Stop)) {
            if ([int]$v.ProtectionStatus -eq 1) { $on += [string]$v.DriveLetter }
        }
    } catch { $on = @() }
    $evt = $null
    try {
        $first = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-BitLocker/BitLocker Management'; StartTime = (Get-Date).AddDays(-$Days) } -MaxEvents 200 -ErrorAction Stop | Sort-Object TimeCreated | Select-Object -First 1)
        if ($first.Count -gt 0) { $evt = [pscustomobject]@{ Id = [int]$first[0].Id; Time = $first[0].TimeCreated } }
    } catch { $evt = $null }
    [pscustomobject]@{ ProtectedDrives = $on; FirstEvent = $evt }
}

function Get-ScamLegalNoticeData {
    [CmdletBinding()]
    param()
    foreach ($loc in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System', 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon')) {
        foreach ($n in 'LegalNoticeCaption', 'LegalNoticeText') {
            $v = Get-ScamRegistryValue $loc $n
            if ($v) { [pscustomobject]@{ Location = $loc; Name = $n; Text = [string]$v } }
        }
    }
}

# Top level of each Desktop and Downloads folder; first 64 KB, read as ASCII and as UTF-16.
function Get-ScamSupportFileData {
    [CmdletBinding()]
    param([int]$MaxPerFolder = 500, [long]$MaxBytes = 1048576)
    foreach ($d in @(Get-RaUserFolder -Kind DesktopDownloads)) {
        $files = @(Get-ChildItem -LiteralPath $d -File -Force -ErrorAction SilentlyContinue |
            Where-Object { @('.url', '.lnk', '.txt', '.html', '.htm') -contains $_.Extension.ToLowerInvariant() } |
            Select-Object -First $MaxPerFolder)
        foreach ($f in $files) {
            $text = ''
            if ($f.Length -le $MaxBytes) {
                try {
                    $bytes = [IO.File]::ReadAllBytes($f.FullName)
                    $n = [math]::Min($bytes.Length, 65536)
                    $text = [Text.Encoding]::ASCII.GetString($bytes, 0, $n) + ' ' + [Text.Encoding]::Unicode.GetString($bytes, 0, $n - ($n % 2))
                } catch { $text = '' }
            }
            [pscustomobject]@{ Path = $f.FullName; Name = $f.Name; Text = $text }
        }
    }
}

function Get-ScamBrowserPolicyData {
    [CmdletBinding()]
    param()
    $hives = @(@{ Root = 'HKLM:\SOFTWARE\Policies'; Scope = 'Machine' })
    foreach ($sid in @(Get-LoadedUserSid)) { $hives += @{ Root = "Registry::HKEY_USERS\$sid\Software\Policies"; Scope = "User:$sid" } }
    foreach ($h in $hives) {
        foreach ($b in @(@{ Key = 'Google\Chrome'; Name = 'Chrome' }, @{ Key = 'Microsoft\Edge'; Name = 'Edge' })) {
            $base = "$($h.Root)\$($b.Key)"
            $item = Get-Item -LiteralPath $base -ErrorAction SilentlyContinue
            if ($item) {
                foreach ($n in 'HomepageLocation', 'NewTabPageLocation', 'DefaultSearchProviderSearchURL') {
                    $v = $item.GetValue($n)
                    if ($v) { [pscustomobject]@{ Scope = $h.Scope; Browser = $b.Name; Name = $n; Value = [string]$v; Path = $base } }
                }
            }
            foreach ($sub in 'RestoreOnStartupURLs', 'ExtensionInstallForcelist') {
                $si = Get-Item -LiteralPath "$base\$sub" -ErrorAction SilentlyContinue
                if (-not $si) { continue }
                foreach ($vn in @($si.GetValueNames())) {
                    $v = $si.GetValue($vn)
                    if ($v) { [pscustomobject]@{ Scope = $h.Scope; Browser = $b.Name; Name = $sub; Value = [string]$v; Path = "$base\$sub" } }
                }
            }
        }
    }
}

function Get-ScamHostsPath {
    [CmdletBinding()]
    param()
    Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
}

function Get-ScamHostsData {
    [CmdletBinding()]
    param([long]$MaxBytes = 2097152)
    $p = Get-ScamHostsPath
    $f = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    if (-not $f -or $f.Length -gt $MaxBytes) { return }
    [IO.File]::ReadAllLines($p, [Text.Encoding]::Default)
}

function Get-ScamProxyData {
    [CmdletBinding()]
    param()
    foreach ($sid in @(Get-LoadedUserSid)) {
        $k = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        $p = Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        $get = { param($n) $x = $p.PSObject.Properties[$n]; if ($x -and $null -ne $x.Value) { $x.Value } else { $null } }
        [pscustomobject]@{ Sid = $sid; KeyPath = $k; ProxyEnable = (& $get 'ProxyEnable'); ProxyServer = [string](& $get 'ProxyServer'); AutoConfigURL = [string](& $get 'AutoConfigURL') }
    }
}

# Ruling 11: the embedded browser history Quick Assist leaves in each profile's Temp folder.
function Get-ScamQuickAssistData {
    [CmdletBinding()]
    param()
    foreach ($pr in @(Get-RaUserProfile)) {
        $p = Join-Path $pr.Path 'AppData\Local\Temp\QuickAssist\EBWebView\Default\History'
        $f = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if ($f) { [pscustomobject]@{ Sid = $pr.Sid; Path = $p; LastWrite = $f.LastWriteTime } }
    }
}

function Get-ScamMakerName {
    [CmdletBinding()]
    param()
    $m = ''
    try { $m = [string](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).Manufacturer } catch { $m = '' }
    $first = (($m.Trim()) -split '\s+')[0]
    if ($first.Length -ge 3) { return $first }
    ''
}

# ---- Rules ----

function Get-ScamRecentAdmin {
    [CmdletBinding()]
    param([int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    $enabled = @(@(Get-ScamAdminData) | Where-Object { $_ -and $_.Enabled })
    if ($enabled.Count -eq 0) { return }
    $ev = Get-ScamAccountEventData -Days $Days
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $interactive = ''
    $iu = Get-InteractiveUser
    if ($iu -and $iu.PSObject.Properties['Sid'] -and $iu.Sid) { $interactive = [string]$iu.Sid }
    foreach ($a in $enabled) {
        $why = @()
        foreach ($e in @(@($ev.Events) | Where-Object { $_ -and $_.Sid -eq $a.Sid })) {
            if ($e.Id -eq 4720) { $why += "created $($e.Time.ToString('yyyy-MM-dd HH:mm'))" }
            else { $why += "added to Administrators $($e.Time.ToString('yyyy-MM-dd HH:mm'))" }
        }
        if ($why.Count -eq 0 -and -not $ev.Readable -and $a.PasswordLastSet -is [datetime] -and $a.PasswordLastSet -ge $since -and $null -eq $a.LastLogon) {
            $why += "password set $($a.PasswordLastSet.ToString('yyyy-MM-dd')) and never signed in (the Security log could not be read)"
        }
        if ($why.Count -eq 0) { continue }
        # Ruling 32: accounts that are never offered.
        $notOffered = ''
        if ($a.Sid -match '-500$') { $notOffered = 'built-in Administrator' }
        elseif ($a.Sid -eq $me) { $notOffered = 'the account running this check' }
        elseif ($a.Sid -eq $interactive) { $notOffered = 'the signed-in user' }
        elseif ($enabled.Count -le 1) { $notOffered = 'the only enabled administrator' }
        $evidence = "Local administrator '$($a.Name)' ($($a.Sid)): $($why -join '; ')."
        $action = 'DisableAccount'
        if ($notOffered) { $action = ''; $evidence = "$evidence Not offered for disabling: $notOffered." }
        New-ScamSign -Rule 'recent-admin' -Category 'Accounts' -Severity 'Warn' -Title "Recently added administrator '$($a.Name)'" -Evidence $evidence -Action $action -Target $a.Sid
    }
}

function Get-ScamRemoteSetting {
    [CmdletBinding()]
    param()
    $d = Get-ScamRemoteSettingData
    if ($d.DenyTsPolicy -eq 0) {
        New-ScamSign -Rule 'rdp-policy' -Category 'Accounts' -Severity 'Warn' -Title 'Remote Desktop is turned on by a policy' -Evidence 'Policies\...\Terminal Services fDenyTSConnections = 0. Review the policy by hand.' -Target 'policy'
    } elseif ($d.DenyTs -eq 0 -and [string]$d.EditionId -notlike 'Core*') {
        New-ScamSign -Rule 'rdp' -Category 'Accounts' -Severity 'Warn' -Title 'Remote Desktop is turned on' -Evidence 'Control\Terminal Server fDenyTSConnections = 0.' -Action 'DisableRdp' -Target 'rdp'
    }
    if ($d.AllowHelpPolicy -eq 1) {
        New-ScamSign -Rule 'remote-assistance-policy' -Category 'Accounts' -Severity 'Info' -Title 'Remote Assistance is turned on by a policy' -Evidence 'Policies\...\Terminal Services fAllowToGetHelp = 1.' -Target 'policy'
    } elseif ($d.AllowHelp -eq 1) {
        New-ScamSign -Rule 'remote-assistance' -Category 'Accounts' -Severity 'Info' -Title 'Remote Assistance is turned on' -Evidence 'Control\Remote Assistance fAllowToGetHelp = 1 (the Windows default on many PCs).' -Action 'DisableRemoteAssistance' -Target 'ra'
    }
}

function Get-ScamFirewallRule {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog)
    foreach ($r in @(Get-ScamFirewallData)) {
        if (-not $r -or [string]$r.Group -like '@*') { continue }
        $m = $null
        if ($r.Program) { $m = Find-RemoteToolMatch -Catalog $Catalog -FileName (Split-Path -Leaf ([string]$r.Program)) }
        if ($m -and $m.Tool.Trusted) { continue }
        if ($m) {
            New-ScamSign -Rule 'firewall-rule' -Category 'Accounts' -Severity 'Warn' -Title "Firewall opening for $($m.Tool.Name)" -Evidence "Inbound allow rule '$($r.DisplayName)' ($($r.Name)) for $($r.Program)." -Action 'RemoveFirewallRule' -Target ([string]$r.Name)
            continue
        }
        $hit = @(@($r.LocalPorts) | Where-Object { [string]$_ -match '^\d+$' -and @($Catalog.Ports) -contains [int]$_ })
        if ($hit.Count -gt 0) {
            New-ScamSign -Rule 'firewall-port' -Category 'Accounts' -Severity 'Warn' -Title 'Firewall opening on a remote-control port' -Evidence "Inbound allow rule '$($r.DisplayName)' ($($r.Name)) on port(s) $($hit -join ', '). Report only." -Target ([string]$r.Name)
        }
    }
}

function Get-ScamBitLocker {
    [CmdletBinding()]
    param([int]$Days = 30)
    $d = Get-ScamBitLockerData -Days $Days
    if (@($d.ProtectedDrives).Count -eq 0 -or $null -eq $d.FirstEvent) { return }
    $evidence = ('BitLocker protection is on for {0}. Earliest BitLocker Management event in the last {1} days: id {2} at {3}. Ask the customer whether they turned it on, and with them confirm the recovery key is in their Microsoft account (aka.ms/myrecoverykey) before any restart into recovery or reset. Keys were not read.' -f (@($d.ProtectedDrives) -join ', '), $Days, $d.FirstEvent.Id, $d.FirstEvent.Time.ToString('yyyy-MM-dd HH:mm'))
    New-ScamSign -Rule 'bitlocker-recent' -Category 'LockOut' -Severity 'Warn' -Title 'Drive encryption was turned on recently' -Evidence $evidence -Target 'bitlocker' -ReportText 'Drive encryption (BitLocker) was turned on recently. If you did not turn it on yourself, make sure your recovery key is saved in your Microsoft account before the computer is reset or repaired again.'
}

function Get-ScamLegalNotice {
    [CmdletBinding()]
    param()
    foreach ($n in @(Get-ScamLegalNoticeData)) {
        if (-not $n -or -not (Test-ScamPhone ([string]$n.Text))) { continue }
        New-ScamSign -Rule 'legal-notice' -Category 'LockOut' -Severity 'Warn' -Title 'Sign-in message with a phone number' -Evidence "$($n.Location) $($n.Name): $($n.Text)" -Target "$($n.Location)\$($n.Name)" -ReportText 'The sign-in screen shows a message with a phone number. Do not call that number unless you know who added the message.'
    }
}

function Get-ScamSupportFile {
    [CmdletBinding()]
    param()
    foreach ($f in @(Get-ScamSupportFileData)) {
        if (-not $f) { continue }
        $all = "$($f.Name) $($f.Text)"
        if ($all -notmatch '(?i)support|help\s*desk|microsoft|windows' -or -not (Test-ScamPhone $all)) { continue }
        New-ScamSign -Rule 'support-file' -Category 'FakeSupport' -Severity 'Warn' -Title "Possible fake support file '$($f.Name)'" -Evidence "$($f.Path) mentions support, Microsoft or Windows together with a phone number." -Action 'QuarantineFile' -Target ([string]$f.Path)
    }
}

function Get-ScamBrowserPolicy {
    [CmdletBinding()]
    param()
    foreach ($p in @(Get-ScamBrowserPolicyData)) {
        if (-not $p) { continue }
        $warn = ([string]$p.Value -match '(?i)support|help|tech|fix|microsoft|windows|secur') -or (Test-ScamPhone ([string]$p.Value))
        $sev = 'Info'
        $text = ''
        if ($warn) {
            $sev = 'Warn'
            $text = 'Your web browser has a start page, search setting or add-on that was forced by a setting. Have it reviewed if you did not set it up.'
        }
        New-ScamSign -Rule 'browser-policy' -Category 'FakeSupport' -Severity $sev -Title "$($p.Browser) policy $($p.Name)" -Evidence "$($p.Path) ($($p.Scope)): $($p.Name) = $($p.Value). Report only." -Target "$($p.Path)|$($p.Name)|$($p.Value)" -ReportText $text
    }
}

function Get-ScamHostsEntry {
    [CmdletBinding()]
    param()
    $domains = '(?i)(^|\.)(microsoft|windows|windowsupdate|live|office|office365|msn|bing|outlook|google|gmail|apple|icloud|paypal|amazon|[a-z0-9-]*bank[a-z0-9-]*|chase|wellsfargo|citi|capitalone|norton|mcafee|avast|avg|kaspersky|eset|bitdefender|malwarebytes|sophos|trendmicro|avira|webroot)\.'
    foreach ($line in @(Get-ScamHostsData)) {
        $t = ([string]$line).Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $parts = @((($t -split '#', 2)[0]).Trim() -split '\s+' | Where-Object { $_ })
        if ($parts.Count -lt 2) { continue }
        $names = @($parts[1..($parts.Count - 1)] | Where-Object { $_ -match $domains })
        if ($names.Count -eq 0) { continue }
        New-ScamSign -Rule 'hosts' -Category 'FakeSupport' -Severity 'Warn' -Title "Hosts file redirects $($names -join ', ')" -Evidence "hosts line: $t" -Action 'RemoveHostsEntry' -Target $t
    }
}

function Get-ScamProxy {
    [CmdletBinding()]
    param()
    foreach ($p in @(Get-ScamProxyData)) {
        if (-not $p) { continue }
        $parts = @()
        if ($p.ProxyEnable -eq 1 -and $p.ProxyServer) { $parts += "manual proxy $($p.ProxyServer)" }
        if ($p.AutoConfigURL) { $parts += "proxy script $($p.AutoConfigURL)" }
        if ($parts.Count -eq 0) { continue }
        New-ScamSign -Rule 'proxy' -Category 'FakeSupport' -Severity 'Warn' -Title 'Web proxy is set' -Evidence "User $($p.Sid): $($parts -join '; ')." -Action 'RemoveProxy' -Target ([string]$p.KeyPath)
    }
}

function Get-ScamRecentInstall {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    $good = @($Catalog.KnownGoodSigners)
    $maker = Get-ScamMakerName
    if ($maker) { $good += "$maker*" }
    # '' when the program looks fine, else the reason it is flagged.
    $check = { param([string]$Exe, [string]$Publisher)
        $f = $null
        if ($Exe) { $f = Get-RaCachedFacts -Path $Exe }
        if ($f) {
            if ([string]$f.SignatureStatus -ne 'Valid') { return "not validly signed ($($f.SignatureStatus))" }
            if (-not (Test-RaLike ([string]$f.Signer) $good)) { return "signed by '$($f.Signer)', not a known publisher" }
            return ''
        }
        if ($Publisher -and (Test-RaLike $Publisher $good)) { return '' }
        if ($Publisher) { return "publisher '$Publisher' is not a known publisher (no program file to check)" }
        'no publisher and no program file to check'
    }
    foreach ($e in @(Get-ArpEntry -AllUsers)) {
        if (-not $e) { continue }
        $d = ConvertTo-ScamDate ([string]$e.InstallDate)
        if ($null -eq $d -or $d -lt $since) { continue }
        if (Find-RemoteToolMatch -Catalog $Catalog -DisplayName ([string]$e.DisplayName) -Publisher ([string]$e.Publisher)) { continue }
        $exe = ''
        $icon = (([string]$e.DisplayIcon) -replace ',\s*-?\d+\s*$', '').Trim().Trim('"')
        if ($icon -like '*.exe' -and (Test-Path -LiteralPath $icon -PathType Leaf)) { $exe = $icon }
        $why = & $check $exe ([string]$e.Publisher)
        if ($why) { New-ScamSign -Rule 'recent-install' -Category 'RecentInstall' -Severity 'Warn' -Title "Recently installed: $($e.DisplayName)" -Evidence "Installed $($d.ToString('yyyy-MM-dd')); $why." -Target "arp|$($e.KeyPath)" }
    }
    $sysRoot = ([string]$env:SystemRoot).TrimEnd('\')
    foreach ($s in @(Get-RaService)) {
        if (-not $s) { continue }
        $p = [string]$s.Path
        if (-not $p -or $p.StartsWith($sysRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
        $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if (-not $item -or $item.CreationTime -lt $since) { continue }
        if (Find-RemoteToolMatch -Catalog $Catalog -ServiceName ([string]$s.Name) -ServiceDisplayName ([string]$s.DisplayName) -FileName $item.Name) { continue }
        $why = & $check $p ''
        if ($why) { New-ScamSign -Rule 'recent-install' -Category 'RecentInstall' -Severity 'Warn' -Title "Recently added service: $($s.DisplayName) ($($s.Name))" -Evidence "$p created $($item.CreationTime.ToString('yyyy-MM-dd')); $why." -Target "svc|$($s.Name)" }
    }
    foreach ($t in @(Get-RaScheduledTask)) {
        if (-not $t -or [string]$t.TaskPath -like '\Microsoft\*') { continue }
        $d = ConvertTo-ScamDate ([string]$t.Date)
        if ($null -eq $d -or $d -lt $since) { continue }
        $exe = [string]$t.Exe
        if ($exe -and (Find-RemoteToolMatch -Catalog $Catalog -FileName (Split-Path -Leaf $exe))) { continue }
        $why = & $check $exe ''
        if ($why) { New-ScamSign -Rule 'recent-install' -Category 'RecentInstall' -Severity 'Warn' -Title "Recently added scheduled task: $($t.Name)" -Evidence "Registered $($d.ToString('yyyy-MM-dd')), runs '$exe'; $why." -Target "task|$($t.Name)" }
    }
}

function Get-ScamQuickAssist {
    [CmdletBinding()]
    param([int]$Days = 30)
    $since = (Get-Date).AddDays(-$Days)
    foreach ($q in @(Get-ScamQuickAssistData)) {
        if (-not $q -or -not ($q.LastWrite -is [datetime]) -or $q.LastWrite -lt $since) { continue }
        New-ScamSign -Rule 'quick-assist' -Category 'FakeSupport' -Severity 'Warn' -Title 'Quick Assist was used recently' -Evidence "Quick Assist session evidence for user $($q.Sid), last at $($q.LastWrite.ToString('yyyy-MM-dd HH:mm')) ($($q.Path)). A missing file would not prove it was unused." -Target ([string]$q.Path) -ReportText 'Quick Assist, the remote help tool built into Windows, was used on this computer recently. If you did not expect this, someone may have been able to see or control this computer.'
    }
}

function Get-ScamSign {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [int]$Days = 30)
    $rules = @(
        @{ Name = 'recent-admin'; Run = { Get-ScamRecentAdmin -Days $Days } },
        @{ Name = 'remote-settings'; Run = { Get-ScamRemoteSetting } },
        @{ Name = 'firewall'; Run = { Get-ScamFirewallRule -Catalog $Catalog } },
        @{ Name = 'bitlocker'; Run = { Get-ScamBitLocker -Days $Days } },
        @{ Name = 'legal-notice'; Run = { Get-ScamLegalNotice } },
        @{ Name = 'support-file'; Run = { Get-ScamSupportFile } },
        @{ Name = 'browser-policy'; Run = { Get-ScamBrowserPolicy } },
        @{ Name = 'hosts'; Run = { Get-ScamHostsEntry } },
        @{ Name = 'proxy'; Run = { Get-ScamProxy } },
        @{ Name = 'recent-install'; Run = { Get-ScamRecentInstall -Catalog $Catalog -Days $Days } },
        @{ Name = 'quick-assist'; Run = { Get-ScamQuickAssist -Days $Days } }
    )
    foreach ($r in $rules) {
        try { & $r.Run }
        catch { New-ScamSign -Rule 'check-error' -Category 'Info' -Severity 'Info' -Title "Check '$($r.Name)' could not run" -Evidence $_.Exception.Message -Target $r.Name }
    }
}

function Format-ScamBanner {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Tools = @(), [AllowEmptyCollection()][object[]]$Signs = @())
    $flagged = @(@($Tools) | Where-Object { $_ -and -not $_.Trusted })
    $warn = @(@($Signs) | Where-Object { $_ -and $_.Severity -eq 'Warn' })
    if (($flagged.Count + $warn.Count) -eq 0) { return }
    $bar = '=' * 72
    $bar
    '  POSSIBLE SCAM / REMOTE ACCESS'
    $bar
    foreach ($t in $flagged) {
        "  Remote-control program: $(Format-RemoteAccessTool -Tool $t)"
        foreach ($e in @(@($t.Evidence) | Select-Object -First 3)) { "      $e" }
    }
    foreach ($s in $warn) {
        "  Check this: $($s.Title)"
        "      $($s.Evidence)"
    }
    foreach ($s in @(@($Signs) | Where-Object { $_ -and $_.Severity -eq 'Info' })) { "  Note: $($s.Title)" }
    foreach ($t in @(@($Tools) | Where-Object { $_ -and $_.Trusted })) { "  Shop tool (left in place): $($t.Name)" }
    if ($flagged.Count -gt 0) { '  Recommended: Security.RemoteAccess (remove the programs you tick, one at a time).' }
    if ($warn.Count -gt 0) { '  Recommended: Security.ScamCheck (undo the changes you tick, one at a time).' }
    $bar
}

function Invoke-ScamScan {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, $Catalog = $null, [int]$Days = 30)
    if ($null -eq $Catalog) { $Catalog = Read-RemoteToolCatalog }
    $tools = @(Get-RemoteAccessTool -Catalog $Catalog)
    $signs = @(Get-ScamSign -Catalog $Catalog -Days $Days)
    $flagged = @($tools | Where-Object { -not $_.Trusted })
    $warn = @($signs | Where-Object { $_.Severity -eq 'Warn' })
    $keys = @()
    foreach ($k in @(@($flagged | ForEach-Object { "scam-remote-$($_.Id)" }) + @($warn | ForEach-Object { "scam-sign-$($_.Rule)" }))) { if ($keys -notcontains $k) { $keys += $k } }
    $doc = [ordered]@{
        at = (Get-Date).ToString('o')
        tools = @($tools | ForEach-Object { [ordered]@{ id = $_.Id; name = $_.Name; trusted = [bool]$_.Trusted; kinds = @($_.Kinds); installDate = $_.InstallDate; running = [bool]$_.Running; signer = $_.Signer; evidence = @($_.Evidence) } })
        signs = @($signs | ForEach-Object { [ordered]@{ key = $_.Key; rule = $_.Rule; category = $_.Category; severity = $_.Severity; title = $_.Title; evidence = $_.Evidence; action = $_.Action; reportText = $_.ReportText; doneText = $_.DoneText } })
    }
    $utf8 = New-Object Text.UTF8Encoding $false
    [IO.File]::WriteAllText((Join-Path $SessionDirectory 'scam-scan.json'), (ConvertTo-Json -InputObject $doc -Depth 6), $utf8)
    # Technician report (Ruling 36).
    $md = New-Object System.Collections.Generic.List[string]
    $md.Add('# Remote access and scam check')
    $md.Add('')
    $md.Add("Scanned: $($doc.at)")
    $md.Add('')
    $md.Add('## Remote-control programs')
    if ($tools.Count -eq 0) { $md.Add('- None found.') }
    foreach ($t in $tools) {
        $tag = ''
        if ($t.Trusted) { $tag = ' [shop tool, not offered for removal]' }
        $md.Add("- $(Format-RemoteAccessTool -Tool $t)$tag")
        foreach ($e in @($t.Evidence)) { $md.Add("  - $e") }
    }
    $md.Add('')
    $md.Add('## Signs to check (none of these is proof on its own)')
    if ($signs.Count -eq 0) { $md.Add('- None found.') }
    foreach ($s in $signs) {
        $act = 'Report only'
        if ($s.Action) { $act = "Offered: $($s.Action)" }
        $md.Add("- [$($s.Severity)] $($s.Title) ($act)")
        $md.Add("  - $($s.Evidence)")
    }
    [IO.File]::WriteAllText((Join-Path $SessionDirectory 'scam-check.md'), (($md.ToArray()) -join "`n"), $utf8)
    [pscustomobject]@{
        Tools = $tools; Signs = $signs; Alert = (($flagged.Count + $warn.Count) -gt 0)
        FindingKeys = $keys; Banner = @(Format-ScamBanner -Tools $tools -Signs $signs)
    }
}

Export-ModuleMember -Function Test-ScamPhone, Get-ScamAdminData, Get-ScamAccountEventData, Get-ScamRemoteSettingData, Get-ScamFirewallData, Get-ScamBitLockerData, Get-ScamLegalNoticeData, Get-ScamSupportFileData, Get-ScamBrowserPolicyData, Get-ScamHostsPath, Get-ScamHostsData, Get-ScamProxyData, Get-ScamQuickAssistData, Get-ScamMakerName, Get-ScamRecentAdmin, Get-ScamRemoteSetting, Get-ScamFirewallRule, Get-ScamBitLocker, Get-ScamLegalNotice, Get-ScamSupportFile, Get-ScamBrowserPolicy, Get-ScamHostsEntry, Get-ScamProxy, Get-ScamRecentInstall, Get-ScamQuickAssist, Get-ScamSign, Format-ScamBanner, Invoke-ScamScan
```
Task 6 adds functions to this file and extends this `Export-ModuleMember` line. The line always stays the last line of the file.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `sed -i 's/\r$//' engine/ScamSigns.psm1 tests/unit/ScamSigns.Tests.ps1`
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ScamSigns.Tests.ps1`
Expected: PASS.
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path engine\ScamSigns.psm1`
Expected: no findings.

- [ ] **Step 5: Commit, then run the full suite**

```bash
git add engine/ScamSigns.psm1 tests/unit/ScamSigns.Tests.ps1
git commit -m "feat(scam): scam-sign rules (accounts, lock-out, fake support, recent installs) and the session-start scan

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 6: ScamCheck actions and the `Security.ScamCheck` fix

**Files:**
- Modify: `engine\ScamSigns.psm1` (add the functions below; extend `Export-ModuleMember`)
- Create: `fixes\Security.ScamCheck.ps1`, `tests\unit\ScamSigns.Actions.Tests.ps1`, `tests\unit\Fix.Security.ScamCheck.E2E.Tests.ps1`
- Modify: `labor-times.json` (add the fix's step)

**Interfaces:**
- Consumes:
  - from Task 5: `Get-ScamSign`, `Get-ScamHostsPath` and the sign record;
  - from Task 3: `Move-ItemToQuarantine`;
  - from Common: `Get-LoadedUserSid`.
- Produces:
  - **Snapshot.** `Get-ScamSnapshotItem` emits snapshot items for:
    - the RDP and Remote Assistance values;
    - `ProxyEnable` and `AutoConfigURL` of every loaded user hive;
    - the hosts file (`File`).
  - **State.**
    - `Read-ScamCheckState -SessionDirectory` returns `@{ asked; unattended; items = @{ <key> = @{ rule; title; action; decision; outcome; text; doneText; reportText } } }`.
    - `Save-ScamCheckState -SessionDirectory -State` writes `<session>\scam-check.json`.
  - **Single actions.**
    - `Get-ScamActionQuestion -Sign` returns the Confirm text.
    - `Invoke-ScamAction -Sign -SessionDirectory` performs one action. It throws on failure or on an unknown action.
    - `Disable-ScamHostsLine -Path -Line` comments the line out (Ruling 30). It throws when the line is not found.
    - `Get-ScamFirewallRuleDetail -Name` (read-only) returns `{ Name; DisplayName; Direction; Action; Profile; Program; LocalPorts }`.
    - `Remove-ScamFirewallRule -Name -SessionDirectory` saves the rule's properties to `<session>\quarantine\firewall-rules.json`, then removes the rule.
  - **Round.** `Invoke-ScamSignAction -Catalog -SessionDirectory -Confirm [-Unattended] [-Days 30]` returns `@{ Declined = $true; Detail }` or `@{ Done = <int> }`.
  - **Verify.** `Test-ScamSignsResolved -Catalog -SessionDirectory [-Days 30]` returns `@{ Passed; Detail; Report }`. `Report` is `''`, or `Some settings left by the scam could not be undone. Further service is recommended.`
  - **Fix.** Fix id `Security.ScamCheck`, with the step name `Review scam signs and undo the changes chosen`, `DependsOn = @('Security.RemoteAccess')` and the trigger `^scam-sign-`.

- [ ] **Step 1: Write the failing tests**

`tests\unit\ScamSigns.Actions.Tests.ps1`:
```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    $script:cat = Read-RemoteToolCatalog
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function New-Sign { param([string]$Rule, [string]$Action = '', [string]$Target = 't', [string]$Severity = 'Warn', [string]$Done = '', [string]$Report = '')
        [pscustomobject]@{ Key = "$Rule|$Target"; Rule = $Rule; Category = 'Accounts'; Severity = $Severity; Title = "Title $Rule"; Evidence = "Evidence $Rule."
            Action = $Action; Target = $Target; ReportText = $Report; DoneText = $Done }
    }
}

Describe 'Invoke-ScamAction' {
    BeforeEach {
        $script:dir = New-Dir
        Mock New-ItemProperty -ModuleName ScamSigns { }
        Mock Remove-ItemProperty -ModuleName ScamSigns { }
        Mock Disable-LocalUser -ModuleName ScamSigns { }
        Mock Remove-LocalUser -ModuleName ScamSigns { throw 'accounts are never deleted' }
    }
    It 'disables (never deletes) an account' {
        Invoke-ScamAction -Sign (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1005') -SessionDirectory $script:dir
        Should -Invoke Disable-LocalUser -ModuleName ScamSigns -Times 1 -ParameterFilter { "$SID" -eq 'S-1-5-21-9-9-9-1005' }
    }
    It 'turns off Remote Desktop and Remote Assistance with the documented values' {
        Invoke-ScamAction -Sign (New-Sign 'rdp' 'DisableRdp' 'rdp') -SessionDirectory $script:dir
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'fDenyTSConnections' -and $Value -eq 1 }
        Invoke-ScamAction -Sign (New-Sign 'remote-assistance' 'DisableRemoteAssistance' 'ra') -SessionDirectory $script:dir
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'fAllowToGetHelp' -and $Value -eq 0 }
    }
    It 'turns the proxy off and removes the proxy script for that user only' {
        Mock Get-ItemProperty -ModuleName ScamSigns { [pscustomobject]@{ AutoConfigURL = 'http://wpad.example/p.pac' } }
        Invoke-ScamAction -Sign (New-Sign 'proxy' 'RemoveProxy' 'Registry::HKEY_USERS\S-1-5-21-9-9-9-1001\Software\Microsoft\Windows\CurrentVersion\Internet Settings') -SessionDirectory $script:dir
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'ProxyEnable' -and $Value -eq 0 -and $LiteralPath -like '*S-1-5-21-9-9-9-1001*' }
        Should -Invoke Remove-ItemProperty -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'AutoConfigURL' }
    }
    It 'comments out the hosts line and keeps every other line' {
        $script:h = Join-Path $script:dir 'hosts'
        $h = $script:h
        [IO.File]::WriteAllLines($h, [string[]]@('# header', '127.0.0.1 localhost', '0.0.0.0 www.malwarebytes.com'), [Text.Encoding]::Default)
        Mock Get-ScamHostsPath -ModuleName ScamSigns { $script:h }
        Invoke-ScamAction -Sign (New-Sign 'hosts' 'RemoveHostsEntry' '0.0.0.0 www.malwarebytes.com') -SessionDirectory $script:dir
        $lines = [IO.File]::ReadAllLines($h, [Text.Encoding]::Default)
        $lines[0] | Should -Be '# header'
        $lines[1] | Should -Be '127.0.0.1 localhost'
        $lines[2] | Should -Match '^# Disabled \d{4}-\d{2}-\d{2} \(possible scam redirect\): 0\.0\.0\.0 www\.malwarebytes\.com$'
        { Invoke-ScamAction -Sign (New-Sign 'hosts' 'RemoveHostsEntry' '9.9.9.9 gone.example') -SessionDirectory $script:dir } | Should -Throw '*not found*'
    }
    It 'moves a fake support file to quarantine' {
        $f = Join-Path (New-Dir) 'Microsoft Support.url'
        Set-Content -LiteralPath $f -Value '[InternetShortcut]'
        Invoke-ScamAction -Sign (New-Sign 'support-file' 'QuarantineFile' $f) -SessionDirectory $script:dir
        Test-Path -LiteralPath $f | Should -BeFalse
        @(Get-ChildItem -LiteralPath (Join-Path $script:dir 'quarantine') -Filter '*.quarantine').Count | Should -Be 1
    }
    It 'saves a firewall rule before removing it' {
        Mock Get-ScamFirewallRuleDetail -ModuleName ScamSigns { [pscustomobject]@{ Name = 'R1'; DisplayName = 'AnyDesk'; Direction = 'Inbound'; Action = 'Allow'; Profile = 'Any'; Program = 'C:\Program Files (x86)\AnyDesk\AnyDesk.exe'; LocalPorts = 'Any' } }
        Mock Remove-NetFirewallRule -ModuleName ScamSigns { }
        Invoke-ScamAction -Sign (New-Sign 'firewall-rule' 'RemoveFirewallRule' 'R1') -SessionDirectory $script:dir
        $saved = @([IO.File]::ReadAllText((Join-Path $script:dir 'quarantine\firewall-rules.json')) | ConvertFrom-Json | ForEach-Object { $_ })
        $saved[0].name | Should -Be 'R1'
        $saved[0].program | Should -Match 'AnyDesk.exe'
        Should -Invoke Remove-NetFirewallRule -ModuleName ScamSigns -Times 1 -ParameterFilter { $Name -eq 'R1' }
    }
    It 'refuses an unknown action' {
        { Invoke-ScamAction -Sign (New-Sign 'x' 'FormatDisk' 'c') -SessionDirectory $script:dir } | Should -Throw '*Unknown action*'
    }
}

Describe 'Invoke-ScamSignAction and Test-ScamSignsResolved' {
    BeforeEach {
        $script:dir = New-Dir
        $script:signs = @(
            (New-Sign 'rdp' 'DisableRdp' 'rdp' -Done 'Turned off Remote Desktop.'),
            (New-Sign 'recent-admin' 'DisableAccount' 'S-1-5-21-9-9-9-1005' -Done 'Turned off a recently added administrator account.'),
            (New-Sign 'bitlocker-recent' '' 'bitlocker' -Report 'Drive encryption (BitLocker) was turned on recently.')
        )
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = { param($m) $m -like 'Title rdp*' }
        $script:confirm = { param($m) $script:asked.Add($m); [bool](& $script:answer $m) }
        $script:done = New-Object System.Collections.Generic.List[string]
        Mock Get-ScamSign -ModuleName ScamSigns { @($script:signs) }
        Mock Invoke-ScamAction -ModuleName ScamSigns { $script:done.Add([string]$Sign.Action) }
    }
    It 'asks once per action, runs only the approved ones and records every item' {
        $r = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $r.Done | Should -Be 1
        $script:asked.Count | Should -Be 2
        $script:asked[0] | Should -Match 'Evidence rdp\. Turn off Remote Desktop\?$'
        @($script:done) | Should -Be @('DisableRdp')
        $s = Read-ScamCheckState -SessionDirectory $script:dir
        $s.items['rdp|rdp'].outcome | Should -Be 'Done'
        $s.items['recent-admin|S-1-5-21-9-9-9-1005'].decision | Should -Be 'declined'
        $s.items['bitlocker-recent|bitlocker'].decision | Should -Be 'report'
    }
    It 'returns Declined when every action is declined' {
        $script:answer = { param($m) $false }
        (Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm).Declined | Should -BeTrue
        $script:done.Count | Should -Be 0
    }
    It 'asks nothing when unattended' {
        $r = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm -Unattended
        $r.Declined | Should -BeTrue
        $script:asked.Count | Should -Be 0
        (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp'].decision | Should -Be 'not-asked'
    }
    It 'records a failing action' {
        Mock Invoke-ScamAction -ModuleName ScamSigns { throw 'access denied' }
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $i = (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp']
        $i.outcome | Should -Be 'Failed'
        $i.text | Should -Be 'access denied'
    }
    It 'passes Verify when the approved sign is gone, and lists report-only items for the technician' {
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $script:signs = @($script:signs | Where-Object { $_.Rule -ne 'rdp' })
        $v = Test-ScamSignsResolved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeTrue
        $v.Detail | Should -Match 'Undid 1 of 1'
        $v.Detail | Should -Match 'To review: Title bitlocker-recent'
        $v.Report | Should -Be ''
    }
    It 'fails Verify when the approved sign is still there' {
        $null = Invoke-ScamSignAction -Catalog $script:cat -SessionDirectory $script:dir -Confirm $script:confirm
        $v = Test-ScamSignsResolved -Catalog $script:cat -SessionDirectory $script:dir
        $v.Passed | Should -BeFalse
        $v.Report | Should -Be 'Some settings left by the scam could not be undone. Further service is recommended.'
    }
}

Describe 'Get-ScamSnapshotItem' {
    It 'covers RDP, Remote Assistance, each user proxy and the hosts file' {
        Mock Get-LoadedUserSid -ModuleName ScamSigns { 'S-1-5-21-9-9-9-1001' }
        $i = @(Get-ScamSnapshotItem)
        @($i | Where-Object { $_.Type -eq 'Registry' } | ForEach-Object { $_.Value }) | Should -Be @('fDenyTSConnections', 'fAllowToGetHelp', 'ProxyEnable', 'AutoConfigURL')
        @($i | Where-Object { $_.Type -eq 'File' }).Count | Should -Be 1
    }
}
```

`tests\unit\Fix.Security.ScamCheck.E2E.Tests.ps1`:
```powershell
# End to end: the real Security.ScamCheck fix under the real Invoke-Fix. Registry, accounts and files are mocked.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\RemoteAccess.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\ScamSigns.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixRunner.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\CustomerReport.psm1') -Force
    $script:fix = Test-FixDefinition (& (Join-Path $PSScriptRoot '..\..\fixes\Security.ScamCheck.ps1'))
    function New-Dir { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $d | Out-Null; $d }
    function Get-StatusText { param($Result) & (Get-Module CustomerReport) { param($x) Get-CustomerStatusText $x } $Result }
}

Describe 'Security.ScamCheck under Invoke-Fix' {
    BeforeEach {
        $script:dir = New-Dir
        $script:rdpOn = $true
        $script:extra = @()
        $script:asked = New-Object System.Collections.Generic.List[string]
        $script:answer = $true
        $script:ctx = @{ SessionDirectory = $script:dir; TestInternet = { $true }; Unattended = $false; Confirm = { param($m) $script:asked.Add($m); $script:answer } }
        $script:scan = {
            $list = @()
            if ($script:rdpOn) { $list += [pscustomobject]@{ Key = 'rdp|rdp'; Rule = 'rdp'; Category = 'Accounts'; Severity = 'Warn'; Title = 'Remote Desktop is turned on'; Evidence = 'fDenyTSConnections = 0.'; Action = 'DisableRdp'; Target = 'rdp'; ReportText = ''; DoneText = 'Turned off Remote Desktop.' } }
            $list + @($script:extra)
        }
        Mock Get-ScamSign { & $script:scan }
        Mock Get-ScamSign -ModuleName ScamSigns { & $script:scan }
        Mock Get-ScamSnapshotItem { @() }
        Mock New-Snapshot -ModuleName FixRunner { Join-Path $TestDrive 'manifest.json' }
        Mock Restore-Snapshot -ModuleName FixRunner { [pscustomobject]@{ Success = $true; Errors = @() } }
        Mock New-ItemProperty -ModuleName ScamSigns { if ($Name -eq 'fDenyTSConnections' -and $Value -eq 1) { $script:rdpOn = $false } }
        Mock Disable-LocalUser -ModuleName ScamSigns { throw 'no account change in these scenarios' }
        Mock Remove-NetFirewallRule -ModuleName ScamSigns { throw 'no firewall change in these scenarios' }
    }

    It 'turns off Remote Desktop when approved and ends Fixed' {
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Fixed'
        $script:asked.Count | Should -Be 1
        $script:asked[0] | Should -Match 'Turn off Remote Desktop\?$'
        Get-StatusText $r | Should -Be 'Completed'
        (Read-ScamCheckState -SessionDirectory $script:dir).items['rdp|rdp'].outcome | Should -Be 'Done'
    }
    It 'ends declined when the technician keeps the setting' {
        $script:answer = $false
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        Get-StatusText $r | Should -Be 'Not performed - declined by technician'
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 0
    }
    It 'asks nothing and changes nothing under -Yes' {
        $script:ctx.Unattended = $true
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Skipped'
        $script:asked.Count | Should -Be 0
        Should -Invoke New-ItemProperty -ModuleName ScamSigns -Times 0
    }
    It 'completes with report-only findings and asks nothing' {
        $script:rdpOn = $false
        $script:extra = @([pscustomobject]@{ Key = 'bitlocker-recent|bitlocker'; Rule = 'bitlocker-recent'; Category = 'LockOut'; Severity = 'Warn'; Title = 'Drive encryption was turned on recently'; Evidence = 'x'; Action = ''; Target = 'bitlocker'; ReportText = 'Drive encryption (BitLocker) was turned on recently.'; DoneText = '' })
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Fixed'
        $r.Message | Should -Match 'To review: Drive encryption was turned on recently'
        $script:asked.Count | Should -Be 0
    }
    It 'fails with a customer note when the change does not stick' {
        Mock New-ItemProperty -ModuleName ScamSigns { }
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'Failed'
        $r.ReportNote | Should -Be 'Some settings left by the scam could not be undone. Further service is recommended.'
    }
    It 'is not needed with only Windows-default notes' {
        $script:rdpOn = $false
        $script:extra = @([pscustomobject]@{ Key = 'remote-assistance|ra'; Rule = 'remote-assistance'; Category = 'Accounts'; Severity = 'Info'; Title = 'Remote Assistance is turned on'; Evidence = 'x'; Action = 'DisableRemoteAssistance'; Target = 'ra'; ReportText = ''; DoneText = 'Turned off Remote Assistance.' })
        $r = Invoke-Fix -Fix $script:fix -Context $script:ctx
        $r.Status | Should -Be 'NotNeeded'
        $r.Message | Should -Match 'Remote Assistance is turned on'
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ScamSigns.Actions.Tests.ps1`
Expected: FAIL (`Invoke-ScamAction` is not defined).
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.Security.ScamCheck.E2E.Tests.ps1`
Expected: FAIL (the fix file does not exist).

- [ ] **Step 3: Implement the actions**

Add to `engine\ScamSigns.psm1`, above `Export-ModuleMember`:
```powershell
# ---- ScamCheck actions (change the PC; each one ticked on its own) ----

function Get-ScamSnapshotItem {
    [CmdletBinding()]
    param()
    $items = @(
        @{ Type = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'; Value = 'fDenyTSConnections' },
        @{ Type = 'Registry'; Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance'; Value = 'fAllowToGetHelp' }
    )
    foreach ($sid in @(Get-LoadedUserSid)) {
        $k = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        $items += @{ Type = 'Registry'; Path = $k; Value = 'ProxyEnable' }
        $items += @{ Type = 'Registry'; Path = $k; Value = 'AutoConfigURL' }
    }
    $items += @{ Type = 'File'; Path = (Get-ScamHostsPath) }
    $items
}

function Read-ScamCheckState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory)
    $st = @{ asked = $false; unattended = $false; items = @{} }
    $p = Join-Path $SessionDirectory 'scam-check.json'
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $st }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $st }
    if ($null -eq $doc) { return $st }
    $prop = { param($o, $n) $x = $o.PSObject.Properties[$n]; if ($x) { $x.Value } else { $null } }
    $st.asked = [bool](& $prop $doc 'asked')
    $st.unattended = [bool](& $prop $doc 'unattended')
    $items = & $prop $doc 'items'
    if ($items) {
        foreach ($q in $items.PSObject.Properties) {
            $rec = @{}
            foreach ($f in 'rule', 'title', 'action', 'decision', 'outcome', 'text', 'doneText', 'reportText') { $rec[$f] = [string](& $prop $q.Value $f) }
            $st.items[$q.Name] = $rec
        }
    }
    $st
}

function Save-ScamCheckState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][hashtable]$State)
    $doc = [ordered]@{ asked = [bool]$State.asked; unattended = [bool]$State.unattended; items = $State.items }
    [IO.File]::WriteAllText((Join-Path $SessionDirectory 'scam-check.json'), (ConvertTo-Json -InputObject $doc -Depth 6), (New-Object Text.UTF8Encoding $false))
}

function Get-ScamActionQuestion {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Sign)
    $what = switch ([string]$Sign.Action) {
        'DisableAccount' { 'Disable this account (it is not deleted and can be turned back on)' }
        'DisableRdp' { 'Turn off Remote Desktop' }
        'DisableRemoteAssistance' { 'Turn off Remote Assistance' }
        'RemoveProxy' { 'Turn off this proxy setting' }
        'RemoveHostsEntry' { 'Comment out this hosts-file line' }
        'QuarantineFile' { 'Move this file to quarantine (it is not deleted)' }
        'RemoveFirewallRule' { 'Remove this firewall rule (its settings are saved first)' }
        default { "Apply $($Sign.Action)" }
    }
    "$($Sign.Title). $($Sign.Evidence) $what?"
}

# Ruling 30: the line is kept, commented out, in the code page it was read with.
function Disable-ScamHostsLine {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Line)
    $enc = [Text.Encoding]::Default
    $lines = [IO.File]::ReadAllLines($Path, $enc)
    $stamp = (Get-Date).ToString('yyyy-MM-dd')
    $changed = $false
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in $lines) {
        if (([string]$l).Trim() -eq $Line) { $changed = $true; $out.Add("# Disabled $stamp (possible scam redirect): $(([string]$l).Trim())") }
        else { $out.Add([string]$l) }
    }
    if (-not $changed) { throw "The hosts entry was not found (it may have changed): $Line" }
    [IO.File]::WriteAllLines($Path, $out.ToArray(), $enc)
}

# Ruling 31: the rule's settings are saved before it is removed, so it can be re-created by hand.
# Read-only: the rule's settings, as saved before removal. Separate so tests never need the CIM-typed filter cmdlets.
function Get-ScamFirewallRuleDetail {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)
    $rule = Get-NetFirewallRule -Name $Name -ErrorAction Stop
    $prog = ''
    try { $prog = [string](@($rule | Get-NetFirewallApplicationFilter -ErrorAction Stop)[0].Program) } catch { $prog = '' }
    $ports = ''
    try { $ports = (@(@($rule | Get-NetFirewallPortFilter -ErrorAction Stop)[0].LocalPort) -join ',') } catch { $ports = '' }
    [pscustomobject]@{ Name = $Name; DisplayName = [string]$rule.DisplayName; Direction = [string]$rule.Direction; Action = [string]$rule.Action; Profile = [string]$rule.Profile; Program = $prog; LocalPorts = $ports }
}

function Remove-ScamFirewallRule {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$SessionDirectory)
    $rule = Get-ScamFirewallRuleDetail -Name $Name
    $dir = Join-Path $SessionDirectory 'quarantine'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $file = Join-Path $dir 'firewall-rules.json'
    $list = @()
    if (Test-Path -LiteralPath $file -PathType Leaf) {
        try { $list = @([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ }) } catch { $list = @() }
    }
    $list += [pscustomobject]([ordered]@{
        name = $Name; displayName = $rule.DisplayName; direction = $rule.Direction; action = $rule.Action
        profile = $rule.Profile; program = $rule.Program; localPorts = $rule.LocalPorts; removedAt = (Get-Date).ToString('o')
    })
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject @($list) -Depth 4), (New-Object Text.UTF8Encoding $false))
    Remove-NetFirewallRule -Name $Name -ErrorAction Stop
}

function Invoke-ScamAction {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Sign, [Parameter(Mandatory)][string]$SessionDirectory)
    $target = [string]$Sign.Target
    switch ([string]$Sign.Action) {
        'DisableAccount' { Disable-LocalUser -SID $target -ErrorAction Stop }
        'DisableRdp' { New-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -Value 1 -PropertyType DWord -Force -ErrorAction Stop | Out-Null }
        'DisableRemoteAssistance' { New-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance' -Name 'fAllowToGetHelp' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null }
        'RemoveProxy' {
            New-ItemProperty -LiteralPath $target -Name 'ProxyEnable' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
            $p = Get-ItemProperty -LiteralPath $target -Name 'AutoConfigURL' -ErrorAction SilentlyContinue
            if ($p -and $p.PSObject.Properties['AutoConfigURL']) { Remove-ItemProperty -LiteralPath $target -Name 'AutoConfigURL' -ErrorAction Stop }
        }
        'RemoveHostsEntry' { Disable-ScamHostsLine -Path (Get-ScamHostsPath) -Line $target }
        'QuarantineFile' { $null = Move-ItemToQuarantine -SessionDirectory $SessionDirectory -Path $target -Reason 'Possible fake support file' }
        'RemoveFirewallRule' { Remove-ScamFirewallRule -Name $target -SessionDirectory $SessionDirectory }
        default { throw "Unknown action '$($Sign.Action)'" }
    }
}

function Invoke-ScamSignAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory, [Parameter(Mandatory)][scriptblock]$Confirm,
        [switch]$Unattended, [int]$Days = 30
    )
    $state = Read-ScamCheckState -SessionDirectory $SessionDirectory
    $state.asked = $true
    $state.unattended = [bool]$Unattended
    $actionable = 0
    $approved = 0
    foreach ($s in @(Get-ScamSign -Catalog $Catalog -Days $Days)) {
        $rec = @{ rule = [string]$s.Rule; title = [string]$s.Title; action = [string]$s.Action; decision = 'report'; outcome = 'ReportOnly'; text = ''; doneText = [string]$s.DoneText; reportText = [string]$s.ReportText }
        if ($s.Action) {
            $actionable++
            if ($Unattended) {
                $rec.decision = 'not-asked'; $rec.outcome = 'Kept'
            } else {
                $ok = $false
                try { $ok = [bool](& $Confirm (Get-ScamActionQuestion -Sign $s)) } catch { $ok = $false }
                if ($ok) {
                    $approved++
                    $rec.decision = 'approved'
                    try { Invoke-ScamAction -Sign $s -SessionDirectory $SessionDirectory; $rec.outcome = 'Done' }
                    catch { $rec.outcome = 'Failed'; $rec.text = $_.Exception.Message }
                } else {
                    $rec.decision = 'declined'; $rec.outcome = 'Kept'
                }
            }
        }
        $state.items[[string]$s.Key] = $rec
        Save-ScamCheckState -SessionDirectory $SessionDirectory -State $state
    }
    Save-ScamCheckState -SessionDirectory $SessionDirectory -State $state
    if ($actionable -gt 0 -and $approved -eq 0) { return @{ Declined = $true; Detail = 'No change was chosen.' } }
    @{ Done = $approved }
}

function Test-ScamSignsResolved {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Catalog, [Parameter(Mandatory)][string]$SessionDirectory, [int]$Days = 30)
    $state = Read-ScamCheckState -SessionDirectory $SessionDirectory
    if (-not $state.asked) { return @{ Passed = $false; Detail = 'Scam signs have not been reviewed yet.'; Report = '' } }
    $now = @{}
    foreach ($s in @(Get-ScamSign -Catalog $Catalog -Days $Days)) { $now[[string]$s.Key] = $true }
    $keys = @($state.items.Keys | Sort-Object)
    $approved = @($keys | Where-Object { $state.items[$_].decision -eq 'approved' })
    $failed = @()
    foreach ($k in $approved) {
        if ($now.ContainsKey($k)) {
            $failed += $k
            $state.items[$k].outcome = 'Failed'
            if (-not $state.items[$k].text) { $state.items[$k].text = 'still present after the change' }
        } else {
            $state.items[$k].outcome = 'Done'
        }
    }
    Save-ScamCheckState -SessionDirectory $SessionDirectory -State $state
    $actionable = @($keys | Where-Object { $state.items[$_].action })
    $kept = @($actionable | Where-Object { @('declined', 'not-asked') -contains $state.items[$_].decision })
    $review = @($keys | Where-Object { -not $state.items[$_].action } | ForEach-Object { $state.items[$_].title })
    $parts = @()
    if ($approved.Count -gt 0) { $parts += "Undid $($approved.Count - $failed.Count) of $($approved.Count) chosen change(s)." }
    elseif ($actionable.Count -eq 0) { $parts += 'Nothing to change.' }
    if ($failed.Count -gt 0) { $parts += "Not undone: $(@($failed | ForEach-Object { "$($state.items[$_].title) ($($state.items[$_].text))" }) -join '; ')." }
    if ($kept.Count -gt 0) { $parts += "Left as is: $(@($kept | ForEach-Object { $state.items[$_].title }) -join '; ')." }
    if ($review.Count -gt 0) { $parts += "To review: $($review -join '; ')." }
    $report = ''
    if ($failed.Count -gt 0) { $report = 'Some settings left by the scam could not be undone. Further service is recommended.' }
    @{ Passed = ($failed.Count -eq 0) -and ($approved.Count -gt 0 -or $actionable.Count -eq 0); Detail = ($parts -join ' '); Report = $report }
}
```
Replace the `Export-ModuleMember` line with:
```powershell
Export-ModuleMember -Function Test-ScamPhone, Get-ScamAdminData, Get-ScamAccountEventData, Get-ScamRemoteSettingData, Get-ScamFirewallData, Get-ScamBitLockerData, Get-ScamLegalNoticeData, Get-ScamSupportFileData, Get-ScamBrowserPolicyData, Get-ScamHostsPath, Get-ScamHostsData, Get-ScamProxyData, Get-ScamQuickAssistData, Get-ScamMakerName, Get-ScamRecentAdmin, Get-ScamRemoteSetting, Get-ScamFirewallRule, Get-ScamBitLocker, Get-ScamLegalNotice, Get-ScamSupportFile, Get-ScamBrowserPolicy, Get-ScamHostsEntry, Get-ScamProxy, Get-ScamRecentInstall, Get-ScamQuickAssist, Get-ScamSign, Format-ScamBanner, Invoke-ScamScan, Get-ScamSnapshotItem, Read-ScamCheckState, Save-ScamCheckState, Get-ScamActionQuestion, Disable-ScamHostsLine, Get-ScamFirewallRuleDetail, Remove-ScamFirewallRule, Invoke-ScamAction, Invoke-ScamSignAction, Test-ScamSignsResolved
```

- [ ] **Step 4: Write `fixes\Security.ScamCheck.ps1`**

```powershell
@{
    Id = 'Security.ScamCheck'
    Title = 'Undo changes left by a support scam'
    Summary = 'Checked for settings and files that phone support scams leave behind, and undid the ones chosen.'
    Area = 'Security / scam recovery'
    Risk = 'Medium'
    MaxMinutes = 20
    # Ordering only: a firewall rule or proxy is reviewed after its remote tool is gone.
    DependsOn = @('Security.RemoteAccess')
    Triggers = @('^scam-sign-')
    Detect = { param($Ctx)
        $signs = @(Get-ScamSign -Catalog (Read-RemoteToolCatalog))
        $warn = @($signs | Where-Object { $_.Severity -eq 'Warn' })
        if ($warn.Count -eq 0) {
            $why = 'No signs of a support scam found.'
            $notes = @($signs | ForEach-Object { [string]$_.Title })
            if ($notes.Count -gt 0) { $why = "$why Notes: $($notes -join '; ')." }
            return @{ Applies = $false; Why = $why }
        }
        @{ Applies = $true; Why = "$($warn.Count) sign(s) to check: $(@($warn | Select-Object -First 6 | ForEach-Object { [string]$_.Title }) -join '; ')." }
    }
    Snapshot = { param($Ctx) @(Get-ScamSnapshotItem) }
    Steps = @(
        @{
            Name = 'Review scam signs and undo the changes chosen'
            Run = { param($Ctx)
                $unattended = ($Ctx -is [hashtable]) -and ($Ctx['Unattended'] -is [bool]) -and [bool]$Ctx['Unattended']
                # One question per change; report-only items are recorded for the reports. Under -Yes nothing is asked.
                Invoke-ScamSignAction -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory -Confirm $Ctx.Confirm -Unattended:$unattended
            }
        }
    )
    Verify = { param($Ctx)
        Test-ScamSignsResolved -Catalog (Read-RemoteToolCatalog) -SessionDirectory $Ctx.SessionDirectory
    }
}
```

In `labor-times.json`, add after the `"Security.RemoteAccess"` entry (with a comma after its closing brace):
```json
    "Security.ScamCheck": {
      "Review scam signs and undo the changes chosen": 15
    }
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `sed -i 's/\r$//' engine/ScamSigns.psm1 fixes/Security.ScamCheck.ps1 labor-times.json tests/unit/ScamSigns.Actions.Tests.ps1 tests/unit/Fix.Security.ScamCheck.E2E.Tests.ps1`

Run each, one per run:
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ScamSigns.Actions.Tests.ps1`
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Fix.Security.ScamCheck.E2E.Tests.ps1`
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\ScamSigns.Tests.ps1`

Expected: all PASS.

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path engine\ScamSigns.psm1,fixes\Security.ScamCheck.ps1`
Expected: no findings.

- [ ] **Step 6: Commit, then run the full suite**

```bash
git add engine/ScamSigns.psm1 fixes/Security.ScamCheck.ps1 labor-times.json tests/unit/ScamSigns.Actions.Tests.ps1 tests/unit/Fix.Security.ScamCheck.E2E.Tests.ps1
git commit -m "feat(fix): Security.ScamCheck undoes ticked scam changes (account, RDP, proxy, hosts, file, firewall rule)

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

### Task 7: Customer report section and console wiring

**Files:**
- Modify: `engine\CustomerReport.psm1` (the "Remote access check" section and report-only recommendations), `RepairKit-Console.ps1` (imports, scan, banner, finding keys, order, `Unattended`)
- Modify: `tests\unit\CustomerReport.Tests.ps1` (append)
- Create: `tests\unit\Wiring.ScamCheck.Tests.ps1`

**Interfaces:**
- Consumes:
  - the three session files (File Structure contracts), read through `Get-PropValue $Session 'Directory'`;
  - from Task 5: `Invoke-ScamScan`;
  - the fixes from Tasks 4 and 6.
- Produces:
  - `Get-RemoteAccessReportSection -Session` returns `$null`, or `{ Tools:@({ Name; Status }); Done:string[]; Warning:string; Recommendations:string[] }`. It is not exported; tests call it through the module scope.
  - Customer tool statuses:
    - `Removed`;
    - `Kept at your request`;
    - `Not removed`;
    - `Could not be removed - see recommendations below`.
  - The section shows when `scam-scan.json` lists a non-trusted tool or `scam-check.json` has a `Done` item. The warning (spec E, verbatim) shows when a non-trusted tool was found.
  - Report-only signs with `reportText` are added to Recommendations.
  - Console behaviour:
    - `Unattended = [bool]$Yes` is set in both the detect and the run contexts;
    - a `scam-scan` record is written to `actions.jsonl`;
    - `Security.*` candidates come first.

- [ ] **Step 1: Write the failing tests**

Append to `tests\unit\CustomerReport.Tests.ps1`:
```powershell
Describe 'Remote access check section' {
    BeforeAll {
        $script:warning = 'If you did not install this program yourself, someone may have been able to access this computer. Microsoft and other companies never call you uninvited to fix your computer. Change your passwords (email and banking first) from a safe device, and contact your bank if you shared payment details or allowed a payment.'
        function New-ScamSession {
            param([object[]]$Tools = @(), $Remote = $null, $Check = $null, [object[]]$Signs = @())
            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $dir | Out-Null
            $scan = [ordered]@{ at = '2026-12-18T10:00:00'; tools = @($Tools); signs = @($Signs) }
            Set-Content -LiteralPath (Join-Path $dir 'scam-scan.json') -Value (ConvertTo-Json -InputObject $scan -Depth 6) -Encoding UTF8
            if ($Remote) { Set-Content -LiteralPath (Join-Path $dir 'remote-access.json') -Value (ConvertTo-Json -InputObject $Remote -Depth 6) -Encoding UTF8 }
            if ($Check) { Set-Content -LiteralPath (Join-Path $dir 'scam-check.json') -Value (ConvertTo-Json -InputObject $Check -Depth 6) -Encoding UTF8 }
            $s = New-ReportSession
            $s | Add-Member -NotePropertyName Directory -NotePropertyValue $dir
            $s.CustomerReportPath = $null
            $s
        }
        function Get-Section { param($Session) & (Get-Module CustomerReport) { param($x) Get-RemoteAccessReportSection -Session $x } $Session }
        $script:anyTool = @{ id = 'anydesk'; name = 'AnyDesk'; trusted = $false; kinds = @('Installed'); installDate = '2026-12-10'; running = $true; signer = ''; evidence = @() }
        $script:shopTool = @{ id = 'kaseya'; name = 'Kaseya agent'; trusted = $true; kinds = @('Service'); installDate = ''; running = $true; signer = ''; evidence = @() }
    }

    It 'shows each tool with its status and the warning, in html and txt' {
        $tv = @{ id = 'teamviewer'; name = 'TeamViewer'; trusted = $false; kinds = @('Portable'); installDate = ''; running = $false; signer = ''; evidence = @() }
        $sc = @{ id = 'screenconnect'; name = 'ScreenConnect'; trusted = $false; kinds = @('Service'); installDate = ''; running = $false; signer = ''; evidence = @() }
        $remote = @{ asked = $true; unattended = $false; tools = @{
            anydesk = @{ name = 'AnyDesk'; decision = 'approved'; outcome = 'Removed'; text = '' }
            teamviewer = @{ name = 'TeamViewer'; decision = 'declined'; outcome = 'Kept'; text = '' }
            screenconnect = @{ name = 'ScreenConnect'; decision = 'approved'; outcome = 'Failed'; text = 'exit code 1603' } } }
        $s = New-ScamSession -Tools @($script:anyTool, $tv, $sc, $script:shopTool) -Remote $remote
        $html = Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $s.Directory) -Final
        $c = Get-Content -LiteralPath $html -Raw
        $c | Should -Match 'Remote access check'
        $c | Should -Match 'AnyDesk</td><td>Removed'
        $c | Should -Match 'TeamViewer</td><td>Kept at your request'
        $c | Should -Match 'ScreenConnect</td><td>Could not be removed - see recommendations below'
        $c | Should -Not -Match 'Kaseya'
        $c | Should -Not -Match '1603'
        $t = Get-Content -LiteralPath ([IO.Path]::ChangeExtension($html, '.txt')) -Raw
        $t | Should -Match ([regex]::Escape($script:warning))
        $t | Should -Match 'AnyDesk: Removed'
    }
    It 'shows Not removed when the tool was never reviewed or the run was unattended' {
        (Get-Section (New-ScamSession -Tools @($script:anyTool))).Tools[0].Status | Should -Be 'Not removed'
        $remote = @{ asked = $true; unattended = $true; tools = @{ anydesk = @{ name = 'AnyDesk'; decision = 'not-asked'; outcome = 'NotRemoved'; text = '' } } }
        (Get-Section (New-ScamSession -Tools @($script:anyTool) -Remote $remote)).Tools[0].Status | Should -Be 'Not removed'
    }
    It 'lists the changes undone in plain words and report-only items under Recommendations' {
        $check = @{ asked = $true; unattended = $false; items = @{
            'rdp|rdp' = @{ rule = 'rdp'; title = 'Remote Desktop is turned on'; action = 'DisableRdp'; decision = 'approved'; outcome = 'Done'; text = ''; doneText = 'Turned off Remote Desktop.'; reportText = '' }
            'proxy|k' = @{ rule = 'proxy'; title = 'Web proxy is set'; action = 'RemoveProxy'; decision = 'declined'; outcome = 'Kept'; text = ''; doneText = 'Removed a proxy setting that could redirect web traffic.'; reportText = '' } } }
        $signs = @(@{ key = 'bitlocker-recent|bitlocker'; rule = 'bitlocker-recent'; category = 'LockOut'; severity = 'Warn'; title = 'x'; evidence = 'y'; action = ''; reportText = 'Drive encryption (BitLocker) was turned on recently.'; doneText = '' })
        $sec = Get-Section (New-ScamSession -Check $check -Signs $signs)
        $sec.Done | Should -Be @('Turned off Remote Desktop.')
        $sec.Warning | Should -Be ''
        @($sec.Tools).Count | Should -Be 0
        $sec.Recommendations | Should -Be @('Drive encryption (BitLocker) was turned on recently.')
        $s = New-ScamSession -Check $check -Signs $signs
        $c = Get-Content -LiteralPath (Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $s.Directory)) -Raw
        $c | Should -Match 'Turned off Remote Desktop\.'
        $c | Should -Not -Match 'proxy setting'
        $c | Should -Match '(?s)Recommendations.*Drive encryption \(BitLocker\) was turned on recently\.'
    }
    It 'adds nothing when only the shop tool was found, or there is no session folder' {
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'plain') -Force | Out-Null
        Get-Section (New-ScamSession -Tools @($script:shopTool)) | Should -BeNullOrEmpty
        Get-Section (New-ReportSession) | Should -BeNullOrEmpty
        $c = Get-Content -LiteralPath (Write-CustomerReport -Session (New-ReportSession) -LaborTable (New-Labor) -Folder (Join-Path $TestDrive 'plain')) -Raw
        $c | Should -Not -Match 'Remote access check'
    }
    It 'tolerates a damaged state file' {
        $s = New-ScamSession -Tools @($script:anyTool)
        Set-Content -LiteralPath (Join-Path $s.Directory 'remote-access.json') -Value '{ not json'
        (Get-Section $s).Tools[0].Status | Should -Be 'Not removed'
    }
    It 'never names files, scripts or the kit in the section' {
        $s = New-ScamSession -Tools @($script:anyTool)
        $c = Get-Content -LiteralPath (Write-CustomerReport -Session $s -LaborTable (New-Labor) -Folder (Split-Path $s.Directory) -Final) -Raw
        $c | Should -Not -Match '(?i)RepairKit|\bscripts?\b|automat|\.json|[A-Z]:\\'
    }
}
```
`tests\unit\Wiring.ScamCheck.Tests.ps1`:
```powershell
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\Common.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '..\..\engine\FixLibrary.psm1') -Force
    $script:root = Join-Path $PSScriptRoot '..\..'
    $script:lib = @(Get-FixLibrary -Path (Join-Path $script:root 'fixes'))
    $script:c = Get-Content -LiteralPath (Join-Path $script:root 'RepairKit-Console.ps1') -Raw
}

Describe 'Scam check fixes in the library' {
    It 'recommends each fix from its finding keys' {
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('scam-remote-anydesk')) | Should -Contain 'Security.RemoteAccess'
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('scam-sign-rdp')) | Should -Contain 'Security.ScamCheck'
        @(Get-RecommendedFixIds -Library $script:lib -FindingKeys @('wu-KB5034441')) | Should -Not -Contain 'Security.RemoteAccess'
    }
    It 'removes remote tools before undoing scam settings' {
        @((Resolve-FixPlan -Library $script:lib -SelectedIds 'Security.ScamCheck', 'Security.RemoteAccess') | ForEach-Object { $_.Id }) | Should -Be @('Security.RemoteAccess', 'Security.ScamCheck')
    }
    It 'has labor minutes for every step of both fixes' {
        $l = Get-Content -LiteralPath (Join-Path $script:root 'labor-times.json') -Raw | ConvertFrom-Json
        foreach ($id in 'Security.RemoteAccess', 'Security.ScamCheck') {
            $f = $script:lib | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            $f | Should -Not -BeNullOrEmpty
            foreach ($s in @($f.Steps)) { $l.fixes.$id.($s.Name) | Should -BeGreaterThan 0 }
        }
    }
}

Describe 'Console wiring for the scam check' {
    It 'imports the new modules' {
        $script:c | Should -Match "'RemoteAccess', 'ScamSigns'"
    }
    It 'scans after the analysis, inside the diagnostic block, and never stops the session on an error' {
        $m = [regex]::Match($script:c, '(?s)# ---- Scan ----(.*?)# ---- Choose fixes')
        $m.Success | Should -BeTrue
        $m.Groups[1].Value | Should -Match '(?s)Analyze-RepairDiagnostics.*Invoke-ScamScan -SessionDirectory \$session\.Directory'
        $m.Groups[1].Value | Should -Match '(?s)try \{\s*\$scam = Invoke-ScamScan.*\} catch \{'
        $m.Groups[1].Value | Should -Match "type = 'scam-scan'"
        $m.Groups[1].Value | Should -Match 'ForegroundColor Red'
        $m.Groups[1].Value | Should -Match '\$findings \+= \[pscustomobject\]@\{ Key = \$k'
    }
    It 'puts Security fixes first' {
        $script:c | Should -Match "Where-Object \{ \`$_ -like 'Security\.\*' \}"
    }
    It 'tells Detect and the run whether a technician is at the keyboard' {
        $d = [regex]::Match($script:c, '(?s)\$detectContext = @\{(.*?)\n        \}')
        $d.Groups[1].Value | Should -Match 'Unattended = \[bool\]\$Yes'
        $r = [regex]::Match($script:c, '(?s)\n    \$context = @\{(.*?)\n    \}')
        $r.Groups[1].Value | Should -Match 'Unattended = \[bool\]\$Yes'
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\CustomerReport.Tests.ps1`
Expected: FAIL (`Get-RemoteAccessReportSection` is not defined).
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Wiring.ScamCheck.Tests.ps1`
Expected: FAIL in "Console wiring for the scam check". The library tests already pass after Tasks 4 and 6.

- [ ] **Step 3: Add the report section to `engine\CustomerReport.psm1`**

Add above `Write-CustomerReport`:
```powershell
function Read-ReportJson {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { return ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { return $null }
}

# Spec E. Built from the session's state files so it appears even when a fix was declined,
# run unattended or never selected (Ruling 21).
function Get-RemoteAccessReportSection {
    param($Session)
    $dir = [string](Get-PropValue $Session 'Directory')
    if (-not $dir) { return $null }
    $scan = Read-ReportJson (Join-Path $dir 'scam-scan.json')
    $remote = Read-ReportJson (Join-Path $dir 'remote-access.json')
    $check = Read-ReportJson (Join-Path $dir 'scam-check.json')
    $remoteTools = Get-PropValue $remote 'tools'
    $tools = New-Object System.Collections.Generic.List[object]
    foreach ($t in @(Get-PropValue $scan 'tools')) {
        if ($null -eq $t -or [bool](Get-PropValue $t 'trusted')) { continue }
        $rec = Get-PropValue $remoteTools ([string](Get-PropValue $t 'id'))
        $decision = [string](Get-PropValue $rec 'decision')
        $outcome = [string](Get-PropValue $rec 'outcome')
        $status = 'Not removed'
        if ($decision -eq 'approved' -and $outcome -eq 'Removed') { $status = 'Removed' }
        elseif ($decision -eq 'approved' -and $outcome -eq 'Failed') { $status = 'Could not be removed - see recommendations below' }
        elseif ($decision -eq 'declined') { $status = 'Kept at your request' }
        $tools.Add([pscustomobject]@{ Name = [string](Get-PropValue $t 'name'); Status = $status })
    }
    $done = New-Object System.Collections.Generic.List[string]
    $items = Get-PropValue $check 'items'
    if ($items) {
        foreach ($p in $items.PSObject.Properties) {
            $text = [string](Get-PropValue $p.Value 'doneText')
            if ([string](Get-PropValue $p.Value 'outcome') -eq 'Done' -and $text -and -not $done.Contains($text)) { $done.Add($text) }
        }
    }
    $recs = New-Object System.Collections.Generic.List[string]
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
```

In `Write-CustomerReport`:

1. Directly after the `ReportNote` loop (before `$stateText = ...`), add:
```powershell
    $scamSection = Get-RemoteAccessReportSection -Session $Session
    if ($scamSection) { foreach ($a in @($scamSection.Recommendations)) { $attention.Add([string]$a) } }
    $showScam = $scamSection -and (@($scamSection.Tools).Count -gt 0 -or @($scamSection.Done).Count -gt 0)
```

2. In the HTML, directly after the `Total labor` line and before `if ($attention.Count -gt 0) {`, add:
```powershell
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
```

3. In the TXT, directly after `[void]$txt.AppendLine("Total labor: ...")` and before its `if ($attention.Count -gt 0) {`, add:
```powershell
    if ($showScam) {
        [void]$txt.AppendLine('')
        [void]$txt.AppendLine('Remote access check:')
        foreach ($t in @($scamSection.Tools)) { [void]$txt.AppendLine(" - $($t.Name): $($t.Status)") }
        if ($scamSection.Warning) { [void]$txt.AppendLine($scamSection.Warning) }
        foreach ($d in @($scamSection.Done)) { [void]$txt.AppendLine(" - $d") }
    }
```

The HTML test matches `AnyDesk</td><td>Removed`, so the table cells must stay exactly as written: no extra markup around the name.

- [ ] **Step 4: Wire the console (`RepairKit-Console.ps1`)**

1. In the import loop, change `'WindowsRepair', 'WinGet')` to `'WindowsRepair', 'WinGet', 'RemoteAccess', 'ScamSigns')`.

2. In the scan block, directly after the line `Write-Host "Most likely cause: $($doc.topCause) (confidence $($doc.confidence))" -ForegroundColor Yellow`, add:
```powershell
        # Remote access and scam check (live, read-only). An error here never stops the session.
        try {
            $scam = Invoke-ScamScan -SessionDirectory $session.Directory
            Write-ActionLog -Session $session -Record @{ type = 'scam-scan'; alert = [bool]$scam.Alert; tools = @($scam.Tools | ForEach-Object { [string]$_.Id }); signs = @($scam.Signs | ForEach-Object { [string]$_.Key }) }
            foreach ($line in @($scam.Banner)) { Write-Host $line -ForegroundColor Red }
            if (-not $scam.Alert) { Write-Host 'Remote access check: nothing suspicious found.' -ForegroundColor Green }
            foreach ($k in @($scam.FindingKeys)) { $findings += [pscustomobject]@{ Key = $k; Cause = 'Remote access / scam'; Score = 0; Text = $k } }
        } catch {
            Write-Host "Remote access check could not run: $($_.Exception.Message)" -ForegroundColor Yellow
        }
```

3. Directly after `$candidates = @(@($recommended) + @($Fix) | Where-Object { $_ } | Select-Object -Unique)`, add:
```powershell
        # Remote tools and scam changes are handled before anything else (Ruling 19).
        $candidates = @(@($candidates | Where-Object { $_ -like 'Security.*' }) + @($candidates | Where-Object { $_ -notlike 'Security.*' }))
```

4. In `$detectContext = @{ ... }`, add the line `            Unattended = [bool]$Yes` after `Mode = 'Repair'`.

5. In `$context = @{ ... }` (the run context), add the line `        Unattended = [bool]$Yes` after `Mode = 'Repair'`.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `sed -i 's/\r$//' engine/CustomerReport.psm1 RepairKit-Console.ps1 tests/unit/CustomerReport.Tests.ps1 tests/unit/Wiring.ScamCheck.Tests.ps1`

Run each, one per run:
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\CustomerReport.Tests.ps1`
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Wiring.ScamCheck.Tests.ps1`
- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1 -Path tests\unit\Console.Tests.ps1`

Expected: all PASS. Console tests run with `-Scan None`, so the scan is not reached (Ruling 17).

Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File dev\Invoke-Lint.ps1 -Path engine\CustomerReport.psm1,RepairKit-Console.ps1`
Expected: no findings.

Run: `grep -nP '[^\x00-\x7F]' engine/RemoteAccess.psm1 engine/ScamSigns.psm1 engine/remote-tools.json fixes/Security.*.ps1 engine/CustomerReport.psm1 RepairKit-Console.ps1`
Expected: no output (ASCII only).

- [ ] **Step 6: Commit, then run the full suite**

```bash
git add engine/CustomerReport.psm1 RepairKit-Console.ps1 tests/unit/CustomerReport.Tests.ps1 tests/unit/Wiring.ScamCheck.Tests.ps1
git commit -m "feat(console): remote access and scam check at session start, banner, and the customer report section

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```
Run: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Invoke-Tests.ps1`
Expected: all PASS.

---

## After the plan

- **Real-PC check (approved by the shop owner; spec "Testing").** On a test PC, not a customer's and not the development PC:
  1. Install AnyDesk, and put one portable remote tool (for example a portable RustDesk) in Downloads.
  2. Run the kit with `-Scan Quick`.
  3. Confirm the red banner names both tools, and that Kaseya (if the agent is present) shows as the shop tool.
  4. Approve removal of both.
  5. Confirm the uninstall worked, the portable file is in `<session>\quarantine` with `manifest.json`, and the customer report shows "Removed" and the warning.
  6. Run again with `-Yes` and confirm nothing is removed and the report says "Not removed".
- **Values to confirm on that PC, then fold into `engine\remote-tools.json` and the rulings:**
  - the Kaseya agent's signer and service names (Ruling 7);
  - TeamViewer's `/S` switch (Ruling 6);
  - the BitLocker Management event ids seen after turning BitLocker on (Ruling 13).
- The catalog update (new tools from LOLRMM) is a data change to a signed file. It ships with the next release, through the normal KitUpdate path.

## Self-review

- **Spec coverage:**
  - A, the catalog: Task 1.
  - B, detection: Task 2. Its sources are uninstall entries for HKLM, WOW and every loaded hive, services, processes, tasks, Run and Startup, and portable files in user folders. The trust rule is in `New-RaHit`.
  - C, the signs:
    - accounts and access: `recent-admin`, `rdp`, `remote-assistance`, `firewall-*`;
    - lock-out tricks: `bitlocker-recent`, `legal-notice`. SYSKEY is dropped by Ruling 12, and password hints by Ruling 15;
    - fake support: `support-file`, `browser-policy`, `hosts`, `proxy`, `quick-assist`;
    - recent installs: `recent-install`.
    All of these are in Task 5.
  - D, the fixes, snapshots and per-item confirmation: Tasks 3, 4 and 6.
  - E, the customer report: Task 7.
  - F, the never-do list:
    - files are quarantined, never deleted. The tests mock `Remove-Item` to throw;
    - accounts are disabled, never deleted (the tests mock `Remove-LocalUser` to throw);
    - Kaseya is never offered (Task 3 and Task 4 tests);
    - BitLocker is status and event time only (`Get-ScamBitLockerData`);
    - there is no antivirus or firewall toggle, only single rules;
    - there is no self-reboot, only `NeedsReboot`.
  - Testing: covered by unit tests per rule, positive and negative, the E2E tests and the "After the plan" step.
- **Placeholder scan:** every step has complete code or an exact command. The unverified catalog values are named in the Rulings and in "After the plan". They are not left as TODOs in code.
- **Type consistency:**
  - Tool summary fields (`Id`, `Name`, `Trusted`, `Kinds`, `InstallDate`, `Running`, `Signer`, `Entries`, `Services`, `ProcessIds`, `PortableFiles`, `Evidence`, `Hits`) are produced in Task 2 and used unchanged in Tasks 3, 4 and 5.
  - Sign records (`Key`, `Rule`, `Category`, `Severity`, `Title`, `Evidence`, `Action`, `Target`, `ReportText`, `DoneText`) are produced in Task 5 and used in Task 6.
  - The JSON field names in `scam-scan.json`, `remote-access.json` and `scam-check.json` match the File Structure contracts and the Task 7 reader.
  - Step names match the `labor-times.json` keys (`Choose and remove remote-control programs`, `Review scam signs and undo the changes chosen`).
  - Finding keys `scam-remote-<id>` and `scam-sign-<rule>` match the fix `Triggers`.
- **House rules:**
  - no PowerShell 7 operators;
  - no variable named `$args`;
  - optional properties are read through `Get-RaProp` and `Get-PropValue`, or `PSObject.Properties[...]`;
  - external commands only through `Invoke-Tool` (`sc.exe`, uninstallers, `msiexec`);
  - every wait is bounded (`WaitMs`/`PollMs`, `TimeoutSec`);
  - Detect and Verify only read, and the snapshot items are listed before any change;
  - tests mock every PC-touching call and write only under `TestDrive`;
  - customer strings name no automation, scripts, files or run times (Task 7 test).
