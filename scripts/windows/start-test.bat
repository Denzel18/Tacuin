@echo off
chcp 65001 >nul
setlocal
rem scripts live in scripts\windows: work from the project root
cd /d "%~dp0..\.."
title Tacuin - start for testing (Ctrl+C to stop)

rem Everything in brackets: Windows reads the whole block before running it,
rem so the code update (git pull) can change this file too without problems.
(
  set "PY="
  py -3 -c "import sys; sys.exit(sys.version_info < (3, 9))" >nul 2>&1 && set "PY=py -3"
  python -c "import sys; sys.exit(sys.version_info < (3, 9))" >nul 2>&1 && if not defined PY set "PY=python"
  call :run %*
  echo.
  pause
  exit /b
)

:run
if not defined PY (
  echo.
  echo  Python 3 not found: install it from https://www.python.org/downloads/
  echo  and during setup tick "Add python.exe to PATH".
  exit /b 1
)
where git >nul 2>&1 || (
  echo  Git not found: without git updates can't be downloaded. Install it from https://git-scm.com/
)
if not exist ".env" (
  copy ".env.example" ".env" >nul
  echo  Created the .env file: fill it in, save and close Notepad.
  notepad ".env"
)
%PY% scripts\test_start.py %*
exit /b
