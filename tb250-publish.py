"""Publish one signed GameMenu.res to TBClient's isolated 2.5.0 feed on Ubuntu.
Run as root with --check /root/pack-N, then --publish /root/pack-N.
The signing key never leaves the Windows publisher.
"""
import argparse
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile

CHANNEL = 'TBClient-Menu-250-v1'
MENU = 'cstrike/resource/GameMenu.res'
JOURNAL = Path('/opt/tbadmin-releases-v1/journal.json')
STATE = Path('/opt/tbadmin-menu-250-v1')
PIN = 'storage/framework/tbpack-public.xml'


def require(condition, why):
    if not condition:
        raise ValueError(why)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read(path, limit=131072):
    require(path.resolve(strict=True) == path, f'Unexpected link: {path}')
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as file:
        info = os.fstat(file.fileno())
        require(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= limit, f'Invalid file: {path}')
        data = file.read(limit + 1)
        require(len(data) == info.st_size, f'File changed: {path}')
        return data


def public_der(xml, pin):
    require(digest(xml) == pin, 'Publisher fingerprint changed')
    m = re.fullmatch(rb'<RSAKeyValue><Modulus>([A-Za-z0-9+/]{512})</Modulus>'
                     rb'<Exponent>AQAB</Exponent></RSAKeyValue>', xml)
    require(m, 'Expected the installed RSA-3072 public XML')
    n = base64.b64decode(m[1], validate=True)
    require(n[0] >= 128 and n[-1] & 1, 'Invalid publisher modulus')
    # Fixed X.509 SubjectPublicKeyInfo framing for exactly 3072 bits, exponent 65537.
    return (bytes.fromhex('308201a2300d06092a864886f70d01010105000382018f003082018a0282018100')
            + n + bytes.fromhex('0203010001'))


def verify(key, payload, signature):
    # Linux memory-backed descriptors keep --check free of on-disk writes.
    with os.fdopen(os.memfd_create('public'), 'wb', 0) as pub, \
            os.fdopen(os.memfd_create('signature'), 'wb', 0) as sig:
        pub.write(key)
        sig.write(signature)
        pub.seek(0)
        sig.seek(0)
        result = subprocess.run([
            'openssl', 'dgst', '-sha256', '-keyform', 'DER',
            '-verify', f'/proc/self/fd/{pub.fileno()}', '-signature', f'/proc/self/fd/{sig.fileno()}'
        ], input=payload, pass_fds=(pub.fileno(), sig.fileno()), capture_output=True, timeout=10)
        require(result.returncode == 0, 'Invalid release signature')


def unique(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), 'Duplicate JSON key')
    return result


def decode(text):
    require(isinstance(text, str), 'Expected Base64 text')
    data = base64.b64decode(text, validate=True)
    require(data and base64.b64encode(data).decode() == text, 'Invalid Base64')
    return data


def manifest(raw, key):
    env = json.loads(raw.decode('utf-8'), object_pairs_hook=unique)
    require(type(env) is dict and env.keys() == {'payload', 'signature'}, 'Invalid envelope')
    payload, signature = decode(env['payload']), decode(env['signature'])
    require(len(signature) == 384, 'Invalid signature size')
    verify(key, payload, signature)
    doc = json.loads(payload.decode('utf-8'), object_pairs_hook=unique)
    require(type(doc) is dict and doc.keys() == {'channel', 'revision', 'notes', 'files'},
            'Invalid manifest')
    require(doc['channel'] == CHANNEL, 'Wrong channel')
    revision = doc['revision']
    require(type(revision) is int and 1 <= revision <= 2147483647, 'Invalid revision')
    require(isinstance(doc['notes'], str) and
            re.fullmatch(r'[^\x00-\x1f\x7f-\x9f\ud800-\udfff]{0,240}', doc['notes']), 'Invalid notes')
    require(type(doc['files']) is list and len(doc['files']) == 1, 'Expected one file')
    item = doc['files'][0]
    require(type(item) is dict and item.keys() == {'path', 'sha256', 'size'} and
            item['path'] == MENU, 'Only GameMenu.res is allowed')
    require(isinstance(item['sha256'], str) and re.fullmatch('[a-f0-9]{64}', item['sha256'])
            and type(item['size']) is int and 1 <= item['size'] <= 65536, 'Invalid digest or size')
    return revision, item['sha256'], item['size']


