# A Windows 11 Kernel Fault (BugCheck 0x139) Triggered by FPGA Device Programming: Root-Cause Analysis and Remediation of a Mixed-Generation FTDI Driver Stack

## Abstract

This report documents the investigation of an unexpected system restart occurring at the instant the **Gowin (高云) EDA Programmer** initiated a device programming operation. Analysis of kernel crash dumps and driver-store metadata established that the fault was not a power-supply or hardware failure, but a Control Flow Guard (CFG) integrity violation inside the FTDI kernel bus driver, precipitated by the coexistence of two non-consecutive generations of FTDI drivers on a single host. The remedy consisted of the surgical removal of the obsolete driver packages, the deletion of stale device instances, and the elimination of a legacy port-driver service, without modification of the FPGA logic, the vendor tool chain, or the host's memory-integrity posture. The report further documents the generalised, machine-independent remediation script that resulted from the investigation, discusses the transferable methodological findings, and situates the fault within the broader ecosystem of FPGA vendor programming tools.

---

## 1. Symptom Presentation

On a Windows 11 host, executing a "Program" (device programming) action within the **Gowin EDA Programmer** caused the workstation to terminate abruptly at the moment the target hardware interface was opened. To an observer the machine appeared to restart spontaneously; no application error dialog was raised, and no normal shutdown sequence occurred.

Three occurrences were reproduced across separate sessions, each following an identical sequence of actions:

1. Connection of the manufacturer's USB interface adapter (FTDI-based JTAG cable) to the host;
2. Invocation of the programmer's device-scan or configuration-write command;
3. Immediate loss of the desktop session.

The apparent reproducibility on every attempt distinguished this behaviour from sporadic power or thermal failure.

## 2. Initial Hypotheses and Their Elimination

Three candidate explanations were considered at the outset:

| Hypothesis | Disposition | Basis for rejection |
|---|---|---|
| Power-supply instability under programmer load | Rejected | Event records showed a non-zero bug-check code, which is inconsistent with an unplanned power loss |
| Host-side electrical or bus fault | Rejected | The failure was deterministic and confined to a single driver module |
| User-mode library incompatibility | Rejected | Replacement of the vendor application's bundled user-mode library produced no change in behaviour; the fault resides below the user-mode boundary |

The third rejection was instructive: the initial remediation attempt, which upgraded a user-mode device-access library in the programmer's installation directory, was ineffective precisely because the failing code executes in kernel mode.

## 3. Diagnostic Evidence

### 3.1 Kernel crash artefacts

Two complementary evidence sources were used, and agreement between them was required before any conclusion was drawn:

- **Minidumps** written to the system crash-dump directory, timestamped to correlate with the reported failures.
- **Windows Error Reporting (WER)** records, which supplied a human-readable fault signature.

The WER event name was of the form:

```
0x139_a_GUARD_ICALL_CHECK_FAILURE_ftdibus!FT_Create
```

`0x139` is the Windows bug-check code for `GUARD_ICALL_CHECK_FAILURE`: an indirect call was rejected because the target did not satisfy CFG validation requirements. The faulting module was identified as the FTDI kernel bus driver, with the failing routine named as `FT_Create` — the entry point responsible for instantiating a device object for an FTDI device.

### 3.2 Platform protection state

The host's memory-integrity configuration was established through the DeviceGuard registry policy key. It was found to be **enabled** and **not user-configurable** (`Enabled = 1`, `WasEnabledBy = 0`), i.e. imposed by platform default. On this configuration, CFG validation is enforced across kernel-mode image loads, and any image lacking appropriate CFG metadata, or performing an indirect call to an unguarded target, is liable to terminate the system.

### 3.3 Driver-store inventory

An enumeration of the driver store revealed **three** simultaneously installed FTDI driver packages:

| Package | DriverVer date | Version | Character |
|---|---|---|---|
| Package A | 2017-08-16 | 2.12.28 | Legacy (no CFG metadata) |
| Package B | 2017-08-16 | 2.12.28 | Legacy (port class) |
| Package C | 2024-10-28 | 2.12.36.20 | WHQL, declarative, CFG-compatible |

Corroborating evidence established that the two generations were not merely co-installed but *interoperable at the device-instance level*: the candidate-driver listings for each of the four recorded FTDI device instances contained both the current package and the legacy package, meaning that re-enumeration could legitimately bind a device to the obsolete image.

