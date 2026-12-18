"""Read-only, offline inspection for a TBClient pilot. No Laravel boot or writes."""
import datetime as dt
import json
import re
import sqlite3
import subprocess
import sys

def source(path):
    result = subprocess.run(['docker','exec','gctop-boostnet-octane-1','cat','app/'+path+'.php'],
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,timeout=12)
    if result.returncode: raise SystemExit('Cannot read '+path)
    return result.stdout.decode('utf-8',errors='replace')

def inspect(job, enum, handlers):
    # Only emit simple identifiers, enum values and structural hints, never PHP source.
    key=r"""['"]([a-zA-Z_][a-zA-Z_0-9]{0,47})['"]"""
    data=r'\$(?:this->)?data'
    fields=set(re.findall(data+r'\s*\[\s*'+key,job))
    fields.update(re.findall(r'array_key_exists\(\s*'+key+r'\s*,\s*'+data,job))
    fields.update(re.findall(r'\$this->(?:str|int|bool|float|get)\(\s*'+key,job))
    types=set(re.findall(r'\$this->type\s*(?:===?|!==?)\s*'+key,job))
    types.update(re.findall(r'case\s+'+key+r'\s*:',job))
    calls={}
    for name,code in handlers.items():
        matches=re.findall(r'(?:ProcessPlayerSession::dispatch(?:Sync)?|new\s+ProcessPlayerSession)\s*\(([^;]{0,800})',code)
        calls[name]=[re.sub(r'\s+',' ',m.split(',',1)[1].split(',',1)[0].strip()) if ',' in m else '?' for m in matches]
        calls[name]=[x if re.fullmatch(r"""(?:type:\s*)?['"][\w.-]{1,48}['"]""",x) else 'dynamic' for x in calls[name]]
    items=re.findall(r"""\bcase\s+(\w+)\s*=\s*['"]?(\d+|[a-zA-Z_]\w*)['"]?\s*;""",enum)
    hints=sorted(set(re.findall(r'\b(?:fromTimestamp\w*|createFromTimestamp\w*|parse|eventTime|connecting_start|connected_at|disconnected_at|connection_source|duration|updateOrCreate|upsert|firstOrCreate)\b',job)))
    return dict(source_cases=dict(items),job_data_keys=sorted(fields),possible_type_checks=sorted(types),
                handler_type_literals=calls,time_and_storage_hints=hints)

def preview(rows):
    if not rows or len({r['profile'] for r in rows})!=1: raise SystemExit('Missing or ambiguous session')
    if [r['seq'] for r in rows]!=list(range(len(rows))): raise SystemExit('Sequence gap: inspect local delivery before mapping')
    out=[]
    active=None
    for r in rows:
        kind=r['kind']
        if kind=='attempt':
            active=dict(start_utc=dt.datetime.fromtimestamp(r['at'],dt.timezone.utc).isoformat(),
                        source=r['source'],uid_present=bool(r['uid']),state='pending')
            out.append(active)
            start=r['at']
            server=r['server']
            joined=None
        elif active is not None:
            if kind=='exit':
                active['state']='missing_terminal_event'
                active=None
            elif r['server']==server:
                if kind=='joined' and joined is None:
                    joined=r['at']
                    active.update(state='joined',loading_s=joined-start,has_map=bool(r['map']),has_nick=bool(r['username']))
                if kind in ('leave','cancel','error','disconnected','replaced'):
                    active['state']=kind
                    if joined is not None: active['play_s']=r['at']-joined
                    active=None
    return dict(event_count=len(rows),last=rows[-1]['kind'],attempts=out)

def main(sid):
    if not re.fullmatch('[a-f0-9]{32}',sid): raise SystemExit('Expected session ID')
    db=sqlite3.connect('file:/opt/tbclient-events/data/tb.sqlite?mode=ro',uri=True)
    db.row_factory=sqlite3.Row
    rows=db.execute('SELECT * FROM events WHERE session=? ORDER BY seq',(sid,)).fetchall()
    db.close()
    handlers={x:source('Services/GC/Handlers/'+x+'Handler') for x in ('UserActivity','SessionEnd')}
    result=inspect(source('Jobs/ProcessPlayerSession'),source('Enums/ConnectionSource'),handlers)
    print(json.dumps({'tb_preview':preview(rows),'gc_static_hints':result},indent=2))

if __name__=='__main__':
    if len(sys.argv)!=2: raise SystemExit('Usage: python3 -I tb-session-check.py SESSION')
    main(sys.argv[1])
