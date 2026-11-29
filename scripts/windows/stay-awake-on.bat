@echo off
chcp 65001 >nul
setlocal
echo.
echo  Sets the PC to stay on while plugged in,
echo  so Tacuin always works (even with the lid closed).
echo  On battery the PC still goes to sleep as usual.
echo.
rem On AC power: never sleep, never hibernate
powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-ac 0
rem On AC power: closing the lid does nothing (0 = Do nothing)
powercfg /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0
powercfg /setactive SCHEME_CURRENT
if errorlevel 1 (
  echo  [!!] Could not change the settings: try again with right click ^> Run as administrator.
) else (
  echo  Done! On AC power the PC no longer sleeps, not even when closing the lid.
  echo  The screen still turns off by itself to save energy.
  echo  To go back: "scripts\windows\stay-awake-off.bat".
)
echo.
pause
