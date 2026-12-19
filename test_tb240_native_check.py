"""Offline fixtures. No access to the deployed collector, Docker or player data."""
import hashlib
import json
import runpy
import sqlite3
import unittest
from pathlib import Path
from unittest.mock import patch

mod = runpy.run_path(str(Path(__file__).with_name('tb240-native-check.py')))
uid = '01234567-89AB-CDEF-1234-567890ABCDEF'
build = 'A958CD838426C13E'


class Check(unittest.TestCase):
    def setUp(self):
        self.db = db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.executescript("""
        CREATE TABLE events(profile, session, seq, at, kind, uid, build);
        CREATE TABLE players(id, uid, client);
        CREATE TABLE player_sessions(id, player_id, event_time, is_connected);
        """)
        db.create_function('FROM_UNIXTIME', 1, int)
        db.create_function('SHA2', 2, lambda s, bits: hashlib.sha256(s.encode()).hexdigest())

    def session(self, name, start, end, profile='p', identity=uid, version=build, detail=False):
        self.db.execute('INSERT INTO events VALUES(?,?,?,?,?,?,?)',
                        (profile, name, 0, start, 'launch', identity, version))
        if detail:
            self.db.execute('INSERT INTO events VALUES(?,?,?,?,?,?,?)',
                            (profile, name, 1, start+1, 'attempt', identity, version))
        if end is not None:
            self.db.execute('INSERT INTO events VALUES(?,?,?,?,?,?,?)',
                            (profile, name, 1+detail, end, 'exit', identity, version))

    def snapshot(self):
        return mod['windows'](self.db, 1000, 2000)

    def test_only_closed_native_sessions(self):
        self.session('a', 1010, 1020, version='6FC89604B1213D61')
        self.session('b', 1030, 1040, detail=True)
        self.session('c', 1050, 1060, identity='')
        self.session('d', 1070, None)
        self.session('e', 1080, 1080)
        self.session('f', 990, 1040)
        self.session('g', 1999, None)
        stats, ranges = self.snapshot()
        self.assertEqual(stats['native_launches'], 5)
        self.assertEqual(stats['already_detailed'], 1)
        self.assertEqual(stats['missing_exit'], 2)
        self.assertEqual(stats['recent_missing_exit_15m'], 1)
        self.assertEqual(stats['invalid_sequence'], 1)
        self.assertEqual(stats['missing_uid'], 1)
        self.assertFalse(ranges)
        with patch('subprocess.run', side_effect=AssertionError):
            self.assertEqual(mod['count'](ranges), [0,0,0,0])

    def test_only_exact_240_build(self):
        self.session('other', 1020, 1030, version='37BBBBB150CAF203')
        self.session('short', 1040, 1060, version=build[:12])
        self.session('current', 1200, 1300)
        stats, ranges = self.snapshot()
        self.assertEqual(stats['native_launches'], 1)
        self.assertEqual([row[1:] for row in ranges], [(1200, 1300)])

    def test_open_launch_conflicts(self):
        self.session('other-version', 1200, None, version='37BBBBB150CAF203')
        self.session('closed', 1210, 1290)
        self.session('open', 1400, None)
        recent = []
        stats, ranges = mod['windows'](self.db, 1000, 2000, open_ranges=recent)
        self.assertEqual(stats['native_launches'], 2)
        self.assertEqual(stats['ambiguous'], 1)
        self.assertEqual(stats['ambiguous_unclosed'], 1)
        self.assertFalse(ranges or recent)

    def test_unclosed_recent_launch_is_separate(self):
        self.session('open', 1500, None)
        recent = []
        stats, ranges = mod['windows'](self.db, 1000, 2000, open_ranges=recent)
        self.assertEqual(stats['missing_exit'], 1)
        self.assertEqual(stats['eligible_sessions'], 0)
        self.assertEqual(ranges, [])
        self.assertEqual([row[1:] for row in recent], [(1500,2000)])
        later = []
        mod['windows'](self.db, 1000, 5101, open_ranges=later)
        self.assertEqual(later, [])
        self.session('conflict', 1600, 1700, version='other')
        mod['windows'](self.db, 1000, 2000, open_ranges=later)
        self.assertEqual(later, [])

    def test_conflicts(self):
        self.session('a', 1010, 1070)
        self.session('b', 1060, 1090)
        self.session('c', 1200, 1450)
        self.session('d', 1440, 1520, version='6FC89604B1213D61', detail=True)
        stats, ranges = self.snapshot()
        self.assertFalse(ranges)
        self.assertEqual(stats['ambiguous'], 3)
        self.session('e', 1660, 1740, profile='someone-else')
        self.assertEqual(self.snapshot()[0]['ambiguous'], 4)

    def test_match_boundaries_and_late_uid(self):
        self.session('a', 1010, 1050)
        self.session('b', 1140, 1180)
        self.db.execute("UPDATE events SET uid = '' WHERE seq = 0 AND session = 'a'")
        self.db.executemany('INSERT INTO players VALUES(?,?,?)', [
            (1, '{'+uid.lower()+'}', 'nextclient'), (2, uid, 'spaceclient'),
            (3, '00000000-0000-0000-0000-000000000000', 'nextclient')])
        self.db.executemany('INSERT INTO player_sessions VALUES(?,?,?,?)', [
            (1,1,1009,1), (2,1,1010,0), (3,1,1050,1), (4,1,1051,1),
            (5,1,1179,1), (6,1,1179,None), (7,2,1040,1), (8,3,1040,1)])
        self.db.execute('PRAGMA query_only=ON')
        stats, ranges = self.snapshot()
        self.assertEqual(stats['eligible_sessions'], 2)
        query = mod['query'](ranges)
        self.assertNotIn(uid, json.dumps(query))
        self.assertEqual(self.db.execute(*query).fetchone(), (2,4,2,0))
        self.assertEqual(self.db.execute(*mod['query'](ranges[:1])).fetchone(), (1,2,1,0))
        self.assertIn('START TRANSACTION READ ONLY', mod['PHP'])

    def test_duplicate_ndirect_profiles_do_not_count_as_matches(self):
        self.session('a', 1001, 1100)
        self.db.executemany('INSERT INTO players VALUES(?,?,?)', [
            (1, uid, 'nextclient'), (2, uid.replace('-', '').lower(), 'nextclient')])
        self.db.executemany('INSERT INTO player_sessions VALUES(?,?,?,?)',
                            [(1,1,1050,1), (2,2,1050,1)])
        _, ranges = self.snapshot()
        self.assertEqual(self.db.execute(*mod['query'](ranges)).fetchone(), (0,0,0,1))

    def test_reject_unexpected_output(self):
        self.session('good', 1010, 1050)
        _, ranges = self.snapshot()
        with patch('subprocess.run') as call:
            call.return_value.stdout = b'[1,3,2,0]'
            self.assertEqual(mod['count'](ranges), [1,3,2,0])
            self.assertNotIn(uid, repr(call.call_args))
            for value in [b'[1,1,2,0]',b'[2,10,4,0]',b'[1,3,"private",0]',b'[1,2,2,1]',b'PHP warning']:
                call.return_value.stdout = value
                with self.assertRaises(ValueError):
                    mod['count'](ranges)


if __name__ == '__main__':
    unittest.main()
