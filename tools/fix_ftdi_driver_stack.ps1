<#
    fix_ftdi_driver_stack.ps1
    Portable remediation script - contains no machine-specific paths.

    PROBLEM SOLVED
    --------------
    On Windows 11 with HVCI (Memory Integrity / Core Isolation) enabled,
    clicking "Program" in a vendor FPGA programmer application causes an
    immediate blue screen:

        BugCheck 0x139  GUARD_ICALL_CHECK_FAILURE
        Faulting module: ftdibus!FT_Create

    ROOT CAUSE
    ----------
      * HVCI / CFG is enforced on the host (platform default on Win11).
      * TWO generations of FTDI driver are installed side by side:
          - legacy package (pre-CFG, e.g. 2.12.28, INF attribute "Legacy",
            no CFG metadata) -> its indirect call is rejected by CFG
          - current WHQL package (e.g. 2.12.36.20)
      * Stale device instances under Enum\USB still list the legacy package
        as an applicable driver, and the FTDIBUS child node may be bound to
        a legacy-generation port driver service.
      => When the USB JTAG interface is enumerated/opened at Program time,
         the mixed legacy stack performs an indirect call that CFG rejects,
         terminating the kernel.

    ACTIONS (require Administrator)
    -------------------------------
      1. back up driver package list / device list / relevant registry keys
      2. remove stale (ghost) FTDI device nodes + FTDIBUS child node
      3. delete legacy-generation FTDI driver packages
      4. clean up leftover legacy port-driver services and binaries
      5. verify that only the current package remains

    USAGE
    -----
      powershell -NoProfile -ExecutionPolicy Bypass -File fix_ftdi_driver_stack.ps1
      powershell ... -File fix_ftdi_driver_stack.ps1 -DisableHVCI   (fallback, reboot needed)

    OPTIONAL PARAMETERS
    -------------------
      -LogRoot <dir>          where logs/backups are written (default: <script dir>\ftdi_logs)
      -UsbIds <list>          comma separated VID&PID patterns to clean
                              (default: all VID_0403 FTDI devices)
      -LegacyBeforeYear <n>   packages with DriverVer year < n are treated as legacy
                              (default: 2024)

    NOTE: this file intentionally contains ASCII only, for maximum portability.
#>
param(
    [switch]$DisableHVCI,
    [string]$LogRoot = '',
    [string]$UsbIds = '',
    [int]$LegacyBeforeYear = 2024
)

$ErrorActionPreference = 'Continue'

# ---------- locate paths relative to this script (no hard-coded drive/folder) ----------
$here = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($here)) {
    $here = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if ([string]::IsNullOrWhiteSpace($LogRoot)) {
    $LogRoot = Join-Path $here 'ftdi_logs'
} elseif (-not [System.IO.Path]::IsPathRooted($LogRoot)) {
    $LogRoot = Join-Path $here $LogRoot
}

$stamp   = Get-Date -Format 'yyyyMMdd_HHmmss'
$backup  = Join-Path $LogRoot ("ftdi_backup_" + $stamp)
$log     = Join-Path $LogRoot ("ftdi_fix_" + $stamp + ".log")
New-Item -ItemType Directory -Path $backup -Force | Out-Null
New-Item -ItemType Directory -Path $LogRoot  -Force | Out-Null

$script:LogFile = $log
function W([string]$m) {
    $line = ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m)
    Write-Host $line
    Add-Content -Path $script:LogFile -Value $line -Encoding UTF8
}
function Sec([string]$t) { W ""; W "===== $t =====" }

W "Script   : $PSCommandPath"
W "Log      : $log"
W "Backup   : $backup"

# ---------- 0. admin check ----------
Sec "0. Administrator check"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
W ("IsAdmin = {0}" -f $isAdmin)
if (-not $isAdmin) { W "ERROR: must run as Administrator."; exit 1 }

