# Repair Diagnostics System

A repeatable, read-only workflow for diagnosing customer Windows PCs. It collects the evidence, scores the likely cause and produces a report the tech can act on.

## Quick Start (techs)

1. Copy this whole folder to a USB stick (or the customer's Desktop).
2. On the customer's PC, double-click **`Run-RepairDiagnostics.cmd`** and click **Yes** on the admin prompt.
3. Answer the intake questions (press Enter to skip any).
4. Choose **F** (Full, 15-30 min, most accurate) or **Q** (Quick, 3-6 min).
5. When it finishes, the report opens in the browser automatically.

Results are saved in `diagnostic-output` next to the script (on the USB stick). If that folder is read-only, they go to `Desktop\RepairDiagnostics`.

Each run produces:

| File | What it is |
| --- | --- |
| `RepairDiag-PC-DATE.analysis.html` | The report. Open this. |
| `RepairDiag-PC-DATE.analysis.md` | Same report as text, for tickets/notes |
| `RepairDiag-PC-DATE.zip` | Full evidence package. Keep it with the ticket |

Nothing on the customer's PC is changed. The Full scan runs SFC, DISM and chkdsk in **report-only** mode.

> Mapped network drives are not visible after the admin prompt. Run from a USB stick or local folder, not a mapped drive.

## Reading the Report

- **Red "BACK UP DATA NOW" banner**: the drive shows failure signs. Back up before doing anything else, and do not run repairs that write heavily to the disk.
- **Yellow "BENCH TEST" banner**: there are hardware fault indicators (fatal WHEA errors, failed memory test, reported spill or drop). Don't attempt remote repair.
- **Most likely cause / Share of evidence**: the cause with the most weighted evidence and its share of all evidence found. This is a relative weighting, not a guarantee.
- **Confidence**
  - High: one cause clearly dominates with strong evidence.
  - Medium: a clear leader, but the evidence is moderate.
  - Low: weak or mixed evidence. Reproduce the problem and run again right after it happens.
- **Recommended next steps**: concrete tests and fixes for the top cause and any other cause above 20%.
- **Evidence for**: each finding with its points. Repeated events are grouped, for example "x12, first to last date".
- **Checked and clean**: things that were checked and are fine. Use these to rule causes out.
- **Notes**: limits of this run, such as collected without admin rights or health checks not run.

## Shop Workflow

1. Intake symptoms. The launcher asks the key questions; `templates/intake-form.md` has the full list.
2. Run `Run-RepairDiagnostics.cmd` (Full scan when time allows).
3. If the PC is too unstable to finish, boot Safe Mode with Networking and run it there.
4. Follow the report: back up first if flagged, bench test if flagged, otherwise follow the next steps.
5. After the repair, run it again and confirm the evidence is gone.

Remote sessions (RDP, Quick Assist, RustDesk, ScreenConnect, AnyDesk) are for after the report shows a software problem. Failing disks, bad RAM, overheating and unstable power make remote repair risky.

## Sending for a Second Opinion

Send the `.zip` and the `.analysis.md` (to Codex or another reviewer), plus anything the intake didn't capture:

- Desktop/laptop model and approximate age
- Exact error text or stop code seen on screen
- What was already tried

## Advanced / Command Line

Open PowerShell **as Administrator** in this folder:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass

# Guided run without questions (e.g. scripted)
.\Start-RepairDiagnostics.ps1 -Full -NoPrompt -Ticket 1042 -Symptom "Random restarts while gaming"

# Collector only
.\engine\Collect-RepairDiagnostics.ps1 -RunHealthChecks            # full
.\engine\Collect-RepairDiagnostics.ps1 -IncludeDumps:$false        # skip copying crash dumps
.\engine\Collect-RepairDiagnostics.ps1 -DaysBack 60                # look further back

# Analyze an existing package (ZIP or extracted folder)
.\engine\Analyze-RepairDiagnostics.ps1 -Path .\diagnostic-output\RepairDiag-PC-DATE.zip -Open
```

Both scripts run on Windows PowerShell 5.1 (built into Windows 10/11) and PowerShell 7. They do not use `wmic`, which is removed from current Windows 11 builds.

## How the Scoring Works

Each finding adds points to one or more causes:

- Storage hardware
- RAM
- CPU or motherboard
- GPU or display
- Thermal or power
- Driver or software
- OS corruption
- Malware or unwanted software

Rules that keep the result accurate:

- **Only warnings and errors count.** Routine informational events are ignored.
- **Repeats are grouped.** 1 event = 1x, 2 = 1.5x, 4 = 2x, 16 or more = 3x (the cap). A log flooded with one error can't drown out everything else.
- **Old events count less.** Events last seen more than 14 days before collection are weighted at 60%.
- **Blue screens are decoded.** Event 1001 stop codes, such as `0x1A` = MEMORY_MANAGEMENT, are mapped to RAM, GPU, storage or driver causes. Several *different* stop codes point to unstable hardware. The *same* code repeating points to one driver.
- **Unexpected shutdowns are classified.** Kernel-Power 41 is split into after a blue screen, power button held during a hang, or true power loss (PSU, charger, battery, heat).
- **Crash patterns.** Crashes concentrated in one module point to that software. Crashes spread across many unrelated programs point to RAM or CPU instability.
- **Evidence against.** A passed Windows Memory Diagnostic lowers the RAM score. Healthy SMART, a clean SFC/DISM and no WHEA errors are listed as ruled out.
- **External USB disks** are not blamed for the PC's problems.
- **Confidence needs strong evidence.** Many small, common errors that appear on most healthy PCs never produce High or Medium confidence.

See `docs/diagnostic-method.md` for the evidence tiers behind the weights.

## RepairKit (repair) - preview

`RepairKit.cmd` runs a scan, shows recommended fixes for approval, applies them with a restore point and automatic rollback, and writes a customer report to the signed-in user's Downloads folder (`PC Service Report - <date>.html`).

- List fixes: `.\RepairKit-Console.ps1 -ListFixes`
- Fix one thing without a scan: `.\RepairKit-Console.ps1 -Scan None -Fix Print.Spooler`
- Labor times on the customer report come from `labor-times.json` (edit to match your shop's rates).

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
- **Stick safety:** a writable FAT stick has no file permissions, so recreate a stick that was used on an infected PC with `launcher\New-RepairKitStick.ps1`; the signed-release checks protect downloads, not files already on the stick.

### Tool cache

RepairKit downloads outside tools (Defender definitions and the LSUClient module for Lenovo updates now; Dell, HP and winget parts as their fixes arrive) into `cache\` on the stick. A tool is used only if it is signed by its maker (or matches a pinned hash) and came only from that maker's servers. Run `RepairKit.cmd -RefreshCache` while online to fill the cache for offline jobs. Offline, cached tools are used if they still verify; otherwise the fix says the tool is not available offline. Fixes run tools from a verified copy in the session folder.

### Publishing (publisher's PC only)

1. Once: `dev\New-SigningKey.ps1 -BackupPath <offline place>\repairkit-signing.backup`, then commit `launcher\release-key.xml`. Keep the backup and its passphrase offline; `-Restore` re-imports them on a new PC.
2. Once before the repository goes public: `dev\Test-PublicReady.ps1` must pass. It also reads `dev\public-ready-allow.txt`; list only fake sample lines there, each reviewed (whole-line matches only).
3. Each release: bump `VERSION`, commit, push, then `dev\Publish-Release.ps1 -Owner <owner> -Repo <repo>`.
