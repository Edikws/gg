@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-cancel-fix-010"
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
set "PATCHFILE=build\vs2022\tb-cancel-fix.patch"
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
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('v0.1.0  /  MODERN R2') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient Modern R2: %MODE%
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
echo [ERROR] Expected menu-modern.cmd. Check local changes in GameUi.
exit /b 1
:dirty
echo [ERROR] Staged GameUi edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected Modern label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index a274400..db0703a 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -628,7 +628,7 @@ static void background() {
     fill(2*m,h*33/100,w/3,2,110,112,118,130);
     fill(2*m,h*33/100,w/16,3,255,135,36);
     fill(m,h-l.footer,w-m*2,1,90,94,106,175);
-    text(font(h/48),L"v0.1.0   /   MODERN",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
+    text(font(h/48),L"v0.1.0  /  MODERN R2",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
 }
 static void card(int i,int w,int h,bool hot) {
     if(i>=static_cast<int>(tbList.size())) return;
@@ -869,6 +869,13 @@ CBasePanel::~CBasePanel(void)
     g_pBasePanel = NULL;
 }
 
+// A closed VGUI dialog can keep its handle until the next frame.
+static bool TBShowDesktop(bool loading, bool editor)
+{
+    auto* dialog = g_hLoadingDialog.Get();
+    return !loading && !editor && !GameUI().IsInLevel() && !(dialog && dialog->IsVisible());
+}
+
 void CBasePanel::PaintBackground(void)
 {
     if (!m_hOptionsDialog.Get())
@@ -885,7 +892,7 @@ void CBasePanel::PaintBackground(void)
         DrawBackgroundImage();
     }
 
-    if (!GameUI().IsInLevel() && !g_hLoadingDialog.Get() && !m_bLevelLoading)
+    if (TBShowDesktop(m_bLevelLoading, m_Host.is_material_editor_open()))
         modern::background();
 
     if (m_flBackgroundFillAlpha)
@@ -1254,8 +1261,7 @@ void CBasePanel::RunFrame(void)
         vgui2::surface()->PaintTraverse(GetVPanel());
 
     UpdateBackgroundState();
-    TBDesktop(!GameUI().IsInLevel() && !g_hLoadingDialog.Get() && !m_bLevelLoading
-        && !m_Host.is_material_editor_open() && m_pGameMenu->IsVisible());
+    TBDesktop(TBShowDesktop(m_bLevelLoading, m_Host.is_material_editor_open()));
     if (m_pDeveloperTools != nullptr)
     {
         m_pDeveloperTools->Refresh(
diff --git a/nextclient/gameui/src/GameUi/GameUi.cpp b/nextclient/gameui/src/GameUi/GameUi.cpp
index f3d0caf..38718d7 100644
--- a/nextclient/gameui/src/GameUi/GameUi.cpp
+++ b/nextclient/gameui/src/GameUi/GameUi.cpp
@@ -476,6 +476,10 @@ int CGameUI::HasExclusiveInput(void)
 
 void CGameUI::RunFrame(void)
 {
+    // Recover when the progress panel was destroyed without a completion callback.
+    if (m_bLoadlingLevel && !g_hLoadingDialog.Get() && !IsInLevel())
+        ResetLoadingState();
+
     if (is_material_editor_open() && (m_bLoadlingLevel || g_pScenePreview == nullptr || !g_pScenePreview->is_authoring_available()))
     {
         CloseMaterialEditDialog();
@@ -516,6 +520,7 @@ void CGameUI::ConnectToServer(const char *game, int IP, int port)
 
 void CGameUI::DisconnectFromServer(void)
 {
+    ResetLoadingState();
     CloseMaterialEditDialog();
     CloseHudRadarDialog();
     ClosePanelOverGame();
@@ -618,11 +623,18 @@ void CGameUI::LoadingStarted(const char *resourceType, const char *resourceName)
     BasePanel()->OnLevelLoadingStarted(resourceName);
 }
 
-void CGameUI::LoadingFinished(const char *resourceType, const char *resourceName)
+// Aborting a connection does not always deliver LoadingFinished.
+// Reset both flags without hiding the UI or closing a visible error dialog.
+void CGameUI::ResetLoadingState()
 {
     m_bLoadlingLevel = false;
+    if (BasePanel())
+        BasePanel()->OnLevelLoadingFinished();
+}
 
-    BasePanel()->OnLevelLoadingFinished();
+void CGameUI::LoadingFinished(const char *resourceType, const char *resourceName)
+{
+    ResetLoadingState();
     g_pBaseUI->HideGameUI();
 }
 
@@ -648,6 +660,8 @@ int CGameUI::ContinueProgressBar(int progressPoint, float progressFraction)
 
 void CGameUI::StopProgressBar(bool bError, const char *failureReason, const char *extendedReason)
 {
+    if (bError)
+        ResetLoadingState();
     if (!g_hLoadingDialog.Get() && bError)
         g_hLoadingDialog = new CLoadingDialog(BasePanel());
 
diff --git a/nextclient/gameui/src/GameUi/GameUi.h b/nextclient/gameui/src/GameUi/GameUi.h
index b6c6888..9425c8f 100644
--- a/nextclient/gameui/src/GameUi/GameUi.h
+++ b/nextclient/gameui/src/GameUi/GameUi.h
@@ -108,6 +108,7 @@ public:
 
 public:
     bool IsInLevel();
+    void ResetLoadingState();
     bool IsInMultiplayer();
 
 private:
diff --git a/nextclient/gameui/src/GameUi/LoadingDialog.cpp b/nextclient/gameui/src/GameUi/LoadingDialog.cpp
index a7d87fd..177476a 100644
--- a/nextclient/gameui/src/GameUi/LoadingDialog.cpp
+++ b/nextclient/gameui/src/GameUi/LoadingDialog.cpp
@@ -389,6 +389,7 @@ void CLoadingDialog::OnCommand(const char *command)
 {
     if (!stricmp(command, "Cancel"))
     {
+        GameUI().ResetLoadingState();
         engine->pfnClientCmd("disconnect\n");
 
         Close();
