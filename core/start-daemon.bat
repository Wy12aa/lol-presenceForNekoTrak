@echo off
rem 静默启动守护进程(不留窗口)
setlocal
set ROOT=%~dp0
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%ROOT%presence-daemon.ps1"
exit /b
