# FTDI Driver Stack Remediation Scripts

Portable, machine-independent scripts for diagnosing and fixing Windows BSODs  
caused by a mismatched FTDI driver stack after connecting an FT232H-based FPGA  
download cable (`VID_0403&PID_6014`).

## Symptoms and search keywords

- Plugging in an FT232H-based FPGA download cable (Gowin, Pango, Xilinx, or  
  third-party) and opening the vendor programmer triggers a Windows blue screen.
- The crash also occurs **without opening the programmer at all** -- even after  
  uninstalling Gowin Programmer, simply viewing the downloader's details or  
  Properties in **Windows Device Manager** triggers a BSOD.
- A USB bus analyzer shows **no IN / OUT / SETUP packets** before the crash:  
  the host never issues a request, so this is not a firmware or USB protocol  
  defect.
- Reproducible on a freshly installed Windows system after Windows Update;  
  third-party FT232H cables and industrial USB-to-serial devices are affected  
  as well.
- Typical failure: `BugCheck 0x139 GUARD_ICALL_CHECK_FAILURE` in  
  `ftdibus!FT_Create`. The BSOD is brief, so to an observer it can look like a  
  spontaneous reboot.
- Root cause: Windows Update upgrades only **USB Serial Converter** to  
  `2.12.36.20`, while **USB Serial Port** on the same physical device stays at  
  `2.12.28.0`.

## The problem

Connecting an FT232H download cable and opening a vendor FPGA programmer -- or  
merely opening the device's **Properties** in Windows Device Manager -- causes  
the workstation to blue-screen immediately:

```text
BugCheck 0x139  GUARD_ICALL_CHECK_FAILURE
Faulting module: ftdibus!FT_Create
```

To an observer the machine looks like it spontaneously rebooted.

## The cause

- HVCI (Memory Integrity / Core Isolation) is enforced on Windows 11, so CFG  
  validation applies to kernel images.
- Two non-consecutive generations of FTDI driver are installed side by side on  
  the host. The legacy package predates CFG instrumentation and carries no CFG  
  metadata.
- Windows Update upgrades only the **USB Serial Converter** driver  
  (`ftdibus.inf`, e.g. `2.12.36.20`) while leaving **USB Serial Port** at an  
  older version (e.g. `2.12.28.0`). One physical device thus exposes two  
  driver components from different generations.
- Stale device instances still list the legacy package as an applicable driver,  
  and the bus driver's child node may remain bound to a legacy port-driver  
  service.
- When the programmer or Device Manager opens the USB interface, the mixed  
  legacy stack performs an indirect call that CFG rejects, terminating the  
  kernel.

The fault therefore occurs as soon as the mixed driver stack is instantiated,  
whether by opening the vendor programmer or by inspecting the device in Device  
Manager. Reinstalling the complete official FTDI driver package so both  
components share the same version resolves the crash.

## Files

| File                              | Purpose                                                                                                                         |
| --------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `tools/run_ftdi_fix.bat`          | Launcher. Double-click it and accept the UAC prompt.                                                                            |
| `tools/fix_ftdi_driver_stack.ps1` | Remediation script (backs up, cleans, verifies).                                                                                |
| `tools/remote_jtag_forward.py`    | Optional helper: forwards a vendor JTAG server port so the cable can stay on another machine. Requires no administrator rights. |

All paths are resolved relative to the script directory, so the folder can be  
copied to any machine and run as-is. Every script is pure ASCII so that it  
survives transfer between hosts with differing code pages.

## Usage

From the repository root, run:

```bat
tools\run_ftdi_fix.bat
```

Or open `tools/` and double-click `run_ftdi_fix.bat`.

Optional parameters of `tools/fix_ftdi_driver_stack.ps1`:

| Parameter               | Meaning                                                                  | Default                     |
| ----------------------- | ------------------------------------------------------------------------ | --------------------------- |
| `-LogRoot <dir>`        | Where logs and backups are written                                       | `<script dir>\ftdi_logs`    |
| `-UsbIds <list>`        | Comma-separated `VID&PID` patterns to clean                              | all `VID_0403` FTDI devices |
| `-LegacyBeforeYear <n>` | Packages whose `DriverVer` year is older than this are treated as legacy | `2024`                      |
| `-DisableHVCI`          | Fallback: turn off memory integrity (requires a reboot)                  | off                         |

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

1. Unplug and replug the USB download cable.
2. Confirm the device binds exclusively to the current package:
   ```text
   pnputil /enum-devices /instanceid "USB\VID_0403&PID_<pid>\<serial>" /drivers
   ```
3. Verify that **USB Serial Converter** and **USB Serial Port** report matching  
   driver versions in Device Manager, then retry the programming operation.

## Notes

- Administrator rights are required.
- The driver enumeration output is localised; the script therefore parses the  
  INF files directly, which is language independent.
- Device enumeration APIs report only *present* devices. Stale instances are  
  read from the registry device tree instead.
- Driver-store package indices are recycled after removal, so packages are  
  classified by content and attributes, never by index or file name.

## References

- Full root-cause analysis: [tools/bsod\_0x139\_ftdi\_incident\_report.md](tools/bsod_0x139_ftdi_incident_report.md)
- Original FT232H / Gowin / Pango BSOD investigation and driver-version analysis:  
  <https://mp.weixin.qq.com/s/9eYW2hdKuUkVOd922Y9H4w>
