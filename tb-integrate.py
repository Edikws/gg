"""TBClient private nDirect widget for the TOP-BOOST deployment. Python 3.12.
--check, --install, --status, --undo. No settings or player DB edits.
"""
import argparse, fcntl, getpass, hashlib, json, os, re, secrets, shutil
import socket, stat, subprocess, sys, tempfile, time
from pathlib import Path

APP='gctop-boostnet-app-1'
NAME='tbadmin-ndirect-v1'
LABEL='net.topboost.tbadmin'
HOST='gc.top-boost.net'
BASE='/var/www/html'
DATA=Path('/opt/tbclient-events/data')
STATE=Path('/opt/tbadmin-ndirect-v1')
MAN=STATE/'state.json'
CHAN='storage/framework/tbclient-v1'
TOKEN=CHAN+'.token'
CLASSMAP='vendor/composer/autoload_classmap.php'
STATIC='vendor/composer/autoload_static.php'
ROUTES='bootstrap/cache/routes-v7.php'
PANEL='bootstrap/cache/filament/panels/admin.php'
PAGEPATH='app/Filament/Pages/TbClientConsole.php'
CTRL_PATH='app/Http/Controllers/TbClientViewV1.php'
HTMLPATH='resources/views/tbclient-v1.html'
VIEW='resources/views/tbclient-console.blade.php'
ROOT=None
SERVICE=r'''"""Server-side aggregate nDirect stats. No redirects, persistent cache or write API."""
import copy
import datetime as dt
import hashlib
import http.client
import json
import re
import time
import urllib.parse
from zoneinfo import ZoneInfo

_STATS_CACHE = None
_STATS_TZ = ZoneInfo("Europe/Kyiv")
_STATS_LIMIT = 3 * 1024 * 1024


def _stats_days():
    today = dt.datetime.now(_STATS_TZ).date()
    return [(today - dt.timedelta(days=n)).isoformat() for n in range(6, -1, -1)]


def _stats_fetch(key, endpoint, days, deadline):
    remaining = deadline - time.monotonic()
    if remaining < .25:
        raise TimeoutError
    query = urllib.parse.urlencode({"from": days[0], "to": days[-1], "tz": "Europe/Kyiv"})
    conn = http.client.HTTPSConnection("gc.top-boost.net", timeout=min(3, remaining))
    limit = _STATS_LIMIT if endpoint == "connects" else 65536
    try:
        conn.request("GET", f"/api/v1/{endpoint}?{query}",
                     headers={"X-API-Key": key, "Accept": "application/json"})
        with conn.getresponse() as response:
            if response.status != 200:
                return response.status, None
            if response.length is not None and response.length > limit:
                raise ValueError
            body = bytearray()
            while True:
                if time.monotonic() >= deadline:
                    raise TimeoutError
                block = response.read1(min(32768, limit + 1 - len(body)))
                if not block:
                    break
                body.extend(block)
                if len(body) > limit:
                    raise ValueError
        return 200, json.loads(body)
    finally:
        conn.close()


def _stats_columns(endpoint, payload, days):
    # Validate a whole endpoint before changing its column. An invalid result
    # must stay unknown (None), distinct from a day with no records (zero).
    if endpoint == "connects":
        if payload == []:
            payload = {}
        if not isinstance(payload, dict) or not payload.keys() <= set(days):
            raise ValueError
        values = {}
        for day in days:
            rows = payload.get(day, [])
            if not isinstance(rows, list):
                raise ValueError
            joined = 0
            for row in rows:
                if not isinstance(row, dict):
                    raise ValueError
                flag = row.get("is_connected")
                if type(flag) not in (int, bool, str) or flag not in (0, 1, "0", "1"):
                    raise ValueError
                joined += int(flag)
            values[day] = {"attempts": len(rows), "joined": joined}
        return values
    if not isinstance(payload, list):
        raise ValueError
    counts = {}
    for row in payload:
        if not isinstance(row, dict) or row.get("date") not in days or row["date"] in counts:
            raise ValueError
        count = row.get("count")
        if type(count) is not int or not 0 <= count <= 2**53 - 1:
            raise ValueError
        counts[row["date"]] = count
    return {day: {endpoint: counts.get(day, 0)} for day in days}


def stats(key):
    """Fetch the last seven Kyiv calendar days. Cache only safe summary values."""
    global _STATS_CACHE
    days = _stats_days()
    result = dict(enabled=False, days=[dict(date=d, unique=None, installs=None,
        uninstall=None, attempts=None, joined=None) for d in days], errors=[], fetched=0)
    if not key:
        return result
    if not isinstance(key, str) or not re.fullmatch(r"[!-~]{1,512}", key):
        result["errors"].append("nDirect: неверный формат ключа")
        return result
    result["enabled"] = True
    fingerprint = (hashlib.sha256(key.encode()).digest(), days[-1])
    if _STATS_CACHE and _STATS_CACHE[0] == fingerprint and _STATS_CACHE[1] > time.monotonic():
        return copy.deepcopy(_STATS_CACHE[2])
    deadline = time.monotonic() + 13
    for endpoint in ("unique", "installs", "uninstall", "connects"):
        try:
            status, payload = _stats_fetch(key, endpoint, days, deadline)
            if status != 200:
                result["errors"].append(f"{endpoint}: HTTP {status}")
                if status in (401, 403, 429):
                    break
                continue
            for_day = _stats_columns(endpoint, payload, days)
            for row in result["days"]:
                row.update(for_day[row["date"]])
            del payload
        except TimeoutError:
            result["errors"].append(f"{endpoint}: тайм-аут")
        except (OSError, http.client.HTTPException):
            result["errors"].append(f"{endpoint}: нет связи")
        except (TypeError, ValueError, RecursionError):
            result["errors"].append(f"{endpoint}: ошибка формата или размера")
    result["fetched"] = int(time.time())
    _STATS_CACHE = (fingerprint, time.monotonic() + 120, copy.deepcopy(result))
    return result

import collections, os, secrets, sqlite3, urllib.request, urllib.error
from pathlib import Path
TZ=_STATS_TZ
KEY=''
CACHE={}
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
    sql='SELECT * FROM (SELECT * FROM events WHERE at BETWEEN ? AND ? ORDER BY at DESC,rowid DESC LIMIT 18001) ORDER BY profile,session,seq'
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
                days=activity,pulse=enabled,gc=bool(KEY),limited=n>=18001)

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
    if CACHE and time.monotonic()-max(x[0] for x in CACHE.values())<3: raise ValueError('Пауза 4 с')
    url='https://gc.top-boost.net/api/v1/connects?from='+date+'&to='+date+'&tz=UTC'
    req=urllib.request.Request(url,headers={'X-API-Key':KEY})
    with urllib.request.build_opener(Direct()).open(req,timeout=5) as f:
        data=json.loads(f.read(3145728))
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
        if i: time.sleep(3.1)
        for t,ok in gc_rows(d).get((uid.upper(),server),[]):
            if abs(t-at)<=60: hits.append((t-at,ok))
    return dict(hits=hits)


import socketserver
import socket
import hmac
import stat

def handle_command(action):
    if action=='data':
        return read()
    if action=='stats':
        return stats(KEY)
    m=re.fullmatch(r'compare/([0-9a-f]{32})/([0-9a-f]{32})/([0-9]{1,6})',action)
    if not m: return {'error':'Unknown request'}
    try:
        return compare(*m.groups())
    except urllib.error.HTTPError as exc:
        return dict(error='nDirect HTTP '+str(exc.code))
    except ValueError as exc:
        text=str(exc)
        return dict(error=text if text in ('Нет UID','Пауза 4 с') else 'Проверьте данные и доступ nDirect')
    except Exception:
        return dict(error='nDirect не отвечает')

class Bridge(socketserver.StreamRequestHandler):
    timeout=4
    def handle(self):
        raw=self.rfile.readline(200)
        if not raw.endswith(b'\n'): return
        token,sep,cmd=raw[:-1].partition(b' ')
        if not sep or not hmac.compare_digest(token,self.server.token): return
        data=handle_command(cmd.decode('ascii'))
        buf=json.dumps(data,ensure_ascii=False,separators=(',',':')).encode()
        if len(buf)>12000000: return
        self.wfile.write(buf)

class Private(socketserver.UnixStreamServer):
    def handle_error(self,*args):
        print('TBClient read failed',file=sys.stderr,flush=True)

def serve():
    global KEY,DB
    os.umask(0o077)
    DB=Path('/data/tb.sqlite')
    KEY=Path('/service/ndirect').read_text().strip()
    private=Path('/service/token').read_bytes()
    if not re.fullmatch(b'[a-f0-9]{64}',private): raise ValueError('Invalid service token')
    path='/channel/bridge.sock'
    if os.path.lexists(path):
        if not stat.S_ISSOCK(os.lstat(path).st_mode): raise RuntimeError('Socket conflict')
        os.unlink(path)
    with Private(path,Bridge) as server:
        server.token=private
        os.chmod(path,0o666)
        server.serve_forever()
if __name__=='__main__': serve()
'''
PAGE=r'''<?php

namespace App\Filament\Pages;

use App\Http\Controllers\TbClientViewV1;
use Filament\Facades\Filament;
use Filament\Pages\Page;
use Filament\Pages\PageConfiguration;
use Filament\Panel;
use Filament\Support\Components\Attributes\Unexposed;
use Illuminate\Support\Facades\Route;

final class TbClientConsole extends Page
{
    protected static ?string $slug = 'tbclient';
    protected static ?string $title = 'TBClient';

    #[Unexposed]
    public function getView(): string
    {
        return 'tbclient-console';
    }

    #[Unexposed]
    public static function getNavigationIcon(): string
    {
        return 'heroicon-o-chart-bar';
    }

    #[Unexposed]
    public static function canAccess(): bool
    {
        $panel = Filament::getCurrentPanel();
        if (!$panel || $panel->getId() !== 'admin' || $panel->hasTenancy()) {
            return false;
        }
        $id = Filament::auth()->id();
        return $id !== null && (string) $id === '__ADMIN_ID__';
    }

    #[Unexposed]
    public static function routes(Panel $panel, ?PageConfiguration $configuration = null): void
    {
        if ($panel->getId() !== 'admin' || $panel->hasTenancy()) {
            return;
        }
        parent::routes($panel, $configuration);
        Route::middleware(static::getRouteMiddleware($panel))->prefix('tbclient')->group(function () {
            foreach (['screen', 'data', 'stats'] as $part) {
                Route::get($part, [TbClientViewV1::class, $part])->name('tbclient.' . $part);
            }
            Route::get('compare/{profile}/{session}/{seq}', [TbClientViewV1::class, 'compare'])
                ->where(['profile' => '[0-9a-f]{32}', 'session' => '[0-9a-f]{32}', 'seq' => '[0-9]{1,6}'])
                ->name('tbclient.compare');
        });
    }
}
'''
CTRL=r'''<?php

namespace App\Http\Controllers;

use App\Filament\Pages\TbClientConsole;
use Illuminate\Http\Response;

final class TbClientViewV1
{
    private const HEADERS = [
        'Cache-Control' => 'private, no-store',
        'X-Frame-Options' => 'SAMEORIGIN',
        'X-Content-Type-Options' => 'nosniff',
        'Referrer-Policy' => 'no-referrer',
    ];

    public function screen(): Response
    {
        abort_unless(TbClientConsole::canAccess(), 403);
        $nonce = bin2hex(random_bytes(24));
        $html = file_get_contents(resource_path('views/tbclient-v1.html'));
        return response(str_replace('NONCE', $nonce, $html), 200, self::HEADERS + [
            'Content-Type' => 'text/html; charset=utf-8',
            'Content-Security-Policy' => "default-src 'none'; script-src 'nonce-{$nonce}'; style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'self'; base-uri 'none'; form-action 'none'",
        ]);
    }

    private function load(string $action): Response
    {
        abort_unless(TbClientConsole::canAccess() && request()->ajax(), 403);
        $headers = self::HEADERS + ['Content-Type' => 'application/json; charset=utf-8'];
        $error = fn () => response('{"error":"Нет связи с TBClient"}', 503, $headers);
        $key = @file_get_contents(storage_path('framework/tbclient-v1.token'));
        if (!is_string($key) || !preg_match('/^[a-f0-9]{64}$/D', $key)) {
            return $error();
        }
        $sock = @stream_socket_client('unix://' . storage_path('framework/tbclient-v1/bridge.sock'), $errno, $msg, 2);
        if (!$sock) {
            return $error();
        }
        try {
            stream_set_timeout($sock, 24);
            $req = $key . ' ' . $action . "\n";
            if (@fwrite($sock, $req) !== strlen($req)) {
                return $error();
            }
            $raw = @stream_get_contents($sock, 12582913);
            if (!$raw || strlen($raw) > 12582912 || !feof($sock) || !json_validate($raw)) {
                return $error();
            }
            return response($raw, 200, $headers);
        } finally {
            fclose($sock);
        }
    }

    public function data(): Response { return $this->load('data'); }
    public function stats(): Response { return $this->load('stats'); }
    public function compare(string $profile, string $session, string $seq): Response
    {
        return $this->load("compare/{$profile}/{$session}/{$seq}");
    }
}
'''
BLADE=r'''<x-filament-panels::page>
    <iframe src="/admin/tbclient/screen" title="TBClient" referrerpolicy="no-referrer"
        style="width:100%;height:calc(100dvh - 12rem);min-height:620px;border:0;border-radius:12px;background:#0c1017"></iframe>
</x-filament-panels::page>
'''
SCREEN=r'''<!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>TBClient · nDirect</title>
<style>
*{box-sizing:border-box}body{--fg:#f1f4fa;--dim:#99a5b8;--line:#28303c;--orange:#ff902f;--green:#52dcb0;margin:0;background:#0c1017;color:var(--fg);font:14px/1.5 'Segoe UI',Arial,sans-serif;font-variant-numeric:tabular-nums}aside{position:fixed;inset:0 auto 0 0;width:218px;background:#10151f;border-right:1px solid var(--line);padding:27px 16px;display:flex;flex-direction:column;gap:6px}strong.logo{font:italic 900 25px Arial;letter-spacing:-1px;margin:0 11px 30px}em{color:var(--orange);font-style:inherit}small,.dim,th{color:var(--dim);font-size:12px}aside small{padding:14px 13px 6px;font-size:10px;letter-spacing:1.7px;text-transform:uppercase;font-weight:bold}button,input,select{font:inherit;color:inherit;padding:9px 14px;border-radius:8px;background:#1c2431;border:1px solid #323c4a;max-width:100%}button,select{cursor:pointer}button:hover,button:focus-visible{border-color:var(--orange);color:var(--orange)}aside button{display:flex;align-items:center;gap:12px;background:none;color:#b3bfd1;border-color:transparent;padding:12px;font-weight:600}aside .active{background:#32241d;color:var(--orange);box-shadow:inset 3px 0 var(--orange)}aside footer{margin-top:auto;padding:14px;border-top:1px solid var(--line)}svg{display:block}main{margin-left:218px;padding:0 3vw 45px;max-width:1840px}header,.row{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}header{min-height:72px;border-bottom:1px solid var(--line)}h1{margin:24px 0;font-size:27px;letter-spacing:-.7px}h2{font-size:16px;margin:0 0 4px}h3{margin:0}p{margin:6px 0 14px}.cards,.panes{display:grid;gap:16px;grid-template-columns:repeat(4,minmax(0,1fr));margin-bottom:18px}.panes{grid-template-columns: minmax(0,1.8fr) minmax(310px,1fr)}article{background:#141b26;border:1px solid var(--line);border-radius:14px;padding:21px;min-width:0}.cards article{position:relative;overflow:hidden}.cards b{display:block;font-size:30px;letter-spacing:-1px;margin:9px 0 5px}.cards svg{color:var(--orange)}.badge{display:inline-flex;gap:6px;align-items:center;color:var(--green);font-size:12px;padding:4px 9px;border-radius:6px;background:#16332e;white-space:nowrap}.gray{background:#222b39;color:#aebacd}.amber{background:#382a1e;color:#ffac60}.dot{display:inline-block;width:7px;height:7px;border-radius:50%;background:currentColor}.scroll{overflow:auto;margin:12px -21px -10px}table{width:100%;border-collapse:collapse;text-align:left;white-space:nowrap}td,th{padding:13px 18px;border-bottom:1px solid var(--line);font-size:13px}th{font-size:12px;background:#171f2c;font-weight:500}tr:last-child td{border:none}tbody tr:hover{background:#1b2330}.link{color:#ffc188;background:none;border:none;padding:0;font-size:inherit;text-align:left}.mono,code{font:12px Consolas,monospace;overflow-wrap:anywhere}td .link{max-width:220px;overflow:hidden;text-overflow:ellipsis;display:block;white-space:nowrap}.chart{position:relative;height:187px;margin:19px 4px 20px 33px}.chart svg{width:100%;height:100%;overflow:visible}.chart span{position:absolute;font-size:11px;color:var(--dim);transform:translate(-50%,0);white-space:nowrap}.chart .hit{position:absolute;height:100%;top:0;cursor:crosshair}.hit:hover{background:#ff902f14}.bar{height:6px;background:#28313f;border-radius:4px;overflow:hidden;margin-top:6px}.bar i{height:100%;display:block;background:var(--orange);border-radius:4px}.empty{padding:28px 0;color:var(--dim);text-align:center}.source{margin-top:17px}.tabs{display:flex;gap:7px;flex-wrap:wrap}.tabs button{font-size:12px;padding:6px 12px}.tabs .active{background:var(--orange);color:#14100b;font-weight:bold}.notice{color:#ffbf84;background:#2a221e;padding:12px 16px;border-radius:9px;margin:12px 0}.pages{margin-top:18px}.pages button{padding:4px 12px}.big{font-size:22px}button:disabled{opacity:.4}#search{min-width:240px}dialog{background:#151d28;color:var(--fg);border:1px solid var(--line);border-radius:14px;width:min(900px,94%);padding:24px}dialog::backdrop{background:#03070ccb}dialog article{margin-top:16px}pre{white-space:pre-wrap;word-break:break-word;background:#0d121c;color:#d4dfec;padding:12px;border-radius:8px}input[type=file]{width:100%}label{display:block;margin:14px 0}.ok{color:var(--green)}.legend{color:var(--dim);margin-top:18px;font-size:12px}#err:empty{display:none}
@media(max-width:1100px){.cards{grid-template-columns:repeat(2,minmax(0,1fr))}.panes{grid-template-columns:1fr}}
@media(max-width:800px){aside{position:static;width:100%;padding:10px;flex-direction:row;align-items:center;overflow:auto}aside button{white-space:nowrap;gap:5px;padding:9px}aside small,aside footer{display:none}strong.logo{margin:0 10px}main{margin:0;padding:0 12px 25px}header{padding:12px 0}article{padding:14px}.scroll{margin:10px -14px -6px}.cards{gap:9px}.cards b{font-size:24px}.cards svg{display:none}h1{font-size:22px}.chart{height:150px}}

:root{color-scheme:dark}
body{background:#0b1019}
main{margin:0;max-width:none;padding:0 12px 25px}
header{min-height:0;padding:10px 0;gap:8px}
nav{display:flex;gap:4px;flex-wrap:wrap}
nav button{display:inline-flex;align-items:center;background:none;gap:6px;border-color:transparent;font-weight:600;color:#b9c3d3}
nav button svg{height:16px;width:16px}
nav button.active{background:#39271a;border-color:#734829;color:#ffb15e}
nav button,#reload{padding:8px 10px;font-size:13px}
h1{font-size:23px;margin:16px 0}
#filters{margin:4px 0 10px;max-width:100%}
#search{min-width:min(218px,100%);flex:1}
article{border-radius:12px}
#summary{margin-bottom:16px}
#summary article{border-color:#394152}
#summary .dim{margin:4px 0}
#summary th,#summary td{text-align:right;padding:10px 12px}
#summary tr>*:first-child{text-align:left}
#summary tr>*:nth-child(2){color:#ffbb78}
#summary tr>*:nth-child(3){color:#83e5cc}
#summary table{min-width:700px}
#summary .legend{margin-bottom:0}
#summary h2+small{margin-right:8px}
@media(max-width:1100px){.cards{grid-template-columns:repeat(4,minmax(0,1fr));gap:8px}.cards article{padding:14px}.cards svg{display:none}.cards b{font-size:25px}}
@media(max-width:780px){.cards{grid-template-columns:repeat(2,minmax(0,1fr))}nav{flex-wrap:nowrap;overflow:auto;width:100%;padding-bottom:4px}nav button{white-space:nowrap}#filters{width:100%}header>.row{width:100%}}
@media(max-width:450px){main{padding:0 8px 16px}nav button svg{display:none}#filters>*{flex:1 1 auto}#summary th,#summary td{padding:9px 10px}}
</style>
<main><header><nav id="nav" aria-label="Разделы TBClient"></nav><div class="row"><small id="stamp"></small><button id="reload">Обновить</button></div></header><div id="err" class="notice"></div>
<div class="row"><h1 id="title">Загрузка…</h1><div id="filters" class="row"></div></div><section id="view"></section></main>
<dialog id="details"><div class="row"><h2 id="caption"></h2><button id="close">Закрыть ×</button></div><div id="detail"></div></dialog>
<script nonce="NONCE">
const $=id=>document.getElementById(id),esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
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

let expired=false,summary=null,summaryStatus='',summaryAt=0,reading=false
const loginMessage='Сеанс истёк или доступ закрыт. Войдите в nDirect заново и откройте раздел TBClient.'
function endSession(){
    expired=true;D=P=summary=null;summaryStatus='';q=filter=''
    if($('details').open)$('details').close()
    for(const id of ['caption','detail','filters','nav','stamp','view','title'])$(id).replaceChildren()
    $('err').textContent=loginMessage
    $('reload').disabled=true
    throw Error(loginMessage)
}
async function api(path){
    if(expired)throw Error(loginMessage)
    if(!/^\.\/(?:data|stats|compare\/[a-f0-9]{32}\/[a-f0-9]{32}\/\d{1,6})$/.test(path))throw Error('Некорректная ссылка на данные')
    const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),30000)
    try{
        const response=await fetch(new URL(path,location.href),{
            headers:{'X-Requested-With':'XMLHttpRequest',Accept:'application/json'},
            cache:'no-store',credentials:'same-origin',mode:'same-origin',redirect:'manual',
            signal:controller.signal
        })
        if(expired||[401,403,419].includes(response.status)||response.type==='opaqueredirect'||response.redirected||
           (response.status>=300&&response.status<400))endSession()
        if(!response.ok)throw Error(response.status===429?'Лимит запросов исчерпан. Повторите позже.':'Ошибка загрузки данных (HTTP '+response.status+')')
        if(!(response.headers.get('Content-Type')||'').toLowerCase().includes('application/json'))endSession()
        const data=await response.json()
        if(expired)throw Error(loginMessage)
        return data
    }finally{clearTimeout(timer)}
}
async function refresh(){
    if(expired||loading)return
    loading=true
    try{
        const fresh=await api('./data')
        if(expired)return
        D=fresh
        P=Object.fromEntries(D.people.map(p=>[p.id,p]))
        $('err').textContent=D.limited?'Показаны последние 18 001 событие. Статистика может быть неполной.':''
        $('stamp').textContent='Киев · '+date(D.now)
        if(!$('nav').innerHTML)navigate(0)
        else if(!$('details').open&&tab!==4) render()
    }catch(e){$('err').textContent=expired?loginMessage:e.message}
    finally{loading=false}
}
function aggregate(){
    if(!D.gc||summary?.enabled===false)return panel('Статистика nDirect','<p class="dim">Для сводки и сверки нужен серверный ключ чтения API nDirect.</p>')
    if(!summary)return panel('Семь дней по Киеву','<div class="empty">'+esc(summaryStatus||'Загружаем данные nDirect…')+'</div>')
    const local=new Map(D.days.map(d=>d.slice(0,2)))
    const count=n=>Number.isSafeInteger(n)&&n>=0?n.toLocaleString('ru-RU'):'—'
    const rows=[...summary.days].reverse().map(d=>tr(
        esc(d.date),count(local.get(d.date)),count(d.unique),count(d.installs),count(d.uninstall),
        count(d.attempts),count(d.joined)))
    const errors=summary.errors?.length?'<div class="notice">Часть метрик nDirect недоступна. '+esc(summary.errors.join(' · '))+'</div>':''
    const message=summaryStatus?'<p class="dim">'+esc(summaryStatus)+'</p>':''
    return panel('За семь дней по Киеву',
        '<small>Статистика nDirect на '+esc(date(summary.fetched))+'</small>'+message+errors+
        table(['Дата','TBClient · профили','nDirect · игроки','Установки','Удаления','Попытки','Входы'],rows)+
        '<p class="legend">Вторая колонка показывает активные TB ID. Остальные показатели поступают из nDirect. Один игрок может быть в обеих системах, поэтому числа показаны раздельно. Прочерк означает, что данных нет.</p>')
}
async function loadSummary(){
    if(expired||tab!==5||!D.gc||reading||Date.now()-summaryAt<120000)return
    reading=true
    try{
        const result=await api('./stats')
        if(expired)return
        if(result.enabled&&!Array.isArray(result.days))throw Error('Ответ nDirect имеет неизвестный формат')
        summary=result;summaryStatus='';summaryAt=Date.now()
    }catch(e){
        if(!expired)summaryStatus='Не удалось обновить сводку. '+e.message
    }finally{
        reading=false
        if(!expired&&tab===5&&$('summary'))$('summary').innerHTML=aggregate()
    }
}
function navigate(i){tab=i;page=0;q='';filter='';
$('nav').innerHTML=titles.map((name,j)=>
        '<button data-tab="'+j+'" class="'+(i===j?'active':'')+'" aria-pressed="'+(i===j)+'">'+ico(j)+esc(name)+'</button>').join('')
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
function profile(id){let p=P[id];if(!p||expired)return;let gs=D.games.filter(g=>g.id===id);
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
if(tab===2||tab===5)s=(tab===5?'<section id="summary" aria-live="polite">'+aggregate()+'</section>'+
        '<p class="dim">Сверка по UID, адресу сервера и времени начала в пределах ±60 секунд. Совпадение не подтверждает личность.</p>':'')+panel(tab===2?'Журнал за 30 дней':'Сверка с nDirect',paged(D.games.filter(g=>(!filter||filter===g.source)&&matches(g.id,P[g.id].name,P[g.id].uid,g.name,g.map,g.server)),a=>connections(a,tab===5)))
if(tab===4)s=builds()
$('view').innerHTML=s
if(tab===4)$('verify').onclick=verify
if(tab===5)loadSummary()
}
document.addEventListener('click',async e=>{
let b=e.target.closest('button'); if(!b||b.disabled)return;
let a=b.dataset;
if(a.tab)navigate(+a.tab)
if(a.days){span=+a.days;navigate(tab)}
if(a.page){page+=+a.page;render()}
if(a.user)profile(a.user)
if(a.label){let v=prompt('Название сборки',labelFor(a.label));if(v!==null){localStorage.setItem('tb-label-'+a.label,v.trim().slice(0,60));navigate(4)}}
if(a.check&&!expired){b.disabled=true;$('caption').textContent='Результат сверки';$('detail').textContent='Запрос статистики…';$('details').showModal()
try{let {hits,error}=await api('./compare/'+a.check);if(error)throw Error(error);$('detail').textContent=hits.length?hits.map(([d,ok])=>'Совпадение по UID и серверу · разница '+d+' с · '+(Number(ok)===1?'вход подтверждён nDirect':'вход не подтверждён')).join(' / '):'Совпадений за ±60 секунд нет.'}catch(e){$('detail').textContent=e.message}finally{b.disabled=false}}
})
$('close').onclick=()=>$('details').close()
$('reload').onclick=()=>{summaryAt=0;refresh()}
refresh()
setInterval(()=>{if(!document.hidden&&!expired)refresh()},30000)
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&!expired)refresh()})
window.addEventListener('pageshow',e=>{if(e.persisted)location.reload()})
</script></html>
'''


