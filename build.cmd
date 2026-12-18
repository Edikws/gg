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
echo [SOURCE] NextClient 2.6.0-preview.2
set "REV=90b4bf76ee4ff1ea3afb2c823feb2137bd65034e"
if exist upstream goto verify
git clone --no-checkout --single-branch --branch 2.6.0-preview.2 https://github.com/CS-NextClient/NextClient.git upstream || exit /b 1
:verify
cd upstream || exit /b 1
if not exist .git exit /b 1
set "HEADSHA="
for /f %%a in ('git rev-parse HEAD') do set "HEADSHA=%%a"
if not "%HEADSHA%"=="%REV%" (
 echo Unexpected revision. Use a fresh working directory.
 exit /b 1
)
git lfs install --local || exit /b 1
git checkout --detach "%REV%" || exit /b 1
git submodule update --init --recursive || exit /b 1
git lfs pull || exit /b 1
call vcpkg\bootstrap-vcpkg.bat -disableMetrics || exit /b 1
cmake --preset vs2022 || exit /b 1
cmake --build --preset vs2022-release --target BUILD_ALL || exit /b 1
echo NextClient reference build complete.
exit /b 0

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
