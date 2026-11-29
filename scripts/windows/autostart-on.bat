@echo off
chcp 65001 >nul
setlocal
rem scripts live in scripts\windows: work from the project root
cd /d "%~dp0..\.."

set "PY="
py -3 -c "import sys; sys.exit(sys.version_info < (3, 9))" >nul 2>&1 && set "PY=py -3"
if not defined PY (
  python -c "import sys; sys.exit(sys.version_info < (3, 9))" >nul 2>&1 && set "PY=python"
)
if not defined PY (
  echo  Python 3 not found: install it from https://www.python.org/downloads/
  pause
  exit /b 1
)
if not exist ".env" (
  echo  First run "scripts\windows\start.bat" once to create the .env file
  pause
  exit /b 1
)

rem pythonw.exe = Python without a window, runs in the background
for /f "usebackq delims=" %%p in (`%PY% -c "import sys; print(sys.executable)"`) do set "PYEXE=%%p"
for %%d in ("%PYEXE%") do set "PYW=%%~dpdpythonw.exe"
if not exist "%PYW%" (
  echo  pythonw.exe not found: reinstall Python from python.org
  pause
  exit /b 1
)
set "APPDIR=%CD%\"

powershell -NoProfile -ExecutionPolicy Bypass -Command "$l = (New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Startup') + '\Tracker.lnk'); $l.TargetPath = $env:PYW; $l.Arguments = [char]34 + $env:APPDIR + 'server.py' + [char]34; $l.WorkingDirectory = $env:APPDIR; $l.Description = 'Tacuin - server'; $l.Save()"
if errorlevel 1 (
  echo  Could not create the autostart shortcut.
  pause
  exit /b 1
)

rem Start it now in the background (if it is already running, the second copy exits by itself)
start "" "%PYW%" "%APPDIR%server.py"

set "PORT=8080"
for /f "usebackq eol=# tokens=1,* delims==" %%a in (".env") do if /i "%%a"=="PORT" if not "%%b"=="" set "PORT=%%b"
timeout /t 2 /nobreak >nul
start "" "http://localhost:%PORT%"

echo.
echo  Done! Tacuin now starts by itself, in the background, every time you log in to Windows.
echo  Address: http://localhost:%PORT%
echo  Log:     %APPDIR%data\server.log
echo  To remove it run "scripts\windows\autostart-off.bat".
echo.
pause
