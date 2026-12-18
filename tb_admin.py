"""TBAdmin. Run over an SSH tunnel only. No public routes or database writes by UI."""
import argparse, collections, datetime as dt, getpass, hashlib, http.server, json, os
import re, secrets, sqlite3, subprocess, sys, tempfile, time, urllib.request, urllib.error
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT=Path('/opt/tbclient-events')
DB=ROOT/'data/tb.sqlite'
TZ=ZoneInfo('Europe/Kyiv')
BASE='b055ceb76fd2abdd3190f5c74357cbd8a7975311d494cabcfe8f51e5663e3516'
TOKEN=secrets.token_urlsafe(32)
KEY=''
CACHE={}
PULSE="""
    if isinstance(data,dict) and data.get('pulse') is True:
        sid=data.get('session')
        if not re.fullmatch('[0-9a-f]{64}',token) or not isinstance(sid,str) or not re.fullmatch('[0-9a-f]{32}',sid):
            raise ValueError
        profile=hashlib.sha256(token.encode()).hexdigest()[:32]
        last=con.execute('SELECT kind FROM events WHERE profile=? AND session=? ORDER BY seq DESC LIMIT 1',(profile,sid)).fetchone()
        if not last or last[0]=='exit': raise ValueError
        with con:
            con.execute('INSERT OR REPLACE INTO tb_presence VALUES(?,?,?)',(profile,sid,int(time.time())))
        return profile
"""

def patched(raw):
    if hashlib.sha256(raw).hexdigest()!=BASE:
        raise ValueError('Collector differs from verified R1. No changes.')
    src=raw.decode().replace('    return con\n',"""    con.execute('CREATE TABLE IF NOT EXISTS tb_presence(profile TEXT PRIMARY KEY,session TEXT,seen INTEGER)')
    return con
""").replace('    rows=list(parse(token,data))',PULSE+'    rows=list(parse(token,data))').replace(
        '            server.handle_request()',"""                with con: con.execute('DELETE FROM tb_presence WHERE seen<?',(int(last)-90,))
            server.handle_request()""")
    compile(src,'collector','exec')
    return src.encode()

def activate(undo):
    target=ROOT/'code/tbservice.py'
    bak=ROOT/'before-admin-r1.py'
    before=target.read_bytes()
    raw=bak.read_bytes() if bak.exists() else before
    new=patched(raw)
    if before not in (new,raw): raise ValueError('Unknown collector version')
    desired=raw if undo else new
    if before==desired:
        print('Collector already in requested state'); return
    if not bak.exists():
        with bak.open('xb') as f: f.write(raw)
    def restart(blob):
        with tempfile.NamedTemporaryFile(dir=target.parent,delete=False) as f:
            f.write(blob); f.flush(); os.fchmod(f.fileno(),0o644)
        os.replace(f.name,target)
        subprocess.run(['docker','restart','-t','5','tbclient-events'],check=True,timeout=45)
        probe="""import http.client,time
for n in range(30):
    try:
        c=http.client.HTTPConnection('127.0.0.1',8765,timeout=2)
        c.request('POST','/tb/events',body=b'{}')
        if c.getresponse().status==400: break
    except OSError: pass
    time.sleep(1)
else: raise SystemExit(1)"""
        subprocess.run(['docker','exec','tbclient-events','python','-IB','-c',probe],check=True,timeout=45)
    try: restart(desired)
    except BaseException:
        print('Restoring previous collector',flush=True)
        restart(before); raise
    print('Collector ready. Backup:',bak)

def day(t):
    return dt.datetime.fromtimestamp(t,TZ).date().isoformat()

