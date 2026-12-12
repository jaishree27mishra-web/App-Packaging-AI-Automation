@echo off
rem Starts Intune App Watch as administrator. Windows asks for permission once.
rem Optional: Start-IntuneAppWatch.cmd "7-Zip"
rem First time on this computer: run Setup-IntuneAppWatch.cmd once.
rem A PowerShell 7 window passes on its own module path, which breaks Windows PowerShell. Empty = Windows default.
set "PSModulePath="
set "IAW_PS1=%~dp0Watch-IntuneApp.ps1"
set "IAW_ARGS=%*"
powershell.exe -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy RemoteSigned -NoExit -File \"' + $env:IAW_PS1 + '\" -OpenReport ' + $env:IAW_ARGS)"
if errorlevel 1 pause