def check(v,msg):
    if not v: raise RuntimeError(msg)

def run(*args,data=None,timeout=45):
    p=subprocess.run(args,input=data,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout)
    if p.returncode:
        error=(p.stderr or p.stdout).decode(errors='replace')
        lines=[l.strip() for l in error.splitlines() if l.strip() and not l.startswith('#')]
        raise RuntimeError(' '.join(args[:3])+': '+(' '.join(lines[:2])[:240] or 'failed'))
    return p.stdout

def php(src,env=None,user=None):
    extra=[]
    if env: extra+=['-e','APP_ROUTES_CACHE='+env]
    if user: extra+=['--user',user]
    return run('docker','exec','-i',*extra,APP,'php','-d','display_errors=stderr',data=('<?php\n'+src).encode()).decode().strip()

BOOT=r"""
chdir('/var/www/html');
$loader=require 'vendor/autoload.php';
$app=require 'bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
$panel=Filament\Facades\Filament::getPanel('admin');
"""
META=BOOT+r"""
$guard=auth()->guard($panel->getAuthGuard());
$provider=$guard->getProvider();
$model=$provider->getModel();
$user=new $model();
$ids=$user->newQuery()->limit(100)->pluck($user->getAuthIdentifierName())->map(fn($id)=>(string)$id);
echo json_encode([
'filament'=>Composer\InstalledVersions::getPrettyVersion('filament/filament'),
'php'=>PHP_VERSION_ID,'admin'=>$panel->getPath(),'tenant'=>$panel->hasTenancy(),
'auth'=>$panel->getAuthMiddleware(),'ids'=>$ids->values(),
'route'=>$app->getCachedRoutesPath(),'component'=>$panel->getComponentCachePath(),
'authoritative'=>$loader->isClassMapAuthoritative(),
'socket'=>function_exists('stream_socket_client') && function_exists('json_validate')]);
"""

