@echo off
setlocal
cd /d "%~dp0"
set "STARTUP=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
if not exist "%STARTUP%" mkdir "%STARTUP%"
> "%STARTUP%\uVoice.bat" (
    echo @echo off
    echo cd /d "%~dp0"
    echo call "%~dp0start-uvoice.bat"
)
echo uVoice will now start when you log in to Windows.
echo Run disable-uvoice-login.bat to turn that off.
exit /b 0