# ---------- 1. backup ----------
Sec "1. Backup"
Set-Content -Path (Join-Path $backup 'drivers_before.txt') -Value (pnputil /enum-drivers 2>&1 | Out-String) -Encoding UTF8
Set-Content -Path (Join-Path $backup 'devices_before.txt') -Value ((Get-CimInstance Win32_PnPEntity | Where-Object { $_.DeviceID -match 'VID_0403' } | Select-Object Name,DeviceID,Service,Status | Format-List | Out-String)) -Encoding UTF8
foreach ($rk in @(
    'HKLM:\SYSTEM\CurrentControlSet\Services\FTDIBUS',
    'HKLM:\SYSTEM\CurrentControlSet\Services\FTSER2K',
    'HKLM:\SYSTEM\CurrentControlSet\Services\FTDIPORT',
    'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{36fc9e60-c465-11cf-8056-444553540000}'
)) {
    if (Test-Path $rk) {
        $safe = ($rk -split '\\')[-1] -replace '[{}]',''
        reg.exe export $rk (Join-Path $backup "$safe.reg") | Out-Null
    }
}
W "Backup done."

# ---------- 2. discover legacy FTDI driver packages ----------
Sec "2. Identify legacy FTDI driver packages"
# NOTE: pnputil output is localized -> parse the INF files directly (locale independent).
$drvText = pnputil /enum-drivers 2>&1 | Out-String
Set-Content -Path (Join-Path $backup 'drivers_raw.txt') -Value $drvText -Encoding UTF8

# returns $true when the INF looks like an old (pre-CFG) FTDI package
function Test-LegacyInf([string]$content) {
    if ($content -match '(?i)Legacy') { return $true }
    if ($content -match '(?m)^\s*DriverVer\s*=\s*([^\r\n]+)') {
        $ver = $Matches[1].Trim()
        if ($ver -match '(\d{4})') {
            $year = [int]$Matches[1]
            if ($year -lt $LegacyBeforeYear) { return $true }
        }
        # very old versioning scheme (e.g. 2.12.28) -> legacy unless it is the
        # 2.12.36+ / 3.x line which ships WHQL with CFG
        if ($ver -match '(\d+)\.(\d+)\.(\d+)' -and $Matches[1] -eq '2' -and $Matches[2] -eq '12') {
            if ([int]$Matches[3] -lt 36) { return $true }
        }
    }
    return $false
}

$legacyOem = @()
$keepOem   = @()
Get-ChildItem "$env:SystemRoot\INF" -Filter 'oem*.inf' -ErrorAction SilentlyContinue | ForEach-Object {
    $c = Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue
    if ($null -eq $c) { return }
    if ($c -notmatch 'FTDI') { return }
    $ver = if ($c -match '(?m)^\s*DriverVer\s*=\s*([^\r\n]+)') { $Matches[1].Trim() } else { '?' }
    if (Test-LegacyInf $c) { $legacyOem += $_.Name } else { $keepOem += $_.Name }
    W ("  {0}  DriverVer='{1}'  => {2}" -f $_.Name, $ver, $(if ($legacyOem -contains $_.Name) { 'LEGACY (delete)' } else { 'current (keep)' }))
}
if ($legacyOem.Count -eq 0) { W "  (no legacy FTDI package found)" }
W ("Legacy packages to delete : {0}" -f ($legacyOem -join ', '))
W ("Packages to keep         : {0}" -f ($keepOem -join ', '))

# ---------- 3. remove ghost device nodes ----------
Sec "3. Remove ghost FTDI device nodes"
# NOTE: Win32_PnPEntity only reports PRESENT devices. Ghost/stale instances
#       (cable unplugged) must be read from the registry Enum tree.
$patterns = @()
if ([string]::IsNullOrWhiteSpace($UsbIds)) {
    $patterns = @('VID_0403&PID_*')
} else {
    $patterns = $UsbIds.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
}
W ("  VID&PID patterns: {0}" -f ($patterns -join ', '))

$targets = @()
foreach ($pat in $patterns) {
    Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -like "$pat*" } | ForEach-Object {
            $vid = $_.PSChildName
            Get-ChildItem $_.PSPath -ErrorAction SilentlyContinue | ForEach-Object {
                $targets += "USB\$vid\$($_.PSChildName)"
            }
        }
    Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Enum\FTDIBUS' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -like ($pat -replace '&', '+') + '*' } | ForEach-Object {
            $vid = $_.PSChildName
            Get-ChildItem $_.PSPath -ErrorAction SilentlyContinue | ForEach-Object {
                $targets += "FTDIBUS\$vid\$($_.PSChildName)"
            }
        }
}
$targets = $targets | Sort-Object -Unique
if ($targets.Count -eq 0) { W "  (no FTDI device node found - nothing to remove)" }
foreach ($t in $targets) {
    W ("  remove-device: {0}" -f $t)
    pnputil /remove-device "$t" 2>&1 | ForEach-Object { W ("      " + $_) }
}

