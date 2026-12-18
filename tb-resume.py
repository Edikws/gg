"""Resume only with an existing R1 backup. Run as root with --check, --apply or --undo."""
import hashlib, os, re, subprocess, sys, time, tempfile, shutil, fcntl
from pathlib import Path

proxy='gctop-boostnet-caddy-1'
name='tbclient-events'
cfg=Path('/opt/gc.top-boost.net/Caddyfile')
code=Path('/opt/tbclient-events/code/tbservice.py')
backup=Path('/root/tb-route-r1-backup')
mounted='/etc/caddy/Caddyfile'
original='8028392f194bd496a7d76b51b0771b1c884f372f00ecfbbedc25f7b9bece8244'
route=b'''
    # TBClient pilot R1
    handle /tb/events {
        @tb_wrong_method not method POST
        respond @tb_wrong_method 405
        request_body {
            max_size 65536
        }
        reverse_proxy tbclient-events:8765 {
            header_up X-TB-Remote {remote_host}
            header_up -Cookie
            header_up -Authorization
            header_down X-TB-Route pilot-r1
        }
    }
'''
guard=b'''
# Single-threaded collector. Bound source buckets and expire them every minute.
_window = -1
_counts = {}
def permit(remote):
    global _window
    now = int(time.monotonic() // 60)
    if now != _window:
        _counts.clear()
        _window = now
    if _counts.get(None,0) >= 600 or _counts.get(remote,0) >= 90:
        return False
    _counts[None] = _counts.get(None,0)+1
    _counts[remote] = _counts.get(remote,0)+1
    return True

'''
limit=b'''        if not permit(self.headers.get("X-TB-Remote") or self.client_address[0]):
            self.send_response(429)
            self.send_header("Retry-After","60")
            self.end_headers()
            return
'''

def require(ok,why):
    if not ok: raise RuntimeError(why)

def run(*args,data=None):
    proc=subprocess.run(args,input=data,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=45)
    require(proc.returncode==0,'Command failed: '+' '.join(args[:4])+' '+proc.stderr.decode(errors='replace')[-300:])
    return proc.stdout

def build(c,s):
    require(hashlib.sha256(s).hexdigest()==original,'Unexpected collector version. No changes.')
    require(b'/tb/events' not in c and b'@tb_wrong_method' not in c,'Route already present.')
    sites=list(re.finditer(rb'(?m)^[ \t]*(?:https://)?gc\.top-boost\.net(?::443)?[ \t]*\{[ \t]*(?:#[^\n]*)?\r?$',c))
    require(len(sites)==1,'Expected one explicit gc.top-boost.net site. No changes.')
    pos=sites[0].end()
    c=c[:pos]+route+c[pos:]
    s=s.replace(b'class Handler(',guard+b'class Handler(',1).replace(b'        self.connection.settimeout(5)',limit+b'        self.connection.settimeout(5)',1)
    require(limit in s and guard in s,'Missing insertion point')
    compile(s,'tbservice.py','exec')
    return c,s

def probe():
    image=run('docker','inspect','-f','{{.Image}}',name).decode().strip()
    script="""import http.client,time
deadline=time.monotonic()+30
attempt=0
while True:
    attempt+=1
    c=http.client.HTTPConnection('tbclient-events',8765,timeout=3)
    try:
        c.request('POST','/tb/events',body=b'{}')
        r=c.getresponse()
        if r.status!=400 or not (r.getheader('Server') or '').startswith('BaseHTTP/'):
            raise SystemExit('Unexpected collector response: '+str(r.status))
        print(r.status,r.getheader('Server'),'attempt',attempt)
        break
    except (OSError,http.client.HTTPException) as exc:
        if time.monotonic()>=deadline: raise SystemExit('Collector unavailable: '+str(exc))
        time.sleep(1)
    finally:
        c.close()
"""
    out=run('docker','run','--rm','--network','container:'+proxy,'--read-only','--cap-drop=ALL','--user','65534:65534','--memory=48m','--pids-limit=12',image,'python','-IB','-c',script)
    print('Internal POST:',out.decode().strip(),flush=True)

def validate(c):
    run('docker','exec','-i',proxy,'caddy','validate','--adapter','caddyfile','--config','-',data=c)
    print('Caddy validation OK',flush=True)

