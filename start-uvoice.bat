@echo off
setlocal EnableDelayedExpansion
cd /d "%~dp0"

if exist "uvoice.pid" (
    set /p OLD_PID=<"uvoice.pid"
    if defined OLD_PID (
        tasklist /FI "PID eq !OLD_PID!" /NH 2>nul | findstr /C:"!OLD_PID!" >nul
        if not errorlevel 1 (
            echo uVoice is already running.
            exit /b 0
        )
    )
    del /f /q "uvoice.pid" >nul 2>&1
)

if not exist "uvoice.exe" (
    echo uvoice.exe is missing. Build it first.
    exit /b 1
)

if not exist "logs" mkdir "logs"
if not exist "tmp" mkdir "tmp"

start "uVoice" /MIN /D "%~dp0" "%~dp0uvoice.exe"
echo Starting uVoice on http://127.0.0.1:8765 ...
exit /b 0
