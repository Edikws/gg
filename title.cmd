@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/GameUi.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\reference-90b4bf7"
set "MODE=apply"
if /i "%~1"=="--undo" set "MODE=undo"
if not "%~1"=="" if "%MODE%"=="apply" exit /b 2
set "HEADSHA="
for /f %%H in ('git rev-parse --verify HEAD') do set "HEADSHA=%%H"
echo [CHECK] Upstream HEAD: %HEADSHA%
if /i not "%HEADSHA%"=="90b4bf76ee4ff1ea3afb2c823feb2137bd65034e" goto wrong_rev
set "CACHE=build\vs2022\CMakeCache.txt"
if not exist "%CACHE%" goto missing_cache
echo [CHECK] Found "%CD%\%CACHE%"
set "CMAKE_EXE="
for /f "tokens=1,* delims==" %%A in (build\vs2022\CMakeCache.txt) do if /i "%%A"=="CMAKE_COMMAND:INTERNAL" set "CMAKE_EXE=%%B"
if defined CMAKE_EXE set "CMAKE_EXE=%CMAKE_EXE:/=\%"
if defined CMAKE_EXE if exist "%CMAKE_EXE%" goto have_cmake
echo [CHECK] Cached CMake unavailable: "%CMAKE_EXE%"
set "CMAKE_EXE=%ProgramFiles%\Microsoft Visual Studio\2022\Community\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
if exist "%CMAKE_EXE%" goto have_cmake
set "CMAKE_EXE="
for %%C in (cmake.exe) do set "CMAKE_EXE=%%~$PATH:C"
if not defined CMAKE_EXE goto missing_cmake
:have_cmake
echo [CHECK] CMake: "%CMAKE_EXE%"
"%CMAKE_EXE%" --version || goto missing_cmake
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
if not exist "%DLL%" goto missing_dll
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('TBClient 0.1.0 | TOP-BOOST.NET') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
echo [OK] GameUI.dll verified: %MODE%
exit /b 0
:wrong_rev
echo [ERROR] Expected upstream revision 90b4bf7. See actual HEAD above.
exit /b 1
:missing_cache
echo [ERROR] Missing "%CD%\%CACHE%". Check the VS 2022 build directory.
exit /b 1
:missing_cmake
echo [ERROR] CMake unavailable. Run build.cmd --check from the project root.
exit /b 1
:missing_dll
echo [ERROR] Build finished without "%CD%\%DLL%".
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
