[README.md](https://github.com/user-attachments/files/36920881/README.md)
# FTDI Driver Stack Remediation Scripts

Portable, machine-independent scripts for diagnosing and fixing the Windows 11
kernel fault that occurs when an FPGA vendor programmer application opens a
USB JTAG interface.

## The problem

Clicking **Program** (or any device-scan / configuration-write action) in a
vendor FPGA programmer application causes the workstation to blue-screen
immediately:

```
BugCheck 0x139  GUARD_ICALL_CHECK_FAILURE
Faulting module: ftdibus!FT_Create
```

To an observer the machine looks like it spontaneously rebooted.

We can find people online who have encountered the same issue: https://mp.weixin.qq.com/s/9eYW2hdKuUkVOd922Y9H4w

## The cause

* HVCI (Memory Integrity / Core Isolation) is enforced on Windows 11, so CFG
  validation applies to kernel images.
* Two non-consecutive generations of FTDI driver are installed side by side on
  the host. The legacy package predates CFG instrumentation and carries no CFG
  metadata.
* Stale device instances still list the legacy package as an applicable driver,
  and the bus driver's child node may remain bound to a legacy port-driver
  service.
* When the programmer opens the USB interface, the mixed legacy stack performs
  an indirect call that CFG rejects, terminating the kernel.

The fault therefore occurs exactly at device instantiation, which is why it is
triggered by the programming action and by nothing else.

## Files

| File | Purpose |
|---|---|
| `run_ftdi_fix.bat` | Launcher. Double-click it and accept the UAC prompt. |
| `fix_ftdi_driver_stack.ps1` | Remediation script (backs up, cleans, verifies). |
| `remote_jtag_forward.py` | Optional helper: forwards a vendor JTAG server port so the cable can stay on another machine. Requires no administrator rights. |

All paths are resolved relative to the script directory, so the folder can be
copied to any machine and run as-is. Every script is pure ASCII so that it
survives transfer between hosts with differing code pages.

## Usage

```
run_ftdi_fix.bat
```

Optional parameters of `fix_ftdi_driver_stack.ps1`:

| Parameter | Meaning | Default |
|---|---|---|
| `-LogRoot <dir>` | Where logs and backups are written | `<script dir>\ftdi_logs` |
| `-UsbIds <list>` | Comma-separated `VID&PID` patterns to clean | all `VID_0403` FTDI devices |
| `-LegacyBeforeYear <n>` | Packages whose `DriverVer` year is older than this are treated as legacy | `2024` |
| `-DisableHVCI` | Fallback: turn off memory integrity (requires a reboot) | off |

## What the script does

1. Backs up the driver-package list, device list and relevant registry keys.
2. Removes stale (ghost) FTDI device nodes, including the bus enumerator's
   port-class child node.
3. Deletes legacy-generation FTDI driver packages, leaving the current WHQL
   package.
4. Removes leftover legacy port-driver services and binaries.
5. Verifies the resulting state and writes a log.

The host's memory-integrity posture is deliberately left untouched: the fault
is eliminated by correcting the driver stack rather than by weakening platform
protection. Disable it only as a last resort.

## After running

1. Unplug and replug the USB JTAG cable.
2. Confirm the device binds exclusively to the current package:
   ```
   pnputil /enum-devices /instanceid "USB\VID_0403&PID_<pid>\<serial>" /drivers
   ```
3. Retry the programming operation.

## Notes

* Administrator rights are required.
* The driver enumeration output is localised; the script therefore parses the
  INF files directly, which is language independent.
* Device enumeration APIs report only *present* devices. Stale instances are
  read from the registry device tree instead.
* Driver-store package indices are recycled after removal, so packages are
  classified by content and attributes, never by index or file name.

See `../bsod_0x139_ftdi_incident_report.md` for the full root-cause analysis.
