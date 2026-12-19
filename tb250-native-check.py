"""Private VDS diagnostic. Only count potential native 2.5.0 correlations.
No credentials on the command line, no player details in output, no service edits.
A time window and a reported UID cannot prove which client made a connection.
"""
import argparse
import hashlib
import json
import re
import sqlite3
import subprocess
import sys
import time
from collections import defaultdict
from contextlib import closing
from pathlib import Path

DB = Path('/opt/tbclient-events/data/tb.sqlite')
BUILD = '37BBBBB150CAF203'
APP = 'gctop-boostnet-app-1'
PHP = r"""
chdir('/var/www/html');
require 'vendor/autoload.php';
$app = require 'bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
[$sql, $args] = json_decode(stream_get_contents(STDIN), true, 8, JSON_THROW_ON_ERROR);
$pdo = $app->make('db')->connection()->getPdo();
$pdo->exec('START TRANSACTION READ ONLY');
try {
    $q = $pdo->prepare($sql);
    $q->execute($args);
    $row = $q->fetch(PDO::FETCH_NUM);
    if (!$row) exit(2);
    echo json_encode(array_map('intval', $row), JSON_THROW_ON_ERROR);
} finally {
    $pdo->exec('ROLLBACK');
}
"""


def windows(db, since, now, *, open_ranges=None):
    # Other builds are observed solely to rule out collisions with detailed TB sessions.
    events = db.execute('SELECT profile,session,seq,at,kind,uid,build FROM events '
                        'WHERE at BETWEEN ? AND ? LIMIT 50001', (since-3, now)).fetchall()
    if len(events) > 50000:
        raise ValueError('range')
    groups = defaultdict(list)
    owners, spans = defaultdict(set), defaultdict(list)
    for profile, session, seq, at, kind, uid, build in events:
        uid = (uid or '').upper().replace('-', '')
        if not re.fullmatch('[0-9A-F]{32}', uid) or uid == '0'*32:
            uid = ''
        groups[profile, session].append((seq, at, kind, uid, build))
        if uid:
            owners[uid].add(profile)
    stats = dict(native_launches=0, missing_exit=0, recent_missing_exit_15m=0,
                 invalid_sequence=0, already_detailed=0, missing_uid=0,
                 ambiguous=0, eligible_sessions=0)
    candidates, recent = [], []
    for key, rows in groups.items():
        rows.sort()
        uids = {r[3] for r in rows if r[3]}
        for uid in uids:
            spans[uid].append((min(r[1] for r in rows), max(r[1] for r in rows), key))
        if not any(r[4] == BUILD and r[2] == 'launch' and r[1] >= since for r in rows):
            continue
        stats['native_launches'] += 1
        if any(r[2] == 'attempt' for r in rows):
            stats['already_detailed'] += 1
        elif not any(r[2] == 'exit' for r in rows):
            stats['missing_exit'] += 1
            if rows[0][1] >= now-900:
                stats['recent_missing_exit_15m'] += 1
            # Separate observational counter, never an inferred exit or a paired join.
            if (open_ranges is not None and len(rows) == 1 and rows[0][0] == 0
                    and rows[0][1] >= now-3600 and len(uids) == 1
                    and len(owners[next(iter(uids))]) == 1):
                recent.append((next(iter(uids)), rows[0][1], key))
        elif ([(r[0], r[2], r[4]) for r in rows] != [(0, 'launch', BUILD), (1, 'exit', BUILD)]
              or rows[1][1] <= rows[0][1]):
            stats['invalid_sequence'] += 1
        elif not uids:
            stats['missing_uid'] += 1
        elif len(uids) > 1 or len(owners[next(iter(uids))]) > 1:
            stats['ambiguous'] += 1
        else:
            candidates.append((next(iter(uids)), rows[0][1], rows[1][1], key))
    if len(candidates) + len(recent) > 256:
        raise ValueError('range')
    result = []
    for uid, start, end, key in candidates:
        if any(k != key and a <= end+3 and b >= start-3 for a, b, k in spans[uid]):
            stats['ambiguous'] += 1
            continue
        result.append((hashlib.sha256(uid.encode('ascii')).hexdigest(), start, end))
    for uid, start, key in recent:
        if not any(k != key and a <= now and b >= start-3 for a, b, k in spans[uid]):
            open_ranges.append((hashlib.sha256(uid.encode('ascii')).hexdigest(), start, now))
    stats['eligible_sessions'] = len(result)
    return stats, result


def query(ranges):
    # Only counters cross back from nDirect. event_time follows ConnectsController.
    slots = ' UNION ALL '.join(
        f'SELECT {i} AS slot, ? AS digest, FROM_UNIXTIME(?) AS lo, FROM_UNIXTIME(?) AS hi'
        for i in range(len(ranges)))
    sql = f"""SELECT COUNT(DISTINCT w.slot), COUNT(DISTINCT s.id),
              COUNT(DISTINCT CASE WHEN s.is_connected = 1 THEN s.id END)
              FROM ({slots}) w
              JOIN players p ON p.client = 'nextclient'
              AND SHA2(UPPER(REPLACE(REPLACE(REPLACE(TRIM(p.uid),'-',''), '{{',''), '}}','')), 256) = w.digest
              JOIN player_sessions s ON s.player_id = p.id AND s.event_time BETWEEN w.lo AND w.hi"""
    return sql, [value for row in ranges for value in row]


def count(ranges):
    if not ranges:
        return [0, 0, 0]
    reply = subprocess.run(['docker','exec','-i','--user','33:33',APP,'php','-d','display_errors=stderr','-r',PHP],
                           input=json.dumps(query(ranges)).encode(), capture_output=True, timeout=25, check=True)
    values = json.loads(reply.stdout)
    if (not isinstance(values, list) or len(values) != 3 or
            any(type(x) is not int or x < 0 for x in values) or
            values[0] > min(len(ranges), values[1]) or values[2] > values[1]):
        raise ValueError('reply')
    return values


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--hours', type=int, default=24, help='Rolling window, 1 to 168 hours')
    args = parser.parse_args()
    if not 1 <= args.hours <= 168:
        parser.error('Choose 1 to 168 hours.')
    now = int(time.time())
    recent = []
    try:
        with closing(sqlite3.connect(DB.as_uri()+'?mode=ro', uri=True, timeout=3)) as db:
            stats, ranges = windows(db, now-3600*args.hours, now, open_ranges=recent)
    except (sqlite3.Error, TypeError, ValueError):
        sys.exit('Cannot read collector snapshot. Check tb.sqlite or use fewer hours.')
    try:
        matched, attempts, joined = count(ranges)
        if recent:
            _, observed, accepted = count(recent)
            stats.update(unclosed_launches_checked=len(recent), same_uid_attempts_since_launch=observed,
                         same_uid_joins_since_launch=accepted)
    except (OSError, subprocess.SubprocessError, ValueError, TypeError):
        sys.exit('Cannot read nDirect counters. Check the app container or use fewer hours.')
    print(json.dumps(dict(hours=args.hours, **stats, ndirect_checked=bool(ranges or recent),
                          sessions_with_candidates=matched, candidate_attempts=attempts,
                          candidate_joins=joined), indent=2))


if __name__ == '__main__':
    main()
