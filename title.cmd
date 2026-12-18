@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/GameUi.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\reference-90b4bf7"
set "MODE=apply"
if /i "%~1"=="--undo" set "MODE=undo"
if not "%~1"=="" if "%MODE%"=="apply" exit /b 2
git rev-parse HEAD | findstr /x "90b4bf76ee4ff1ea3afb2c823feb2137bd65034e" >nul || goto wrong
if not exist "build\vs2022\CMakeCache.txt" goto wrong
set "CMAKE_EXE="
for /f "tokens=1,* delims==" %%A in ('findstr /b "CMAKE_COMMAND:INTERNAL=" build\vs2022\CMakeCache.txt') do set "CMAKE_EXE=%%B"
if not exist "%CMAKE_EXE%" goto wrong
if "%MODE%"=="undo" goto undo
git apply --reverse --check --ignore-space-change "%~f0" 2>nul && goto compile
git diff --quiet HEAD -- "%SRC%" || goto dirty
git apply --check --ignore-space-change "%~f0" || exit /b 1
if not exist "%SAVED%" mkdir "%SAVED%"
if not exist "%SAVED%" exit /b 1
if exist "%SAVED%\GameUI.dll" goto backed_up
copy /b "%DLL%" "%SAVED%\GameUI.dll" || exit /b 1
:backed_up
if not exist "%SAVED%\GameUI.dll" exit /b 1
git apply --ignore-space-change "%~f0" || exit /b 1
goto compile
:undo
git apply --check --ignore-space-change "%~f0" 2>nul && goto compile
git apply --reverse --ignore-space-change "%~f0" || exit /b 1
:compile
"%CMAKE_EXE%" --build build\vs2022 --config Release --target gameui || exit /b 1
if not exist "%DLL%" goto wrong
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('TBClient 0.1.0 | TOP-BOOST.NET') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
echo [OK] GameUI.dll verified: %MODE%
exit /b 0
:wrong
echo [ERROR] Expected a successful build.cmd at 90b4bf7 with its CMake installation.
exit /b 1
:dirty
echo [ERROR] Local GameUi.cpp edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected window title in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/GameUi.cpp b/nextclient/gameui/src/GameUi/GameUi.cpp
--- a/nextclient/gameui/src/GameUi/GameUi.cpp
+++ b/nextclient/gameui/src/GameUi/GameUi.cpp
@@ -278,7 +278,9 @@
 void CGameUI::Initialize(CreateInterfaceFn *factories, int count)
 {
 #ifdef _WIN32
     g_MainWindow = GetActiveWindow();
+    if (g_MainWindow != nullptr)
+        SetWindowTextW(g_MainWindow, L"TBClient 0.1.0 | TOP-BOOST.NET");
 #endif
 
     ConnectTier1Libraries(factories, count);
