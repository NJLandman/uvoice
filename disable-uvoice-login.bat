@echo off
setlocal
set "STARTUP=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
if exist "%STARTUP%\uVoice.bat" del /f /q "%STARTUP%\uVoice.bat"
echo uVoice will no longer start at login.
exit /b 0
