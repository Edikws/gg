// Offline. g++ -std=c++20 -Wall -Wextra -Werror PanelTests.cpp -o panel-tests
// Compile the actual desktop against a minimal VGUI/game double. No Windows SDK,
// game assets, network access or native calls are required.
#include <algorithm>
#include <cstdlib>
#include <format>
#include <iostream>
#include <string>
#include <string_view>
#include <vector>

using std::clamp;
#define CHECK(expr) do { if (!(expr)) { \
    std::cerr << "Line " << __LINE__ << ": " #expr "\n"; std::exit(1); \
} } while (false)

struct Rect {
    int x{}, y{}, w{}, h{};
    bool overlaps(const Rect& b) const {
        return x < b.x+b.w && b.x < x+w && y < b.y+b.h && b.y < y+h;
    }
};
static std::vector<std::string> events;
static std::string snapshot;
static int reads, paints;

namespace vgui2 {
using HFont = int;
struct ISurface {
    enum { FONTFLAG_ANTIALIAS=1, FONTFLAG_ITALIC=2 };
    int width{}, height{}, clipW{}, clipH{}, texture{};
    std::vector<int> fonts{0, 12};
    std::vector<std::string> paths{""};
    std::vector<std::wstring> labels;
    std::vector<std::string> images;
    void GetScreenSize(int& w, int& h) { w=width; h=height; }
    void DrawSetColor(int, int, int, int) {}
    void DrawFilledRect(int x, int y, int right, int bottom) {
        CHECK(x >= 0 && x < right && right <= clipW);
        CHECK(y >= 0 && y < bottom && bottom <= clipH);
    }
    HFont CreateFont() { fonts.push_back(0); return static_cast<int>(fonts.size()-1); }
    bool AddGlyphSetToFont(HFont f, const char*, int size, int, int, int, int, int, int) {
        fonts.at(f)=size;
        return true;
    }
    int GetFontTall(HFont f) { return fonts.at(f); }
    void GetTextSize(HFont f, std::wstring_view s, int& w, int& h) {
        h=GetFontTall(f);
        w=static_cast<int>(s.size())*h/2; // Approximate metrics, not a rendering oracle.
    }
    void DrawSetTextFont(HFont) {}
    void DrawSetTextColor(int, int, int, int) {}
    void DrawSetTextPos(int, int) {}
    void DrawPrintText(const wchar_t* s, int n) { labels.emplace_back(s,n); }
    int CreateNewTextureID() { paths.emplace_back(); return static_cast<int>(paths.size()-1); }
    void DrawSetTextureFile(int id, const char* path, int, bool) { paths.at(id)=path; }
    void DrawSetTexture(int id) { texture=id; }
    void DrawTexturedRect(int x, int y, int right, int bottom) {
        DrawFilledRect(x,y,right,bottom);
        images.push_back(paths.at(texture));
    }
} screen;
ISurface* surface() { return &screen; }
struct System {
    void ShellExecute(std::string_view verb, const char* url) {
        CHECK(verb=="open");
        events.emplace_back(url);
    }
};
System* system() { static System instance; return &instance; }
struct Panel {
    bool visible=true;
    bool IsVisible() const { return visible; }
    void SetVisible(bool value) { visible=value; }
};
struct Button : Panel {
    Rect bounds;
    bool armed=false;
    Button(Panel*, const char*, const char*) {}
    virtual ~Button() = default;
    virtual void FireActionSignal() = 0;
    virtual void Paint() = 0;
    void SetPaintBorderEnabled(bool) {}
    void SetPaintBackgroundEnabled(bool) {}
    bool IsArmed() const { return armed; }
    void GetSize(int& w, int& h) { w=bounds.w; h=bounds.h; }
    void SetBounds(int x, int y, int w, int h) { bounds={x,y,w,h}; }
    void Repaint() {}
};
}

