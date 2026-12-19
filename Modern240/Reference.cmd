@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "NEXTCLIENT_INSTALL_DIR="
set "TBVS="
if not exist "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" goto missing
pushd "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer" || goto missing
for /f "usebackq delims=" %%D in (`.\vswhere.exe -latest -products * -version "[17.0,18.0)" -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "TBVS=%%D"
popd
if not defined TBVS goto missing
if "%VSCMD_ARG_TGT_ARCH%"=="x86" if "%VisualStudioVersion%"=="17.0" goto ready
call "%TBVS%\VC\Auxiliary\Build\vcvars32.bat" || goto missing
:ready
if not "%VSCMD_ARG_TGT_ARCH%"=="x86" goto missing
set "PATH=%TBVS%\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin;%TBVS%\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja;%PATH%"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0Build-Reference.ps1" -Prepared
exit /b %ERRORLEVEL%
:missing
echo [ERROR] VS 2022 with C++ x86 tools is required.
exit /b 1
