@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0.." || exit /b 1
set "TBROOT=%CD%"
call :build
set "RC=%ERRORLEVEL%"
popd
exit /b %RC%

:build
set "REV=1d37cea8e0cf587f7265589767148c623d1ed793"
set "PATCH=%TBROOT%\Modern240\modern-240.patch"
set "PANEL=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "NEXTCLIENT_INSTALL_DIR="
if not exist "%PATCH%" goto dirty
where.exe git.exe >nul 2>&1 || goto missing_git
git lfs version || goto missing_git
set "TBVS="
if not exist "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" goto fallback
pushd "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer" || goto fallback
for /f "usebackq delims=" %%D in (`.\vswhere.exe -latest -products * -version "[17.0,18.0)" -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "TBVS=%%D"
popd
:fallback
if not defined TBVS if defined VSINSTALLDIR set "TBVS=%VSINSTALLDIR%"
if not defined TBVS goto missing_vs
if not exist "%TBVS%\VC\Auxiliary\Build\vcvars32.bat" goto missing_vs
if "%VSCMD_ARG_TGT_ARCH%"=="x86" if "%VisualStudioVersion%"=="17.0" goto cmake
call "%TBVS%\VC\Auxiliary\Build\vcvars32.bat" || goto missing_vs
:cmake
if not "%VSCMD_ARG_TGT_ARCH%"=="x86" goto missing_vs
where.exe cl.exe >nul 2>&1 || goto missing_vs
set "TBCMAKE=%TBVS%\Common7\IDE\CommonExtensions\Microsoft\CMake"
if exist "%TBCMAKE%\CMake\bin\cmake.exe" set "PATH=%TBCMAKE%\CMake\bin;%PATH%"
if exist "%TBCMAKE%\Ninja\ninja.exe" set "PATH=%TBCMAKE%\Ninja;%PATH%"
where.exe cmake.exe >nul 2>&1 || goto missing_cmake
where.exe ninja.exe >nul 2>&1 || goto missing_cmake
echo [OK] VS 2022 x86, CMake, Ninja and Git LFS.

cd /d "%TBROOT%" || exit /b 1
if exist upstream-240 goto verify
git clone --config core.autocrlf=false --no-checkout --single-branch --branch 2.4.0 https://github.com/CS-NextClient/NextClient.git upstream-240 || exit /b 1
:verify
cd /d "%TBROOT%\upstream-240" || exit /b 1
if not exist .git\HEAD goto dirty
set "HEADSHA="
for /f %%S in ('git rev-parse --verify HEAD') do set "HEADSHA=%%S"
if not "%HEADSHA%"=="%REV%" goto dirty
git lfs install --local || exit /b 1
if not exist CMakeLists.txt git checkout --detach "%REV%" || exit /b 1
git diff --quiet --ignore-submodules=dirty -- . ":(exclude,glob)**/src/config/library_config.h" || goto dirty
git diff --cached --quiet HEAD -- . ":(exclude)%PANEL%" || goto dirty
git submodule update --init --recursive || exit /b 1
git lfs pull || exit /b 1
if not exist vcpkg\vcpkg.exe call vcpkg\bootstrap-vcpkg.bat -disableMetrics || exit /b 1

rem A repeat after an interrupted build can use the same staged patch.
git diff --cached --quiet HEAD -- "%PANEL%" || goto verify_patch
git apply --check --index --include="%PANEL%" "%PATCH%" || goto dirty
git apply --index --include="%PANEL%" "%PATCH%" || exit /b 1
:verify_patch
git diff --cached --quiet HEAD -- "%PANEL%" && goto dirty
git apply --reverse --check --index --include="%PANEL%" "%PATCH%" || goto dirty
echo [OK] Patched BasePanel.cpp on NextClient 2.4.0 %REV%.
call :compile
set "BUILD_RC=%ERRORLEVEL%"
rem Restore the upstream panel for the next revision. Never discard local edits.
git apply --reverse --index --include="%PANEL%" "%PATCH%" || goto dirty
exit /b %BUILD_RC%

:compile
cmake -S . -B build\tb240 -G Ninja -DCMAKE_BUILD_TYPE=Release -DVCPKG_TARGET_TRIPLET=x86-windows-static -DCMAKE_C_COMPILER=cl.exe -DCMAKE_CXX_COMPILER=cl.exe || exit /b 1
cmake --build build\tb240 --target gameui --parallel 4 || exit /b 1
set "DLL=%CD%\out\bin\Release\cstrike\cl_dlls\GameUI.dll"
if not exist "%DLL%" goto bad_dll
powershell.exe -NoProfile -Command "$ErrorActionPreference='Stop'; $b=[IO.File]::ReadAllBytes($env:DLL); $p=[BitConverter]::ToInt32($b,60); if ([BitConverter]::ToUInt16($b,0) -ne 0x5A4D -or [BitConverter]::ToUInt32($b,$p) -ne 0x4550 -or [BitConverter]::ToUInt16($b,$p+4) -ne 0x14C -or !([BitConverter]::ToUInt16($b,$p+22) -band 0x2000)) {exit 1}; Write-Host ('[OK] GameUI 2.4.0 x86 SHA256 '+(Get-FileHash -LiteralPath $env:DLL).Hash)" || goto bad_dll
exit /b 0

:bad_dll
echo [ERROR] Missing or invalid 32-bit GameUI.dll.
exit /b 1
:dirty
echo [ERROR] Unexpected source or patch. Check Modern240\modern-240.patch and move upstream-240 aside before retrying.
exit /b 1
:missing_git
echo [ERROR] Git for Windows with Git LFS is required.
exit /b 1
:missing_vs
echo [ERROR] Install MSVC v143 x86/x64 tools and Windows SDK for Visual Studio 2022.
exit /b 1
:missing_cmake
echo [ERROR] Install C++ CMake tools for Windows with Ninja in Visual Studio Installer.
exit /b 1
