// VGUI desktop for TBClient 2.4. The stock browser, pause and loading dialogs stay native.
#include "CardData.h"

namespace {
static vgui2::HFont s_tbMenuFont{};
static int tbAccent = 0xff8f28;
static bool tbCompact = false;
static std::wstring TBText(const char* text);
static std::string TBReadCards();
static void TBFirstPaint();
static std::vector<tb240::Card> tbList;
static double nextUpdate = 0;
static const wchar_t* tbStatus = L"LOCAL";

static void TBInitList()
{
    tb240::parse("91.211.118.106:27015\t0\t0\t-1\t\t\n"
                 "57.128.252.192:27015\t0\t0\t-1\t\t\n"
                 "57.128.252.192:27016\t0\t0\t-1\t\t\n"
                 "57.128.252.192:27018\t0\t0\t-1\t\t\n", tbList);
    nextUpdate = 0;
    tbStatus = L"LOCAL";
}
static void TBRefresh()
{
    const double now = engine->GetAbsoluteTime();
    if (now < nextUpdate && nextUpdate - now <= 1.0) return;
    nextUpdate = now + 1.0;
    if (!tb240::parse(TBReadCards(), tbList)) {
        tbStatus = L"LOCAL";
        return;
    }
    tbStatus = L"IP";
    for (const auto& row : tbList) if (row.capacity) tbStatus = L"LIVE";
}

// Modern is drawn by VGUI. All geometry uses the live viewport.
namespace modern {
struct Layout {
    int w,h,margin,gap,top,bar,footer,cardY,cardH,quickY,qh;
    Layout() {
        vgui2::surface()->GetScreenSize(w,h);
        margin=clamp(w/42,10,52); gap=clamp(w/100,6,22);
        top=h/55; bar=clamp(h/(tbCompact?17:14),32,86); footer=clamp(h/12,32,88);
        cardH=clamp(h*23/100,108,340);
        cardY=h-footer-cardH-gap;
        quickY=h*38/100; qh=clamp(h/11,37,100);
    }
};
static void fill(int x,int y,int w,int h,int r,int g,int b,int a=255) {
    if(w<=0 || h<=0) return;
    auto* c=vgui2::surface();
    c->DrawSetColor(r,g,b,a);
    c->DrawFilledRect(x,y,x+w,y+h);
}
static void box(int w,int h,int r,int g,int b,int a=255) {
    const int n=clamp(h/6,3,10);
    fill(0,n,w,h-2*n,r,g,b,a);
    for(int i=0;i<n;++i){
        int d=(n-i)*(n-i)/(2*n);
        fill(d,i,w-d*2,1,r,g,b,a);
        fill(d,h-1-i,w-d*2,1,r,g,b,a);
    }
}
static vgui2::HFont font(int size,bool italic=false) {
    static vgui2::HFont fonts[2][129]{};
    static bool tried[2][129]{};
    size=clamp(size,12,128);
    auto& f=fonts[italic][size];
    auto* c=vgui2::surface();
    if(!tried[italic][size]) {
        tried[italic][size]=true;
        auto id=c->CreateFont();
        int flags=vgui2::ISurface::FONTFLAG_ANTIALIAS;
        if(italic) flags|=vgui2::ISurface::FONTFLAG_ITALIC;
        if(id && c->AddGlyphSetToFont(id,"Arial",size,italic?900:700,0,0,flags,32,1279)) f=id;
    }
    return f ? f : s_tbMenuFont;
}
static int measure(vgui2::HFont f,const std::wstring& str) {
    int w=0,h=0;
    vgui2::surface()->GetTextSize(f,str.c_str(),w,h);
    return w;
}
static int text(vgui2::HFont f,std::wstring str,int x,int cy,int width,int rgb=0xfafafa,int align=0) {
    if(!f || width<4) return 0;
    auto* c=vgui2::surface();
    int tw=measure(f,str);
    if(tw>width){
        while(!str.empty() && measure(f,str+L"...")>width) str.pop_back();
        str+=L"..."; tw=measure(f,str);
    }
    x+=align==1?(width-tw)/2:(align==2?width-tw:0);
    c->DrawSetTextFont(f);
    c->DrawSetTextColor(rgb>>16,(rgb>>8)&255,rgb&255,255);
    c->DrawSetTextPos(x,cy-c->GetFontTall(f)/2);
    c->DrawPrintText(str.c_str(),static_cast<int>(str.size()));
    return tw;
}
static void accent(int x, int y, int w, int h, int alpha = 255) {
    fill(x, y, w, h, tbAccent >> 16, (tbAccent >> 8) & 255, tbAccent & 255, alpha);
}
static void logo(int x,int cy,int room,int size) {
    auto f=font(size,true);
    while(size>12 && measure(f,L"TBCLIENT")+5>room){size-=2;f=font(size,true);}
    int dx=text(f,L"TB",x,cy,room,tbAccent);
    text(f,L"CLIENT",x+dx+2,cy,room-dx-2);
}
static void image(int idx,int x,int y,int w,int h) {
    static int ids[6]{};
    static const char* paths[]={"resource/tbmodern1/snow","resource/tbmodern1/winter",
        "resource/tbmodern1/industrial","resource/tbmodern1/courtyard",
        "resource/tbmodern1/harbor","resource/tbmodern1/profile"};
    auto* c=vgui2::surface();
    if(!ids[idx]){
        ids[idx]=c->CreateNewTextureID();
        c->DrawSetTextureFile(ids[idx],paths[idx],1,false);
    }
    c->DrawSetColor(255,255,255,255);
    c->DrawSetTexture(ids[idx]);
    c->DrawTexturedRect(x,y,x+w,y+h);
}
static void background() {
    Layout l;
    int w=l.w,h=l.h,m=l.margin;
    fill(0,0,w,h,5,10,18,25);
    for(int i=0;i<48;i++){
        int a=i*w/80,b=(i+1)*w/80;
        fill(a,0,b-a,h,7,11,18,140- i*  2);
        int y=h/2+i*h/96, end=h/2+(i+1)*h/96;
        fill(0,y,w,end-y,7,11,18,clamp(i*7,0,246));
    }
    fill(m,l.top,w-2*m,l.bar,12,16,23,229);
    fill(m,l.top+l.bar-1,w-2*m,1,80,87,95);
    logo(m+10,l.top+l.bar/2,w/7-16,l.bar/2);
    logo(2*m,h/4,w*43/100,clamp(w/15,34,124));
    fill(2*m,h*33/100,w/3,2,110,112,118,130);
    accent(2*m,h*33/100,w/16,3);
    fill(m,h-l.footer,w-m*2,1,90,94,106,175);
    text(font(h/48),L"2.4.0  /  MODERN R3.2",w/2,h-l.footer/2,w/2-m,0xc5cbd4,2);
}
static void card(int i,int w,int h,bool hot) {
    if(i>=static_cast<int>(tbList.size())) return;
    const auto& info = tbList[i];
    const std::wstring caption(info.endpoint.begin(), info.endpoint.end());
    auto name = TBText(info.title.c_str());
    if (name.empty()) name = caption;
    auto map = TBText(info.map.c_str());
    const auto players = std::to_wstring(info.players) + L"/" + std::to_wstring(info.capacity);
    int art=4;
    if(map.find(L"xmas")!=std::wstring::npos || map.find(L"winter")!=std::wstring::npos) art=1;
    else if(map.find(L"snow")!=std::wstring::npos) art=0;
    else if(map.starts_with(L"zm_")) art=2;
    else if(map.starts_with(L"hns_") || map.find(L"dust")!=std::wstring::npos) art=3;
    box(w,h,hot?58:24,hot?41:29,hot?32:37);
    int cut=h*54/100;
    image(art,1,1,w-2,cut);
    for(int j=0;j<12;++j) fill(1,cut-11+j,w-2,1,12,15,21,j*13);
    int inset=clamp(w/24,6,17);
    auto title=font(clamp(w/15,13,30),true);
    auto small=font(clamp(w/20,12,21));
    text(title,name,inset,h*67/100,w-inset*2,hot?tbAccent:0xffffff);
    int y=h*86/100;
    if(!info.capacity){
        text(small,std::wstring_view(tbStatus)==L"LIVE"?L"\u041d\u0435\u0442 \u043e\u0442\u0432\u0435\u0442\u0430":L"IP",inset,y,w-inset*2,0xc2c8d2);
    } else {
        auto latency=std::to_wstring(info.ping)+L" ms";
        int pingWidth=measure(small,latency)+2;
        int playerWidth=measure(small,players)+2;
        int available=w-2*inset-pingWidth-playerWidth-16;
        if(available<36){pingWidth=0;available=w-2*inset-playerWidth-8;}
        text(small,hot?caption:map,inset,y,hot?w-2*inset:available,0xdfe3ea);
        if(!hot){
            text(small,players,w-inset-playerWidth-(pingWidth?pingWidth+8:0),y,playerWidth);
            if(pingWidth) text(small,latency,w-inset-pingWidth,y,pingWidth,info.ping<90?0x8fea74:0xffac58,2);
        }
    }
    if(hot) accent(5,h-3,w-10,3);
}
}

class TBAction final : public vgui2::Button
{
    int id_;
public:
    TBAction(vgui2::Panel* parent, int id) : vgui2::Button(parent, "TBAction", ""), id_(id)
    {
        SetVisible(false);
        SetPaintBorderEnabled(false);
        SetPaintBackgroundEnabled(false);
    }
    void FireActionSignal() override
    {
        if (!IsVisible() || !engine || GameUI().IsInLevel()) return;
        if (id_ >= 8 && id_ <= 12) {
            auto* base = BasePanel();
            if (!base) return;
            if (id_ == 8) base->OnOpenCreateMultiplayerGameDialog();
            if (id_ == 9) base->OnOpenServerBrowser();
            if (id_ == 10) base->OnOpenOptionsDialog();
            if (id_ == 12) base->OnOpenOptionsDialog("multiplayer");
            if (id_ == 11) base->OnOpenQuitConfirmationDialog();
            return;
        }
        if (id_ == 1 || id_ == 2 || id_ == 13)
        {
            vgui2::system()->ShellExecute("open", id_ == 1 ? "https://top-boost.net/" : "https://t.me/topboostnet");
            return;
        }
        if (id_ == 3) return;
        int row = id_ - 4;
        if (id_ == 0) {
            row = 0;
            while (row < static_cast<int>(tbList.size()) &&
                   tbList[row].capacity <= tbList[row].players) ++row;
        }
        if (row < 0 || row >= 4 || row >= static_cast<int>(tbList.size()))
        {
            GameUI().ActivateServerBrowser();
            return;
        }
        const auto& selected = tbList[row];
        tb240::Card target;
        if (!tb240::endpoint(selected.endpoint, target)) return;
        servernetadr_t addr{};
        addr.Init(target.ip, target.port, target.port);
        GameUINext().SetLastConnectionInfo(addr, GuiConnectionSource::GameMenu, "");
        engine->pfnClientCmd(std::format("connect {}\n", target.endpoint).c_str());
    }
    void Paint() override
    {
        if (!s_tbMenuFont || !engine) return;
        int w,h;
        GetSize(w,h);
        const bool hot=IsArmed();
        modern::Layout l;
        const auto mapFont=modern::font(clamp(l.w/79,12,25));
        const int color=hot?tbAccent:0xf7f8fa;
        if(id_==0){
            modern::box(w,h,tbAccent>>16,(tbAccent>>8)&255,tbAccent&255,hot?255:225);
            const int x=w/9, r=h/7;
            for(int i=-r;i<=r;++i) modern::fill(x,h/2+i,2+(r-(i<0?-i:i))*3/2,1,17,22,30);
            modern::text(modern::font(clamp(w/13,14,h*43/100)),L"\u0411\u044b\u0441\u0442\u0440\u0430\u044f \u0438\u0433\u0440\u0430",w/6,h/2,w*3/4,0x11161e,1);
        } else if(id_<=2){
            modern::text(mapFont,id_==1?L"TOP-BOOST.NET":L"Telegram",0,h/2,w,color);
        } else if(id_==3){
            auto f=modern::font(clamp(l.h/34,14,30),true);
            int x=modern::text(f,L"TOP-BOOST",0,h/2,w/2);
            std::wstring status(tbStatus);
            int width=modern::text(mapFont,status,x+18,h/2,w/2,status==L"LIVE"?0x88ec67:0xffac5b);
            modern::fill(x+width+36,h/2,w-x-width-36,1,102,109,122,150);
        } else if(id_<8){
            modern::card(id_-4,w,h,hot);
            if (id_ == 4 && !tbList.empty()) TBFirstPaint();
        } else if(id_<12){
            const wchar_t* nav[]={L"\u041d\u043e\u0432\u0430\u044f \u0438\u0433\u0440\u0430",L"\u041d\u0430\u0439\u0442\u0438 \u0441\u0435\u0440\u0432\u0435\u0440\u044b",L"\u041d\u0430\u0441\u0442\u0440\u043e\u0439\u043a\u0438",L"\u0412\u044b\u0445\u043e\u0434"};
            if(hot){
                modern::accent(0,0,w,h,22);
                modern::accent(w/5,h-3,w*3/5,3);
            }
            int a=w>135?24:0;
            if(a){
                int x=8,y=h/2;
                auto bar=[&](int dx,int dy,int ww,int hh){
                    if (hot) modern::accent(x+dx,y+dy,ww,hh);
                    else modern::fill(x+dx,y+dy,ww,hh,244,244,244);
                };
                if(id_==8){bar(0,-1,14,2);bar(6,-7,2,14);}
                if(id_==9){for(int j=-6;j<=6;j+=6){bar(0,j,3,3);bar(5,j,11,3);}}
                if(id_==10){for(int j=-6;j<=6;j+=6){bar(0,j,16,1);bar(j==0?10:3,j-2,3,5);}}
                if(id_==11){bar(0,-8,2,16);bar(0,-8,8,2);bar(0,6,8,2);bar(6,-1,10,2);
                    for(int j=-4;j<=4;++j)bar(15-(j<0?-j:j),j,2,1);}
            }
            modern::text(mapFont,nav[id_-8],a,h/2,w-a,color,1);
        } else if(id_==12){
            int d=h*2/3;
            modern::image(5,2,(h-d)/2,d,d);
            const char* nick=engine->pfnGetCvarString("name");
            auto name=nick && *nick?TBText(nick):std::wstring(L"Player");
            modern::text(mapFont,name,d+10,h/2,w-d-12,color);
        } else {
            modern::accent(1,3,3,h-6);
            modern::text(modern::font(l.h/54),L"\u041d\u041e\u0412\u041e\u0421\u0422\u0418",13,h/4,w-16,0xbfc6cf);
            modern::text(mapFont,L"TOP-BOOST  /  Telegram",13,h*7/10,w-16,color);
        }
    }
};
static TBAction* tbActions[14]{};

static void TBDesktop(bool show)
{
    if (!engine || !tbActions[0]) return;
    if (!show)
    {
        for (auto* b : tbActions) if (b->IsVisible()) b->SetVisible(false);
        return;
    }
    TBRefresh();
    modern::Layout l;
    int m=l.margin,g=l.gap;
    int nav=l.w/6;
    int panel=l.w-2*m;
    int avail=panel-2*nav;
    int start=m+nav;
    int cards=(panel-3*g)/4;
    int count=tbList.size()>4?4:static_cast<int>(tbList.size());
    for(int i=0;i<14;++i){
        auto* b=tbActions[i];
        bool present=i<4 || i>=8 || i<4+count;
        if(b->IsVisible()!=present) b->SetVisible(present);
        if(!present) continue;
        if(i==0) b->SetBounds(2*m,l.quickY,clamp(l.w*28/100,190,580),l.qh);
        else if(i<=2) b->SetBounds(m+(i-1)*nav,l.h-l.footer,nav,l.footer);
        else if(i==3) b->SetBounds(m,l.cardY-l.bar,panel,l.bar);
        else if(i<8) b->SetBounds(m+(i-4)*(cards+g),l.cardY,cards,l.cardH);
        else if(i<12) {
            const int weights[]={0,26,58,84,100};
            int j=i-8;
            b->SetBounds(start+avail*weights[j]/100,l.top,avail*(weights[j+1]-weights[j])/100,l.bar);
        }
        else if(i==12) b->SetBounds(l.w-m-nav,l.top,nav,l.bar);
        else b->SetBounds(2*m,l.quickY+l.qh+g,l.w/3,l.bar);
        if(i>=3 && i<=7) b->Repaint();
    }
}
}

// A closed VGUI dialog can keep its handle until the next frame.
static bool TBShowDesktop(bool loading)
{
    auto* dialog = g_hLoadingDialog.Get();
    return !loading && !GameUI().IsInLevel() && !(dialog && dialog->IsVisible());
}