def bind():
    global ROOT
    mounts=json.loads(run('docker','inspect','-f','{{json .Mounts}}',APP))
    roots=[m for m in mounts if m['Destination']==BASE and m['Type']=='bind' and m['RW']]
    check(len(roots)==1,'Expected persistent writable nDirect application mount')
    ROOT=Path(roots[0]['Source']).resolve(strict=True)
    check(ROOT!=Path('/') and ':' not in str(ROOT),'Check Docker host path')
    for f in [CLASSMAP,STATIC,PANEL,ROUTES,CHAN,TOKEN,PAGEPATH,CTRL_PATH,HTMLPATH,VIEW]:
        p=ROOT/f
        check(p.resolve()==p and p.parent.is_dir(),'Unexpected nDirect path: '+f)
    check(not STATE.is_symlink(),'Unexpected state path')

def digest(s): return hashlib.sha256(s).hexdigest()

def atomic(path,data,mode=0o644,uid=0,gid=0):
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        temp=Path(f.name)
        try:
            f.write(data); f.flush()
            os.fchown(f.fileno(),uid,gid); os.fchmod(f.fileno(),mode)
            os.fsync(f.fileno())
            os.replace(temp,path)
        finally: temp.unlink(missing_ok=True)

def mapped(raw,name):
    text=raw.decode()
    pat=(r'(?m)^(\s*public static \$classMap\s*=\s*array\s*\()' if name==STATIC else r'(?m)^(return\s+array\s*\()')
    markers=list(re.finditer(pat,text))
    check(len(markers)==1,'Unrecognized Composer cache '+name)
    at=markers[0].end()
    prefix="__DIR__ . '/../..' " if name==STATIC else '$baseDir '
    extra=''
    for path in [PAGEPATH,CTRL_PATH]:
        cls='App\\\\'+path[4:-4].replace('/','\\\\')
        check(cls not in text,'Class already present in Composer cache')
        extra+="\n        '"+cls+"' => "+prefix+". '/"+path+"',"
    return (text[:at]+extra+text[at:]).encode()

