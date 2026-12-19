@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0" || exit /b 1
echo [CHECK] Git
where.exe git.exe >nul 2>&1 || goto missing_git
git --version || goto missing_git
echo [CHECK] Visual Studio 2022 x86 tools
set "TBVS="
set "FINDER=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%FINDER%" goto fallback
pushd "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer" || goto fallback
for /f "usebackq delims=" %%D in (`.\vswhere.exe -latest -products * -version "[17.0,18.0)" -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "TBVS=%%D"
popd
:fallback
if not defined TBVS if defined VSINSTALLDIR set "TBVS=%VSINSTALLDIR%"
if not defined TBVS goto missing_vs
echo [VS] "%TBVS%"
if not exist "%TBVS%\VC\Auxiliary\Build\vcvars32.bat" goto missing_vs
if "%VSCMD_ARG_TGT_ARCH%"=="x86" if "%VisualStudioVersion%"=="17.0" goto check_cmake
call "%TBVS%\VC\Auxiliary\Build\vcvars32.bat" || goto missing_vs
:check_cmake
echo [CHECK] CMake
set "TBCMAKE=%TBVS%\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin"
if exist "%TBCMAKE%\cmake.exe" set "PATH=%TBCMAKE%;%PATH%"
where.exe cmake.exe 2>nul || goto missing_cmake
cmake --version || goto missing_cmake
cmake -E capabilities | findstr /C:"Visual Studio 17 2022" >nul || goto missing_cmake
echo [CHECK] Git LFS
git lfs version || goto missing_lfs
echo [OK] Build tools detected.
if /i "%~1"=="--check" exit /b 0
if /i "%~1"=="--reference" goto reference
if not "%~1"=="" exit /b 2
echo [SOURCE] NextClient 2.5.0 - TBClient Modern
set "REV=e040cc6fcfe46a78b105103d8193bcfbb092d4de"
set "NEXTCLIENT_INSTALL_DIR="
set "PATCH=%CD%\modern-250.patch"
set "UPGRADE=%CD%\upgrade-250.patch"
if not exist "%PATCH%" exit /b 1
if exist upstream-250 goto verify
git clone --config core.autocrlf=false --no-checkout --single-branch --branch 2.5.0 https://github.com/CS-NextClient/NextClient.git upstream-250 || exit /b 1
:verify
cd upstream-250 || exit /b 1
if not exist .git exit /b 1
set "HEADSHA="
for /f %%a in ('git rev-parse --verify HEAD') do set "HEADSHA=%%a"
if not "%HEADSHA%"=="%REV%" (
 echo [ERROR] Unexpected upstream. Use a clean directory for 2.5.0.
 exit /b 1
)
git lfs install --local || exit /b 1
if not exist CMakeLists.txt git checkout --detach "%REV%" || exit /b 1
git submodule update --init --recursive || exit /b 1
git lfs pull || exit /b 1
git apply --reverse --check --index "%PATCH%" 2>nul && goto configured
git apply --check --index "..\upgrade-250-init.patch" 2>nul && goto upgrade_init
git apply --check --index "%UPGRADE%" 2>nul && goto upgrade
git apply --check --index "%PATCH%" || goto dirty
git apply --index "%PATCH%" || exit /b 1
goto configured
:upgrade_init
set "UPGRADE=%CD%\..\upgrade-250-init.patch"
:upgrade
git apply --index "%UPGRADE%" || exit /b 1
git apply --reverse --check --index "%PATCH%" && goto configured
git apply --reverse --index "%UPGRADE%" || exit /b 1
goto dirty
:configured
echo [OK] Modern R3.2 patch on %REV%
if not exist vcpkg\vcpkg.exe call vcpkg\bootstrap-vcpkg.bat -disableMetrics || exit /b 1
cmake --preset vs2022 -DNEXTCLIENT_INSTALL_DIR:PATH= || exit /b 1
cmake --build --preset vs2022-release --target gameui || exit /b 1
set "DLL=%CD%\out\bin\Release\cstrike\cl_dlls\GameUI.dll"
powershell.exe -NoProfile -Command "$bytes=[IO.File]::ReadAllBytes($env:DLL); if (![Text.Encoding]::Unicode.GetString($bytes).Contains('2.5.0  /  MODERN R3.2')) { exit 1 }; Write-Host ('[OK] GameUI 2.5.0 SHA256 '+(Get-FileHash -LiteralPath $env:DLL).Hash)" || exit /b 1
echo [OK] Menu ready. No game files installed.
exit /b 0

:reference
set "NEXTCLIENT_INSTALL_DIR="
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0Build-Reference250.ps1"
exit /b %errorlevel%

:dirty
echo [ERROR] Source is modified or has a different patch. Move upstream-250 aside and rebuild.
exit /b 1

:missing_git
echo [ERROR] Git not found. Install Git for Windows and reopen PowerShell.
exit /b 1
:missing_vs
echo [ERROR] VS 2022 x86 tools not found or failed to initialize.
echo In Visual Studio Installer select Modify, Desktop development with C++, MSVC v143 x86/x64 and Windows SDK.
echo If installed, retry in x86 Native Tools Command Prompt for VS 2022.
exit /b 2
:missing_cmake
echo [ERROR] CMake with VS 2022 support not found.
echo In Visual Studio Installer select Modify, Individual components, C++ CMake tools for Windows.
echo Alternatively install CMake 3.21 or newer with PATH support and reopen PowerShell.
exit /b 3
:missing_lfs
echo [ERROR] Git LFS not found. Install Git LFS and reopen PowerShell.
exit /b 4
