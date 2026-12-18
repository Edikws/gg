@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-actions-010"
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
set "PATCHFILE=build\vs2022\tb-actions.patch"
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
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('GAMEMENU  /  TEST') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient menu actions: %MODE%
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
echo [ERROR] Expected menu-v2.cmd. Check BasePanel.cpp.
exit /b 1
:dirty
echo [ERROR] Local BasePanel.cpp edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected GAMEMENU label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index 1b7cb55..6c9ace4 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -1,3 +1,6 @@
+#include <future>
+#include <string_view>
+#include <chrono>
 #include "GameUi.h"
 #include "GameUINext.h"
 #include "BasePanel.h"
@@ -377,6 +380,176 @@ static CBackgroundMenuButton *CreateMenuButton(CBasePanel *parent, const char *p
     return pButton;
 }
 
+// TBClient desktop controls. URLs are fixed; server data never becomes a command.
+namespace {
+struct TBEntry {
+    std::string endpoint;
+    std::wstring caption;
+};
+static std::vector<TBEntry> tbList;
+static bool TBValid(const std::string& address)
+{
+    size_t pos = 0;
+    for (int part = 0; part < 5; ++part)
+    {
+        const size_t start = pos;
+        int value = 0;
+        while (pos < address.size() && address[pos] >= '0' && address[pos] <= '9')
+        {
+            value = value * 10 + address[pos++] - '0';
+            if (value > (part == 4 ? 65535 : 255) || pos - start > (part == 4 ? 5u : 3u)) return false;
+        }
+        if (pos == start || (pos > start + 1 && address[start] == '0')) return false;
+        if (!part && (!value || value >= 224)) return false;
+        if (part == 4) return value > 0 && pos == address.size();
+        if (pos == address.size() || address[pos++] != (part == 3 ? ':' : '.')) return false;
+    }
+    return false;
+}
+
+static std::vector<TBEntry> TBParse(const std::string& lines)
+{
+    std::vector<TBEntry> rows;
+    size_t pos = lines.starts_with("\xEF\xBB\xBF") ? 3 : 0;
+    while (pos < lines.size()) {
+        const auto end = lines.find_first_of("\r\n", pos);
+        const auto address = lines.substr(pos, end - pos);
+        if (!address.empty()) {
+            if (!TBValid(address)) return {};
+            rows.push_back({address,std::wstring(address.begin(),address.end())});
+        }
+        if (end == std::string::npos) break;
+        pos = end+1;
+    }
+    return rows;
+}
+static std::string TBFetch();
+static std::string TBReadCache();
+static bool TBSaveCache(const std::string&);
+static std::future<std::string> tbRequest;
+static double tbNextCheck = 0;
+static const wchar_t* tbStatus = L"GAMEMENU  /  TEST";
+static void TBInitList()
+{
+    tbNextCheck = 0;
+    tbList = TBParse(TBReadCache());
+    tbStatus = L"GAMEMENU  /  CACHE";
+    if (tbList.empty()) {
+        tbList = TBParse("91.211.118.106:27015\n57.128.252.192:27015\n57.128.252.192:27016\n57.128.252.192:27018");
+        tbStatus = L"GAMEMENU  /  TEST";
+    }
+}
+static void TBRefresh()
+{
+    const double now = engine->GetAbsoluteTime();
+    try {
+        if (tbRequest.valid()) {
+            if (tbRequest.wait_for(std::chrono::milliseconds(0)) != std::future_status::ready) return;
+            auto text = tbRequest.get();
+            auto fresh = TBParse(text);
+            if (!fresh.empty()) {
+                tbList = std::move(fresh);
+                tbStatus = TBSaveCache(text) ? L"GAMEMENU  /  LIVE" : L"GAMEMENU  /  NO SAVE";
+            } else if (tbStatus == std::wstring_view(L"GAMEMENU  /  LIVE")) {
+                tbStatus = L"GAMEMENU  /  CACHE";
+            }
+        } else if (now >= tbNextCheck) {
+            tbNextCheck = now + 180;
+            tbRequest = std::async(std::launch::async, TBFetch);
+        }
+    } catch (...) { tbNextCheck = now + 180; }
+}
+
+class TBAction final : public vgui2::Button
+{
+    int id_;
+public:
+    TBAction(vgui2::Panel* parent, int id) : vgui2::Button(parent, "TBAction", ""), id_(id)
+    {
+        SetVisible(false);
+        SetPaintBorderEnabled(false);
+        SetPaintBackgroundEnabled(false);
+    }
+    void FireActionSignal() override
+    {
+        if (GameUI().IsInLevel()) return;
+        if (id_ == 1 || id_ == 2)
+        {
+            vgui2::system()->ShellExecute("open", id_ == 1 ? "https://top-boost.net/" : "https://t.me/topboostnet");
+            return;
+        }
+        if (id_ == 3) return;
+        const int row = id_ == 0 ? 0 : id_ - 4;
+        if (row < 0 || row >= static_cast<int>(tbList.size()))
+        {
+            GameUI().ActivateServerBrowser();
+            return;
+        }
+        const auto& ip = tbList[row].endpoint;
+        if (TBValid(ip)) engine->pfnClientCmd(std::format("connect {}\n", ip).c_str());
+    }
+    void Paint() override
+    {
+        if (!s_tbMenuFont) return;
+        int w, h;
+        GetSize(w,h);
+        auto* c = vgui2::surface();
+        bool hot = id_ != 3 && IsArmed();
+        if (id_ == 0) c->DrawSetColor(255, hot ? 166 : 131, hot ? 72 : 36, 255);
+        else c->DrawSetColor(hot ? 55 : 23, hot ? 42 : 27, hot ? 35 : 34, 244);
+        c->DrawFilledRect(0, 1, w, h-1);
+        const wchar_t* label = L"";
+        if (id_ == 0) label = L"\u0411\u042b\u0421\u0422\u0420\u0410\u042f \u0418\u0413\u0420\u0410";
+        if (id_ == 1) label = L"TOP-BOOST.NET";
+        if (id_ == 2) label = L"Telegram";
+        if (id_ == 3) label = tbStatus;
+        if (id_ >= 4) label = (id_-4 < static_cast<int>(tbList.size())) ? tbList[id_-4].caption.c_str() : L"\u041d\u0430\u0439\u0442\u0438 \u0441\u0435\u0440\u0432\u0435\u0440\u044b  >";
+        c->DrawSetTextFont(s_tbMenuFont);
+        if (id_ == 0) c->DrawSetTextColor(18,20,25,255);
+        else if (hot || id_ == 3) c->DrawSetTextColor(255,151,68,255);
+        else c->DrawSetTextColor(234,237,242,255);
+        int tw,th;
+        c->GetTextSize(s_tbMenuFont,label,tw,th);
+        c->DrawSetTextPos(id_ < 3 ? (w-tw)/2 : 14, (h-th)/2);
+        c->DrawPrintText(label, wcslen(label));
+    }
+};
+static TBAction* tbActions[8]{};
+
+
+static void TBDesktop(bool show)
+{
+    if (!tbActions[0]) return;
+    if (!show)
+    {
+        for (auto* b : tbActions) if (b->IsVisible()) b->SetVisible(false);
+        return;
+    }
+    TBRefresh();
+    int w,h;
+    vgui2::surface()->GetScreenSize(w,h);
+    const int pad = clamp(h/18,18,64);
+    const int width = clamp(w/3,260,480) - 2*pad;
+    const int row = clamp(h/15,34,54);
+    const int y = h*2/5;
+    const int half = (width-4)/2;
+    const int rh = clamp(h/22,26,40);
+    const int count = tbList.size() > 4 ? 4 : static_cast<int>(tbList.size());
+    const int card = clamp(w/4,224,330);
+    for (int i=0; i<8; ++i)
+    {
+        auto* b = tbActions[i];
+        const bool present = i < count+4;
+        if (b->IsVisible() != present) b->SetVisible(present);
+        if (!present) continue;
+        if (i >= 3) b->Repaint();
+        if (i == 0) b->SetBounds(pad, y-row-5, width, row);
+        else if (i < 3) b->SetBounds(pad+(i-1)*(half+4), y+4*row+6, half, rh+4);
+        else b->SetBounds(w-pad-card,h-pad-(count+4-i)*rh,card,rh);
+    }
+}
+}
+
 CBasePanel::CBasePanel(CGameUI& host, ScenePreviewInterface* preview, render::ShaderRendererInterface* renderer) :
     vgui2::Panel(NULL, "BaseGameUIPanel"),
     m_Host(host),