struct Game {
    bool inLevel=false;
    double now=0;
    bool IsInLevel() const { return inLevel; }
    double GetAbsoluteTime() const { return now; }
    const char* pfnGetCvarString(std::string_view key) { CHECK(key=="name"); return "Player"; }
    void pfnClientCmd(const char* cmd) { events.emplace_back(cmd); }
    void ActivateServerBrowser() { events.emplace_back("browser"); }
} game;
static Game* engine=&game;
Game& GameUI() { return game; }
struct DialogHandle {
    vgui2::Panel* ptr=nullptr;
    vgui2::Panel* Get() const { return ptr; }
} g_hLoadingDialog;
struct Desktop : vgui2::Panel {
    void OnOpenCreateMultiplayerGameDialog() { events.emplace_back("new"); }
    void OnOpenServerBrowser() { events.emplace_back("find"); }
    void OnOpenQuitConfirmationDialog() { events.emplace_back("quit"); }
    void OnOpenOptionsDialog(const char* tab=nullptr) { events.emplace_back(tab?tab:"options"); }
} desktop;
Desktop* BasePanel() { return &desktop; }
enum class GuiConnectionSource { GameMenu };
struct servernetadr_t {
    unsigned int ip;
    unsigned short query, port;
    void Init(unsigned int a, unsigned short q, unsigned short p) { ip=a; query=q; port=p; }
};
struct Next {
    servernetadr_t last{};
    // Match the 2.4.0 interface exactly. A fourth argument must fail to compile.
    void SetLastConnectionInfo(servernetadr_t a, GuiConnectionSource source, const char* map) {
        CHECK(source==GuiConnectionSource::GameMenu && map && !*map);
        last=a;
        events.emplace_back("selected");
    }
} nextUI;
Next& GameUINext() { return nextUI; }

#include "ModernPanel.inc"

namespace {
static std::wstring TBText(const char* text) { return {text, text+std::string_view(text).size()}; }
static std::string TBReadCards() { ++reads; return snapshot; }
static void TBFirstPaint() { ++paints; }
}

static void checkLayout(int w, int h, bool compact) {
    auto& s=vgui2::screen;
    s.clipW=s.width=w;
    s.clipH=s.height=h;
    s.labels.clear();
    s.images.clear();
    tbCompact=compact;
    TBDesktop(TBShowDesktop(false));
    modern::background();
    const int before=paints;
    for (int i=0; i<14; ++i) {
        auto& button=*tbActions[i];
        CHECK(button.IsVisible());
        const auto r=button.bounds;
        CHECK(r.x>=0 && r.y>=0 && r.w>0 && r.h>0 && r.x+r.w<=w && r.y+r.h<=h);
        for (int j=0; j<i; ++j) CHECK(!r.overlaps(tbActions[j]->bounds));
        if (i>4 && i<8) CHECK(r.x>tbActions[i-1]->bounds.x && r.y==tbActions[4]->bounds.y);
        s.clipW=r.w;
        s.clipH=r.h;
        for (bool armed : {false,true}) { button.armed=armed; button.Paint(); }
    }
    CHECK(paints>before);
    for (auto label : {L"2.4.0  /  MODERN R3.2",L"LIVE",L"Alpha",L"12/32",L"Player"})
        CHECK(std::find(s.labels.begin(),s.labels.end(),label)!=s.labels.end());
    for (auto path : {"snow","winter","industrial","courtyard","profile"})
        CHECK(std::find(s.images.begin(),s.images.end(),std::string("resource/tbmodern1/")+path)!=s.images.end());
    CHECK(events.empty());
}

static void checkConnect(int id, const std::string& endpoint, unsigned int ip, unsigned short port) {
    events.clear();
    tbActions[id]->FireActionSignal();
    CHECK(events.size()==2 && events[0]=="selected" && events[1]=="connect "+endpoint+"\n");
    CHECK(nextUI.last.ip==ip && nextUI.last.query==port && nextUI.last.port==port);
}

