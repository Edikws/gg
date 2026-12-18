@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0" || exit /b 1
set "BIN=%CD%\upstream\out\bin\Release"
set "ASSETS=%CD%\upstream\assets"
set "CRASH=%CD%\upstream\build\vs2022\vcpkg_installed\x86-windows-static\tools\sentry-native\crashpad_handler.exe"
set "DEST=%LOCALAPPDATA%\TBClient-Test-010"
if exist "%DEST%" goto occupied
if not exist "%CRASH%" goto crash
if not exist "%ASSETS%\cstrike\materials\" goto assets
for %%F in (cstrike.exe next_engine_mini.dll FileSystem_Proxy.dll cstrike\cl_dlls\client_mini.dll cstrike\cl_dlls\GameUI.dll steam_api.dll nitro_api2.dll vgui2.dll) do if not exist "%BIN%\%%F" (
 echo [ERROR] Missing %%F in Release.
 exit /b 1
)
echo Use the official Steam Half-Life folder with steam_legacy selected.
echo Close the game first. Steam can stay open.
set "SOURCE=%~1"
if not defined SOURCE set /p "SOURCE=Paste the full path to Half-Life and press Enter: "
if not defined SOURCE exit /b 1
set "SOURCE=%SOURCE:"=%"
for %%D in ("%SOURCE%") do set "SOURCE=%%~fD"
if "%SOURCE:~-1%"=="\" set "SOURCE=%SOURCE:~0,-1%"
echo Source: "%SOURCE%"
echo New test folder: "%DEST%"
for %%F in (hl.exe hw.dll cstrike\cl_dlls\client.dll valve\liblist.gam) do if not exist "%SOURCE%\%%F" (
 echo [ERROR] Missing %%F in the source. Select the entire Half-Life folder.
 exit /b 1
)
powershell.exe -NoProfile -Command "$d=[IO.Path]::GetFullPath($env:DEST); $s=[IO.Path]::GetFullPath($env:SOURCE).TrimEnd('\')+'\'; if ($d.StartsWith($s,[StringComparison]::OrdinalIgnoreCase) -or $d -match '\\steamapps\\') {exit 1}" || goto unsafe
mkdir "%DEST%" || exit /b 1
echo [1/3] Copying game data
robocopy "%SOURCE%" "%DEST%" /E /XJ /R:1 /W:1 /NP /NFL /NDL /COPY:DT
if errorlevel 8 goto failed
echo [2/3] Copying NextClient assets
robocopy "%ASSETS%" "%DEST%" /E /XJ /R:1 /W:1 /NP /NFL /NDL /COPY:DT /IS /IT
if errorlevel 8 goto failed
echo [3/3] Installing local Release modules
for %%F in (cstrike.exe next_engine_mini.dll FileSystem_Proxy.dll cstrike\cl_dlls\client_mini.dll cstrike\cl_dlls\GameUI.dll steam_api.dll nitro_api2.dll vgui2.dll) do (
 copy /b /y "%BIN%\%%F" "%DEST%\%%F" >nul || goto failed
 fc.exe /b "%BIN%\%%F" "%DEST%\%%F" >nul || goto failed
)
copy /b /y "%CRASH%" "%DEST%\crashpad_handler.exe" >nul || goto failed
echo [OK] Test copy ready: "%DEST%\cstrike.exe"
exit /b 0
:occupied
echo [ERROR] Already exists, no files changed: "%DEST%"
exit /b 1
:crash
echo [ERROR] Missing "%CRASH%"
exit /b 1
:assets
echo [ERROR] Missing assets in "%ASSETS%"
exit /b 1
:unsafe
echo [ERROR] Cannot verify a separate destination outside Steam.
exit /b 1
:failed
echo [ERROR] Incomplete copy. Do not launch: "%DEST%"
exit /b 1
