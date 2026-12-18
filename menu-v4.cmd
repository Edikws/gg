@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-details-010"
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
set "PATCHFILE=build\vs2022\tb-details.patch"
powershell.exe -NoProfile -Command "$s=[IO.File]::ReadAllText($env:MENUSCRIPT); [IO.File]::WriteAllText($env:PATCHFILE,$s.Replace([string][char]13,''))" || exit /b 1
if "%MODE%"=="undo" goto undo
git apply --reverse --check --ignore-space-change "%PATCHFILE%" 2>nul && goto compile
git diff --cached --quiet HEAD -- "%SRC%" || goto dirty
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
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('GAMEMENU   /   LIVE') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient server details: %MODE%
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
echo [ERROR] Expected menu-v3.cmd. Check BasePanel.cpp.
exit /b 1
:dirty
echo [ERROR] Local BasePanel.cpp edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected GAMEMENU label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index f8ea60c..485a88d 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -2,6 +2,8 @@
 #include <string_view>
 #include <chrono>
 #include "GameUi.h"
+#include <steam/steam_api.h>
+#include <GameServerHelpers.h>
 #include "GameUINext.h"
 #include "BasePanel.h"
 
@@ -449,8 +451,8 @@ static void TBRefresh()
             auto fresh = TBParse(text);
             if (!fresh.empty()) {
                 tbList = std::move(fresh);
-                tbStatus = TBSaveCache(text) ? L"GAMEMENU  /  LIVE" : L"GAMEMENU  /  NO SAVE";
-            } else if (tbStatus == std::wstring_view(L"GAMEMENU  /  LIVE")) {
+                tbStatus = TBSaveCache(text) ? L"GAMEMENU   /   LIVE" : L"GAMEMENU  /  NO SAVE";
+            } else if (tbStatus == std::wstring_view(L"GAMEMENU   /   LIVE")) {
                 tbStatus = L"GAMEMENU  /  CACHE";
             }
         } else if (now >= tbNextCheck) {
@@ -460,6 +462,112 @@ static void TBRefresh()
     } catch (...) { tbNextCheck = now + 180; }
 }
 
