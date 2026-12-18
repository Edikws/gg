@echo off
setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0upstream" || exit /b 1
set "SRC=nextclient/gameui/src/GameUi/BasePanel.cpp"
set "DLL=out\bin\Release\cstrike\cl_dlls\GameUI.dll"
set "SAVED=..\out\before-modern-010"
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
set "PATCHFILE=build\vs2022\tb-modern.patch"
powershell.exe -NoProfile -Command "$s=[IO.File]::ReadAllText($env:MENUSCRIPT); [IO.File]::WriteAllText($env:PATCHFILE,$s.Replace([string][char]13,''))" || exit /b 1
if "%MODE%"=="undo" goto undo
powershell.exe -NoProfile -File "%~dp0modern-art.ps1" || exit /b 1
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
powershell.exe -NoProfile -Command "$s=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes((Resolve-Path $env:DLL).Path)); if ($s.Contains('v0.1.0   /   MODERN') -ne ($env:MODE -eq 'apply')) {exit 1}" || goto check_failed
copy /b /y "%DLL%" "%TESTDLL%" >nul || exit /b 1
fc.exe /b "%DLL%" "%TESTDLL%" >nul || exit /b 1
echo [OK] TBClient Modern: %MODE%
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
echo [ERROR] Expected menu-v4.cmd. Check BasePanel.cpp.
exit /b 1
:dirty
echo [ERROR] Local BasePanel.cpp edits detected. Review them before applying.
exit /b 1
:check_failed
echo [ERROR] Unexpected Modern label in GameUI.dll. Close the game and check the build.
exit /b 1

diff --git a/nextclient/gameui/src/GameUi/BasePanel.cpp b/nextclient/gameui/src/GameUi/BasePanel.cpp
index 485a88d..a274400 100644
--- a/nextclient/gameui/src/GameUi/BasePanel.cpp
+++ b/nextclient/gameui/src/GameUi/BasePanel.cpp
@@ -472,6 +472,7 @@ struct TBDetails final : ISteamMatchmakingPingResponse
     unsigned int ip = 0;
     unsigned short port = 0;
     double next = 0;
+    int ping = -1;
     bool failed = false;
 
     void Cancel()
@@ -483,7 +484,7 @@ struct TBDetails final : ISteamMatchmakingPingResponse
     void Reset()
     {
         Cancel();
-        address.clear(); name.clear(); map.clear(); players.clear();
+        address.clear(); name.clear(); map.clear(); players.clear(); ping = -1;
         failed = false;
         next = 0;
     }
@@ -492,6 +493,7 @@ struct TBDetails final : ISteamMatchmakingPingResponse
         if (server.m_NetAdr.GetIP() != ip || server.m_NetAdr.GetConnectionPort() != port) return;
         query = 0;
         failed = false;
+        ping = server.m_nPing;
         name = TBText(server.GetName().c_str());
         map = TBText(server.m_szMap);
         players = std::to_wstring(GetHumanPlayerCount(server)) + L"/" + std::to_wstring(server.m_nMaxPlayers);
@@ -500,7 +502,7 @@ struct TBDetails final : ISteamMatchmakingPingResponse
     {
         query = 0;
         failed = true;
-        name.clear(); map.clear(); players.clear();
+        name.clear(); map.clear(); players.clear(); ping = -1;
     }
     void Tick(const std::string& target, double now)
     {
@@ -526,46 +528,143 @@ struct TBDetails final : ISteamMatchmakingPingResponse
     }
 };
 static TBDetails tbDetails[4];
