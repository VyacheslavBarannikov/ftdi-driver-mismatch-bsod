@echo off
REM ============================================================
REM  FPGA programmer BSOD 0x139 (ftdibus!FT_Create) fixer
REM
REM  Symptom:
REM    Clicking "Program" in a vendor FPGA programmer application
REM    immediately blue-screens Windows 11 with
REM       BugCheck 0x139  GUARD_ICALL_CHECK_FAILURE
REM
REM  Root cause:
REM    HVCI / CFG is enforced AND two generations of FTDI driver
REM    are installed side by side. The legacy one has no CFG
REM    metadata, so its indirect call is rejected and the kernel
REM    terminates.
REM
REM  Usage : just double-click this file, then click "Yes" on the
REM          UAC prompt. No paths to edit - everything is resolved
REM          relative to this script, so the folder can be copied
REM          to any other PC and run as-is.
REM
REM  ASCII only on purpose, so it survives being copied between
REM  machines with different code pages.
REM ============================================================
setlocal

REM --- resolve everything relative to this script (no absolute paths) ---
set "SCRIPT=%~dp0fix_ftdi_driver_stack.ps1"
set "LOGDIR=%~dp0ftdi_logs"

if not exist "%SCRIPT%" (
    echo [ERROR] fix_ftdi_driver_stack.ps1 not found next to this bat.
    echo         Expected: %SCRIPT%
    echo.
    pause
    exit /b 1
)
if not exist "%LOGDIR%" mkdir "%LOGDIR%" >nul 2>&1

REM --- elevation check: fltmc works everywhere, unlike "net session" ---
fltmc >nul 2>&1
if %errorlevel% equ 0 (
    echo [INFO] Already elevated.
    call :run
) else (
    echo [INFO] Requesting elevation...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%ComSpec%' -ArgumentList '/c','\"\"%~f0\" elevate\"' -Verb RunAs" 2>nul
    if errorlevel 1 (
        echo [ERROR] Elevation was cancelled or blocked.
        echo         Right-click this file and choose "Run as administrator".
        echo.
        pause
    )
)
goto :eof

:elevate
REM this instance was re-launched elevated -> do not forward the "elevate"
REM token as a parameter to the PowerShell script
set "ELEVATED=1"
call :run
exit /b

:run
echo.
echo ==== Running FTDI driver stack fix (elevated) ====
echo     Script : %SCRIPT%
echo     Logs   : %LOGDIR%
echo.
if "%ELEVATED%"=="1" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
)
echo.
echo ==== Done. Check the newest log under %LOGDIR% ====
echo.
pause
exit /b