+// Replies only decorate existing slots. Never reorder or replace connection targets.
+static std::wstring TBText(const char* text);
+struct TBDetails final : ISteamMatchmakingPingResponse
+{
+    HServerQuery query{};
+    std::string address;
+    std::wstring name, map, players;
+    unsigned int ip = 0;
+    unsigned short port = 0;
+    double next = 0;
+    bool failed = false;
+
+    void Cancel()
+    {
+        if (query && SteamMatchmakingServers())
+            SteamMatchmakingServers()->CancelServerQuery(query);
+        query = 0;
+    }
+    void Reset()
+    {
+        Cancel();
+        address.clear(); name.clear(); map.clear(); players.clear();
+        failed = false;
+        next = 0;
+    }
+    void ServerResponded(gameserveritem_t& server) override
+    {
+        if (server.m_NetAdr.GetIP() != ip || server.m_NetAdr.GetConnectionPort() != port) return;
+        query = 0;
+        failed = false;
+        name = TBText(server.GetName().c_str());
+        map = TBText(server.m_szMap);
+        players = std::to_wstring(GetHumanPlayerCount(server)) + L"/" + std::to_wstring(server.m_nMaxPlayers);
+    }
+    void ServerFailedToRespond() override
+    {
+        query = 0;
+        failed = true;
+        name.clear(); map.clear(); players.clear();
+    }
+    void Tick(const std::string& target, double now)
+    {
+        if (address != target)
+        {
+            Reset();
+            if (!TBValid(target)) return;
+            address = target;
+            unsigned int parts[5]{};
+            int i = 0;
+            for (char ch : address)
+                if (ch == '.' || ch == ':') ++i;
+                else parts[i] = parts[i] * 10 + (ch - '0');
+            ip = (parts[0]<<24) | (parts[1]<<16) | (parts[2]<<8) | parts[3];
+            port = static_cast<unsigned short>(parts[4]);
+        }
+        if (now < next) return;
+        next = now + 30;
+        Cancel();
+        auto* api = SteamMatchmakingServers();
+        if (api) query = api->PingServer(ip, port, this);
+        if (!query || query == static_cast<HServerQuery>(-1)) ServerFailedToRespond();
+    }
+};
+static TBDetails tbDetails[4];
+static void TBDrawRow(int index, int width, int height, bool hot)
+{
+    if (index < 0 || index >= 4 || index >= static_cast<int>(tbList.size())) return;
+    auto* canvas = vgui2::surface();
+    const auto& info = tbDetails[index];
+    const auto& addr = tbList[index].caption;
+    const int fh = canvas->GetFontTall(s_tbMenuFont);
+    const int top = clamp((height - 2 * fh) / 3, 1, 10);
+    canvas->DrawSetTextFont(s_tbMenuFont);
+    auto draw = [&](const std::wstring& label, int x, int y, int limit) {
+        int tw = 0, th = 0;
+        std::wstring clipped = label.substr(0, 80);
+        canvas->GetTextSize(s_tbMenuFont,clipped.c_str(),tw,th);
+        if (tw > limit)
+        {
+            while (!clipped.empty() && tw > limit - 16)
+            {
+                clipped.pop_back();
+                canvas->GetTextSize(s_tbMenuFont,clipped.c_str(),tw,th);
+            }
+            clipped += L"...";
+        }
+        canvas->DrawSetTextPos(x,y);
+        canvas->DrawPrintText(clipped.c_str(),static_cast<int>(clipped.size()));
+    };
+    if (hot) canvas->DrawSetTextColor(255,158,75,255);
+    else canvas->DrawSetTextColor(241,243,246,255);
+    draw(info.name.empty() ? addr : info.name,12,top,width-88);
+    if (!info.players.empty())
+    {
+        int tw = 0, th = 0;
+        canvas->GetTextSize(s_tbMenuFont,info.players.c_str(),tw,th);
+        canvas->DrawSetTextColor(255,158,75,255);
+        draw(info.players,width-12-tw,top,65);
+    }
+    canvas->DrawSetTextColor(173,183,198,255);
+    const int bottom = height - top - fh;
+    if (info.failed) draw(L"\u041d\u0435\u0442 \u043e\u0442\u0432\u0435\u0442\u0430",12,bottom,width-24);
+    else if (info.map.empty() && info.players.empty()) draw(L"...",12,bottom,width-24);
+    else draw(info.map + L"   /   " + addr,12,bottom,width-24);
+}
+
 class TBAction final : public vgui2::Button
 {
     int id_;
@@ -498,12 +606,12 @@ public:
         if (id_ == 0) c->DrawSetColor(255, hot ? 166 : 131, hot ? 72 : 36, 255);
         else c->DrawSetColor(hot ? 55 : 23, hot ? 42 : 27, hot ? 35 : 34, 244);
         c->DrawFilledRect(0, 1, w, h-1);
+        if (id_ >= 4) { TBDrawRow(id_-4,w,h,hot); return; }
         const wchar_t* label = L"";
         if (id_ == 0) label = L"\u0411\u042b\u0421\u0422\u0420\u0410\u042f \u0418\u0413\u0420\u0410";
         if (id_ == 1) label = L"TOP-BOOST.NET";
         if (id_ == 2) label = L"Telegram";
         if (id_ == 3) label = tbStatus;
-        if (id_ >= 4) label = (id_-4 < static_cast<int>(tbList.size())) ? tbList[id_-4].caption.c_str() : L"\u041d\u0430\u0439\u0442\u0438 \u0441\u0435\u0440\u0432\u0435\u0440\u044b  >";
         c->DrawSetTextFont(s_tbMenuFont);
         if (id_ == 0) c->DrawSetTextColor(18,20,25,255);
         else if (hot || id_ == 3) c->DrawSetTextColor(255,151,68,255);
@@ -535,7 +643,14 @@ static void TBDesktop(bool show)
     const int half = (width-4)/2;
     const int rh = clamp(h/22,26,40);
     const int count = tbList.size() > 4 ? 4 : static_cast<int>(tbList.size());
-    const int card = clamp(w/4,224,330);
+    const int card = clamp(w*31/100,250,470);
+    const int detailH = clamp(h/13,42,64);
+    const double now = engine->GetAbsoluteTime();
+    for (int i=0; i<4; ++i)
+    {
+        if (i<count) tbDetails[i].Tick(tbList[i].endpoint,now);
+        else if (!tbDetails[i].address.empty()) tbDetails[i].Reset();
+    }
     for (int i=0; i<8; ++i)
     {
         auto* b = tbActions[i];
@@ -545,7 +660,8 @@ static void TBDesktop(bool show)
         if (i >= 3) b->Repaint();
         if (i == 0) b->SetBounds(pad, y-row-5, width, row);
         else if (i < 3) b->SetBounds(pad+(i-1)*(half+4), y+4*row+6, half, rh+4);
-        else b->SetBounds(w-pad-card,h-pad-(count+4-i)*rh,card,rh);
+        else if (i == 3) b->SetBounds(w-pad-card,h-pad-count*detailH-rh,card,rh);
+        else b->SetBounds(w-pad-card,h-pad-(count+4-i)*detailH,card,detailH);
     }
 }
 }
@@ -605,6 +721,7 @@ KeyValues *CBasePanel::GetConsoleControlSettings(void)
 
 CBasePanel::~CBasePanel(void)
 {
+    for (auto& info : tbDetails) info.Reset();
     if (tbRequest.valid()) { tbRequest.wait(); tbRequest = {}; }
     for (auto& b : tbActions) b = nullptr;
     g_pBasePanel = NULL;
@@ -1858,6 +1975,21 @@ void CBasePanel::CloseBaseDialogs(void)
 #include <winhttp.h>
 #pragma comment(lib, "winhttp.lib")
 namespace {
+static std::wstring TBText(const char* text)
+{
+    if (!text || !*text) return {};
+    wchar_t buffer[512]{};
+    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, buffer, 512))
+        if (!MultiByteToWideChar(1251, 0, text, -1, buffer, 512)) return {};
+    std::wstring result;
+    for (wchar_t ch : buffer)
+    {
+        if (!ch || result.size() >= 80) break;
+        if (ch >= 32 && ch != 127 && !(ch >= 0x202a && ch <= 0x202e) && !(ch >= 0xd800 && ch <= 0xdfff))
+            result.push_back(ch);
+    }
+    return result;
+}
 struct TBHandle {
     HINTERNET h;
     ~TBHandle(){ if (h) WinHttpCloseHandle(h); }
