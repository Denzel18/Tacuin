@echo off
chcp 65001 >nul
setlocal
rem Restores the Windows defaults (on AC power): sleep after 30 minutes, lid = sleep
powercfg /change standby-timeout-ac 30
powercfg /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 1
powercfg /setactive SCHEME_CURRENT
echo.
echo  Done: on AC power the PC sleeps after 30 minutes and when you close the lid.
echo.
pause
