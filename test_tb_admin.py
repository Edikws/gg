import sqlite3, time, json, unittest, threading, http.client
from unittest.mock import patch
import tb_admin as a

class Admin(unittest.TestCase):
    def setUp(self):
        self.db=sqlite3.connect(':memory:')
        self.db.execute('CREATE TABLE events(profile,session,seq,at,kind,server,source,map,username,uid,build)')
        self.now=int(time.time())
        self.db.execute('CREATE TABLE tb_presence(profile,session,seen)')
        self.db.execute('INSERT INTO tb_presence VALUES(?,?,?)',('a'*32,'b'*32,self.now))
    def add(self,seq,kind,seconds=0):
        self.db.execute('INSERT INTO events VALUES(?,?,?,?,?,?,?,?,?,?,?)',('a'*32,'b'*32,seq,self.now-seconds,kind,'192.0.2.1:27015','internet','maps/test.bsp','<script>','uid','DEMO'))
    def get(self): return a.snapshot(self.db,self.now)
    def test_game(self):
        self.add(0,'launch',630); self.add(1,'attempt',622);self.add(2,'engine',619);self.add(3,'joined',619)
        self.assertEqual(self.get()['people'][0]['status'],'game')
        self.add(4,'leave',1)
        self.assertEqual(self.get()['people'][0]['status'],'menu')
        self.add(5,'exit')
        r=self.get();g=r['games'][0]
        self.assertEqual((g['join']-g['at'],g['end']-g['join'],g['map']),(3,618,'test'))
        self.assertEqual(r['people'][0]['status'],'offline')
    def test_expiry(self):
        self.add(0,'launch')
        self.assertEqual(a.snapshot(self.db,self.now+91)['people'][0]['status'],'offline')
    def test_retention(self):
        self.add(0,'launch',86400);self.add(1,'exit')
        self.assertEqual(self.get()['days'][-1][1:],[1,1,1])
    def test_cancel(self):
        self.add(0,'attempt',7);self.add(1,'cancel')
        self.assertIsNone(self.get()['games'][0]['join'])
    def test_denied(self):
        server=a.http.server.HTTPServer(('127.0.0.1',0),a.Handler)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        self.add(0,'launch')
        with patch.object(a,'read',return_value=self.get()):
            for path,token,status in [('/', '',200),('/data','',401),('/data',a.TOKEN,200)]:
                c=http.client.HTTPConnection(*server.server_address)
                c.request('GET',path,headers={'Host':'127.0.0.1:8877','Authorization':'Bearer '+token})
                r=c.getresponse()
                self.assertEqual(r.status,status)
                self.assertNotIn(a.TOKEN.encode(),r.read())
                self.assertNotIn(a.TOKEN,str(r.getheaders()))
                c.close()
if __name__=='__main__':unittest.main()
