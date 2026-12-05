@echo off
setlocal EnableDelayedExpansion
cd /d "%~dp0"

if exist "uvoice.pid" (
    set /p PID=<"uvoice.pid"
    if defined PID (
        taskkill /PID !PID! /F >nul 2>&1
    )
    del /f /q "uvoice.pid" >nul 2>&1
)

taskkill /IM uvoice.exe /F >nul 2>&1
taskkill /IM asr_stream_server.exe /F >nul 2>&1
echo uVoice stopped.
exit /b 0
