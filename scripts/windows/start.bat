@echo off
chcp 65001 >nul
setlocal
rem scripts live in scripts\windows: work from the project root
cd /d "%~dp0..\.."
title Tacuin - keep this window open

rem --- Look for Python 3.9 or newer ---
set "PY="
py -3 -c "import sys; sys.exit(sys.version_info < (3, 9))" >nul 2>&1 && set "PY=py -3"
if not defined PY (
  python -c "import sys; sys.exit(sys.version_info < (3, 9))" >nul 2>&1 && set "PY=python"
)
if not defined PY (
  echo.
  echo  Python 3 not found.
  echo  Install it from https://www.python.org/downloads/  and during setup
  echo  tick "Add python.exe to PATH". Then open this file again.
  echo.
  pause
  exit /b 1
)

rem --- First run: create the .env file ---
if not exist ".env" (
  copy ".env.example" ".env" >nul
  echo.
  echo  Created the configuration file .env
  echo  Check the settings (email, ROOT_EMAIL...), save and close Notepad.
  echo.
  notepad ".env"
)

echo.
echo  Starting Tacuin... the browser will open by itself.
echo  To stop it close this window (or press Ctrl+C).
echo.
set "OPEN_BROWSER=1"
%PY% server.py
echo.
pause
