"""Run from repository root with python3 -m unittest test_tb_updates."""
import json
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

mod=runpy.run_path('tb-updates.py')['main'].__globals__
base=mod['load_base']()

class UpgradeTest(unittest.TestCase):
    def setUp(self):
        patcher=patch.dict(mod)
        patcher.start()
        self.addCleanup(patcher.stop)
        for op in ['os.chown','os.fchown','time.sleep','builtins.print']:
            p=patch(op)
            p.start()
            self.addCleanup(p.stop)
        td=tempfile.TemporaryDirectory(dir='.')
        self.addCleanup(td.cleanup)
        tmp=Path(td.name).resolve()
        self.root=root=tmp/'panel'
        self.man=tmp/'man.json'
        self.dir=tmp/'release'
        self.before={
            base['PAGEPATH']:base['PAGE'].replace('__ADMIN_ID__','1').encode(),
            base['CTRL_PATH']:base['CTRL'].encode(),
            base['HTMLPATH']:base['SCREEN'].encode(),
            base['ROUTES']:b'original routes',
            base['PANEL']:b'original panel',
        }
        for p in ['storage/app','storage/framework','public']:
            (root/p).mkdir(parents=True)
        rows=[]
        for path,data in self.before.items():
            (root/path).parent.mkdir(parents=True,exist_ok=True)
            (root/path).write_bytes(data)
            rows.append([path,mod['sha'](data),'',0o644,0,33])
        self.data=json.dumps({'root':str(root),'files':rows}).encode()
        self.man.write_bytes(self.data)
        self.pin=b'public test marker'
        self.out=mod['render'](base,mod['sha'](self.pin))
        self.routes={'GET|HEAD admin/tbclient/release':'r','POST admin/tbclient/release':'p'}
        mod.update(root=root,man=self.man,DIR=self.dir,LOG=self.dir/'journal.json',
                   preflight=lambda *a:(mod['state'](),self.pin,self.out,{}),
                   cache=lambda *a:(b'new routes',self.routes),atom=base['atomic'],
                   validate_storage=lambda:None,php=lambda *a:json.dumps(self.routes),
                   checkpin=lambda *a:None,guest=lambda:None,static_test=lambda:None,host='unit.test')
    def original(self):
        self.assertEqual(self.man.read_bytes(),self.data)
        self.assertFalse(self.dir.exists())
        for p,data in self.before.items():self.assertEqual((self.root/p).read_bytes(),data)
        for p in ['public/tb',mod['PIN'],mod['WORK']]:self.assertFalse((self.root/p).exists())
    def test_new_routes_and_csrf(self):
        page=self.out[base['PAGEPATH']]
        self.assertIn(b"Route::post('release'",page)
        self.assertIn(b"=== '1'",page)
        ctrl=self.out[base['CTRL_PATH']]
        self.assertIn(b'hash_equals(request()->session()->token(),$csrf)',ctrl)
        self.assertIn(mod['sha'](self.pin).encode(),ctrl)
        self.assertIn(b'TbClientConsole::canAccess() && request()->ajax()',ctrl)
        html=self.out[base['HTMLPATH']]
        self.assertNotIn(b"$('verify')",html)
        self.assertIn(b'content="TBCSRF"',html)
        self.assertIn(b'X-CSRF-TOKEN',html)
    def test_undo(self):
        mod['install'](base,None)
        mod['status'](base)
        self.assertEqual((self.root/base['PANEL']).read_bytes(),b'original panel')
        mod['undo'](base)
        self.original()
    def test_failure_each_phase(self):
        for phase in ['static_test','cache','guest']:
            with self.subTest(phase=phase),patch.dict(mod,{phase:lambda *a:1/0}):
                with self.assertRaises(ZeroDivisionError):mod['install'](base,None)
                self.original()
    def test_preserve_user_changes(self):
        mod['install'](base,None)
        for rel in [mod['PUB']+'/release.json',mod['WORK']+'/staged.json',base['CTRL_PATH']]:
            p=self.root/rel
            p.write_bytes(b'changed')
            with self.assertRaises(RuntimeError):mod['undo'](base)
            self.assertEqual(p.read_bytes(),b'changed')
            p.unlink()
    def test_public_key_only(self):
        key=self.root/'test.xml'
        key.write_bytes(b'<RSAKeyValue><Modulus>'+b'x'*512+b'</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>')
        fn=runpy.run_path('tb-updates.py')['checkpin']
        fp=mod['sha'](key.read_bytes())
        self.assertEqual(fn(key,fp.upper()),key.read_bytes())
        with self.assertRaises(RuntimeError):fn(key,'f'*64)
        key.write_bytes(b'<D>secret</D>')
        with self.assertRaises(RuntimeError):fn(key,mod['sha'](key.read_bytes()))
if __name__=='__main__':unittest.main()
