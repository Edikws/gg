@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-services-010"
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
set "PATCHFILE=build\vs2022\tb-services.patch"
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
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('v0.1.0  /  MODERN R3') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient Modern R3: %MODE%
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
echo [ERROR] Expected fix-cancel.cmd. Check local changes in GameUi.
exit /b 1
:dirty
echo [ERROR] Staged GameUi edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected Modern label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index a3b10ac..795edc1 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -2,6 +2,7 @@
 #include <string_view>
 #include <chrono>
 #include "GameUi.h"
+#include "TBTrace.h"
 #include <steam/steam_api.h>
 #include <GameServerHelpers.h>
 #include "GameUINext.h"
@@ -628,7 +629,7 @@ static void background() {
     fill(2*m,h*33/100,w/3,2,110,112,118,130);
     fill(2*m,h*33/100,w/16,3,255,135,36);
     fill(m,h-l.footer,w-m*2,1,90,94,106,175);
-    text(font(h/48),L"v0.1.0  /  MODERN R2",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
+    text(font(h/48),L"v0.1.0  /  MODERN R3",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
 }
 static void card(int i,int w,int h,bool hot) {
     if(i>=static_cast<int>(tbList.size())) return;
@@ -702,7 +703,10 @@ public:
             return;
         }
         const auto& ip = tbList[row].endpoint;
-        if (TBValid(ip)) engine->pfnClientCmd(std::format("connect {}\n", ip).c_str());
+        if (TBValid(ip)) {
+            tbtrace::selectServer(ip,id_==0?"quick":"card");
+            engine->pfnClientCmd(std::format("connect {}\n", ip).c_str());
+        }
     }
     void Paint() override
     {
diff --git a/nextclient/gameui/src/GameUi/GameUi.cpp b/nextclient/gameui/src/GameUi/GameUi.cpp
index 38718d7..db53373 100644
--- a/nextclient/gameui/src/GameUi/GameUi.cpp
+++ b/nextclient/gameui/src/GameUi/GameUi.cpp
@@ -1,4 +1,5 @@
 #include "GameUi.h"
+#include "TBTrace.h"
 
 #include <filesystem>
 #include <format>
@@ -476,6 +477,8 @@ int CGameUI::HasExclusiveInput(void)
 
 void CGameUI::RunFrame(void)
 {
+    if (tbtrace::bound && !m_bLoadlingLevel && !g_hLoadingDialog.Get() && IsInMultiplayer())
+        tbtrace::playing(engine->pfnGetLevelName(), engine->pfnGetCvarString("name"));
     // Recover when the progress panel was destroyed without a completion callback.
     if (m_bLoadlingLevel && !g_hLoadingDialog.Get() && !IsInLevel())
         ResetLoadingState();
@@ -503,6 +506,8 @@ void CGameUI::RunFrame(void)
 
 void CGameUI::ConnectToServer(const char *game, int IP, int port)
 {
+    const unsigned net=static_cast<unsigned>(IP);
+    tbtrace::connect((net<<24)|((net&0xff00)<<8)|((net>>8)&0xff00)|(net>>24),port,engine->pfnGetCvarString("name"));
     if (g_pServerBrowser)
         g_pServerBrowser->ConnectToGame(IP, port);
 
@@ -520,6 +525,7 @@ void CGameUI::ConnectToServer(const char *game, int IP, int port)
 
 void CGameUI::DisconnectFromServer(void)
 {
+    tbtrace::end("disconnected");
     ResetLoadingState();
     CloseMaterialEditDialog();
     CloseHudRadarDialog();
@@ -660,6 +666,7 @@ int CGameUI::ContinueProgressBar(int progressPoint, float progressFraction)
 
 void CGameUI::StopProgressBar(bool bError, const char *failureReason, const char *extendedReason)
 {
+    if (bError) tbtrace::end("error");
     if (bError)
         ResetLoadingState();
     if (!g_hLoadingDialog.Get() && bError)
@@ -723,6 +730,7 @@ bool CGameUI::IsServerBrowserValid(void)
 
 void CGameUI::ActivateServerBrowser(void)
 {
+    tbtrace::emit("browser");
     if (g_pServerBrowser)
     {
         if (!m_bServBrowserFirstActivatePassed)
diff --git a/nextclient/gameui/src/GameUi/GameUiNext.cpp b/nextclient/gameui/src/GameUi/GameUiNext.cpp
index 8c70f10..614289d 100644
--- a/nextclient/gameui/src/GameUi/GameUiNext.cpp
+++ b/nextclient/gameui/src/GameUi/GameUiNext.cpp
@@ -1,4 +1,5 @@
 #include "GameUINext.h"
+#include "TBTrace.h"
 #include <cstdio>
 #include <vgui_controls/MessageBox.h>
 #include <library_config.h>
@@ -46,6 +47,17 @@ void CGameUINext::GetInternetFilterState(FilterState *out)
 
 void CGameUINext::SetLastConnectionInfo(servernetadr_t address, GuiConnectionSource connection_source, const char* sq_map)
 {
+    if (address.GetIP() && address.GetConnectionPort()) {
+        const char* origin = "unknown";
+        switch (connection_source) {
+            case GuiConnectionSource::ServersInternet: origin="internet"; break;
+            case GuiConnectionSource::ServersFavorites: origin="favorites"; break;
+            case GuiConnectionSource::ServersHistory: origin="history"; break;
+            case GuiConnectionSource::GameMenu: origin="menu"; break;
+            default: break;
+        }
+        tbtrace::selectServer(address.GetConnectionAddressString(),origin);
+    }
     last_connection_info_.address = address;
     last_connection_info_.connection_source = connection_source;
     V_strcpy_safe(last_connection_info_.sq_map, sq_map);
diff --git a/nextclient/gameui/src/GameUi/LoadingDialog.cpp b/nextclient/gameui/src/GameUi/LoadingDialog.cpp
index 177476a..807919c 100644
--- a/nextclient/gameui/src/GameUi/LoadingDialog.cpp
+++ b/nextclient/gameui/src/GameUi/LoadingDialog.cpp
@@ -1,4 +1,5 @@
 #include "GameUi.h"
+#include "TBTrace.h"
 #include "LoadingDialog.h"
 #include "IGameUIFuncs.h"
 
@@ -389,6 +390,7 @@ void CLoadingDialog::OnCommand(const char *command)
 {
     if (!stricmp(command, "Cancel"))
     {
+        tbtrace::end("cancel");
         GameUI().ResetLoadingState();
         engine->pfnClientCmd("disconnect\n");
 
diff --git a/nextclient/gameui/src/GameUi/TBTrace.h b/nextclient/gameui/src/GameUi/TBTrace.h
new file mode 100644
index 0000000..ee719c5
--- /dev/null
+++ b/nextclient/gameui/src/GameUi/TBTrace.h
@@ -0,0 +1,52 @@
+#pragma once
+#include <cstdio>
+#include <cstdlib>
+#include <ctime>
+#include <string>
+namespace tbtrace {
+inline std::string server, source, level;
+inline bool bound = false;
+inline std::string endpoint(unsigned ip, unsigned port) {
+    return std::to_string(ip >> 24)+"."+std::to_string(ip >> 16 & 255)+"."+
+        std::to_string(ip >> 8 & 255)+"."+std::to_string(ip & 255)+":"+std::to_string(port);
+}
+inline std::string field(const char* s) {
+    std::string out;
+    for (; s && *s && out.size()<96; ++s)
+        if (static_cast<unsigned char>(*s)>=32 && *s!=127) out+=*s;
+    return out;
+}
+inline void emit(const char* kind, const char* name="") {
+    wchar_t path[2048]{};
+    size_t len=0;
+    if (_wgetenv_s(&len,path,2048,L"TBCLIENT_SESSION_FILE") || !len || !*path) return;
+    FILE* f=nullptr;
+    if (!_wfopen_s(&f,path,L"ab") && f) {
+        std::fprintf(f,"%lld\t%s\t%s\t%s\t%s\t%s\n",static_cast<long long>(std::time(nullptr)),
+            kind,server.c_str(),source.c_str(),level.c_str(),field(name).c_str());
+        std::fclose(f);
+    }
+}
+inline void end(const char* why) {
+    if (!server.empty()) emit(level.empty()?why:"leave");
+    server.clear(); level.clear(); source.clear(); bound=false;
+}
+inline void selectServer(std::string host, const char* origin) {
+    end("replaced");
+    server=host; source=origin; emit("attempt");
+}
+inline void connect(unsigned ip, int port, const char* name) {
+    if (!ip || port<=0 || port>65535) return;
+    const auto host=endpoint(ip,port);
+    if (host!=server) selectServer(host,"unknown");
+    if (!bound) { bound=true; emit("engine",name); }
+}
+inline void playing(const char* map, const char* name) {
+    if (!bound || !map || !*map) return;
+    const auto current=field(map);
+    if (level==current) return;
+    const bool first=level.empty();
+    level=current;
+    emit(first?"joined":"map",name);
+}
+}