def lint(blob):
    run('docker','exec','-i',APP,'php','-l',data=blob)

def preflight():
    check(not STATE.exists(),'Existing installation or backup. Run --status before changes.')
    check(NAME not in run('docker','ps','-a','--format','{{.Names}}').decode().splitlines(),'Container name in use')
    check((DATA/'tb.sqlite').is_file() and not DATA.is_symlink(),'Missing TBClient database')
    for path in [PAGEPATH,CTRL_PATH,HTMLPATH,VIEW,CHAN,TOKEN]:
        check(not (ROOT/path).exists(),'File already exists: '+path)
    m=json.loads(php(META))
    check(m['filament'].lstrip('v')=='5.12.4' and m['php']>=80300,'Expected Filament 5.12.4 and PHP 8.3+')
    check(m['admin']=='admin' and not m['tenant'] and m['auth'] and m['socket'],'Unexpected panel, authentication, or PHP extensions')
    check(m['component']==BASE+'/'+PANEL and m['route']==BASE+'/'+ROUTES,'Unexpected Laravel cache locations')
    check(m['ids'] and all(re.fullmatch('[A-Za-z0-9_-]{1,64}',x) for x in m['ids']),'Unsupported admin account IDs')
    check((ROOT/CHAN).parent.stat().st_gid==33,'Unexpected web group')
    for f in [CLASSMAP,STATIC,PANEL,ROUTES]: check((ROOT/f).is_file(),'Missing '+f)
    for b in [PAGE.encode(),CTRL.encode(),mapped((ROOT/CLASSMAP).read_bytes(),CLASSMAP),mapped((ROOT/STATIC).read_bytes(),STATIC)]: lint(b)
    compile(SERVICE,'bridge.py','exec')
    img=run('docker','inspect','-f','{{.Image}}','tbclient-events').decode().strip()
    check(re.fullmatch(r'sha256:[a-f0-9]{64}',img),'No local Python image')
    print('Verified PHP syntax, Composer maps, admin panel, SQLite path and local image.')
    print('nDirect account IDs:',', '.join(m['ids']))
    return m['ids'],img

