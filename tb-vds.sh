#!/bin/bash
# Ubuntu 24.04. Default is a read-only preflight. No proxy or Docker changes.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
cd /
mode=${1:---check}
case "$mode" in --check|--install) ;; *) echo 'Use --check or --install'; exit 2;; esac
echo "Host: $(hostname)"
python3 -I -c 'import sqlite3,sys;print("Python",sys.version.split()[0],"SQLite",sqlite3.sqlite_version)'
df -h / | tail -1
free -m | head -2
ss -ltnp '( sport = :443 or sport = :8765 )'
if command -v docker >/dev/null; then
    docker ps --format '{{.Names}} {{.Ports}}' | grep -E '(:443->|:8765->)' || true
fi
if command -v nginx >/dev/null; then
    echo "Host nginx: $(systemctl is-active nginx || true)"
    grep -lE 'server_name.*gc\.top-boost\.net' /etc/nginx/{conf.d/*.conf,sites-enabled/*} 2>/dev/null || true
fi
if [[ $mode == --check ]]; then echo 'Check complete. No changes.'; exit 0; fi
[[ $EUID == 0 && $(hostname -s) == topboost ]] || { echo 'Expected sudo on topboost'; exit 1; }
if getent passwd tbclient >/dev/null || getent group tbclient >/dev/null || systemctl cat tbclient.service >/dev/null 2>&1; then
    echo 'Existing account or unit. Stopping.'; exit 1
fi
for p in /opt/tbclient /var/lib/tbclient /etc/systemd/system/tbclient.service; do
    if [[ -e $p || -L $p ]]; then echo "Already exists: $p"; exit 1; fi
done
python3 -I -c 'import socket; socket.socket().bind(("127.0.0.1",8765))'
umask 077
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
base=https://raw.githubusercontent.com/Edikws/gg/0311c38330550969e18e061b31d1144d97c37c9a
for f in tbservice.py test_service.py; do curl -q -fsS --max-time 30 "$base/$f" -o "$f"; done
sha256sum -c <<'HASH'
5477fb0d8f7446d4a5c61e0347e3e664234b52782a349d208f0bc7d37d157c80  tbservice.py
5644e1916eb5d9c0a41c3db8014c2d1a82d94be97e5ead7b5a25ce61bcb31125  test_service.py
HASH
python3 -E -s test_service.py
cat >tbclient.service <<'UNIT'
[Unit]
Description=TBClient loopback event collector
After=network.target
[Service]
User=tbclient
StateDirectory=tbclient
StateDirectoryMode=0700
WorkingDirectory=/var/lib/tbclient
ExecStart=/usr/bin/python3 -I /opt/tbclient/tbservice.py serve
Restart=on-failure
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
MemoryMax=96M
CPUQuota=20%
UMask=0077
[Install]
WantedBy=multi-user.target
UNIT
systemd-analyze verify "$tmp/tbclient.service"
useradd --system --user-group --home-dir /var/lib/tbclient --shell /usr/sbin/nologin tbclient
install -d -m 755 /opt/tbclient
install -m 644 tbservice.py /opt/tbclient/
install -m 644 tbclient.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now tbclient.service
for i in {1..10}; do
    if [[ $(curl -q --noproxy '*' -s --max-time 2 -o /dev/null -w '%{http_code}' -d '{}' http://127.0.0.1:8765/tb/events) == 400 ]]; then
        echo 'OK: 127.0.0.1:8765 rejected invalid request. HTTPS not configured.'
        exit 0
    fi
    sleep 1
done
echo 'Check systemctl status tbclient.service'
exit 1
