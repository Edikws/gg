"""Compare one TBClient session to nDirect, without client filtering or remote writes."""
import datetime as dt
import getpass
import json
import os
import re
import sqlite3
import sys
import urllib.request as http
import urllib.error

class Direct(http.HTTPRedirectHandler):
    def redirect_request(self,*args): return None

def norm(s):
    return str(s or '').strip().strip('{}').lower()

def mapname(s):
    return norm(s).replace('\\','/').split('/')[-1].removesuffix('.bsp')

def compare(events, rows):
    out=[]
    for i,e in enumerate(events):
        if e['kind']!='attempt': continue
        tail=[]
        for x in events[i+1:]:
            if x['kind']=='attempt': break
            tail.append(x)
        joined=next((x for x in tail if x['kind']=='joined'),None)
        leave=next((x for x in tail if x['kind']=='leave'),None)
        at=dt.datetime.fromtimestamp(e['at'],dt.timezone.utc)
        record=dict(utc=at.isoformat(),server=e['server'],source=e['source'],
                    map=mapname(joined['map']) if joined else None,
                    loading_s=joined['at']-e['at'] if joined else None,
                    play_s=leave['at']-joined['at'] if joined and leave else None,
                    same_uid=[],other_uid_candidates=0)
        for r in rows:
            if r.get('server')!=e['server']: continue
            when=dt.datetime.strptime(r['connected_at'],'%Y-%m-%d %H:%M:%S').replace(tzinfo=dt.timezone.utc)
            delta=int(when.timestamp())-e['at']
            if abs(delta)>60: continue
            same_map=bool(record['map']) and record['map']==mapname(r.get('map'))
            if norm(e['uid']) and norm(e['uid'])==norm(r.get('uid')):
                record['same_uid'].append(dict(client=r.get('client'),delta_s=delta,
                    map_matches=same_map,connected=r.get('is_connected'),source=r.get('connection_source')))
            elif same_map and norm(r.get('uid')) and norm(e['uid']):
                record['other_uid_candidates']+=1
        out.append(record)
    return out

def main(session):
    if not re.fullmatch('[0-9a-f]{32}',session): sys.exit('Expected session ID')
    db=sqlite3.connect('file:/opt/tbclient-events/data/tb.sqlite?mode=ro',uri=True)
    db.row_factory=sqlite3.Row
    events=db.execute('SELECT profile,seq,at,kind,server,source,map,uid FROM events WHERE session=? ORDER BY seq',(session,)).fetchall()
    db.close()
    if len({e['profile'] for e in events})!=1: sys.exit('Missing or ambiguous session')
    times=[e['at'] for e in events if e['kind']=='attempt']
    if not times: sys.exit('No attempts')
    first=dt.datetime.fromtimestamp(min(times)-60,dt.timezone.utc).date()
    last=dt.datetime.fromtimestamp(max(times)+60,dt.timezone.utc).date()
    if (last-first).days>=7: sys.exit('Date range exceeds API limit')
    key=os.getenv('NDIRECT_KEY') or getpass.getpass('nDirect read key: ')
    if not key.strip(): sys.exit('Missing key')
    url=f'https://gc.top-boost.net/api/v1/connects?from={first}&to={last}&tz=UTC'
    req=http.Request(url,headers={'X-API-Key':key.strip()})
    with http.build_opener(Direct()).open(req,timeout=20) as f:
        result=json.load(f)
    if result==[]: result={}
    if not isinstance(result,dict) or any(not isinstance(v,list) for v in result.values()):
        sys.exit('Unexpected GC response')
    rows=[r for group in result.values() for r in group]
    print(json.dumps(dict(events=len(events),last_event=events[-1]['kind'],
        gc_rows_in_range=len(rows),attempts=compare(events,rows)),indent=2))

if __name__=='__main__':
    if len(sys.argv)!=2: sys.exit('Usage: tb-match.py SESSION')
    try: main(sys.argv[1])
    except urllib.error.HTTPError as e: sys.exit('GC HTTP '+str(e.code))
    except (OSError,ValueError,KeyError,sqlite3.Error) as e: sys.exit('Check failed: '+type(e).__name__)
