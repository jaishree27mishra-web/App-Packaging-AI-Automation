@echo off
rem Run this once on the computer where you test apps. No administrator rights needed.
rem It checks the signatures, trusts the certificate and sets the execution policy, only for your user.
rem Undo: Setup-IntuneAppWatch.cmd -Remove
title Jaishree - Intune App Watch setup
if "%~d0"=="\\" echo   Copy the folder to a local drive first, for example C:\Tools. & pause & exit /b 1
rem A PowerShell 7 window passes on its own module path, which breaks Windows PowerShell. Empty = Windows default.
set "PSModulePath="
set "IAW_SETUP=%~dp0Setup-IntuneAppWatch.ps1"
powershell.exe -NoProfile -Command "Unblock-File -LiteralPath $env:IAW_SETUP"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%IAW_SETUP%" %*
pause
