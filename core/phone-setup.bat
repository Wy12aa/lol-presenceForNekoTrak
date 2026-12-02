@echo off
chcp 65001 >nul
setlocal
set ADB=%~dp0platform-tools\adb.exe

echo ============================================================
echo   NekoTrak - phone status setup (ADB over Wi-Fi)
echo ============================================================
echo.
echo   On your phone:
echo     1) Settings - About phone - tap "Build number" 7 times
echo     2) Developer options - "Wireless debugging" - ON
echo     3) Inside it: "Pair device with pairing code"
echo        The dialog shows  IP:PORT  and a 6-digit code
echo.
set /p PAIR=  Enter IP:PORT from the PAIRING dialog: 
"%ADB%" pair %PAIR%
echo.
echo   Now look at the "Wireless debugging" page itself
echo   (NOT the pairing dialog) - it shows another IP:PORT.
echo.
set /p CONN=  Enter IP:PORT from the Wireless debugging page: 
"%ADB%" connect %CONN%
echo.
"%ADB%" devices
echo.
(echo %CONN%)>"%~dp0phone.txt"
echo   Saved to phone.txt
echo.
echo   Quick test (should print a package name):
"%ADB%" -s %CONN% shell "dumpsys activity activities | grep topResumedActivity"
echo.
echo   Done. Restart NekoTrak or wait a few seconds.
pause
