"""TBClient collector. Only expose POST /tb/events through a rate-limited HTTPS proxy."""
import sys, json, os, sqlite3, hashlib, re, ipaddress, time, datetime as dt
import urllib.request as http
from http.server import BaseHTTPRequestHandler, HTTPServer

os.umask(0o077)
def db():
    con = sqlite3.connect(os.environ.get('TB_DB','tb.sqlite'))
    con.execute('''CREATE TABLE IF NOT EXISTS events(
        profile TEXT, session TEXT, seq INTEGER, at INTEGER, kind TEXT,
        server TEXT, source TEXT, map TEXT, username TEXT, uid TEXT, build TEXT,
        PRIMARY KEY(profile,session,seq))''')
    con.execute('CREATE INDEX IF NOT EXISTS timeline ON events(at)')
    return con

def parse(token, data):
    if not re.fullmatch('[0-9a-f]{64}',token):
        raise ValueError
    profile = hashlib.sha256(token.encode()).hexdigest()[:32]
    sid, uid, build = data['session'],data['uid'],data['build']
    if not re.fullmatch('[0-9a-f]{32}',sid) or not re.fullmatch(r'[a-zA-Z0-9_.-]{1,32}',build):
        raise ValueError
    if not isinstance(uid,str) or uid and not re.fullmatch('[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}',uid):
        raise ValueError
    start, lines = data['start'],data['lines']
    if type(start)!=int or not 0<=start<100000 or not isinstance(lines,list) or not 1<=len(lines)<=50:
        raise ValueError
    for i,line in enumerate(lines,start):
        at,kind,server,source,level,name=line.split('\t')
        if not re.fullmatch('[0-9]{10}',at) or not time.time()-30*86400<int(at)<time.time()+600:
            raise ValueError
        if kind not in 'launch browser attempt engine joined map cancel error disconnected replaced leave exit'.split():
            raise ValueError
        if source and source not in 'quick card internet favorites history menu unknown'.split():
            raise ValueError
        if server:
            addr,port=server.split(':')
            if not ipaddress.IPv4Address(addr).is_global or not port.isdecimal() or not 1<=int(port)<=65535:
                raise ValueError
        elif kind not in ('launch','browser','exit'):
            raise ValueError
        if len(name)>96 or len(level)>96 or any(ord(c)<32 for c in name+level):
            raise ValueError
        yield profile,sid,i,int(at),kind,server,source,level,name,uid.upper(),build

def ingest(con,token,data):
    rows=list(parse(token,data))
    with con:
        con.executemany('INSERT OR IGNORE INTO events VALUES(?,?,?,?,?,?,?,?,?,?,?)',rows)
    return rows[0][0]

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_POST(self):
        self.connection.settimeout(5)
        if self.path!='/tb/events':
            return self.send_error(404)
        try:
            n=int(self.headers.get('Content-Length','0'))
            if not 1<=n<=65536: raise ValueError
            data=json.loads(self.rfile.read(n))
            profile=ingest(self.server.con,self.headers.get('X-TB-Token',''),data)
        except (ValueError,KeyError,AttributeError,TypeError,OverflowError,RecursionError):
            return self.send_error(400)
        self.send_response(200)
        self.send_header('Content-Type','application/json')
        self.end_headers()
        self.wfile.write(json.dumps(dict(profile=profile)).encode())

class NoRedirect(http.HTTPRedirectHandler):
    def redirect_request(self,*args): return None

def gc(day,uid,opener):
    url='https://gc.top-boost.net/api/v1/connects?from='+day+'&to='+day+'&tz=UTC&client=nextclient'
    req=http.Request(url,headers={'X-API-Key':os.environ['NDIRECT_KEY']})
    with opener.open(req,timeout=12) as f:
        rows=json.load(f).get(day,[])
    keys='server map connection_source is_connected duration connected_at disconnected_at'.split()
    return [{k:r.get(k) for k in keys} for r in rows if r.get('uid','').strip('{}').upper()==uid]

def report(con,profile,day):
    date=dt.date.fromisoformat(day)
    start=int(dt.datetime.combine(date,dt.time(),tzinfo=dt.timezone.utc).timestamp())
    con.row_factory=sqlite3.Row
    rows=[dict(r) for r in con.execute('SELECT * FROM events WHERE profile=? AND at>=? AND at<? ORDER BY at,session,seq',(profile,start,start+86400))]
    print(json.dumps({'tbclient':rows},indent=2))
    uids={r['uid'] for r in rows if r['uid']}
    if os.getenv('NDIRECT_KEY') and len(uids)==1:
        print(json.dumps({'ndirect_by_claimed_uid':gc(date.isoformat(),uids.pop(),http.build_opener(NoRedirect()))},indent=2))
    else:
        print('GC skipped. Need NDIRECT_KEY and a single shared UID.',file=sys.stderr)

if __name__=='__main__':
    con=db()
    if sys.argv[1:]==['serve']:
        server=HTTPServer(('127.0.0.1',8765),Handler)
        server.con=con
        last=0
        while True:
            if time.time()-last>3600:
                last=time.time()
                with con: con.execute('DELETE FROM events WHERE at<?',(int(last)-30*86400,))
            server.handle_request()
    elif sys.argv[1:]==['profiles']:
        for r in con.execute('SELECT profile, max(at), count(distinct session) FROM events GROUP BY profile ORDER BY 2 DESC LIMIT 100'):
            print(*r)
    elif len(sys.argv)==4 and sys.argv[1]=='report':
        report(con,*sys.argv[2:])
    else:
        sys.exit('serve | profiles | report PROFILE YYYY-MM-DD (UTC)')
