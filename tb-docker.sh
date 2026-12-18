#!/usr/bin/env bash
# Pilot on the existing Caddy bridge. Never edits or reloads Caddy.
set -euo pipefail
umask 077
cd /
proxy=gctop-boostnet-caddy-1
net=gctop-boostnet_default
name=tbclient-events
dir=/opt/tbclient-events
[[ $(hostname -s) == topboost && $EUID == 0 ]] || { echo 'Expected root on topboost'; exit 1; }
[[ $(docker network inspect -f '{{.Driver}}' "$net") == bridge ]]
[[ $(docker inspect -f '{{.State.Running}}' "$proxy") == true ]]
docker inspect -f '{{range $n,$v := .NetworkSettings.Networks}}{{println $n}}{{end}}' "$proxy" | grep -Fxq "$net"
# Report structural tokens only. Hide all values, including headers and TLS paths.
python3 -I - <<'PY'
import re
allowed=set('handle handle_path route reverse_proxy redir rewrite respond tls encode import log header root file_server php_fastcgi request_body try_files bind abort forward_auth basic_auth basicauth handle_errors order servers'.split())
for i,raw in enumerate(open('/opt/gc.top-boost.net/Caddyfile'),1):
    s=raw.split('#',1)[0].strip()
    if not s: continue
    token=s.split()[0]
    if 'gc.top-boost.net' in s and s.endswith('{'): label='gc.top-boost.net'
    elif token in allowed: label=token
    elif token.startswith('@'): label='matcher'
    elif token=='}': label='}'
    elif s.endswith('{'): label='block'
    else: continue
    print(i,label,'{' if s.endswith('{') else '')
PY
case ${1:---check} in
 --check) exit 0;;
 --install)
    if [[ -e $dir || -L $dir ]] || docker container inspect "$name" >/dev/null 2>&1 || systemctl is-active --quiet tbclient.service; then
        echo 'Existing installation detected. No overwrite.'; exit 1
    fi
    tmp=$(mktemp -d)
    trap 'rm -rf -- "$tmp"' EXIT
    cd "$tmp"
    base=https://raw.githubusercontent.com/Edikws/gg/0311c38330550969e18e061b31d1144d97c37c9a
    for f in tbservice.py test_service.py; do curl -q -fsS --max-time 30 "$base/$f" -o "$f"; done
    sha256sum -c <<'HASH'
5477fb0d8f7446d4a5c61e0347e3e664234b52782a349d208f0bc7d37d157c80  tbservice.py
5644e1916eb5d9c0a41c3db8014c2d1a82d94be97e5ead7b5a25ce61bcb31125  test_service.py
HASH
    # Bind inside the container only. No host port mapping.
    python3 -I - <<'PY'
from pathlib import Path
p=Path('tbservice.py')
s=p.read_text()
assert s.count("('127.0.0.1',8765)")==1
s=s.replace("('127.0.0.1',8765)","('0.0.0.0',8765)")
s=s.replace("    return con\n","    con.execute('PRAGMA max_page_count=65536')\n    return con\n")
s=s.replace('    def log_message', '''    def setup(self):
        self.request.settimeout(5)
        super().setup()
    def log_message''')
s=s.replace('        self.send_response(200)', '''        except sqlite3.Error:
            return self.send_error(503)
        self.send_response(200)''')
p.write_text(s)
PY
    image=python:3.12-alpine
    docker pull "$image"
    image=$(docker image inspect -f '{{.Id}}' "$image")
    opts=(--user 65534:65534 --read-only --cap-drop ALL --security-opt no-new-privileges=true --memory 96m --cpus 0.20 --pids-limit 24)
    install -d -m 700 "$dir"
    install -d -m 755 "$dir/code"
    install -m 644 tbservice.py test_service.py "$dir/code/"
    install -d -m 700 -o 65534 -g 65534 "$dir/data"
    opts+=(-v "$dir/code:/app:ro")
    docker run --rm --network none "${opts[@]}" "$image" python -B /app/test_service.py
    docker run -d --name "$name" --network "$net" --restart unless-stopped \
      --log-opt max-size=2m --log-opt max-file=2 "${opts[@]}" \
      -v "$dir/data:/data" -w /data "$image" python -IB /app/tbservice.py serve
    ;;
 --test) ;;
 *) exit 2;;
esac
for i in {1..10}; do
    reply=$(docker exec "$proxy" sh -c 'wget -T 3 -S -O /dev/null --post-data="{}" http://tbclient-events:8765/tb/events 2>&1' 2>&1 || true)
    if grep -Eq 'HTTP/[0-9.]+ 400|error: 400' <<<"$reply"; then
        echo 'OK: Caddy container reached collector. Invalid request rejected (400).'
        echo 'Internal check only. HTTPS was not tested.'
        exit 0
    fi
    sleep 1
done
docker inspect -f '{{.State.Status}}' "$name"
printf '%s\n' "$reply"
echo 'Check failed. No Caddy changes made.'
exit 1
