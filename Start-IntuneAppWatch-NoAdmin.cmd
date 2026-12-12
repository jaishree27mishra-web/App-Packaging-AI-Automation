@echo off
rem Starts Intune App Watch without administrator rights. No permission prompt.
rem Optional: Start-IntuneAppWatch-NoAdmin.cmd "7-Zip"
rem First time on this computer: run Setup-IntuneAppWatch.cmd once.
title Intune App Watch (no admin)
rem A PowerShell 7 window passes on its own module path, which breaks Windows PowerShell. Empty = Windows default.
set "PSModulePath="
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0Watch-IntuneApp.ps1" -OpenReport %*
if errorlevel 1 echo   The tool did not start? Run Setup-IntuneAppWatch.cmd once.
pause