def public():
    h=run('curl','-q','--noproxy','*','--max-time','10','--resolve','gc.top-boost.net:443:127.0.0.1',
          '-sS','-D','-','-o','/dev/null','-H','Content-Type: application/json','--data','{}','https://gc.top-boost.net/tb/events')
    require(re.search(rb'(?im)^HTTP/[^ ]+ 400\b',h) and re.search(rb'(?im)^x-tb-route: *pilot-r1\s*$',h),'HTTPS status or marker missing')
    print('HTTPS POST: 400 with X-TB-Route pilot-r1. OK')

def reload_cfg(data):
    # Preserve the inode of the single-file bind mount.
    with cfg.open('r+b') as f:
        f.write(data); f.truncate(); f.flush(); os.fsync(f.fileno())
    require(run('docker','exec',proxy,'cat',mounted)==data,'Caddy mount mismatch')
    run('docker','exec',proxy,'caddy','reload','--config',mounted,'--adapter','caddyfile')

def restart(data):
    with tempfile.NamedTemporaryFile(dir=code.parent,delete=False) as f:
        f.write(data)
        os.fchmod(f.fileno(),0o644)
    os.replace(f.name,code)
    run('docker','restart','-t','5',name)
    probe()

def main(mode):
    require(mode in ('--apply','--check','--undo','--test'),'Use --check, --apply, --test or --undo')
    require(os.geteuid()==0 and os.uname().nodename.split('.')[0]=='topboost','Expected root on topboost')
    os.umask(0o077)
    lock=open('/run/tb-route.lock','a')
    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    require(not cfg.is_symlink() and not code.is_symlink(),'Unexpected symlink')
    c,s=cfg.read_bytes(),code.read_bytes()
    require(run('docker','exec',proxy,'cat',mounted)==c,'Host Caddyfile differs from container mount')
    if mode=='--undo':
        old,src=(backup/'Caddyfile').read_bytes(),(backup/'tbservice.py').read_bytes()
        new,patched=build(old,src)
        require(c in (old,new) and s in (src,patched),'Files changed since backup, refusing overwrite')
        validate(old); reload_cfg(old); restart(src)
        print('Restored original files. Backup retained.')
        return
    old,src=(backup/'Caddyfile').read_bytes(),(backup/'tbservice.py').read_bytes()
    new,patched=build(old,src)
    require(c in (old,new) and s in (src,patched),'Unexpected files. Refusing to change services.')
    print('Compared with R1 backup: Caddy=%s collector=%s' %
          ('original' if c==old else 'pilot','original' if s==src else 'pilot'),flush=True)
    require(c!=new or s==patched,'Unexpected live route without limiter. Check --undo.')
    probe()
    if mode=='--test' or c==new:
        public()
        return
    validate(new)
    if mode=='--check':
        print('Resume check OK. No changes to services.')
        return
    require(cfg.read_bytes()==c and code.read_bytes()==s,'Files changed during checks')
    touched=False
    try:
        if s!=patched: restart(patched)
        require(cfg.read_bytes()==c,'Caddyfile changed during install')
        touched=True
        reload_cfg(new)
        public()
    except BaseException as exc:
        print('Apply failed:',str(exc)[:500],flush=True)
        print('Restoring from',backup,flush=True)
        if touched:
            require(cfg.read_bytes() in (new,c),'Concurrent edit, inspect backup')
            reload_cfg(c)
        restart(src)
        print('Rollback complete. Backup retained.')
        raise
    print('Pilot active. Backup:',backup)

if __name__=='__main__':
    try: main(sys.argv[1] if len(sys.argv)==2 else '--check')
    except Exception as exc:
        print('STOP:',str(exc),flush=True)
        try:
            print(run('docker','inspect','-f','status={{.State.Status}} restarts={{.RestartCount}} oom={{.State.OOMKilled}} exit={{.State.ExitCode}}',name).decode().strip())
            errors=subprocess.run(['docker','logs','--tail','15',name],capture_output=True,timeout=5)
            for line in errors.stderr.decode(errors='replace').splitlines():
                if re.match(r'^(?:[a-zA-Z_]+\.)*[a-zA-Z_]+Error:',line): print(line[:180])
        except Exception: pass
        sys.exit(1)
