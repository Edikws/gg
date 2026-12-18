"""Local TBClient connection history. No write or network operations.
Output is an internal timeline, not a serialized nDirect request.
"""
import argparse
import datetime as dt
import hashlib
import json
import re
import sqlite3
from pathlib import Path

DB=Path('/opt/tbclient-events/data/tb.sqlite')
SOURCES={'internet':2,'favorites':3,'history':4,'unknown':0}
TERMINAL={'cancel','disconnected','error','leave','replaced'}

def utc(at):
    return dt.datetime.fromtimestamp(at,dt.timezone.utc).isoformat()

def level(value):
    return value.replace('\\','/').split('/')[-1].removesuffix('.bsp')

def timeline(rows):
    """One row per attempt. Never pair different profiles, sessions or endpoints."""
    records=[]
    seen={}
    current=None
    owner=None
    last=-1
    for e in rows:
        pair=(e['profile'],e['session'])
        if owner!=pair:
            owner=pair
            last=-1
            current=None
        seq=e['seq']
        identity=pair+(seq,)
        values=tuple(e[k] for k in ('kind','at','server','source','map','username','uid','build'))
        if identity in seen:
            if seen[identity]!=values: raise ValueError('Conflicting event with same sequence')
            continue
        seen[identity]=values
        if seq<=last: raise ValueError('Events must be ordered by session and sequence')
        if seq!=last+1 and current:
            current['status']='sequence_gap'
            current=None
        last=seq
        kind=e['kind']
        at=e['at']
        if kind=='attempt':
            if current: current['status']='missing_end'
            key=hashlib.sha256(('/'.join(pair)+'/'+str(seq)).encode()).hexdigest()
            current=dict(attempt_id=key,server=e['server'],source=e['source'],
                         source_code=SOURCES.get(e['source']),status='pending',
                         map=None,loading_s=None,play_s=None,
                         events=[dict(type='start',utc=utc(at))])
            records.append(current)
            start=previous=at
            joined=None
            uid=e['uid']
            continue
        if current is None: continue
        if kind in ('exit','launch'):
            current['status']='missing_end'
            current=None
            continue
        if kind=='browser': continue
        if e['server']!=current['server'] or uid!=e['uid'] or at<previous:
            current['status']='inconsistent'
            current=None
            continue
        previous=at
        if kind=='joined' and joined is None:
            joined=at
            current.update(status='joined',map=level(e['map']),loading_s=at-start)
            current['events'].append(dict(type='connected',utc=utc(at)))
        elif kind=='map' and joined is not None:
            current.setdefault('map_changes',[]).append(dict(utc=utc(at),map=level(e['map'])))
        elif kind in TERMINAL:
            current['status']=kind
            if joined is not None:
                current['play_s']=at-joined
            else:
                current['attempt_s']=at-start
            current['events'].append(dict(type='end',utc=utc(at)))
            current=None
    return records

def history(path,field,value):
    if field not in ('profile','session') or not re.fullmatch('[0-9a-f]{32}',value):
        raise ValueError('Expected 32 lowercase hex digits')
    db=sqlite3.connect(path.resolve().as_uri()+'?mode=ro',uri=True,timeout=3)
    try:
        db.row_factory=sqlite3.Row
        rows=db.execute('SELECT * FROM events WHERE '+field+'=? ORDER BY profile,session,seq',(value,)).fetchall()
    finally:
        db.close()
    if not rows: raise ValueError('No events found')
    if len({r['profile'] for r in rows})!=1: raise ValueError('Ambiguous session')
    return sorted(timeline(rows),key=lambda a:a['events'][0]['utc'])

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    g=p.add_mutually_exclusive_group(required=True)
    g.add_argument('--profile')
    g.add_argument('--session')
    a=p.parse_args()
    try:
        result=history(DB,'profile' if a.profile else 'session',a.profile or a.session)
        print(json.dumps(result,indent=2))
    except (ValueError,sqlite3.Error) as exc: p.error(str(exc))