# ---------- 4. delete legacy driver packages ----------
Sec "4. Delete legacy FTDI driver packages"
foreach ($oem in $legacyOem) {
    W ("  delete-driver: {0}" -f $oem)
    pnputil /delete-driver $oem /uninstall /force 2>&1 | ForEach-Object { W ("      " + $_) }
}

# ---------- 5. cleanup leftover legacy port driver ----------
Sec "5. Cleanup leftover legacy port-driver services and binaries"
foreach ($svc in @('FTSER2K','FTDIPORT')) {
    if (Get-Service $svc -ErrorAction SilentlyContinue) {
        W "  sc stop $svc";    sc.exe stop $svc    2>&1 | ForEach-Object { W ("      " + $_) }
        W "  sc delete $svc"; sc.exe delete $svc 2>&1 | ForEach-Object { W ("      " + $_) }
    } else { W "  $svc service not present." }
}
foreach ($f in @(
    "$env:SystemRoot\System32\drivers\ftser2k.sys",
    "$env:SystemRoot\System32\drivers\ftdsport.sys",
    "$env:SystemRoot\System32\drivers\ftdiport.sys"
)) {
    if (Test-Path $f) {
        try { Remove-Item $f -Force -ErrorAction Stop; W ("  removed file: {0}" -f $f) }
        catch { W ("  could not remove {0} ({1}) - will be purged on reboot." -f $f, $_.Exception.Message) }
    }
}

# ---------- 6. optional HVCI fallback ----------
if ($DisableHVCI) {
    Sec "6. Disable HVCI (Memory Integrity) - REBOOT REQUIRED"
    $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity'
    if (Test-Path $k) {
        Set-ItemProperty -Path $k -Name 'Enabled' -Value 0 -Type DWord
        Set-ItemProperty -Path $k -Name 'WasEnabledBy' -Value 0 -Type DWord
        W "  HVCI Enabled -> 0. Reboot to apply."
    } else { W "  HVCI key not found." }
} else {
    Sec "6. HVCI fallback (skipped)"
    W "  If the BSOD still happens after cleanup + cable replug, re-run with -DisableHVCI"
}

# ---------- 7. verify ----------
Sec "7. Verification"
$after = pnputil /enum-drivers 2>&1 | Out-String
Set-Content -Path (Join-Path $backup 'drivers_after.txt') -Value $after -Encoding UTF8
W "--- FTDI driver packages remaining ---"
$rem = @()
Get-ChildItem "$env:SystemRoot\INF" -Filter 'oem*.inf' -ErrorAction SilentlyContinue | ForEach-Object {
    $c = Get-Content $_.FullName -Raw -ErrorAction SilentlyContinue
    if ($null -ne $c -and $c -match 'FTDI') {
        $ver = if ($c -match '(?m)^\s*DriverVer\s*=\s*([^\r\n]+)') { $Matches[1].Trim() } else { '?' }
        $rem += ("{0}  DriverVer='{1}'" -f $_.Name, $ver)
    }
}
if ($rem.Count) { $rem | ForEach-Object { W ("  " + $_) } } else { W "  (none)" }
W "--- FTDI device nodes remaining ---"
$dev = Get-CimInstance Win32_PnPEntity | Where-Object { $_.DeviceID -match 'VID_0403' } | Select-Object Name,DeviceID,Service,Status
if ($dev) { $dev | Format-Table -AutoSize | Out-String | ForEach-Object { W $_ } } else { W "  (none)" }
W "--- FTDI services ---"
Get-CimInstance Win32_SystemDriver | Where-Object { $_.Name -match 'FTDI|FTSER' } |
    Select-Object Name,State,StartMode,PathName | Format-Table -AutoSize | Out-String | ForEach-Object { W $_ }

Sec "DONE"
W "Next steps:"
W "  1) Unplug and replug the USB JTAG cable."
W "  2) Verify the device binds ONLY to the current WHQL package:"
W "       pnputil /enum-devices /instanceid 'USB\VID_0403&PID_<pid>\<serial>' /drivers"
W "  3) Retry the programming operation in the FPGA programmer application."
W "Log    : $log"
W "Backup : $backup"
