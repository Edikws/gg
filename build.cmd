@echo off
setlocal
cd /d "%~dp0" || exit /b 1
where git >nul || exit /b 1
where cmake >nul || exit /b 1
git lfs version || exit /b 1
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