-static void TBDrawRow(int index, int width, int height, bool hot)
-{
-    if (index < 0 || index >= 4 || index >= static_cast<int>(tbList.size())) return;
-    auto* canvas = vgui2::surface();
-    const auto& info = tbDetails[index];
-    const auto& addr = tbList[index].caption;
-    const int fh = canvas->GetFontTall(s_tbMenuFont);
-    const int top = clamp((height - 2 * fh) / 3, 1, 10);
-    canvas->DrawSetTextFont(s_tbMenuFont);
-    auto draw = [&](const std::wstring& label, int x, int y, int limit) {
-        int tw = 0, th = 0;
-        std::wstring clipped = label.substr(0, 80);
-        canvas->GetTextSize(s_tbMenuFont,clipped.c_str(),tw,th);
-        if (tw > limit)
-        {
-            while (!clipped.empty() && tw > limit - 16)
-            {
-                clipped.pop_back();
-                canvas->GetTextSize(s_tbMenuFont,clipped.c_str(),tw,th);
-            }
-            clipped += L"...";
+// Modern is drawn by VGUI. All geometry uses the live viewport.
+namespace modern {
+struct Layout {
+    int w,h,margin,gap,top,bar,footer,cardY,cardH,quickY,qh;
+    Layout() {
+        vgui2::surface()->GetScreenSize(w,h);
+        margin=clamp(w/42,10,52); gap=clamp(w/100,6,22);
+        top=h/55; bar=clamp(h/14,32,86); footer=clamp(h/12,32,88);
+        cardH=clamp(h*23/100,108,340);
+        cardY=h-footer-cardH-gap;
+        quickY=h*38/100; qh=clamp(h/11,37,100);
+    }
+};
+static void fill(int x,int y,int w,int h,int r,int g,int b,int a=255) {
+    if(w<=0 || h<=0) return;
+    auto* c=vgui2::surface();
+    c->DrawSetColor(r,g,b,a);
+    c->DrawFilledRect(x,y,x+w,y+h);
+}
+static void box(int w,int h,int r,int g,int b,int a=255) {
+    const int n=clamp(h/6,3,10);
+    fill(0,n,w,h-2*n,r,g,b,a);
+    for(int i=0;i<n;++i){
+        int d=(n-i)*(n-i)/(2*n);
+        fill(d,i,w-d*2,1,r,g,b,a);
+        fill(d,h-1-i,w-d*2,1,r,g,b,a);
+    }
+}
+static vgui2::HFont font(int size,bool italic=false) {
+    static vgui2::HFont fonts[2][129]{};
+    static bool tried[2][129]{};
+    size=clamp(size,12,128);
+    auto& f=fonts[italic][size];
+    auto* c=vgui2::surface();
+    if(!tried[italic][size]) {
+        tried[italic][size]=true;
+        auto id=c->CreateFont();
+        int flags=vgui2::ISurface::FONTFLAG_ANTIALIAS;
+        if(italic) flags|=vgui2::ISurface::FONTFLAG_ITALIC;
+        if(id && c->AddGlyphSetToFont(id,"Arial",size,italic?900:700,0,0,flags,32,1279)) f=id;
+    }
+    return f ? f : s_tbMenuFont;
+}
+static int measure(vgui2::HFont f,const std::wstring& str) {
+    int w=0,h=0;
+    vgui2::surface()->GetTextSize(f,str.c_str(),w,h);
+    return w;
+}
+static int text(vgui2::HFont f,std::wstring str,int x,int cy,int width,int rgb=0xfafafa,int align=0) {
+    if(!f || width<4) return 0;
+    auto* c=vgui2::surface();
+    int tw=measure(f,str);
+    if(tw>width){
+        while(!str.empty() && measure(f,str+L"...")>width) str.pop_back();
+        str+=L"..."; tw=measure(f,str);
+    }
+    x+=align==1?(width-tw)/2:(align==2?width-tw:0);
+    c->DrawSetTextFont(f);
+    c->DrawSetTextColor(rgb>>16,(rgb>>8)&255,rgb&255,255);
+    c->DrawSetTextPos(x,cy-c->GetFontTall(f)/2);
+    c->DrawPrintText(str.c_str(),static_cast<int>(str.size()));
+    return tw;
+}
+static void logo(int x,int cy,int room,int size) {
+    auto f=font(size,true);
+    while(size>12 && measure(f,L"TBCLIENT")+5>room){size-=2;f=font(size,true);}
+    int dx=text(f,L"TB",x,cy,room,0xff8428);
+    text(f,L"CLIENT",x+dx+2,cy,room-dx-2);
+}
+static void image(int idx,int x,int y,int w,int h) {
+    static int ids[6]{};
+    static const char* paths[]={"resource/tbmodern1/snow","resource/tbmodern1/winter",
+        "resource/tbmodern1/industrial","resource/tbmodern1/courtyard",
+        "resource/tbmodern1/harbor","resource/tbmodern1/profile"};
+    auto* c=vgui2::surface();
+    if(!ids[idx]){
+        ids[idx]=c->CreateNewTextureID();
+        c->DrawSetTextureFile(ids[idx],paths[idx],1,false);
+    }
+    c->DrawSetColor(255,255,255,255);
+    c->DrawSetTexture(ids[idx]);
+    c->DrawTexturedRect(x,y,x+w,y+h);
+}
+static void background() {
+    Layout l;
+    int w=l.w,h=l.h,m=l.margin;
+    fill(0,0,w,h,5,10,18,25);
+    for(int i=0;i<48;i++){
+        int a=i*w/80,b=(i+1)*w/80;
+        fill(a,0,b-a,h,7,11,18,140- i*  2);
+        int y=h/2+i*h/96, end=h/2+(i+1)*h/96;
+        fill(0,y,w,end-y,7,11,18,clamp(i*7,0,246));
+    }
+    fill(m,l.top,w-2*m,l.bar,12,16,23,229);
+    fill(m,l.top+l.bar-1,w-2*m,1,80,87,95);
+    logo(m+10,l.top+l.bar/2,w/7-16,l.bar/2);
+    logo(2*m,h/4,w*43/100,clamp(w/15,34,124));
+    fill(2*m,h*33/100,w/3,2,110,112,118,130);
+    fill(2*m,h*33/100,w/16,3,255,135,36);
+    fill(m,h-l.footer,w-m*2,1,90,94,106,175);
+    text(font(h/48),L"v0.1.0   /   MODERN",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
+}
+static void card(int i,int w,int h,bool hot) {
+    if(i>=static_cast<int>(tbList.size())) return;
+    const auto& info=tbDetails[i];
+    auto name=info.name.empty()?tbList[i].caption:info.name;
+    auto map=info.map;
+    int art=4;
+    if(map.find(L"xmas")!=std::wstring::npos || map.find(L"winter")!=std::wstring::npos) art=1;
+    else if(map.find(L"snow")!=std::wstring::npos) art=0;
+    else if(map.starts_with(L"zm_")) art=2;
+    else if(map.starts_with(L"hns_") || map.find(L"dust")!=std::wstring::npos) art=3;
+    box(w,h,hot?58:24,hot?41:29,hot?32:37);
+    int cut=h*54/100;
+    image(art,1,1,w-2,cut);
+    for(int j=0;j<12;++j) fill(1,cut-11+j,w-2,1,12,15,21,j*13);
+    int inset=clamp(w/24,6,17);
+    auto title=font(clamp(w/15,13,30),true);
+    auto small=font(clamp(w/20,12,21));
+    text(title,name,inset,h*67/100,w-inset*2,hot?0xff9237:0xffffff);
+    int y=h*86/100;
+    if(info.failed || info.players.empty()){
+        text(small,info.failed?L"\u041d\u0435\u0442 \u043e\u0442\u0432\u0435\u0442\u0430":L"...",inset,y,w-inset*2,0xc2c8d2);
+    } else {
+        auto latency=info.ping>=0?std::to_wstring(info.ping)+L" ms":L"--";
+        int pingWidth=measure(small,latency)+2;
+        int playerWidth=measure(small,info.players)+2;
+        int available=w-2*inset-pingWidth-playerWidth-16;
+        if(available<36){pingWidth=0;available=w-2*inset-playerWidth-8;}
+        text(small,hot?tbList[i].caption:map,inset,y,hot?w-2*inset:available,0xdfe3ea);
+        if(!hot){
+            text(small,info.players,w-inset-playerWidth-(pingWidth?pingWidth+8:0),y,playerWidth);
+            if(pingWidth) text(small,latency,w-inset-pingWidth,y,pingWidth,info.ping<90?0x8fea74:0xffac58,2);
         }
-        canvas->DrawSetTextPos(x,y);
-        canvas->DrawPrintText(clipped.c_str(),static_cast<int>(clipped.size()));
-    };
-    if (hot) canvas->DrawSetTextColor(255,158,75,255);
-    else canvas->DrawSetTextColor(241,243,246,255);
-    draw(info.name.empty() ? addr : info.name,12,top,width-88);
-    if (!info.players.empty())
-    {
-        int tw = 0, th = 0;
-        canvas->GetTextSize(s_tbMenuFont,info.players.c_str(),tw,th);
-        canvas->DrawSetTextColor(255,158,75,255);
-        draw(info.players,width-12-tw,top,65);
-    }
-    canvas->DrawSetTextColor(173,183,198,255);
-    const int bottom = height - top - fh;
-    if (info.failed) draw(L"\u041d\u0435\u0442 \u043e\u0442\u0432\u0435\u0442\u0430",12,bottom,width-24);
-    else if (info.map.empty() && info.players.empty()) draw(L"...",12,bottom,width-24);
-    else draw(info.map + L"   /   " + addr,12,bottom,width-24);
+    }
+    if(hot) fill(5,h-3,w-10,3,255,124,26);
+}
 }
 
 class TBAction final : public vgui2::Button
@@ -581,7 +680,16 @@ public:
     void FireActionSignal() override
     {
         if (GameUI().IsInLevel()) return;
-        if (id_ == 1 || id_ == 2)
+        if (id_ >= 8 && id_ <= 12) {
+            auto* base = BasePanel();
+            if (!base) return;
+            if (id_ == 8) base->OnOpenCreateMultiplayerGameDialog();
+            if (id_ == 9) base->OnOpenServerBrowser();
+            if (id_ == 10 || id_ == 12) base->OnOpenOptionsDialog();
+            if (id_ == 11) base->OnOpenQuitConfirmationDialog();
+            return;
+        }
+        if (id_ == 1 || id_ == 2 || id_ == 13)
         {
             vgui2::system()->ShellExecute("open", id_ == 1 ? "https://top-boost.net/" : "https://t.me/topboostnet");
             return;
@@ -599,31 +707,63 @@ public:
     void Paint() override
     {
         if (!s_tbMenuFont) return;
-        int w, h;
+        int w,h;
         GetSize(w,h);
-        auto* c = vgui2::surface();
-        bool hot = id_ != 3 && IsArmed();
-        if (id_ == 0) c->DrawSetColor(255, hot ? 166 : 131, hot ? 72 : 36, 255);
-        else c->DrawSetColor(hot ? 55 : 23, hot ? 42 : 27, hot ? 35 : 34, 244);
-        c->DrawFilledRect(0, 1, w, h-1);
-        if (id_ >= 4) { TBDrawRow(id_-4,w,h,hot); return; }
-        const wchar_t* label = L"";
-        if (id_ == 0) label = L"\u0411\u042b\u0421\u0422\u0420\u0410\u042f \u0418\u0413\u0420\u0410";
-        if (id_ == 1) label = L"TOP-BOOST.NET";
-        if (id_ == 2) label = L"Telegram";
-        if (id_ == 3) label = tbStatus;
-        c->DrawSetTextFont(s_tbMenuFont);
-        if (id_ == 0) c->DrawSetTextColor(18,20,25,255);
-        else if (hot || id_ == 3) c->DrawSetTextColor(255,151,68,255);
-        else c->DrawSetTextColor(234,237,242,255);
-        int tw,th;
-        c->GetTextSize(s_tbMenuFont,label,tw,th);
-        c->DrawSetTextPos(id_ < 3 ? (w-tw)/2 : 14, (h-th)/2);
-        c->DrawPrintText(label, wcslen(label));
+        const bool hot=IsArmed();
+        modern::Layout l;
+        const auto mapFont=modern::font(clamp(l.w/79,12,25));
+        const int color=hot?0xff942f:0xf7f8fa;
+        if(id_==0){
+            modern::box(w,h,255,hot?154:116,hot?48:12);
+            const int x=w/9, r=h/7;
+            for(int i=-r;i<=r;++i) modern::fill(x,h/2+i,2+(r-(i<0?-i:i))*3/2,1,255,255,255);
+            modern::text(modern::font(h*43/100),L"\u0411\u044b\u0441\u0442\u0440\u0430\u044f \u0438\u0433\u0440\u0430",w/6,h/2,w*3/4,0xffffff,1);
+        } else if(id_<=2){
+            modern::text(mapFont,id_==1?L"TOP-BOOST.NET":L"Telegram",0,h/2,w,color);
+        } else if(id_==3){
+            auto f=modern::font(clamp(l.h/34,14,30),true);
+            int x=modern::text(f,L"GAMEMENU",0,h/2,w/2);
+            std::wstring status(tbStatus);
+            auto pos=status.find_last_of(L' ');
+            status=status.substr(pos+1);
+            if(status==L"SAVE") status=L"NO SAVE";
+            modern::text(mapFont,status,x+20,h/2,w/2,status==L"LIVE"?0x88ec67:0xffac5b);
+            modern::fill(x+112,h/2,w-x-112,1,102,109,122,150);
+        } else if(id_<8){
+            modern::card(id_-4,w,h,hot);
+        } else if(id_<12){
+            const wchar_t* nav[]={L"\u041d\u043e\u0432\u0430\u044f \u0438\u0433\u0440\u0430",L"\u041d\u0430\u0439\u0442\u0438 \u0441\u0435\u0440\u0432\u0435\u0440\u044b",L"\u041d\u0430\u0441\u0442\u0440\u043e\u0439\u043a\u0438",L"\u0412\u044b\u0445\u043e\u0434"};
+            if(hot){
+                modern::fill(0,0,w,h,255,136,40,22);
+                modern::fill(w/5,h-3,w*3/5,3,255,136,40);
+            }
+            int a=w>135?24:0;
+            if(a){
+                int x=8,y=h/2;
+                auto bar=[&](int dx,int dy,int ww,int hh){
+                    modern::fill(x+dx,y+dy,ww,hh,252,hot?143:244,hot?49:244);
+                };
+                if(id_==8){bar(0,-1,14,2);bar(6,-7,2,14);}
+                if(id_==9){for(int j=-6;j<=6;j+=6){bar(0,j,3,3);bar(5,j,11,3);}}
+                if(id_==10){for(int j=-6;j<=6;j+=6){bar(0,j,16,1);bar(j==0?10:3,j-2,3,5);}}
+                if(id_==11){bar(0,-8,2,16);bar(0,-8,8,2);bar(0,6,8,2);bar(6,-1,10,2);
+                    for(int j=-4;j<=4;++j)bar(15-(j<0?-j:j),j,2,1);}
+            }
+            modern::text(mapFont,nav[id_-8],a,h/2,w-a,color,1);
+        } else if(id_==12){
+            int d=h*2/3;
+            modern::image(5,2,(h-d)/2,d,d);
+            const char* nick=engine->pfnGetCvarString("name");
+            auto name=nick && *nick?TBText(nick):std::wstring(L"Player");
+            modern::text(mapFont,name,d+10,h/2,w-d-12,color);
+        } else {
+            modern::fill(1,3,3,h-6,255,132,33);
+            modern::text(modern::font(l.h/54),L"\u041d\u041e\u0412\u041e\u0421\u0422\u0418",13,h/4,w-16,0xbfc6cf);
+            modern::text(mapFont,L"TOP-BOOST  /  Telegram",13,h*7/10,w-16,color);
+        }
     }
 };
-static TBAction* tbActions[8]{};
-
+static TBAction* tbActions[14]{};
 
 static void TBDesktop(bool show)
 {
@@ -634,34 +774,36 @@ static void TBDesktop(bool show)
         return;
     }
     TBRefresh();
-    int w,h;
-    vgui2::surface()->GetScreenSize(w,h);
-    const int pad = clamp(h/18,18,64);
-    const int width = clamp(w/3,260,480) - 2*pad;
-    const int row = clamp(h/15,34,54);
-    const int y = h*2/5;
-    const int half = (width-4)/2;
-    const int rh = clamp(h/22,26,40);
-    const int count = tbList.size() > 4 ? 4 : static_cast<int>(tbList.size());
-    const int card = clamp(w*31/100,250,470);
-    const int detailH = clamp(h/13,42,64);
-    const double now = engine->GetAbsoluteTime();
-    for (int i=0; i<4; ++i)
-    {
-        if (i<count) tbDetails[i].Tick(tbList[i].endpoint,now);
-        else if (!tbDetails[i].address.empty()) tbDetails[i].Reset();
-    }
-    for (int i=0; i<8; ++i)
-    {
-        auto* b = tbActions[i];
-        const bool present = i < count+4;
-        if (b->IsVisible() != present) b->SetVisible(present);
-        if (!present) continue;
-        if (i >= 3) b->Repaint();
-        if (i == 0) b->SetBounds(pad, y-row-5, width, row);
-        else if (i < 3) b->SetBounds(pad+(i-1)*(half+4), y+4*row+6, half, rh+4);
-        else if (i == 3) b->SetBounds(w-pad-card,h-pad-count*detailH-rh,card,rh);
-        else b->SetBounds(w-pad-card,h-pad-(count+4-i)*detailH,card,detailH);
+    modern::Layout l;
+    int m=l.margin,g=l.gap;
+    int nav=l.w/6;
+    int panel=l.w-2*m;
+    int avail=panel-2*nav;
+    int start=m+nav;
+    int cards=(panel-3*g)/4;
+    int count=tbList.size()>4?4:static_cast<int>(tbList.size());
+    const double now=engine->GetAbsoluteTime();
+    for(int i=0;i<4;++i){
+        if(i<count) tbDetails[i].Tick(tbList[i].endpoint,now);
+        else if(!tbDetails[i].address.empty()) tbDetails[i].Reset();
+    }
+    for(int i=0;i<14;++i){
+        auto* b=tbActions[i];
+        bool present=i<4 || i>=8 || i<4+count;
+        if(b->IsVisible()!=present) b->SetVisible(present);
+        if(!present) continue;
+        if(i==0) b->SetBounds(2*m,l.quickY,l.w*28/100,l.qh);
+        else if(i<=2) b->SetBounds(m+(i-1)*nav,l.h-l.footer,nav,l.footer);
+        else if(i==3) b->SetBounds(m,l.cardY-l.bar,panel,l.bar);
+        else if(i<8) b->SetBounds(m+(i-4)*(cards+g),l.cardY,cards,l.cardH);
+        else if(i<12) {
+            const int weights[]={0,26,58,84,100};
+            int j=i-8;
+            b->SetBounds(start+avail*weights[j]/100,l.top,avail*(weights[j+1]-weights[j])/100,l.bar);
+        }
+        else if(i==12) b->SetBounds(l.w-m-nav,l.top,nav,l.bar);
+        else b->SetBounds(2*m,l.quickY+l.qh+g,l.w/3,l.bar);
+        if(i>=3) b->Repaint();
     }
 }
 }
@@ -696,7 +838,7 @@ CBasePanel::CBasePanel(CGameUI& host, ScenePreviewInterface* preview, render::Sh
 
     CreateGameMenu();
     TBInitList();
-    for (int i=0; i<8; ++i) tbActions[i] = new TBAction(this,i);
+    for (int i=0; i<14; ++i) tbActions[i] = new TBAction(this,i);
     // CreateGameLogo();
     CreateBackGround();
     CreateToolbar();
@@ -743,67 +885,8 @@ void CBasePanel::PaintBackground(void)
         DrawBackgroundImage();
     }
 
-    // TBClient desktop. Keep the stock loading and in-game screens.
     if (!GameUI().IsInLevel() && !g_hLoadingDialog.Get() && !m_bLevelLoading)
-    {
-        auto* canvas = vgui2::surface();
-        int w, h;
-        canvas->GetScreenSize(w, h);
-        const int pad = clamp(h / 18, 18, 64);
-        const int edge = clamp(w / 3, 260, 480);
-        auto rect = [canvas](int x, int y, int right, int bottom, int r, int g, int b, int a)
-        {
-            canvas->DrawSetColor(r, g, b, a);
-            canvas->DrawFilledRect(x, y, right, bottom);
-        };
-        rect(0, 0, w, h, 7, 10, 16, 84);
-        rect(0, 0, edge, h, 15, 18, 24, 242);
-        for (int i = 0; i < 32; ++i)
-            rect(edge + i * pad / 8, 0, edge + (i + 1) * pad / 8, h, 15, 18, 24, 242 - i * 7);
-        const int room = edge - 2 * pad;
-        const int unit = clamp(room / 48, 3, 8);
-        const int top = h / 5;
-        // Reuse one VGUI font per scale, including after resolution changes.
-        static vgui2::HFont faces[9] = {};
-        static bool tried[9] = {};
-        auto& face = faces[unit];
-        if (!tried[unit])
-        {
-            tried[unit] = true;
-            auto font = canvas->CreateFont();
-            int flags = vgui2::ISurface::FONTFLAG_ANTIALIAS | vgui2::ISurface::FONTFLAG_ITALIC;
-            if (font && canvas->AddGlyphSetToFont(font, "Arial", unit * 8, 900, 0, 0, flags, 32, 126))
-                face = font;
-        }
-        auto logo = face ? face : s_tbMenuFont;
-        if (logo)
-        {
-            int tw, th;
-            canvas->GetTextSize(logo, L"TBCLIENT", tw, th);
-            if ((tw > room - 6 || tw <= 0) && s_tbMenuFont)
-                logo = s_tbMenuFont;
-            canvas->GetTextSize(logo, L"TB", tw, th);
-            const int y = top + (8 * unit - th) / 2;
-            canvas->DrawSetTextFont(logo);
-            canvas->DrawSetTextPos(pad, y);
-            canvas->DrawSetTextColor(255, 134, 40, 255);
-            canvas->DrawPrintText(L"TB", 2);
-            canvas->DrawSetTextColor(249, 250, 252, 255);
-            canvas->DrawSetTextPos(pad + tw + 2, y);
-            canvas->DrawPrintText(L"CLIENT", 6);
-        }
-        const int line = top + 10 * unit;
-        rect(pad, line, edge - pad, line + 1, 80, 85, 94, 255);
-        rect(pad, line, pad + 8 * unit, line + 3, 255, 134, 40, 255);
-        if (s_tbMenuFont)
-        {
-            canvas->DrawSetTextFont(s_tbMenuFont);
-            canvas->DrawSetTextColor(194, 199, 209, 255);
-            canvas->DrawSetTextPos(pad, h - pad - canvas->GetFontTall(s_tbMenuFont));
-            const wchar_t label[] = L"TOP-BOOST.NET  /  v0.1.0";
-            canvas->DrawPrintText(label, wcslen(label));
-        }
-    }
+        modern::background();
 
     if (m_flBackgroundFillAlpha)
     {
@@ -1212,7 +1295,7 @@ void CBasePanel::PerformLayout(void)
         m_pGameLogo->SetPos(m_iGameMenuPos.x + m_pGameLogo->GetOffsetX(), idealMenuY - m_pGameLogo->GetTall() + m_pGameLogo->GetOffsetY());
 
     const int menuX = GameUI().IsInLevel() ? m_iGameMenuPos.x : clamp(tall / 18, 18, 64);
-    m_pGameMenu->SetPos(menuX, idealMenuY);
+    m_pGameMenu->SetPos(GameUI().IsInLevel() ? menuX : -menuWide - wide, idealMenuY);
 
     if (m_bInitialLoading)
     {
