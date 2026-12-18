# RepairKit: Remote-Access and Scam Check

Date: 2026-12-18
Status: Design approved in conversation 2026-12-18.
Extends: `2026-12-16-repairkit-design.md` (base spec) and `2026-12-17-repairkit-updates-and-newpc-design.md`. Where they differ, this spec wins for this feature.
Build order: after Plan 4b, before Plan 5 (`Vendor.Updates`).

## Goal

Many customers bring in a PC after a "tech support" scam call: someone claiming to be Microsoft (or another company) talked them into installing remote-control software. RepairKit must:

1. Find remote-control software and other scam leftovers on the PC in front of the technician.
2. Tell the technician clearly, with evidence, before any fix is chosen.
3. Offer to remove each remote tool, one at a time, with the technician deciding.
4. Put a plain-language warning on the customer report.

## Decisions made

| Topic | Decision |
| --- | --- |
| Shop's own tools | Kaseya only. Kaseya is trusted and never flagged. Every other remote-control tool is flagged. |
| Removal | Ask per tool. Installed tools are stopped, then uninstalled silently with their own uninstaller. Portable copies are moved to a quarantine folder, never deleted. Nothing is removed under `-Yes` (unattended). |
| Customer report | Plain scam warning (wording in section E). |
| Anomaly scope | Accounts and access; lock-out tricks; fake-support traces; recent unsigned or unknown installs. |
| Where it runs | Live on the PC, at session start (not from the evidence package alone). |

## A. Remote-tool catalog

- `engine\remote-tools.json` ships in the signed release, so it cannot be tampered with on the stick.
- One entry per tool:
  - `id`;
  - display-name patterns (uninstall entries);
  - publisher / Authenticode signer patterns;
  - service names;
  - process names;
  - usual file names (for portable copies);
  - `trusted` (true only for Kaseya).
- Tools covered at minimum:
  - AnyDesk, TeamViewer (incl. QuickSupport), UltraViewer, ConnectWise ScreenConnect, Supremo, RustDesk;
  - LogMeIn (and LogMeIn Rescue), GoTo Resolve / GoToAssist, Splashtop (incl. SOS);
  - AeroAdmin, Ammyy Admin, RemotePC, Zoho Assist, DWService, HopToDesk, Iperius Remote, ISL Light, NinjaOne/other RMM remote agents;
  - Atera, Action1, Chrome Remote Desktop, RealVNC, TightVNC, UltraVNC, TigerVNC, Remote Utilities, NetSupport Manager/School (a common RAT), Radmin.
- Quick Assist (built into Windows) is not a removable tool. It is reported only when there is evidence of recent use.
- Exact identifiers (service, process and signer names) are researched and cited in the implementation plan.

## B. Detection (read-only)

A new engine module scans the live PC. Each hit carries evidence:
- the tool id;
- what matched;
- the path;
- the install date, if known;
- whether it is running now;
- the signer;
- the kind: `Installed`, `Service` or `Portable`.

Sources:
- uninstall entries (HKLM, WOW6432Node, and every loaded user hive's HKCU);
- services;
- running processes (path and signer);
- scheduled tasks;
- startup entries;
- executables in each user's Downloads, Desktop and `AppData\Local\Temp`, plus their direct subfolders.

A renamed copy is caught by signer and version-info product name, not only by file name.

Trusted matches (Kaseya) are listed as "shop tool" for the technician and never offered for removal.

## C. Other scam signs (read-only, evidence for the technician)

1. **Accounts and access:**
   - local Administrators members created in the last 30 days;
   - Remote Desktop enabled (`fDenyTSConnections = 0`) and Remote Assistance enabled (`fAllowToGetHelp = 1`);
   - inbound firewall rules allowing common remote-control ports or programs from the catalog.
2. **Lock-out tricks:**
   - SYSKEY / startup-password indicators where detectable;
   - BitLocker protection turned on in the last 30 days (status and the event time only; keys are never read);
   - sign-in legal notice text or password hints that contain a phone number.
3. **Fake-support traces:**
   - `.url`/`.lnk`/`.txt`/`.html` files on Desktop or in Downloads whose name or content contains "support", "helpdesk", "Microsoft" or "Windows" together with a phone number;
   - browser start pages or search defaults and policy-forced extensions pointing to unknown "support" sites (reuse the existing browser-policy evidence);
   - hosts-file entries redirecting Microsoft, bank or antivirus domains;
   - a manual proxy or PAC URL.
4. **Recent installs:** programs, services and scheduled tasks created in the last 30 days that are unsigned or signed by a publisher not on a short known-good list (Microsoft, the PC maker, major browsers).

None of these is proof of a scam on its own. The console shows them as "check this", with evidence.

## D. Fixes and console

- **Session start.** After diagnostics, the console shows a red banner whenever the scan found a non-trusted remote tool or any section C sign:
  - "POSSIBLE SCAM / REMOTE ACCESS";
  - the list with evidence;
  - the two fixes below, recommended.
- **`Security.RemoteAccess`:** one Confirm per tool, naming the tool, the kind, the install date and whether it is running.
  - Approved, installed:
    1. Stop its services and processes (bounded waits).
    2. Run its own uninstaller silently (QuietUninstallString or the documented silent switch from the catalog).
    3. Confirm it is gone.
  - Approved, portable: stop the process, then move the file to `<session>\quarantine\` with a manifest.
  - Verify: every approved tool is no longer present or running. Declined tools are listed as kept.
  - Snapshots cover services. Uninstalls cannot be rolled back; the Confirm text says so.
- **`Security.ScamCheck`:** lists the section C findings. Each offers only safe, specific actions, each confirmed on its own:
  - disable (never delete) a recently created local admin account;
  - turn off Remote Desktop / Remote Assistance;
  - remove a scam proxy setting or hosts-file entry (snapshotted);
  - quarantine a fake-support shortcut or file.

  Boot-password and BitLocker findings are report only, with next steps for the technician. Keys are never read, exported or changed.
- Under `-Yes`, every action in both fixes is declined, and the findings still appear on both reports.

## E. Customer report

When a non-trusted remote tool was found, a section "Remote access check" appears:

- Each tool found: "Removed" or "Kept at your request".
- Warning text:
  > "If you did not install this program yourself, someone may have been able to access this computer. Microsoft and other companies never call you uninvited to fix your computer. Change your passwords (email and banking first) from a safe device, and contact your bank if you shared payment details or allowed a payment."

Section C items that were acted on appear in plain words ("Turned off Remote Desktop", "Removed a redirect to a fake support website"). Report-only items appear under recommendations.

The base report rules apply: no mention of automation or run times; labor lines from `labor-times.json`.

## F. Never-do (unchanged, restated for this feature)

- Never delete user files: portable tools and fake-support files are moved to quarantine.
- Never delete user accounts: they are disabled, and only when ticked.
- Never uninstall software the technician did not tick individually. Kaseya is never offered.
- Never read, export or change BitLocker keys.
- Never disable antivirus or the firewall. The kit only removes specific firewall rules that a flagged tool added, and only when ticked.

## G. Testing

- **Unit tests (Pester 5, mocked):**
  - catalog validation;
  - each detection source with fake uninstall entries, services, processes, signatures and files;
  - renamed-binary detection by signer;
  - Kaseya trusted;
  - each section C rule (positive and negative);
  - fix flows under `Invoke-Fix`: approve, decline, `-Yes`, and a failing uninstaller;
  - customer report wording.
- **Real-PC check (approved by the shop owner):** install AnyDesk and one portable remote tool on a test PC, run the kit, remove both.
