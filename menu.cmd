@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-menu-010"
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
set "PATCHFILE=build\vs2022\tb-menu.patch"
powershell.exe -NoProfile -Command "$s=[IO.File]::ReadAllText($env:MENUSCRIPT); [IO.File]::WriteAllText($env:PATCHFILE,$s.Replace([string][char]13,''))" || exit /b 1
if "%MODE%"=="undo" goto undo
git apply --reverse --check --ignore-space-change "%PATCHFILE%" 2>nul && goto compile
git diff --quiet HEAD -- "%SRC%" || goto dirty
git apply --check --ignore-space-change "%PATCHFILE%" || exit /b 1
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
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('TOP-BOOST.NET  /  0.1.0') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient menu: %MODE%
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
:dirty
echo [ERROR] Local BasePanel.cpp edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected menu label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index f2a4594..084dee6 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -46,6 +46,7 @@
 // undef windows stuff
 #undef PostMessage
 
+static vgui2::HFont s_tbMenuFont = 0;
 static CBasePanel *g_pBasePanel = NULL;
 static float g_flAnimationPadding = 0.01f;
 
@@ -70,13 +71,12 @@ void CGameMenuItem::ApplySchemeSettings(vgui2::IScheme *pScheme)
 
     auto bwFgColor = GetSchemeColor("InGameDesktop/MenuColor", pScheme);
     auto bwFgDefaultColor = bwFgColor;
-    auto bwFgArmedColor = GetSchemeColor("InGameDesktop/ArmedMenuColor", pScheme);
     auto bwDepressedColor = GetSchemeColor("InGameDesktop/DepressedMenuColor", pScheme);
 
     SetFgColor(GetSchemeColor("MainMenu.TextColor", bwFgColor, pScheme));
     SetBgColor(Color(0, 0, 0, 0));
     SetDefaultColor(GetSchemeColor("MainMenu.TextColor", bwFgDefaultColor, pScheme), Color(255, 255, 255, 255));
-    SetArmedColor(GetSchemeColor("MainMenu.ArmedTextColor", bwFgArmedColor, pScheme), Color(200, 200, 200, 200));
+    SetArmedColor(Color(255, 148, 58, 255), Color(200, 200, 200, 200));
     SetDepressedColor(GetSchemeColor("MainMenu.DepressedTextColor", bwDepressedColor, pScheme), Color(75, 75, 75, 200));
     SetContentAlignment(Label::a_west);
 
@@ -92,6 +92,7 @@ void CGameMenuItem::ApplySchemeSettings(vgui2::IScheme *pScheme)
     else
         SetFont(pScheme->GetFont("MenuLarge", IsProportional()));
 
+    s_tbMenuFont = pScheme->GetFont("DefaultBold", false);
     SetTextInset(0, 0);
     SetArmedSound("UI/buttonrollover.wav");
     SetDepressedSound("UI/buttonclick.wav");
@@ -416,6 +417,53 @@ void CBasePanel::PaintBackground(void)
         DrawBackgroundImage();
     }
 
+    // TBClient desktop. Keep the stock loading and in-game screens.
+    if (!GameUI().IsInLevel() && !g_hLoadingDialog.Get() && !m_bLevelLoading)
+    {
+        auto* canvas = vgui2::surface();
+        int w, h;
+        canvas->GetScreenSize(w, h);
+        const int pad = clamp(h / 18, 18, 64);
+        const int edge = clamp(w / 3, 260, 480);
+        auto rect = [canvas](int x, int y, int right, int bottom, int r, int g, int b, int a)
+        {
+            canvas->DrawSetColor(r, g, b, a);
+            canvas->DrawFilledRect(x, y, right, bottom);
+        };
+        rect(0, 0, w, h, 7, 10, 16, 84);
+        rect(0, 0, edge, h, 15, 18, 24, 242);
+        for (int i = 0; i < 32; ++i)
+            rect(edge + i * pad / 8, 0, edge + (i + 1) * pad / 8, h, 15, 18, 24, 242 - i * 7);
+        // Five-column display lettering: TB in orange, CLIENT in white.
+        static constexpr int letters[8][7] = {
+            {31,4,4,4,4,4,4}, {30,17,17,30,17,17,30},
+            {15,16,16,16,16,16,15}, {16,16,16,16,16,16,31},
+            {31,4,4,4,4,4,31}, {31,16,16,30,16,16,31},
+            {17,25,25,21,19,19,17}, {31,4,4,4,4,4,4}
+        };
+        const int unit = clamp((edge - 2 * pad) / 48, 3, 8);
+        const int top = h / 5;
+        for (int k = 0; k < 8; ++k)
+            for (int row = 0; row < 7; ++row)
+                for (int col = 0; col < 5; ++col)
+                    if (letters[k][row] & (16 >> col))
+                    {
+                        int x = pad + (k * 6 + col) * unit, y = top + row * unit;
+                        rect(x, y, x + unit, y + unit, 255, k < 2 ? 134 : 250, k < 2 ? 40 : 245, 255);
+                    }
+        const int line = top + 10 * unit;
+        rect(pad, line, edge - pad, line + 1, 80, 85, 94, 255);
+        rect(pad, line, pad + 8 * unit, line + 3, 255, 134, 40, 255);
+        if (s_tbMenuFont)
+        {
+            canvas->DrawSetTextFont(s_tbMenuFont);
+            canvas->DrawSetTextColor(194, 199, 209, 255);
+            canvas->DrawSetTextPos(pad, h - pad - canvas->GetFontTall(s_tbMenuFont));
+            const wchar_t label[] = L"TOP-BOOST.NET  /  0.1.0";
+            canvas->DrawPrintText(label, wcslen(label));
+        }
+    }
+
     if (m_flBackgroundFillAlpha)
     {
         int swide, stall;
@@ -807,6 +855,8 @@ void CBasePanel::PerformLayout(void)
 
     int idealMenuY = tall - menuTall - m_iGameMenuInset;
     //int idealMenuY = tall / 2 - menuTall/2 - m_iGameMenuInset;
+    if (!GameUI().IsInLevel() && menuTall < tall / 2)
+        idealMenuY = tall * 2 / 5;
     int yDiff = idealMenuY - m_iGameMenuPos.y;
 
     for (int i = 0; i < m_pGameMenuButtons.Count(); ++i)
@@ -818,7 +868,8 @@ void CBasePanel::PerformLayout(void)
     if (m_pGameLogo)
         m_pGameLogo->SetPos(m_iGameMenuPos.x + m_pGameLogo->GetOffsetX(), idealMenuY - m_pGameLogo->GetTall() + m_pGameLogo->GetOffsetY());
 
-    m_pGameMenu->SetPos(m_iGameMenuPos.x, idealMenuY);
+    const int menuX = GameUI().IsInLevel() ? m_iGameMenuPos.x : clamp(tall / 18, 18, 64);
+    m_pGameMenu->SetPos(menuX, idealMenuY);
 
     if (m_bInitialLoading)
     {
