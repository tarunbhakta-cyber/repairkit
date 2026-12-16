@echo off
rem Double-click to run RepairKit. Asks for admin rights, then guides you through.
net session >nul 2>&1
if errorlevel 1 (
    powershell.exe -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-NoExit','-File','\"%~dp0RepairKit-Console.ps1\"'"
    exit /b
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File "%~dp0RepairKit-Console.ps1" %*
