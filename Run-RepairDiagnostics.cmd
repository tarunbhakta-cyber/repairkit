@echo off
rem Double-click to run repair diagnostics. Asks for admin rights, then guides you through.
rem Results are saved in the diagnostic-output folder next to this file.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Start-RepairDiagnostics.ps1" %*
if errorlevel 1 pause