def folder(path):
    require(path.resolve() == path and not path.is_symlink(), f'Unexpected link: {path}')
    if path.exists():
        info = path.stat()
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.geteuid() and
                not info.st_mode & 0o022, f'Expected owner-controlled directory: {path}')


def atomic(path, data, *, create=False, mode=0o644):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fchmod(tmp.fileno(), mode)
            os.fsync(tmp.fileno())
            if create:
                os.link(tmp.name, path)  # Content-addressed files are never overwritten.
            else:
                os.replace(tmp.name, path)
            sync = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(sync)
            finally:
                os.close(sync)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def release(root, pack, pin, publish, state=STATE):
    key = public_der(read(root / PIN, 583), pin)
    raw = read(pack / 'release.json')
    revision, sha, size = manifest(raw, key)
    binary = read(pack / 'files' / (sha + '.bin'), size)
    require(len(binary) == size and digest(binary) == sha, 'GameMenu.res hash or size differs')
    menu = binary.decode('utf-8-sig')
    require(not re.search(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', menu) and
            re.match(r'\s*"GameMenu"\s*\{', menu) and menu.rstrip().endswith('}') and
            re.search(r'"command"\s+"ConnectToRandomServer"', menu) and
            re.search(r'"command"\s+"OpenServerBrowser"', menu),
            'Expected native GameMenu.res with quick play and server browser')
    parent = root / 'public/tb'
    feed = parent / 'menu-250'
    live = feed / 'release.json'
    blob = feed / 'files' / (sha + '.bin')
    latest = state / 'latest.json'
    folder(parent)
    lock = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX if publish else fcntl.LOCK_SH)
        for directory in (feed, blob.parent, state):
            folder(directory)
        for path in (live, latest, blob):
            require(not path.is_symlink(), f'Unexpected link: {path}')
        already_live = False
        for path in (live, latest):
            if path.exists():
                old = read(path)
                previous = manifest(old, key)[0]
                # An interruption after saving the private high-water mark may
                # only resume the exact same signed envelope or a later release.
                if not publish and path == live and old == raw:
                    already_live = True
                    continue
                require(revision > previous or (path == latest and old == raw),
                        f'Revision must be newer than {previous}')
        if already_live:
            require(blob.exists() and latest.exists() and read(latest) == raw, 'Incomplete published release')
        if blob.exists():
            require(read(blob, size) == binary, 'Existing public blob is damaged')
        if not already_live:
            require(shutil.disk_usage(parent).free > 2**31 + size, 'Keep 2 GiB free on the VDS')
        print(f'Verified {CHANNEL} revision {revision}, {size} bytes, GameMenu {sha[:16].upper()}')
        if not publish:
            print('Published menu matches. No changes.' if already_live else 'Check OK. No changes.')
            return
        for directory, mode in ((state, 0o700), (feed, 0o755), (blob.parent, 0o755)):
            if not directory.exists():
                directory.mkdir(mode=mode)
                directory.chmod(mode)
        if not blob.exists():
            atomic(blob, binary, create=True)
        atomic(latest, raw, mode=0o600)
        atomic(live, raw)
        print('Published https://gc.top-boost.net/tb/menu-250/release.json')
    finally:
        os.close(lock)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--check', action='store_true', help='verify without publication')
    mode.add_argument('--publish', action='store_true', help='make the signed package public')
    parser.add_argument('pack', type=Path)
    args = parser.parse_args()
    require(os.geteuid() == 0, 'Run as root on the nDirect VDS')
    pack = args.pack.absolute()
    require(pack.resolve(strict=True) == pack and Path('/root') in pack.parents, 'Stage under /root')
    journal = json.loads(read(JOURNAL))
    mounts = json.loads(subprocess.check_output(
        ['docker', 'inspect', '-f', '{{json .Mounts}}', 'gctop-boostnet-app-1'], timeout=10))
    roots = [Path(m['Source']).resolve(strict=True) for m in mounts
             if m['Destination'] == '/var/www/html' and m['Type'] == 'bind' and m['RW']]
    require(journal['done'] and len(roots) == 1 and str(roots[0]) == journal['root']
            and roots[0] != Path('/'), 'Check nDirect mount and publisher installation')
    release(roots[0], pack, journal['pin'], args.publish)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, RecursionError, subprocess.SubprocessError) as error:
        sys.exit(f'STOP: {error}')