def snapshot(db,now):
    first=dt.datetime.fromtimestamp(now,TZ).date()-dt.timedelta(days=29)
    start=int(dt.datetime.combine(first,dt.time(),TZ).timestamp())
    days={(first+dt.timedelta(days=i)).isoformat():set() for i in range(30)}
    people={}; games=[]; opened={}; states={}; latest={}; lastseq={}
    db.row_factory=sqlite3.Row
    enabled=bool(db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='tb_presence'").fetchone())
    pulse={r['profile']:(r['session'],r['seen']) for r in db.execute('SELECT * FROM tb_presence WHERE seen BETWEEN ? AND ?',(now-90,now))} if enabled else {}
    n=0
    sql='SELECT * FROM (SELECT * FROM events WHERE at BETWEEN ? AND ? ORDER BY at DESC,rowid DESC LIMIT 40001) ORDER BY profile,session,seq'
    for e in db.execute(sql,(start,now)):
        n+=1
        pid,s,t,k=e['profile'],e['session'],e['at'],e['kind']
        pair=pid,s
        if not isinstance(pid,str) or not re.fullmatch('[0-9a-f]{32}',pid): continue
        days[day(t)].add(pid)
        p=people.setdefault(pid,dict(id=pid,name='',uid='',build='',last=0,first=t,starts=0,status='offline',server='',nickat=0))
        if t>=p['last']:
            p.update(uid=e['uid'],build=e['build'],last=t)
            latest[pid]=s
        p['first']=min(p['first'],t)
        if e['username'] and t>=p['nickat']: p.update(name=e['username'],nickat=t)
        if pair in lastseq and lastseq[pair]+1!=e['seq']:
            if pair in opened: opened.pop(pair)['result']='gap'
            states[pair]='unknown'
        lastseq[pair]=e['seq']
        if k=='launch':
            p['starts']+=1; states[pair]='menu'
        elif k=='attempt':
            if pair in opened: opened[pair]['result']='missing'
            g=dict(id=pid,sid=s,seq=e['seq'],at=t,server=e['server'],source=e['source'],map='',name='',join=None,end=None,result='pending')
            games.append(g); opened[pair]=g; states[pair]='loading'
        elif k=='exit':
            if pair in opened: opened.pop(pair)['result']='missing'
            states[pair]='offline'
        elif k in ('cancel','error','replaced','leave','disconnected','engine','joined','map'):
            g=opened.get(pair)
            if not g or e['server']!=g['server'] or t<g['at']:
                if g: opened.pop(pair)['result']='gap'
                states[pair]='unknown'; continue
            if e['username']: g['name']=e['username']
            if k=='joined' and g['join'] is None:
                g['join']=t; g['result']='joined'; states[pair]='game'
            if k in ('joined','map'):
                m=e['map'].replace('\\','/').split('/')[-1].removesuffix('.bsp')
                if k=='joined': g['map']=m
                else: g.setdefault('changes',[]).append(m)
            if k not in ('engine','map','joined'):
                g.update(end=t,result=k); states[pair]='menu'; del opened[pair]
    for pid,(s,seen) in pulse.items():
        if pid in people and latest[pid]==s and states.get((pid,s))!='offline':
            p=people[pid]
            p.update(status=states.get((pid,s),'unknown'),last=max(seen,p['last']),server=opened.get((pid,s),{}).get('server',''))
            days[day(seen)].add(pid)
    for (pid,s),g in opened.items():
        if people[pid]['status']=='offline' or latest[pid]!=s: g['result']='missing'
    activity=[]
    prev=set()
    for d,users in days.items():
        activity.append([d,len(users),len(prev&users),len(prev)])
        prev=users
    return dict(now=now,people=sorted(people.values(),key=lambda x:-x['last']),games=sorted(games,key=lambda x:-x['at']),
                days=activity,pulse=enabled,gc=bool(KEY),limited=n>=40001)

def read():
    c=sqlite3.connect(DB.resolve().as_uri()+'?mode=ro',uri=True,timeout=3)
    try: return snapshot(c,int(time.time()))
    finally: c.close()

class Direct(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a): return None

def gc_rows(date):
    if not KEY: raise ValueError('nDirect disabled')
    dt.date.fromisoformat(date)
    if date in CACHE and time.monotonic()-CACHE[date][0]<120: return CACHE[date][1]
    if CACHE and time.monotonic()-max(x[0] for x in CACHE.values())<2.1: raise ValueError('Пауза 3 с')
    url='https://gc.top-boost.net/api/v1/connects?from='+date+'&to='+date+'&tz=UTC'
    req=urllib.request.Request(url,headers={'X-API-Key':KEY})
    with urllib.request.build_opener(Direct()).open(req,timeout=10) as f:
        data=json.loads(f.read(8000000))
    rows=[] if data==[] else data.get(date,[])
    result=collections.defaultdict(list)
    for r in rows:
        uid=str(r.get('uid','')).strip('{}').upper()
        if uid:
            stamp=int(dt.datetime.strptime(r['connected_at'],'%Y-%m-%d %H:%M:%S').replace(tzinfo=dt.timezone.utc).timestamp())
            result[(uid,r['server'])].append((stamp,r.get('is_connected')))
    if len(CACHE)>=3: CACHE.pop(next(iter(CACHE)))
    CACHE[date]=(time.monotonic(),result)
    return result

def compare(pid,sid,seq):
    c=sqlite3.connect(DB.resolve().as_uri()+'?mode=ro',uri=True)
    try:
        row=c.execute("SELECT uid,server,at FROM events WHERE profile=? AND session=? AND seq=? AND kind='attempt'",(pid,sid,seq)).fetchone()
    finally: c.close()
    if not row or not row[0]: raise ValueError('Нет UID')
    uid,server,at=row
    dates=sorted({dt.datetime.fromtimestamp(at+x,dt.timezone.utc).date().isoformat() for x in (-60,60)})
    hits=[]
    for i,d in enumerate(dates):
        if i: time.sleep(2.2)
        for t,ok in gc_rows(d).get((uid.upper(),server),[]):
            if abs(t-at)<=60: hits.append((t-at,ok))
    return dict(hits=hits)

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def setup(self):
        self.request.settimeout(5); super().setup()
    def reply(self,code,data,mime='application/json'):
        body=data.encode() if isinstance(data,str) else json.dumps(data).encode()
        self.send_response(code)
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Type',mime+'; charset=utf-8')
        self.send_header('Content-Length',str(len(body)))
        self.send_header('Referrer-Policy','no-referrer')
        self.send_header('X-Content-Type-Options','nosniff')
        self.send_header('Content-Security-Policy',"default-src 'none'; script-src 'nonce-"+NONCE+"'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
        self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.headers.get('Host')!='127.0.0.1:8877': return self.reply(403,{})
        if self.path=='/': return self.reply(200,HTML.replace('NONCE',NONCE),'text/html')
        if not secrets.compare_digest(self.headers.get('Authorization','').encode(),('Bearer '+TOKEN).encode()): return self.reply(401,{})
        m=re.fullmatch(r'/compare/([a-f0-9]{32})/([a-f0-9]{32})/(\d{1,6})',self.path)
        try:
            if self.path=='/data': return self.reply(200,read())
            if m: return self.reply(200,compare(*m.groups()))
            return self.reply(404,{})
        except urllib.error.HTTPError as e: return self.reply(502,dict(error='nDirect HTTP '+str(e.code)))
        except ValueError as e: return self.reply(400,dict(error=str(e)[:80]))
        except Exception: return self.reply(503,dict(error='Проверьте доступ к базе или API'))

NONCE=secrets.token_urlsafe(24)
def main():
    global KEY
    parser=argparse.ArgumentParser()
    parser.add_argument('--ndirect',action='store_true')
    group=parser.add_mutually_exclusive_group()
    group.add_argument('--enable-live',action='store_true')
    group.add_argument('--undo-live',action='store_true')
    a=parser.parse_args()
    os.umask(0o077)
    if a.enable_live or a.undo_live: return activate(a.undo_live)
    if a.ndirect: KEY=getpass.getpass('nDirect read API key (Enter to skip): ').strip()
    service=http.server.HTTPServer(('127.0.0.1',8877),Handler)
    print('Open privately: http://127.0.0.1:8877/#'+TOKEN,flush=True)
    try: service.serve_forever()
    except KeyboardInterrupt: pass
    finally: service.server_close()
HTML=r'''<!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>TB Admin · TOP-BOOST</title>
<style>
*{box-sizing:border-box}body{--fg:#f1f4fa;--dim:#99a5b8;--line:#28303c;--orange:#ff902f;--green:#52dcb0;margin:0;background:#0c1017;color:var(--fg);font:14px/1.5 'Segoe UI',Arial,sans-serif;font-variant-numeric:tabular-nums}aside{position:fixed;inset:0 auto 0 0;width:218px;background:#10151f;border-right:1px solid var(--line);padding:27px 16px;display:flex;flex-direction:column;gap:6px}strong.logo{font:italic 900 25px Arial;letter-spacing:-1px;margin:0 11px 30px}em{color:var(--orange);font-style:inherit}small,.dim,th{color:var(--dim);font-size:12px}aside small{padding:14px 13px 6px;font-size:10px;letter-spacing:1.7px;text-transform:uppercase;font-weight:bold}button,input,select{font:inherit;color:inherit;padding:9px 14px;border-radius:8px;background:#1c2431;border:1px solid #323c4a;max-width:100%}button,select{cursor:pointer}button:hover,button:focus-visible{border-color:var(--orange);color:var(--orange)}aside button{display:flex;align-items:center;gap:12px;background:none;color:#b3bfd1;border-color:transparent;padding:12px;font-weight:600}aside .active{background:#32241d;color:var(--orange);box-shadow:inset 3px 0 var(--orange)}aside footer{margin-top:auto;padding:14px;border-top:1px solid var(--line)}svg{display:block}main{margin-left:218px;padding:0 3vw 45px;max-width:1840px}header,.row{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}header{min-height:72px;border-bottom:1px solid var(--line)}h1{margin:24px 0;font-size:27px;letter-spacing:-.7px}h2{font-size:16px;margin:0 0 4px}h3{margin:0}p{margin:6px 0 14px}.cards,.panes{display:grid;gap:16px;grid-template-columns:repeat(4,minmax(0,1fr));margin-bottom:18px}.panes{grid-template-columns: minmax(0,1.8fr) minmax(310px,1fr)}article{background:#141b26;border:1px solid var(--line);border-radius:14px;padding:21px;min-width:0}.cards article{position:relative;overflow:hidden}.cards b{display:block;font-size:30px;letter-spacing:-1px;margin:9px 0 5px}.cards svg{color:var(--orange)}.badge{display:inline-flex;gap:6px;align-items:center;color:var(--green);font-size:12px;padding:4px 9px;border-radius:6px;background:#16332e;white-space:nowrap}.gray{background:#222b39;color:#aebacd}.amber{background:#382a1e;color:#ffac60}.dot{display:inline-block;width:7px;height:7px;border-radius:50%;background:currentColor}.scroll{overflow:auto;margin:12px -21px -10px}table{width:100%;border-collapse:collapse;text-align:left;white-space:nowrap}td,th{padding:13px 18px;border-bottom:1px solid var(--line);font-size:13px}th{font-size:12px;background:#171f2c;font-weight:500}tr:last-child td{border:none}tbody tr:hover{background:#1b2330}.link{color:#ffc188;background:none;border:none;padding:0;font-size:inherit;text-align:left}.mono,code{font:12px Consolas,monospace;overflow-wrap:anywhere}td .link{max-width:220px;overflow:hidden;text-overflow:ellipsis;display:block;white-space:nowrap}.chart{position:relative;height:187px;margin:19px 4px 20px 33px}.chart svg{width:100%;height:100%;overflow:visible}.chart span{position:absolute;font-size:11px;color:var(--dim);transform:translate(-50%,0);white-space:nowrap}.chart .hit{position:absolute;height:100%;top:0;cursor:crosshair}.hit:hover{background:#ff902f14}.bar{height:6px;background:#28313f;border-radius:4px;overflow:hidden;margin-top:6px}.bar i{height:100%;display:block;background:var(--orange);border-radius:4px}.empty{padding:28px 0;color:var(--dim);text-align:center}.source{margin-top:17px}.tabs{display:flex;gap:7px;flex-wrap:wrap}.tabs button{font-size:12px;padding:6px 12px}.tabs .active{background:var(--orange);color:#14100b;font-weight:bold}.notice{color:#ffbf84;background:#2a221e;padding:12px 16px;border-radius:9px;margin:12px 0}.pages{margin-top:18px}.pages button{padding:4px 12px}.big{font-size:22px}button:disabled{opacity:.4}#search{min-width:240px}dialog{background:#151d28;color:var(--fg);border:1px solid var(--line);border-radius:14px;width:min(900px,94%);padding:24px}dialog::backdrop{background:#03070ccb}dialog article{margin-top:16px}pre{white-space:pre-wrap;word-break:break-word;background:#0d121c;color:#d4dfec;padding:12px;border-radius:8px}input[type=file]{width:100%}label{display:block;margin:14px 0}.ok{color:var(--green)}.legend{color:var(--dim);margin-top:18px;font-size:12px}#err:empty{display:none}
@media(max-width:1100px){.cards{grid-template-columns:repeat(2,minmax(0,1fr))}.panes{grid-template-columns:1fr}}
@media(max-width:800px){aside{position:static;width:100%;padding:10px;flex-direction:row;align-items:center;overflow:auto}aside button{white-space:nowrap;gap:5px;padding:9px}aside small,aside footer{display:none}strong.logo{margin:0 10px}main{margin:0;padding:0 12px 25px}header{padding:12px 0}article{padding:14px}.scroll{margin:10px -14px -6px}.cards{gap:9px}.cards b{font-size:24px}.cards svg{display:none}h1{font-size:22px}.chart{height:150px}}
</style>
<aside id="nav"></aside><main><header><div class="row"><b>TOP-BOOST.NET</b><small> / TBClient</small></div><div class="row"><small id="stamp"></small><button id="reload">Обновить</button></div></header><div id="err" class="notice"></div>
<div class="row"><h1 id="title">Загрузка…</h1><div id="filters" class="row"></div></div><section id="view"></section></main>
<dialog id="details"><div class="row"><h2 id="caption"></h2><button id="close">Закрыть ×</button></div><div id="detail"></div></dialog>
<script nonce="NONCE">
const $=id=>document.getElementById(id),esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
let token=location.hash.slice(1)||sessionStorage.getItem('tb');if(token)sessionStorage.setItem('tb',token);history.replaceState({},'',location.pathname);
const titles=['Обзор','Игроки','Подключения','Аналитика','Сборки','nDirect'],paths=['M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z','M3 21v-2a6 6 0 0 1 6-6h2a6 6 0 0 1 6 6v2M10 3a4 4 0 1 0 .01 0M17 5a3 3 0 0 1 0 6M19 14q3 1 3 5','M3 6h17l-4-4M21 18H4l4 4','M3 3v18h18M7 16v-4M12 16V5M17 16V8','M12 2 2 7v10l10 5 10-5V7L12 2M2 7l10 5 10-5M12 12v10M7 4.5l10 5','M9 15l6-6M7 11l-3 3a5 5 0 0 0 7 7l3-3M17 13l3-3a5 5 0 0 0-7-7l-3 3'];
const ico=i=>`<svg width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round"><path d="${paths[i]}"/></svg>`;
let D,P,tab=0,span=7,q='',filter='',page=0,loading=false;
const status={menu:'В меню',loading:'Загрузка',unknown:'Активен',game:'В игре',offline:'Нет сигнала',pending:'Ожидание',joined:'В игре',missing:'Нет конца',leave:'Завершено',error:'Ошибка',disconnected:'Разрыв',cancel:'Отмена',replaced:'Смена',gap:'Пропуск'};
const sources={internet:'Интернет',favorites:'Избранное',history:'История',quick:'Быстрая игра',card:'Карточки',menu:'Меню',unknown:'Неизвестно'};
const dayFmt=new Intl.DateTimeFormat('sv-SE',{timeZone:'Europe/Kyiv'}),timeFmt=new Intl.DateTimeFormat('ru-RU',{timeZone:'Europe/Kyiv',day:'2-digit',month:'2-digit',hour:'2-digit',minute:'2-digit',second:'2-digit'}),date=t=>timeFmt.format(t*1000), dur=s=>s==null||s<0?'—':s<60?s+' с':Math.floor(s/60)+' мин '+s%60+' с', pct=(n,total)=>total?Math.round(100*n/total)+'%':'—';
const badge=s=>`<span class="badge ${['menu','game','joined','leave'].includes(s)?'':s=='offline'?'gray':'amber'}"><i class="dot"></i>${esc(status[s]||s)}</span>`;
const empty='<div class="empty">Нет данных за выбранный период</div>';
const panel=(h,b)=>`<article><h2>${h}</h2>${b}</article>`,table=(heads,rows)=>rows.length?`<div class="scroll"><table><thead><tr>${heads.map(x=>'<th>'+x+'</th>').join('')}</tr></thead><tbody>${rows.join('')}</tbody></table></div>`:empty;
const tr=(...a)=>'<tr>'+a.map(x=>'<td>'+x+'</td>').join('')+'</tr>';
const person=id=>`<button class="link" data-user="${id}">${esc(P[id].name||id.slice(0,10))}</button>`;
async function api(url){let r=await fetch(url,{headers:{Authorization:'Bearer '+token}}),j=await r.json();if(!r.ok) throw Error(j.error||'Откройте персональную ссылку из SSH');return j}
async function refresh(){if(loading)return;loading=true;try{D=await api('/data');P=Object.fromEntries(D.people.map(p=>[p.id,p]));$('err').textContent=D.limited?'Показаны последние 40 001 событие. Статистика может быть неполной.':'';$('stamp').textContent='Киев · '+date(D.now);if(!$('nav').innerHTML)navigate(0);else if(!$('details').open&&(tab!==4||!$('pub')?.files?.length&&!$('man')?.files?.length&&!$('bin')?.files?.length))render()}catch(e){$('err').textContent=e.message}finally{loading=false}}
function navigate(i){tab=i;page=0;q='';filter='';
$('nav').innerHTML='<strong class="logo"><em>TB</em>ADMIN</strong><small>Мониторинг</small>'+titles.map((t,j)=>(j===4?'<small>Управление</small>':'')+`<button data-tab="${j}" class="${i===j?'active':''}">${ico(j)}${t}</button>`).join('')+'<footer><b>TBClient</b><br><small style="padding:0">SSH · v1.0</small></footer>';
$('title').textContent=titles[i];
$('filters').innerHTML=[0,3].includes(i)?'<div class="tabs">'+[7,14,30].map(d=>`<button class="${d===span?'active':''}" data-days="${d}">${d} дней</button>`).join('')+'</div>':i===4?'':`<input id="search" placeholder="Ник, ID, сервер или карта" aria-label="Поиск"><select id="filter"><option value="">Все</option>${Object.entries(i===1?{live:'Онлайн',game:'В игре',menu:'В меню',offline:'Нет сигнала'}:sources).map(([k,v])=>`<option value="${k}">${v}</option>`).join('')}</select>`;
if($('search')){$('search').oninput=e=>{page=0;q=e.target.value.trim().toLowerCase();render()};$('filter').onchange=e=>{page=0;filter=e.target.value;render()}}
render()}
function chart(days){
const max=Math.max(1,...days.map(d=>d[1])),x=i=>i*600/(days.length-1),points=days.map((d,i)=>x(i)+','+(170-155*d[1]/max)).join(' ');
return `<div class="chart"><svg viewBox="0 0 600 170" preserveAspectRatio="none"><defs><linearGradient id="grad" x2="0" y2="1"><stop stop-color="#ff8429" stop-opacity=".34"/><stop offset="1" stop-color="#ff8429" stop-opacity=".02"/></linearGradient></defs>${[15,92.5,170].map(y=>`<path d="M0 ${y}H600" stroke="#343c48" stroke-dasharray="4 4"/>`).join('')}<polygon points="0,170 ${points} 600,170" fill="url(#grad)"/><polyline points="${points}" fill="none" stroke="#ff902f" stroke-width="2.6" vector-effect="non-scaling-stroke"/></svg><span style="left:-20px;top:3%">${max}</span><span style="left:-20px;bottom:-7px">0</span>${days.map(([d,n],i)=>`<div class="hit" title="${d} · ${n}" style="left:${x(i)/6-48/days.length}%;width:${96/days.length}%"></div>`+((i%Math.ceil(days.length/7)===0&&i<days.length-2)||i===days.length-1?`<span style="left:${x(i)/6}%;bottom:-25px">${d.slice(8)}.${d.slice(5,7)}</span>`:'')).join('')}</div>`}
function groups(games,key){let m=new Map;for(let a of games){let k=a[key]||'unknown';m.set(k,(m.get(k)||0)+1)}return [...m].sort((a,b)=>b[1]-a[1])}
function bars(games,key){return groups(games,key).slice(0,6).map(([k,n])=>`<div class="source"><div class="row"><span>${esc(key==='source'?sources[k]||k:k)}</span><b>${n} <small>· ${pct(n,games.length)}</small></b></div><div class="bar"><i style="width:${100*n/games.length}%"></i></div></div>`).join('')||empty}
function overview(){
const days=D.days.slice(-span), live=D.people.filter(p=>p.status!='offline'), today=days.at(-1),games=D.games.filter(g=>dayFmt.format(g.at*1000)>=days[0][0]),joined=games.filter(g=>g.join!=null);
let cards=[['Сейчас онлайн',D.pulse?live.length:'—',D.pulse?live.filter(p=>p.status==='game').length+' в игре · '+live.filter(p=>p.status==='menu').length+' в меню':'Сигналы отключены',1],['Активны сегодня',today[1],'Вчера · '+days.at(-2)[1],3],['Входы за '+span+' дн.',joined.length,'Из '+games.length+' попыток',2],['Вернулись сегодня',pct(today[2],today[3]),today[2]+' из '+today[3]+' вчерашних',0]];
return '<div class="cards">'+cards.map(([h,n,s,i])=>`<article><div class="row"><span class="dim">${h}</span>${ico(i)}</div><b>${n}</b><small>${s}</small></article>`).join('')+'</div><div class="panes">'+panel('Активные профили','<small>Уникальные TB ID по дням</small>'+chart(days))+panel('Источники подключений','<small>Все попытки за '+span+' дн.</small>'+bars(games,'source'))+'</div>'+
(tab===0?panel('Последние подключения',connections(games.slice(0,7))):'<div class="panes">'+panel('Возврат на следующий день',table(['Дата','Активны','Вернулись','Доля'],[...days].reverse().map(d=>tr(d[0],d[1],d[3]?d[2]:'—',pct(d[2],d[3])))))+panel('Серверы по входам',bars(joined,'server'))+'</div>')+'<div class="legend">Дни по Киеву. Активность по событиям, возврат за сегодня предварительный. Учитываются профили с включённой передачей данных. Онлайн при сигнале за последние 90 с.</div>'}
function connections(gs,check=false){return table(['Начало','Игрок','Сервер / карта','Источник','Загрузка','Игра',check?'nDirect':'Состояние'],gs.map(g=>tr(date(g.at),person(g.id),esc(g.server)+'<br><small>'+esc([g.map,...(g.changes||[])].filter(Boolean).join(' → '))+'</small>',esc(sources[g.source]||g.source),dur(g.join==null?null:g.join-g.at),dur(g.join!=null&&g.end!=null?g.end-g.join:null),check?`<button data-check="${g.id}/${esc(g.sid)}/${g.seq}" ${D.gc?'':'disabled'}>Сверить</button>`:badge(g.result))))}
function paged(rows,draw){
page=Math.max(0,Math.min(page,Math.ceil(rows.length/20)-1))
return draw(rows.slice(20*page,20*page+20))+`<div class="row pages"><small>Записей · ${rows.length}</small><div class="tabs"><button data-page="-1" ${page?'':'disabled'}>←</button><span>${page+1} / ${Math.max(1,Math.ceil(rows.length/20))}</span><button data-page="1" ${(page+1)*20>=rows.length?'disabled':''}>→</button></div></div>`}
function profile(id){let p=P[id];if(!p)return;let gs=D.games.filter(g=>g.id===id);
$('caption').textContent=p.name||'Профиль TBClient';
$('detail').innerHTML=`<p>${badge(p.status)}</p><div class="mono">TB ID · ${id}<br>UID клиента · ${esc(p.uid||'—')}<br>GameUI · ${esc(p.build)}</div><p class="legend">С первого события в доступной истории · ${date(p.first)}. Запусков · ${p.starts}. Входов · ${gs.filter(g=>g.join!=null).length}. Время завершённых игр · ${dur(gs.reduce((s,g)=>s+(g.end&&g.join?Math.max(0,g.end-g.join):0),0))}.</p>`+panel('Последние 30 попыток',connections(gs.slice(0,30)));
$('details').showModal()}
const labelFor=b=>localStorage.getItem('tb-label-'+b)||''
function builds(){
return panel('Версии GameUI',table(['Версия / SHA-256','Профили','Доля','Последний сигнал','Название'],groups(D.people,'build').map(([b,n])=>tr(esc(labelFor(b)||'Без названия')+'<br><code>'+esc(b)+'</code>',n,pct(n,D.people.length),date(D.people.find(x=>x.build===b).last),'<button data-label="'+esc(b)+'">Назвать</button>'))))+
`<p class="legend">Названия сохраняются в этом браузере. Доля рассчитана по последней сборке каждого профиля за 30 дней.</p><article style="margin-top:16px"><h2>Проверка обновления</h2><p class="dim">Проверка выполняется в браузере. Выбери доверенный открытый ключ из установщика, манифест и модуль. Закрытый ключ не нужен.</p>
<label>1. Открытый ключ · tb-public.xml<input id="pub" type="file" accept=".xml"></label>
<label>2. Манифест · release.json<input id="man" type="file" accept=".json"></label>
<label>3. Модуль · GameUI-N.bin<input id="bin" type="file" accept=".bin"></label>
<button id="verify">Проверить подпись и SHA-256</button><p id="verdict"></p>
<details><summary>Выпуск обновления через PowerShell и WinSCP</summary>
<p>Запусти в папке проекта на ПК издателя. При первом создании ключа добавь -Initialize. Для следующих выпусков увеличивай номер ревизии.</p>
<pre>.\\Publish-TB.ps1 -Revision N</pre>
<p>Из %LOCALAPPDATA%\\TBClientPublisher\\public-N загрузи через WinSCP в каталог сайта <code>top-boost.net/public/tbclient/</code> сначала GameUI-N.bin, затем release.json. Сохрани tb-public.xml в тестовой папке рядом с cstrike.exe. Проверь установку командой</p>
<pre>.\\TBClient.cmd -CheckOnly</pre>
<p>Для отката подпиши предыдущий рабочий файл с более высоким номером ревизии.</p></details></article>`}
async function verify(){
let out=$('verdict');out.className='';out.textContent='Проверка…'
try{
const [p,m,b]=['pub','man','bin'].map(id=>$(id).files[0]);
if(!p||!m||!b||p.size>16384||m.size>16384||b.size>16777216)throw Error('Проверь выбор и размер файлов')
const xml=new DOMParser().parseFromString(await p.text(),'application/xml')
if(xml.querySelector('D, P, Q, parsererror'))throw Error('Требуется только открытый XML-ключ')
const val=k=>xml.querySelector(k).textContent.trim().replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'')
const key=await crypto.subtle.importKey('jwk',{kty:'RSA',n:val('Modulus'),e:val('Exponent')},{name:'RSASSA-PKCS1-v1_5',hash:'SHA-256'},false,['verify'])
let env=JSON.parse(await m.text()),raw=x=>Uint8Array.from(atob(x),c=>c.charCodeAt(0)),data=raw(env.payload)
if(key.algorithm.modulusLength<3072||!await crypto.subtle.verify('RSASSA-PKCS1-v1_5',key,raw(env.signature),data))throw Error('Неверная подпись')
let r=JSON.parse(new TextDecoder().decode(data));
if(r.channel!=='TBClient-R3-GameUI'||!Number.isSafeInteger(r.revision)||r.revision<1||b.name!=='GameUI-'+r.revision+'.bin')throw Error('Проверь канал и номер ревизии')
let hash=[...new Uint8Array(await crypto.subtle.digest('SHA-256',await b.arrayBuffer()))].map(x=>x.toString(16).padStart(2,'0')).join('')
if(hash!==r.hash)throw Error('SHA-256 файла не совпадает')
out.className='ok';out.textContent='Подпись и файл проверены · ревизия '+r.revision+' · сборка '+hash.slice(0,16).toUpperCase()+'. Можно загружать через WinSCP.'
}catch(e){out.textContent=e.message}}
function matches(...a){return a.join(' ').toLowerCase().includes(q)}
function render(){
let s='';
if(tab===0||tab===3)s=overview()
if(tab===1)s=panel('Профили за 30 дней',paged(D.people.filter(p=>(!filter||p.status===filter||filter==='live'&&p.status!=='offline')&&matches(p.name,p.id,p.uid,p.server,p.build)),rows=>table(['Игрок','Состояние','Сервер','Запуски','Последняя активность'],rows.map(p=>tr(person(p.id)+'<small class="mono">'+p.id.slice(0,12)+'…</small>',badge(p.status),esc(p.server||'—'),p.starts,date(p.last))))))
if(tab===2||tab===5)s=(tab===5?`<p class="dim">${D.gc?'API подключено для чтения. Сравниваются UID, сервер и время начала в пределах ±60 с. Совпадение не подтверждает личность.':'Ключ не задан. Запусти панель с --ndirect и введи ключ в SSH.'}</p>`:'')+panel(tab===2?'Журнал за 30 дней':'Сверка с nDirect',paged(D.games.filter(g=>(!filter||filter===g.source)&&matches(g.id,P[g.id].name,P[g.id].uid,g.name,g.map,g.server)),a=>connections(a,tab===5)))
if(tab===4)s=builds()
$('view').innerHTML=s
if(tab===4)$('verify').onclick=verify
}
document.addEventListener('click',async e=>{
let b=e.target.closest('button'); if(!b||b.disabled)return;
let a=b.dataset;
if(a.tab)navigate(+a.tab)
if(a.days){span=+a.days;navigate(tab)}
if(a.page){page+=+a.page;render()}
if(a.user)profile(a.user)
if(a.label){let v=prompt('Название сборки',labelFor(a.label));if(v!==null){localStorage.setItem('tb-label-'+a.label,v.trim().slice(0,60));navigate(4)}}
if(a.check){b.disabled=true;$('caption').textContent='Результат сверки';$('detail').textContent='Запрос статистики…';$('details').showModal()
try{let {hits}=await api('/compare/'+a.check);$('detail').textContent=hits.length?hits.map(([d,ok])=>'Совпадение по UID и серверу · разница '+d+' с · '+(Number(ok)===1?'вход подтверждён nDirect':'вход не подтверждён')).join(' / '):'Совпадений за ±60 секунд нет.'}catch(e){$('detail').textContent=e.message}finally{b.disabled=false}}
})
$('close').onclick=()=>$('details').close()
$('reload').onclick=refresh;refresh();setInterval(()=>{if(!document.hidden&&tab!==4&&!$('details').open)refresh()},30000)
</script></html>
'''
if __name__=='__main__': main()