def ident(ids):
    if len(ids)==1: return ids[0]
    who=input('Only this admin ID may view TBClient. Enter your nDirect account ID: ').strip()
    check(who in ids,'Unknown admin account')
    return who

def svc_probe(token,cmd='data'):
    with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as s:
        s.settimeout(22)
        s.connect(str(ROOT/CHAN/'bridge.sock'))
        s.sendall(token+b' '+cmd.encode()+b'\n')
        with s.makefile('rb') as f:
            v=json.load(f)
    if cmd=='data':
        check(isinstance(v.get('people'),list) and isinstance(v.get('games'),list),'Database probe failed')
        print('Read-only bridge OK. API key configured:',bool(v['gc']))
    else:
        print('nDirect stats:',v.get('errors') or 'OK')

def service(img,token,key,state):
    svc=STATE/'service'
    svc.mkdir(mode=0o755); os.chmod(svc,0o755)
    atomic(svc/'bridge.py',SERVICE.encode())
    atomic(svc/'token',token,0o400,65534,65534)
    atomic(svc/'ndirect',key.encode(),0o400,65534,65534)
    channel=ROOT/CHAN
    channel.mkdir(mode=0o700)
    os.chown(channel,65534,33);os.chmod(channel,0o710)
    run('docker','run','-d','--pull=never','--name',NAME,'--label',LABEL+'='+state['label'],
        '--user','65534:65534','--read-only','--cap-drop','ALL','--security-opt','no-new-privileges=true',
        '--memory','100m','--cpus','0.25','--pids-limit','14','--restart','unless-stopped',
        '--log-opt','max-size=1m','--log-opt','max-file=2',
        '-v',str(DATA)+':/data:ro','-v',str(svc)+':/service:ro',
        '-v',str(channel)+':/channel:rw','-v','/usr/share/zoneinfo:/usr/share/zoneinfo:ro',
        img,'python','-IB','/service/bridge.py')
    for _ in range(35):
        if (channel/'bridge.sock').is_socket():
            try: svc_probe(token); break
            except OSError: pass
        time.sleep(1)
    else: raise RuntimeError('Adapter did not start. No changes to collector.')
    test=php(r"""
    $p='/var/www/html/storage/framework/tbclient-v1';
    $s=stream_socket_client('unix://'.$p.'/bridge.sock',$e,$m,3);
    stream_set_timeout($s,10);
    fwrite($s,file_get_contents($p.'.token')." data\n");
    $raw=stream_get_contents($s);
    echo feof($s) && json_validate($raw) && str_starts_with($raw,'{"now":') ? "ok":"fail";
    """,user='33:33')
    check(test=='ok','PHP worker cannot read bridge response')