### 3.4 Inter-generation service binding

The most decisive finding was a mixed binding in the device tree. A child device instance under the FTDI bus enumerator was bound to the legacy-generation port-driver service, whose binary (version 2.12.28, dated 2017) belongs to the obsolete image, while the bus enumerator itself resolved to the current image. The corresponding current-generation port-driver service key was absent from the service registry, and the current package contains no reference to the legacy port-driver components — indicating that the two driver generations do not share a consistent interface contract.

## 4. Root-Cause Determination

The evidence supports the following causal chain:

1. A 2017-generation FTDI driver package was installed on a host whose 2024-generation package was later added, the former not being removed.
2. Device instances and service bindings were left in a state permitting the legacy image to be selected or invoked, including a port-driver child bound to the legacy service while the bus driver had been updated.
3. The legacy image lacks CFG metadata, and the Windows 11 host enforces CFG as a platform default.
4. When the programmer application opened the device, the legacy code path performed an indirect call that failed CFG validation, raising `GUARD_ICALL_CHECK_FAILURE` and terminating the kernel.
5. The user-visible manifestation was a hard restart, the crash occurring precisely at the point of device instantiation.

The observation that the failure was triggered *only* by the programming action is consistent with this account: device instantiation is the first moment at which the defective code path is executed. A superset of the faulting stack being resident in memory but dormant does not by itself produce a fault.

## 5. Remediation

The following procedure was executed under administrative privilege, with a full backup of the driver inventory, device list, and relevant registry keys taken beforehand.

1. **Removal of stale device instances.** Five FTDI device-instance nodes were deleted, including instances corresponding to disconnected hardware and the bus enumerator's port-class child node.
2. **Removal of obsolete driver packages.** The two 2017-generation packages were uninstalled from the driver store with forced removal, leaving only the current WHQL package.
3. **Removal of the legacy port-driver service.** The residual service registration was stopped and deleted, and the associated obsolete driver binaries were removed from the system driver directory.
4. **Verification.** A post-cleanup inventory confirmed that only the current package remained, that no FTDI device nodes survived, and that no legacy services persisted.

The host's memory-integrity (HVCI) configuration was **deliberately left enabled**: the fault was eliminated by correcting the driver stack rather than by weakening platform protection. A secondary option to disable memory integrity was implemented and retained as a contingency, but was not required.

### 5.1 Verification procedure

Post-remediation validation followed a deliberately staged, low-risk sequence:

1. Purely informational queries — driver bindings, service states, device inventory — which cannot trigger the fault;
2. Confirmation that newly enumerated devices bind exclusively to the current package;
3. Only then, an actual device-open operation;
4. Finally, the programming action that had previously reproduced the crash.

## 6. Scope Across FPGA Vendor Toolchains

Because the proximate trigger is the *opening of an FTDI-based USB JTAG interface* by the programming application, the fault is not specific to one vendor's logic design, device family or bitstream format. It is a property of the **host software environment combined with any programming tool that drives an FTDI adapter**.

### 6.1 Observed behaviour by vendor

| Vendor EDA / programmer | Programming interface | Observed incidence of the 0x139 fault |
|---|---|---|
| **Gowin (高云) EDA Programmer** | FTDI-based USB JTAG adapter | **Reproduced deterministically** — the origin of this investigation |
| **Pango (紫光同芯) EDA** | FTDI-based USB JTAG adapter | **Same fault signature observed**; the trigger mechanism is identical and the same remedy applies |
| **Xilinx (AMD) Vivado / Hardware Manager** | FTDI-based platform cable | **Rarely encountered in practice** — see §6.2 |

The Gowin and Pango tools both ship or commonly co-exist with older-generation FTDI driver payloads on the host, which is what exposes the latent driver-stack inconsistency. The Xilinx flow is notably less exposed.

### 6.2 Why the Xilinx flow is rarely affected

The divergence is not attributable to the FPGA device, the bitstream, or to any property of the Xilinx tool chain's programming logic. It follows from the **host-side driver provisioning history** that each vendor's installer and documentation establish:

