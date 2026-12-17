@echo off
setlocal
rem RepairKit starter. Updates never change this file.
rem It asks for admin rights, finishes a staged launcher update, then starts the launcher.
rem In a development checkout (no kit\ folder) it starts RepairKit-Console.ps1 directly.
rem Options work from an already-elevated prompt; the elevation relaunch does not pass them on.
set "RK_ROOT=%~dp0"
set "RK_SELF=%~f0"
if defined RK_TEST goto elevated
fltmc >nul 2>&1
if not errorlevel 1 goto elevated
powershell.exe -NoProfile -Command "Start-Process -FilePath $env:RK_SELF -Verb RunAs"
exit /b

:elevated
if not exist "%RK_ROOT%kit\launcher\Start-RepairKit.ps1" if exist "%RK_ROOT%kit\launcher.old\Start-RepairKit.ps1" call :recoverlauncher
if exist "%RK_ROOT%kit\launcher.new\verified" call :swaplauncher
if not exist "%RK_ROOT%kit\" goto devmode
if not exist "%RK_ROOT%kit\launcher\Start-RepairKit.ps1" goto nolauncher
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%RK_ROOT%kit\launcher\Start-RepairKit.ps1" -Root "%RK_ROOT%." %*
set "RK_EXIT=%errorlevel%"
goto done

:nolauncher
echo RepairKit launcher is missing on this stick. Recreate the stick with New-RepairKitStick.ps1.
set "RK_EXIT=1"
goto done

:devmode
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%RK_ROOT%RepairKit-Console.ps1" %*
set "RK_EXIT=%errorlevel%"

:done
if not defined RK_TEST pause
exit /b %RK_EXIT%

:swaplauncher
if exist "%RK_ROOT%kit\launcher.old" rmdir /s /q "%RK_ROOT%kit\launcher.old"
move "%RK_ROOT%kit\launcher" "%RK_ROOT%kit\launcher.old" >nul 2>&1
if errorlevel 1 goto :eof
move "%RK_ROOT%kit\launcher.new" "%RK_ROOT%kit\launcher" >nul 2>&1
if errorlevel 1 (
    move "%RK_ROOT%kit\launcher.old" "%RK_ROOT%kit\launcher" >nul 2>&1
    goto :eof
)
del /q "%RK_ROOT%kit\launcher\verified" >nul 2>&1
rmdir /s /q "%RK_ROOT%kit\launcher.old"
goto :eof

:recoverlauncher
if exist "%RK_ROOT%kit\launcher" rmdir /s /q "%RK_ROOT%kit\launcher"
move "%RK_ROOT%kit\launcher.old" "%RK_ROOT%kit\launcher" >nul 2>&1
goto :eof