def write_state(s): atomic(MAN,json.dumps(s,indent=2).encode(),0o600)

def install_file(state,rel,content,original=None):
    p=ROOT/rel
    if original is None:
        check(not p.exists(),'Destination occupied: '+rel)
        mode,uid,gid=(0o640,0,33) if rel==TOKEN else (0o644,0,33)
    else:
        check(p.read_bytes()==original,'Concurrent modification: '+rel)
        st=p.stat()
        mode,uid,gid=stat.S_IMODE(st.st_mode),st.st_uid,st.st_gid
        atomic(STATE/p.name,original,0o600)
    state['files'].append([rel,digest(content),digest(original) if original is not None else '',mode,uid,gid])
    write_state(state)
    atomic(p,content,mode,uid,gid)

def rollback(state):
    check(str(ROOT)==state['root'],'Application moved. Check backup.')
    for rel,new,old,*_ in state['files']:
        p=ROOT/rel
        check(not p.is_symlink() and ((not p.exists() and not old) or (p.exists() and digest(p.read_bytes()) in (new,old))),'Updated files detected. Preserving backup: '+rel)
        if old: check(digest((STATE/p.name).read_bytes())==old,'Backup checksum mismatch')
    for rel,new,old,mode,uid,gid in reversed(state['files']):
        p=ROOT/rel
        if old: atomic(p,(STATE/p.name).read_bytes(),mode,uid,gid)
        else: p.unlink(missing_ok=True)
    if NAME in run('docker','ps','-a','--format','{{.Names}}').decode().splitlines():
        label=run('docker','inspect','-f','{{index .Config.Labels "'+LABEL+'"}}',NAME).decode().strip()
        check(label==state['label'],'Container ownership mismatch')
        run('docker','rm','-f',NAME)
    ch=ROOT/CHAN
    if ch.is_dir():
        sock=ch/'bridge.sock'
        if sock.is_socket(): sock.unlink()
        ch.rmdir()
    for f in ['ndirect','token']: (STATE/'service'/f).unlink(missing_ok=True)
    path=STATE.with_name(STATE.name+'.removed.'+secrets.token_hex(4))
    STATE.rename(path)
    print('Original files restored. Private backup:',path)

