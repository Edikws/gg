import unittest, sqlite3, tempfile
from pathlib import Path
from tb_sessions import timeline,history

def event(i,kind,at,**extra):
    row=dict(profile='a'*32,session='b'*32,seq=i,kind=kind,at=at,server='192.0.2.1:27015',
             source='internet',map='maps/test.bsp',username='test',uid='uid',build='R3')
    row.update(extra)
    return row

rows=[event(i,k,t) for i,(k,t) in enumerate(zip('launch attempt engine joined leave exit'.split(),
    [1000,1011,1014,1014,1632,1633]))]

class Tests(unittest.TestCase):
    def test_repeat(self):
        r=timeline(rows+rows)
        self.assertEqual(len(r),1)
        self.assertEqual((r[0]['loading_s'],r[0]['play_s'],r[0]['source_code']),(3,618,2))
        self.assertEqual([e['type'] for e in r[0]['events']],['start','connected','end'])
    def test_cancel(self):
        r=timeline([event(0,'attempt',1,source='quick'),event(1,'cancel',2)])[0]
        self.assertIsNone(r['source_code'])
        self.assertIsNone(r['play_s'])
        self.assertEqual(len(r['events']),2)
    def test_missing_leave(self):
        self.assertEqual(timeline(rows[:4]+[event(4,'exit',1800)])[0]['status'],'missing_end')
    def test_endpoint(self):
        self.assertEqual(timeline(rows[:3]+[event(3,'joined',1050,server='other')])[0]['status'],'inconsistent')
    def test_reconnect(self):
        r=timeline(rows[:5]+[event(5,'attempt',1632)])
        self.assertNotEqual(r[0]['attempt_id'],r[1]['attempt_id'])
    def test_gap(self):
        self.assertEqual(timeline(rows[:2]+rows[3:])[0]['status'],'sequence_gap')
    def test_database(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'data.sqlite'
            db=sqlite3.connect(path)
            db.execute('CREATE TABLE events ('+','.join(rows[0])+')')
            db.executemany('INSERT INTO events VALUES ('+','.join('?' for k in rows[0])+')',[tuple(r.values()) for r in rows])
            db.commit()
            db.close()
            self.assertEqual(history(path,'session','b'*32),timeline(rows))
if __name__=='__main__': unittest.main()
