@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0..\.."
set "APPDIR=%CD%\"

rem Removes the shortcut from Startup and stops the background Tacuin
powershell -NoProfile -ExecutionPolicy Bypass -Command "$f = Join-Path ([Environment]::GetFolderPath('Startup')) 'Tracker.lnk'; if (Test-Path $f) { Remove-Item $f }; Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'pythonw.exe' -and $_.CommandLine -like ('*' + $env:APPDIR + 'server.py*') } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }"

echo.
echo  Autostart disabled and the background Tacuin stopped.
echo  You can always start it by hand with "scripts\windows\start.bat".
echo.
pause
