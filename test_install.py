import runpy,tempfile,os,socket,threading,unittest,sqlite3,json,hashlib
from pathlib import Path
from unittest.mock import patch
D=runpy.run_path('tb-integrate.py')
I=D['main'].__globals__
S={}
exec(D['SERVICE'],S)

class Bundle(unittest.TestCase):
    def test_transport(self):
        with tempfile.TemporaryDirectory(dir='.') as t:
            path=Path(t)/'test.db'
            c=sqlite3.connect(path)
            c.execute('CREATE TABLE events(profile,session,seq,at,kind,server,source,map,username,uid,build)')
            c.commit();c.close()
            S['DB']=path
            import socketserver
            srv=socketserver.TCPServer(('127.0.0.1',0),S['Bridge'])
            srv.token=b'A'*64
            th=threading.Thread(target=srv.serve_forever,daemon=True);th.start()
            def get(token,cmd):
                with socket.socket(socket.AF_INET) as c:
                    c.connect(srv.server_address)
                    c.sendall(token+b' '+cmd+b'\n')
                    return c.makefile('rb').read()
            try:
                self.assertEqual(get(b'X'*64,b'data'),b'')
                self.assertEqual(json.loads(get(srv.token,b'data'))['people'],[])
                self.assertFalse(json.loads(get(srv.token,b'stats'))['enabled'])
                self.assertIn('error',json.loads(get(srv.token,b'other')))
            finally:
                srv.shutdown();srv.server_close()
    def test_maps(self):
        for f,raw in [(D['CLASSMAP'],b'<?php\nreturn array(\n);'),(D['STATIC'],b'<?php\n    public static $classMap = array(\n);')]:
            patched=D['mapped'](raw,f)
            self.assertEqual(len(patched.splitlines()),len(raw.splitlines())+2)
            self.assertIn(rb'App\\Filament\\Pages\\TbClientConsole',patched)
            with self.assertRaises(RuntimeError): D['mapped'](patched,f)
            with self.assertRaises(RuntimeError): D['mapped'](b'unknown',f)
    def test_rollback(self):
        with tempfile.TemporaryDirectory(dir='.') as d,patch.dict(I):
            root=Path(d)
            I.update(ROOT=root,STATE=root/'private',MAN=root/'private/state.json',run=lambda *a:b'')
            I['STATE'].mkdir()
            state={'files':[],'root':d}
            state['root']=str(root)
            (root/'cached.php').write_bytes(b'old')
            with patch('os.fchown'):
                D['install_file'](state,'new.php',b'inserted')
                D['install_file'](state,'cached.php',b'current',b'old')
                (root/'cached.php').write_bytes(b'changed')
                with self.assertRaises(RuntimeError):D['rollback'](state)
                self.assertTrue((root/'new.php').exists())
                (root/'cached.php').write_bytes(b'current')
                D['rollback'](state)
                self.assertEqual((root/'cached.php').read_bytes(),b'old')
                self.assertFalse((root/'new.php').exists())
    def test_no_legacy_transport(self):
        for s in ('Bearer ','sessionStorage','location.hash','Authorization'):
            self.assertNotIn(s,D['SCREEN'])
        self.assertNotIn('admin/players',D['SERVICE'])
        self.assertIn('mode=ro',D['SERVICE'])
        self.assertIn('TbClientConsole::canAccess()',D['CTRL'])
if __name__=='__main__':unittest.main()
