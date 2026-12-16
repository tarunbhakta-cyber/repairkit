# Diagnostic Method

The goal is to separate hardware failure from software failure using converging evidence.

## Evidence Tiers

Strong evidence:

- Crash dumps with consistent failing module or bugcheck pattern
- SMART/media errors, bad sectors, unsafe shutdown counters, or disk controller resets
- WHEA hardware errors
- Memory diagnostic failures
- Reproducible failure under hardware stress test
- BIOS/UEFI hardware diagnostics failure

Medium evidence:

- Repeated Event Viewer errors from the same provider
- Reliability Monitor crash history
- Driver install or Windows update immediately before symptom start
- Device Manager problem codes
- Thermal shutdown records or fan/temperature symptoms

Weak evidence:

- One-off event log errors
- Generic application crashes
- Slow performance without storage, memory, CPU, or malware signals
- Customer recollection without supporting timestamps

## Hardware Patterns

Storage likely:

- Event IDs 7, 51, 55, 129, 153, 157, 161
- Providers: Disk, Ntfs, stornvme, storahci, iaStorAC, volmgr
- SMART warnings, reallocated/pending sectors, high wear, low spare
- Freezes during file copy, boot loops, missing boot device

RAM likely:

- Bugchecks such as MEMORY_MANAGEMENT, IRQL_NOT_LESS_OR_EQUAL, PAGE_FAULT_IN_NONPAGED_AREA
- Random crashes across unrelated apps and drivers
- Failed memory diagnostics
- Instability changes when DIMMs or slots are moved

CPU/motherboard likely:

- WHEA cache hierarchy, internal parity, bus/interconnect errors
- Random shutdowns under CPU load
- Failure persists across known-good RAM/storage/OS

GPU/display likely:

- Display driver resets
- VIDEO_TDR_FAILURE or GPU driver bugchecks
- Artifacts, black screen under GPU load, external display differences

Thermal/power likely:

- Kernel-Power 41 plus thermal symptoms
- Shutdown under load
- Battery/charger faults
- Swollen battery, failing fan, dust blockage

## Software Patterns

Driver/software likely:

- Failures begin after a driver, BIOS utility, antivirus, VPN, backup agent, or Windows update
- Crash dumps name the same third-party driver repeatedly
- Hardware health is clean
- Safe Mode is stable

OS corruption likely:

- DISM/SFC reports corruption
- Windows Update failures
- Servicing stack or component store errors

Malware/unwanted software likely:

- Browser hijacks, unknown startup entries, suspicious services, disabled security tools
- Network proxy/DNS changes
- High resource use from unknown executables

## Remote Repair Decision

Remote repair is reasonable when:

- Storage health is acceptable
- No strong WHEA/RAM/power/thermal evidence exists
- The machine is stable enough to remain connected
- A restore point or backup exists

Bench repair is safer when:

- Disk health is questionable
- RAM, motherboard, thermal, or power failure is likely
- The customer needs data recovery
- The computer crashes during normal remote work