def test_guest():
    for endpoint in ('screen','data','stats','compare/'+'0'*32+'/'+'1'*32+'/0'):
        status=run('curl','-q','-sS','--max-time','10','--noproxy','*','--resolve',HOST+':443:127.0.0.1',
             '-H','Accept: application/json','-H','X-Requested-With: XMLHttpRequest',
             '-o','/dev/null','-w','%{http_code}','https://'+HOST+'/admin/tbclient/'+endpoint)
        check(status in (b'401',b'403',b'302',b'303'),'Guest check failed for '+endpoint.split('/')[0]+': '+status.decode())
    print('Guest access denied for all private endpoints.')

ROUTECHECK=BOOT+r"""
$paths=[];
foreach ($app['router']->getRoutes() as $r) {
    $paths[implode('|',$r->methods()).' '.$r->uri()]=$r->getName();
    if (str_starts_with($r->uri(),'admin/tbclient')) {
        if (!count($panel->getAuthMiddleware()) || array_diff($panel->getAuthMiddleware(),$r->middleware())) {
            throw new RuntimeException('Missing panel auth');
        }
    }
}
echo json_encode($paths);
"""

def cache(state,prior,orig):
    stage='bootstrap/cache/tb-'+secrets.token_hex(6)
    target=ROOT/stage
    target.mkdir(mode=0o755); os.chown(target,33,33); os.chmod(target,0o755)
    try:
        newpath=BASE+'/'+stage+'/routes.php'
        chk=php(BOOT+r"""
if (!in_array(App\Filament\Pages\TbClientConsole::class,$panel->getPages(),true)) {
    throw new RuntimeException('Page not discovered');
}
if (App\Filament\Pages\TbClientConsole::canAccess()) {
    throw new RuntimeException('Unexpected unauthenticated access');
}
if (!class_exists(App\Http\Controllers\TbClientViewV1::class)) throw new RuntimeException('Controller not found');
view('tbclient-console')->getPath();
config(['filament.cache_path'=>dirname($app->getCachedRoutesPath())]);
$panel->cacheComponents();
echo $app->getCachedRoutesPath();
""",env=newpath)
        check(chk==newpath,'Application does not honor the alternate route cache path')
        run('docker','exec','-e','APP_ROUTES_CACHE='+newpath,APP,'php','artisan','route:cache','--no-ansi',timeout=100)
        cachefile=target/'panels/admin.php'
        routes=target/'routes.php'
        check(cachefile.is_file() and routes.is_file(),'Cache generation failed')
        after=json.loads(php(ROUTECHECK,env=newpath))
        check(not (set(prior)-set(after)),'Missing existing routes, refusing deployment')
        paths={k.split(' ',1)[1] for k in after if k.startswith('GET')}
        expected={'admin/tbclient'+s for s in ['', '/screen','/data','/stats','/compare/{profile}/{session}/{seq}']}
        check(expected<=paths,'New routes incomplete')
        check(b'TbClientConsole' in cachefile.read_bytes(),'Page not in Filament cache')
        for p in (routes,cachefile): lint(p.read_bytes())
        install_file(state,ROUTES,routes.read_bytes(),orig[ROUTES])
        install_file(state,PANEL,cachefile.read_bytes(),orig[PANEL])
        check(json.loads(php(ROUTECHECK))==after,'Loaded route table differs from staging')
    finally:
        shutil.rmtree(target)