@@ -406,6 +579,8 @@ CBasePanel::CBasePanel(CGameUI& host, ScenePreviewInterface* preview, render::Sh
     m_pGameLogo = NULL;
 
     CreateGameMenu();
+    TBInitList();
+    for (int i=0; i<8; ++i) tbActions[i] = new TBAction(this,i);
     // CreateGameLogo();
     CreateBackGround();
     CreateToolbar();
@@ -430,6 +605,8 @@ KeyValues *CBasePanel::GetConsoleControlSettings(void)
 
 CBasePanel::~CBasePanel(void)
 {
+    if (tbRequest.valid()) { tbRequest.wait(); tbRequest = {}; }
+    for (auto& b : tbActions) b = nullptr;
     g_pBasePanel = NULL;
 }
 
@@ -877,6 +1054,8 @@ void CBasePanel::RunFrame(void)
         vgui2::surface()->PaintTraverse(GetVPanel());
 
     UpdateBackgroundState();
+    TBDesktop(!GameUI().IsInLevel() && !g_hLoadingDialog.Get() && !m_bLevelLoading
+        && !m_Host.is_material_editor_open() && m_pGameMenu->IsVisible());
     if (m_pDeveloperTools != nullptr)
     {
         m_pDeveloperTools->Refresh(
@@ -1673,3 +1852,79 @@ void CBasePanel::CloseBaseDialogs(void)
     if (m_hCreateMultiplayerGameDialog.Get())
         m_hCreateMultiplayerGameDialog->Close();
 }
+
+#ifdef _WIN32
+#include <Windows.h>
+#include <winhttp.h>
+#pragma comment(lib, "winhttp.lib")
+namespace {
+struct TBHandle {
+    HINTERNET h;
+    ~TBHandle(){ if (h) WinHttpCloseHandle(h); }
+};
+static std::string TBFetch()
+{
+    TBHandle session{WinHttpOpen(L"TBClient/0.1.0", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
+        WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0)};
+    if (!session.h || !WinHttpSetTimeouts(session.h,3000,3000,3000,4000)) return {};
+    TBHandle host{WinHttpConnect(session.h,L"top-boost.net",INTERNET_DEFAULT_HTTPS_PORT,0)};
+    if (!host.h) return {};
+    TBHandle req{WinHttpOpenRequest(host.h,L"GET",L"/public/get_servers.php?type=gamemenu",
+        nullptr,WINHTTP_NO_REFERER,WINHTTP_DEFAULT_ACCEPT_TYPES,WINHTTP_FLAG_SECURE)};
+    DWORD disable = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES;
+    if (!req.h || !WinHttpSetOption(req.h,WINHTTP_OPTION_DISABLE_FEATURE,&disable,sizeof(disable))
+        || !WinHttpSendRequest(req.h,WINHTTP_NO_ADDITIONAL_HEADERS,0,WINHTTP_NO_REQUEST_DATA,0,0,0)
+        || !WinHttpReceiveResponse(req.h,nullptr)) return {};
+    DWORD status = 0, bytes = sizeof(status);
+    if (!WinHttpQueryHeaders(req.h,WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
+        nullptr,&status,&bytes,nullptr) || status != 200) return {};
+    std::string text;
+    const ULONGLONG start = GetTickCount64();
+    while (GetTickCount64()-start < 6000) {
+        char part[4096];
+        DWORD got = 0;
+        if (!WinHttpReadData(req.h,part,sizeof(part),&got)) return {};
+        if (!got) return text;
+        if (text.size()+got > 65536) return {};
+        text.append(part,got);
+    }
+    return {};
+}
+
+static std::wstring TBCacheFile()
+{
+    wchar_t path[32768];
+    DWORD n = GetModuleFileNameW(nullptr,path,32768);
+    if (!n || n >= 32768) return {};
+    std::wstring file(path,n);
+    return file.substr(0,file.find_last_of(L"\\/")+1) + L"tb-gamemenu.txt";
+}
+static std::string TBReadCache()
+{
+    auto file = TBCacheFile();
+    HANDLE f = CreateFileW(file.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
+    if (f == INVALID_HANDLE_VALUE) return {};
+    std::string result(65537,0);
+    DWORD got = 0;
+    BOOL ok = ReadFile(f,result.data(),65537,&got,nullptr);
+    CloseHandle(f);
+    if (!ok || got > 65536) return {};
+    result.resize(got);
+    return result;
+}
+static bool TBSaveCache(const std::string& text)
+{
+    auto file = TBCacheFile();
+    if (file.empty()) return false;
+    auto temp = file + L"." + std::to_wstring(GetCurrentProcessId()) + L".tmp";
+    HANDLE f = CreateFileW(temp.c_str(),GENERIC_WRITE,0,nullptr,CREATE_NEW,FILE_ATTRIBUTE_NORMAL,nullptr);
+    if (f == INVALID_HANDLE_VALUE) return false;
+    DWORD n = 0;
+    BOOL ok = WriteFile(f,text.data(),static_cast<DWORD>(text.size()),&n,nullptr);
+    CloseHandle(f);
+    if (ok && n == text.size() && MoveFileExW(temp.c_str(),file.c_str(),MOVEFILE_REPLACE_EXISTING|MOVEFILE_WRITE_THROUGH)) return true;
+    DeleteFileW(temp.c_str());
+    return false;
+}
+}
+#endif
