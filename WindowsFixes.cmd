@echo off
rem Windows-Fixes launcher: double-click to open the fix menu as Administrator.
setlocal

net session >nul 2>&1
if errorlevel 1 (
    echo Requesting Administrator rights...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-AllFixes.ps1"
echo.
pause