int main() {
    TBInitList();
    for (int i=0; i<14; ++i) {
        tbActions[i]=new TBAction(&desktop,i);
        CHECK(!tbActions[i]->IsVisible());
    }
    s_tbMenuFont=1;
    snapshot="91.211.118.106:27015\t12\t32\t31\tAlpha\tde_snow\n"
             "57.128.252.192:27018\t9\t32\t41\tName; quit\twinter\n"
             "57.128.252.192:27015\t2\t15\t95\tThird\tzm_test\n"
             "57.128.252.192:27016\t1\t24\t20\tFourth\tde_dust2\n";
    for (bool compact : {false,true}) {
        checkLayout(640,480,compact);
        checkLayout(1024,768,compact);
        checkLayout(1920,1080,compact);
        checkLayout(2560,1440,compact);
    }
    CHECK(reads==1);
    checkConnect(0,"91.211.118.106:27015",0x5bd3766a,27015);
    checkConnect(4,"91.211.118.106:27015",0x5bd3766a,27015);
    checkConnect(5,"57.128.252.192:27018",0x3980fcc0,27018);
    checkConnect(6,"57.128.252.192:27015",0x3980fcc0,27015);
    checkConnect(7,"57.128.252.192:27016",0x3980fcc0,27016);
    events.clear();
    for (int i : {1,2,3,8,9,10,11,12,13}) tbActions[i]->FireActionSignal();
    CHECK((events==std::vector<std::string>{"https://top-boost.net/","https://t.me/topboostnet",
        "new","find","options","quit","multiplayer","https://t.me/topboostnet"}));
    events.clear();
    // Test the click path's second validation independently of the snapshot parser.
    tbList[0].endpoint="91.211.118.106:27015; quit";
    tbActions[0]->FireActionSignal();
    tbActions[4]->FireActionSignal();
    CHECK(events.empty());

    // Full, offline, available and faster available. Respect list order over latency.
    tbList[0].players=tbList[0].capacity;
    tbList[0].endpoint="91.211.118.106:27015";
    tbList[1].players=tbList[1].capacity=0;
    tbList[1].ping=-1;
    checkConnect(0,"57.128.252.192:27015",0x3980fcc0,27015);
    tbList[2].players=tbList[2].capacity;
    checkConnect(0,"57.128.252.192:27016",0x3980fcc0,27016);
    tbList[3].players=tbList[3].capacity;
    events.clear();
    tbActions[0]->FireActionSignal();
    CHECK(events==std::vector<std::string>{"browser"});
    events.clear();
    game.now=1;
    snapshot="57.128.252.192:27016\t0\t0\t-1\t\t\n";
    TBDesktop(true);
    CHECK(reads==2 && std::wstring_view(tbStatus)==L"IP" && tbActions[4]->IsVisible());
    for (int i : {5,6,7}) {
        CHECK(!tbActions[i]->IsVisible());
        tbActions[i]->FireActionSignal();
    }
    CHECK(events.empty());
    tbActions[0]->FireActionSignal();
    CHECK(events==std::vector<std::string>{"browser"});
    checkConnect(4,"57.128.252.192:27016",0x3980fcc0,27016);
    events.clear();
    game.now=2;
    snapshot.clear();
    TBDesktop(true);
    CHECK(reads==3 && std::wstring_view(tbStatus)==L"LOCAL");
    checkConnect(4,"57.128.252.192:27016",0x3980fcc0,27016);
    events.clear();

    game.now=3;
    vgui2::Panel dialog;
    g_hLoadingDialog.ptr=&dialog;
    CHECK(!TBShowDesktop(false));
    TBDesktop(TBShowDesktop(false));
    for (auto* action : tbActions) {
        CHECK(!action->IsVisible());
        action->FireActionSignal();
    }
    CHECK(events.empty());
    dialog.SetVisible(false);
    CHECK(TBShowDesktop(false) && !TBShowDesktop(true));
    TBDesktop(TBShowDesktop(false));
    CHECK(tbActions[4]->IsVisible() && reads==4);
    engine=nullptr;
    for (auto* action : tbActions) action->FireActionSignal();
    engine=&game;
    game.inLevel=true;
    CHECK(!TBShowDesktop(false));
    for (auto* action : tbActions) action->FireActionSignal();
    CHECK(events.empty() && reads==4);
    game.inLevel=false;
    TBDesktop(TBShowDesktop(false));
    CHECK(tbActions[4]->IsVisible() && reads==4);
    for (auto*& action : tbActions) { delete action; action=nullptr; }
    std::cout << "[OK] Modern 2.4.0 desktop: 8 layouts, card rendering, actions, endpoints and loading.\n";
}
