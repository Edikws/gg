import io,json,os,time,sqlite3,unittest
from unittest.mock import patch
import tbservice as tb
class Test(unittest.TestCase):
    def setUp(self):
        with patch.dict(os.environ,TB_DB=':memory:'):
            self.db=tb.db()
        self.token='a'*64
        self.uid='12345678-0000-4000-8000-000000000000'
        self.data=dict(session='b'*32,uid=self.uid,build='R3',start=0,
                       lines=[str(int(time.time()))+'\t'+kind+'\t1.2.3.4:27015\tquick\t\t' for kind in ('attempt','cancel')])
    def test_replay(self):
        for token in [self.token,self.token,'c'*64]:
            tb.ingest(self.db,token,self.data)
        self.assertEqual(self.db.execute('select count(*) from events').fetchone()[0],4)
    def test_invalid(self):
        for line in ('oops',self.data['lines'][0].replace('1.2.3.4','192.168.1.5')):
            with self.assertRaises(ValueError):
                tb.ingest(self.db,self.token,dict(self.data,lines=self.data['lines']+[line]))
        self.assertEqual(self.db.execute('select count(*) from events').fetchone()[0],0)
    def test_gc(self):
        day='2026-09-24'
        rows=[dict(uid=self.uid,server='a',ip='private',is_connected=0),dict(uid='other',server='b')]
        class Mock:
            def open(_,req,timeout):
                self.assertEqual(req.get_method(),'GET')
                self.assertEqual(req.get_header('X-api-key'),'test')
                return io.BytesIO(json.dumps({day:rows}).encode())
        with patch.dict(os.environ,NDIRECT_KEY='test'):
            result=tb.gc(day,self.uid,Mock())
        self.assertEqual(len(result),1)
        self.assertNotIn('ip',result[0])
        self.assertEqual(result[0]['is_connected'],0)
if __name__=='__main__': unittest.main()