- Vendor packages that install their own copy of an FTDI driver (or instruct the user to install a bundled, dated driver) will, over the lifetime of a workstation, tend to accumulate **multiple generations** of FTDI packages. This is precisely the condition under which the legacy, pre-CFG image becomes selectable.
- Xilinx's typical host configuration leaves the **current WHQL FTDI package** as the effective and only functional driver for the platform cable, either because the installation path does not deposit a legacy image or because subsequent driver updates supersede it rather than coexist with it.
- Additionally, where a legacy image is present, Xilinx-supported host configurations commonly pair the cable with a driver path that does not traverse the legacy port-driver service binding identified in §3.4, so the mixed-generation code path is never entered.

The conclusion to be drawn is that the fault is a **host driver-stack hygiene issue**, not an FPGA-vendor defect. It should therefore be expected to appear with any programming tool that drives an FTDI adapter on a host with a mixed-generation FTDI driver installation — a category that includes, but is not limited to, the Gowin and Pango flows — and to be comparatively rare where the host's FTDI driver installation has remained singular and current, as is more often the case with the Xilinx flow.

### 6.3 Practical implication

Because the remediation is entirely driver-stack-level and vendor-neutral, the procedure in §5 transfers to any FTDI-based programming tool. Conversely, any FPGA programming tool that ships an FTDI-based adapter should be regarded as a potential trigger of this fault on hosts whose FTDI driver history is not clean, and the accompanying script should be considered part of the standard preparation for any such host.

---

## 7. Methodological Observations

Several findings of general applicability arose during the investigation.

- **Kernel-mode failures must not be remediated at the user-mode boundary.** The first corrective attempt upgraded a user-mode library and produced no effect, because the faulting code executes in kernel mode. Establishing the privilege boundary of the failing module was the decisive step.
- **Locale-independent inventory techniques are preferable to command-line output parsing.** The driver's enumeration output is localised; parsing it for named fields failed under a non-English installation. Reading the INF driver's version and class attributes directly from the driver-store directory is language-independent and was adopted.
- **Device enumeration APIs report only present devices.** Stale instances belonging to disconnected hardware remain in the registry and are precisely the entries that can re-bind to obsolete drivers. The registry device tree must be traversed to obtain the complete set.
- **Driver-store identifiers are recycled.** Package indices are reassigned after removal, so an identifier observed before cleanup cannot be assumed to denote the same package afterwards. Classification must be based on package content and attributes, not on identifier or file name.
- **Package age is a reliable proxy for CFG compatibility.** Current-generation vendor driver packages are WHQL-signed and declarative, and therefore CFG-instrumented; packages predating this transition are not. A date threshold provides a serviceable heuristic across heterogeneous hosts.

## 8. Generalised Remediation Artefact

The remediation was subsequently repackaged as a host-independent script pair:

- **Launcher**: resolves all paths relative to its own directory, requests elevation through a self-relaunch, and forwards optional arguments. Privilege detection uses a filesystem-filter-manager query rather than a service-dependent network check, which fails on hosts where the corresponding service is disabled by policy.
- **Remediation script**: derives its working directories from its own location, accepts overridable parameters for the log destination, the set of device identifiers to clean, and the driver-version threshold for classifying a package as obsolete, and parses driver metadata from the INF files rather than from localised console output.

The package was validated for syntactic correctness, for absence of machine-specific absolute paths, for pure ASCII content so that it survives transfer between hosts with differing code pages, and by a non-elevated execution confirming correct path resolution and graceful abort.

## 9. Conclusion

A spontaneous-restart symptom encountered during FPGA device programming with the Gowin EDA Programmer was attributed, with converging evidence from kernel crash artefacts, platform protection configuration, and driver-store forensics, to a Control Flow Guard violation in a legacy-generation FTDI kernel driver that coexisted with a current-generation driver on the same host. The condition was remedied entirely at the driver-stack level, with no change to the FPGA logic, the vendor tool chain, or the host security posture. The accompanying generalised script allows the same corrective procedure to be applied, without modification, to any host exhibiting the same driver-stack inconsistency. As §6 establishes, the fault is not specific to one FPGA vendor: the same signature arises with other vendor EDAs that drive FTDI-based JTAG adapters on a host with a mixed-generation FTDI driver installation, whereas Xilinx-based flows are rarely exposed because their typical host driver history leaves a single current-generation package in place.
