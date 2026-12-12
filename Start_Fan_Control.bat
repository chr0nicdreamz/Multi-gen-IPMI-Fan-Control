@echo off
title IPMI Multi-Vendor Fan Control Launcher
cd /d "%~dp0"

:: Launch PowerShell with ExecutionPolicy Bypass so double-clicking works out of the box
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fan_Control.ps1"

if %errorlevel% neq 0 (
    echo.
    echo [!] Script exited with an error. Press any key to close...
    pause >nul
)