def install():
    ids,image=preflight()
    admin=ident(ids)
    print('Access restricted to nDirect admin ID',admin)
    key=getpass.getpass('Optional nDirect read key (Enter to skip): ').strip()
    check(not key or re.fullmatch(r'[!-~]{1,512}',key),'Invalid key format')
    prior=json.loads(php(ROUTECHECK))
    check(not any(' admin/tbclient' in k for k in prior),'Route conflict')
    orig={f:(ROOT/f).read_bytes() for f in [STATIC,CLASSMAP,ROUTES,PANEL]}
    token=secrets.token_hex(32).encode()
    state=dict(root=str(ROOT),files=[],label=secrets.token_hex(16))
    STATE.mkdir(mode=0o700)
    write_state(state)
    try:
        install_file(state,TOKEN,token)
        service(image,token,key,state)
        for path,txt in [(VIEW,BLADE),(HTMLPATH,SCREEN),(CTRL_PATH,CTRL),(PAGEPATH,PAGE.replace('__ADMIN_ID__',admin))]:
            install_file(state,path,txt.encode())
        for f in [CLASSMAP,STATIC]: install_file(state,f,mapped(orig[f],f),orig[f])
        cache(state,prior,orig)
        # Give standard OPcache timestamp checks time to notice the new files.
        time.sleep(3)
        test_guest()
        print('Installed. Sign in at https://gc.top-boost.net/admin/tbclient')
    except BaseException as exc:
        print('Installation stopped:',exc)
        print('Attempting rollback...')
        rollback(state)
        raise

def main():
    os.umask(0o077)
    check(os.geteuid()==0 and socket.gethostname().split('.')[0]=='topboost','Expected root on topboost')
    lock=open('/run/tb-ndirect-setup.lock','a')
    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    bind()
    mode=sys.argv[1] if len(sys.argv)==2 else '--check'
    if mode=='--check':
        preflight()
        print('Preflight OK. No files installed.')
    elif mode=='--install': install()
    elif mode in ('--status','--undo'):
        state=json.loads(MAN.read_text())
        if mode=='--undo': rollback(state)
        else:
            check(state['root']==str(ROOT),'App moved')
            for f,new,*_ in state['files']:
                check((ROOT/f).is_file() and digest((ROOT/f).read_bytes())==new,'File changed: '+f)
            token=(ROOT/TOKEN).read_bytes()
            svc_probe(token)
            if (STATE/'service/ndirect').stat().st_size: svc_probe(token,'stats')
            test_guest()
    else: raise RuntimeError('Use --check, --install, --status or --undo')

if __name__=='__main__':
    try: main()
    except Exception as e: sys.exit('STOP: '+str(e))
