@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-trace-pending-010"
set "TESTDLL=%LOCALAPPDATA%\TBClient-Test-010\cstrike\cl_dlls\GameUI.dll"
if not exist "%TESTDLL%" goto missing_test
powershell.exe -NoProfile -Command "if (Get-Process cstrike -ErrorAction SilentlyContinue) {exit 1}" || goto running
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
set "MENUSCRIPT=%~f0"
set "PATCHFILE=build\vs2022\tb-trace-pending.patch"
powershell.exe -NoProfile -Command "$s=[IO.File]::ReadAllText($env:MENUSCRIPT); [IO.File]::WriteAllText($env:PATCHFILE,$s.Replace([string][char]13,''))" || exit /b 1
if "%MODE%"=="undo" goto undo
git apply --reverse --check --ignore-space-change "%PATCHFILE%" 2>nul && goto compile
git diff --cached --quiet HEAD -- "nextclient/gameui/src/GameUi" || goto dirty
git apply --check --ignore-space-change "%PATCHFILE%" || goto prerequisite
if not exist "%SAVED%" mkdir "%SAVED%"
if not exist "%SAVED%" exit /b 1
if exist "%SAVED%\GameUI.dll" goto backed_up
copy /b "%TESTDLL%" "%SAVED%\GameUI.dll" || exit /b 1
:backed_up
if not exist "%SAVED%\GameUI.dll" exit /b 1
git apply --ignore-space-change "%PATCHFILE%" || exit /b 1
goto compile
:undo
git apply --check --ignore-space-change "%PATCHFILE%" 2>nul && goto compile
git apply --reverse --ignore-space-change "%PATCHFILE%" || exit /b 1
:compile
"%CMAKE_EXE%" --build build\vs2022 --config Release --target gameui || exit /b 1
if not exist "%DLL%" goto missing_dll
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('v0.1.0  /  MODERN R3.2') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient Modern R3.2: %MODE%
exit /b 0
:running
echo [ERROR] Close the game before updating the menu.
exit /b 1
:missing_test
echo [ERROR] Missing "%TESTDLL%"
exit /b 1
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
:prerequisite
echo [ERROR] Expected fix-trace.cmd (R3.1). Check local changes in GameUi.
exit /b 1
:dirty
echo [ERROR] Staged GameUi edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected Modern label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index ecc1a39..ad0e963 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -629,7 +629,7 @@ static void background() {
     fill(2*m,h*33/100,w/3,2,110,112,118,130);
     fill(2*m,h*33/100,w/16,3,255,135,36);
     fill(m,h-l.footer,w-m*2,1,90,94,106,175);
-    text(font(h/48),L"v0.1.0  /  MODERN R3.1",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
+    text(font(h/48),L"v0.1.0  /  MODERN R3.2",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
 }
 static void card(int i,int w,int h,bool hot) {
     if(i>=static_cast<int>(tbList.size())) return;
diff --git a/nextclient/gameui/src/GameUi/TBTrace.h b/nextclient/gameui/src/GameUi/TBTrace.h
index a0e5b93..1a281d8 100644
--- a/nextclient/gameui/src/GameUi/TBTrace.h
+++ b/nextclient/gameui/src/GameUi/TBTrace.h
@@ -9,7 +9,6 @@ inline std::string server, source, level;
 inline bool bound = false;
 using TraceClock = std::chrono::steady_clock;
 inline TraceClock::time_point selectedAt{};
-inline bool startupReset = false;
 inline std::string endpoint(unsigned ip, unsigned port) {
     return std::to_string(ip >> 24)+"."+std::to_string(ip >> 16 & 255)+"."+
         std::to_string(ip >> 8 & 255)+"."+std::to_string(ip & 255)+":"+std::to_string(port);
@@ -33,28 +32,25 @@ inline void emit(const char* kind, const char* name="") {
 }
 inline void end(const char* why) {
     if (!server.empty()) emit(level.empty()?why:"leave");
-    server.clear(); level.clear(); source.clear(); bound=false; startupReset=false;
+    server.clear(); level.clear(); source.clear(); bound=false;
 }
 inline void selectServer(std::string host, const char* origin) {
     end("replaced");
     selectedAt=TraceClock::now();
     server=host; source=origin; emit("attempt");
 }
-// GoldSrc may reset the previous connection just after a menu selection.
-// Only defer the first early reset. Explicit cancel/error always wins.
-inline void onDisconnect() {
-    if (!bound && !server.empty() && !startupReset &&
-        TraceClock::now()-selectedAt < std::chrono::seconds(2)) {
-        startupReset=true;
-        return;
-    }
-    end("disconnected");
-}
 inline void expirePending() {
     if (!bound && !server.empty() &&
         TraceClock::now()-selectedAt >= std::chrono::seconds(120))
         end("disconnected");
 }
+// Before the engine binds, a reset may belong to an earlier connection
+// or a download restart. Do not count these callbacks as extra attempts.
+// Explicit cancellation, errors, a new selection and shutdown still end it.
+inline void onDisconnect() {
+    if (bound) end("disconnected");
+    else expirePending();
+}
 inline void connect(unsigned ip, int port, const char* name) {
     if (!ip || port<=0 || port>65535) return;
     expirePending();
