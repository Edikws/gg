@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-polish-010"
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
set "PATCHFILE=build\vs2022\tb-polish.patch"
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
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('TOP-BOOST.NET  /  v0.1.0') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient menu v2: %MODE%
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
echo [ERROR] Expected the first menu.cmd patch. Check BasePanel.cpp.
exit /b 1
:dirty
echo [ERROR] Local BasePanel.cpp edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected menu label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index 084dee6..1b7cb55 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -93,7 +93,8 @@ void CGameMenuItem::ApplySchemeSettings(vgui2::IScheme *pScheme)
         SetFont(pScheme->GetFont("MenuLarge", IsProportional()));
 
     s_tbMenuFont = pScheme->GetFont("DefaultBold", false);
-    SetTextInset(0, 0);
+    SetTextInset(16, 0);
+    SetPaintBackgroundEnabled(true);
     SetArmedSound("UI/buttonrollover.wav");
     SetDepressedSound("UI/buttonclick.wav");
     SetReleasedSound("UI/buttonclickrelease.wav");
@@ -106,7 +107,30 @@ void CGameMenuItem::ApplySchemeSettings(vgui2::IScheme *pScheme)
 
 void CGameMenuItem::PaintBackground(void)
 {
-    BaseClass::PaintBackground();
+    if (GameUI().IsInLevel())
+    {
+        BaseClass::PaintBackground();
+        return;
+    }
+    int w, h;
+    GetSize(w, h);
+    if (w < 36 || h < 10)
+        return;
+    auto* canvas = vgui2::surface();
+    const bool active = IsArmed();
+    canvas->DrawSetColor(active ? 62 : 32, active ? 40 : 36, active ? 28 : 44, 240);
+    canvas->DrawFilledRect(0, 2, w, h - 2);
+    canvas->DrawSetColor(active ? 255 : 79, active ? 137 : 85, active ? 45 : 97, 255);
+    canvas->DrawFilledRect(0, 2, active ? 4 : 2, h - 2);
+    if (active)
+    {
+        const int mid = h / 2;
+        for (int i = -4; i <= 4; ++i)
+        {
+            const int left = w - 16 - (i < 0 ? -i : i);
+            canvas->DrawFilledRect(left, mid + i, left + 2, mid + i + 1);
+        }
+    }
 }
 
 void CGameMenuItem::SetRightAlignedText(bool state)
@@ -157,6 +181,14 @@ public:
         if(Q_strlen(strMenuItemHeight))
             SetMenuItemHeight(atoi(strMenuItemHeight));
 
+        int screenW, screenH;
+        vgui2::surface()->GetScreenSize(screenW, screenH);
+        if (screenW >= 640 && screenH >= 480)
+        {
+            SetFixedWidth(clamp(screenW / 3, 260, 480) - 2 * clamp(screenH / 18, 18, 64));
+            SetMenuItemHeight(clamp(screenH / 15, 34, 54));
+        }
+
         SetBgColor(Color(0, 0, 0, 0));
         SetBorder(NULL);
         SetPaintBackgroundEnabled(false);
@@ -434,23 +466,38 @@ void CBasePanel::PaintBackground(void)
         rect(0, 0, edge, h, 15, 18, 24, 242);
         for (int i = 0; i < 32; ++i)
             rect(edge + i * pad / 8, 0, edge + (i + 1) * pad / 8, h, 15, 18, 24, 242 - i * 7);
-        // Five-column display lettering: TB in orange, CLIENT in white.
-        static constexpr int letters[8][7] = {
-            {31,4,4,4,4,4,4}, {30,17,17,30,17,17,30},
-            {15,16,16,16,16,16,15}, {16,16,16,16,16,16,31},
-            {31,4,4,4,4,4,31}, {31,16,16,30,16,16,31},
-            {17,25,25,21,19,19,17}, {31,4,4,4,4,4,4}
-        };
-        const int unit = clamp((edge - 2 * pad) / 48, 3, 8);
+        const int room = edge - 2 * pad;
+        const int unit = clamp(room / 48, 3, 8);
         const int top = h / 5;
-        for (int k = 0; k < 8; ++k)
-            for (int row = 0; row < 7; ++row)
-                for (int col = 0; col < 5; ++col)
-                    if (letters[k][row] & (16 >> col))
-                    {
-                        int x = pad + (k * 6 + col) * unit, y = top + row * unit;
-                        rect(x, y, x + unit, y + unit, 255, k < 2 ? 134 : 250, k < 2 ? 40 : 245, 255);
-                    }
+        // Reuse one VGUI font per scale, including after resolution changes.
+        static vgui2::HFont faces[9] = {};
+        static bool tried[9] = {};
+        auto& face = faces[unit];
+        if (!tried[unit])
+        {
+            tried[unit] = true;
+            auto font = canvas->CreateFont();
+            int flags = vgui2::ISurface::FONTFLAG_ANTIALIAS | vgui2::ISurface::FONTFLAG_ITALIC;
+            if (font && canvas->AddGlyphSetToFont(font, "Arial", unit * 8, 900, 0, 0, flags, 32, 126))
+                face = font;
+        }
+        auto logo = face ? face : s_tbMenuFont;
+        if (logo)
+        {
+            int tw, th;
+            canvas->GetTextSize(logo, L"TBCLIENT", tw, th);
+            if ((tw > room - 6 || tw <= 0) && s_tbMenuFont)
+                logo = s_tbMenuFont;
+            canvas->GetTextSize(logo, L"TB", tw, th);
+            const int y = top + (8 * unit - th) / 2;
+            canvas->DrawSetTextFont(logo);
+            canvas->DrawSetTextPos(pad, y);
+            canvas->DrawSetTextColor(255, 134, 40, 255);
+            canvas->DrawPrintText(L"TB", 2);
+            canvas->DrawSetTextColor(249, 250, 252, 255);
+            canvas->DrawSetTextPos(pad + tw + 2, y);
+            canvas->DrawPrintText(L"CLIENT", 6);
+        }
         const int line = top + 10 * unit;
         rect(pad, line, edge - pad, line + 1, 80, 85, 94, 255);
         rect(pad, line, pad + 8 * unit, line + 3, 255, 134, 40, 255);
@@ -459,7 +506,7 @@ void CBasePanel::PaintBackground(void)
             canvas->DrawSetTextFont(s_tbMenuFont);
             canvas->DrawSetTextColor(194, 199, 209, 255);
             canvas->DrawSetTextPos(pad, h - pad - canvas->GetFontTall(s_tbMenuFont));
-            const wchar_t label[] = L"TOP-BOOST.NET  /  0.1.0";
+            const wchar_t label[] = L"TOP-BOOST.NET  /  v0.1.0";
             canvas->DrawPrintText(label, wcslen(label));
         }
     }
