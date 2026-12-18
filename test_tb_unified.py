"""Use python3 -m unittest test_tb_unified with Node 18+."""
import json
from pathlib import Path
import runpy
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import patch

mod=runpy.run_path('tb-unified.py')['main'].__globals__
up=runpy.run_path('tb-updates.py')['main'].__globals__
base=up['load_base']()
old=up['render'](base,'0'*64)
out=mod['render'](base,old)


class Combined(unittest.TestCase):
    def test_gate(self):
        ctrl=out['controller']
        self.assertIn(b"if (request()->query('scope') !== 'joint')",ctrl)
        self.assertIn(b'abort_unless(TbClientConsole::canAccess() && request()->ajax(), 403);',mod['CTRL'].encode())
        self.assertIn(b'hash_equals(request()->session()->token(),$csrf)',ctrl)
        self.assertNotIn('p.ip',mod['CTRL'])
        self.assertNotIn('p.name',mod['CTRL'])
        self.assertIn(b'ORDER',ctrl.upper())
        self.assertIn(b'X-CSRF-TOKEN',out['screen'])
        self.assertIn(b'mode=ro',out['bridge'])
        self.assertEqual(mod['UPDATES_SHA'],mod['sha'](Path('tb-updates.py').read_bytes()))

    def test_old_sessions_keep_own_meta(self):
        bridge={'__name__':'test'}
        exec(out['bridge'],bridge)
        with sqlite3.connect(':memory:') as db:
            db.execute('create table events(profile,session,seq,at,kind,server,source,map,username,uid,build)')
            for i in [0,1]:
                for seq,kind in enumerate(('attempt','joined','leave')):
                    db.execute('insert into events values(?,?,?,?,?,?,?,?,?,?,?)',
                        ('1'*32,str(i)*32,seq,1800000000+i*100+seq,kind,'192.0.2.1:42','quick','maps/test.bsp','Nick','uid'+str(i),'b'+str(i)))
            result=bridge['snapshot'](db,1800000200)
            self.assertEqual(result['attemptMeta'],1)
            self.assertEqual([(g['uid'],g['build']) for g in result['games']],[('uid1','b1'),('uid0','b0')])

    def test_javascript(self):
        js=out['screen'].decode().split('<script nonce="NONCE">')[1].split('</script>')[0]
        before=r"""
const assert=require('node:assert/strict'),elements={},listeners={}
const document={getElementById(k){return elements[k]??={innerHTML:'',textContent:'',open:false,replaceChildren(){this.textContent=this.innerHTML=''},showModal(){this.open=true},close(){this.open=false}}},
 addEventListener(k,f){listeners[k]=f}}
const location={href:'https://example.test/admin/tbclient/screen'},window={addEventListener(){}},setInterval=()=>{},localStorage={getItem(){return ''}}
const now=1797633323,uid='CAFEBABE-1234-4321-9200-123456781234',id='a'.repeat(32),base={at:now-1200,name:'<img src=x>',uid,server:'192.0.2.1:27015',map:'de_test',source:'internet',result:'leave',end:now-900}
const game={...base,id,sid:'b'.repeat(32),seq:1,join:base.at+3,build:'ABCD1234'}
const first={...base,player:'5',client:'nextclient',lastBuild:'2.5.0',ok:true,play:297,loading:3}
const nd=[first,{...first,at:now-3000,end:now-2700}]
const data={attemptMeta:1,now,games:[game],people:[{id,name:game.name,uid,build:'LATER',status:'offline',last:now}],days:[['2026-12-18',0,0,0],['2026-12-19',1,0,0]],gc:true}
let authorized=true
const fetch=async(u,o)=>{
 assert.equal(u.origin,'https://example.test')
 assert.equal(o.credentials,'same-origin')
 assert.equal(o.cache,'no-store')
 const ok=!u.search||authorized
 return {ok,status:ok?200:403,headers:{get(){return 'application/json'}},json:async()=>u.search?{nd,now}:data}
}
"""
        after=r"""
setImmediate(async()=>{
    navigate(6)
    await new Promise(r=>setImmediate(r))
    assert.equal(J.rows.length,2)
    assert.equal(new Set(J.rows.map(g=>g.key)).size,1)
    assert.equal(J.merged,1)
    assert.ok($('view').innerHTML.includes('ABCD1234'))
    assert.ok(!$('view').innerHTML.includes('LATER'))
    assert.ok(!$('view').innerHTML.includes('<img src=x>'))
    assert.ok($('view').innerHTML.includes('&lt;img src=x&gt;'))
    const buttons=[]
    $('jointFilter').querySelectorAll=()=>buttons
    jointBind()
    const click=d=>$('joint').onclick({target:{closest:()=>({dataset:d})}})
    click({jwho:'0'})
    assert.ok($('detail').innerHTML.includes('по профилю'))
    assert.ok($('detail').innerHTML.includes('2.5.0'))
    $('details').close()
    click({jmode:'2'})
    assert.ok($('view').innerHTML.includes('по профилю'))
    $('jointClient').onchange({target:{value:'tbclient'}})
    assert.ok(!$('view').innerHTML.includes('2.5.0'))
    authorized=false
    await jointLoad()
    assert.equal(expired,true)
    assert.equal(J,null)
    assert.equal($('view').innerHTML,'')
    assert.equal($('detail').innerHTML,'')
})
"""
        subprocess.run(['node','-'],input=before+js+after,text=True,check=True)
        subprocess.run(['node','test-combined-core.cjs'],check=True)


class Deployment(unittest.TestCase):
    def setUp(self):
        for p in [patch.dict(mod),patch.dict(up),patch.dict(base),patch('os.fchown'),
                  patch('time.sleep'),patch('builtins.print')]:
            p.start()
            self.addCleanup(p.stop)
        td=tempfile.TemporaryDirectory(dir='.')
        self.addCleanup(td.cleanup)
        t=Path(td.name).resolve()
        state=t/'bridge'
        root=t/'panel'
        base.update(STATE=state,ROOT=root,MAN=state/'state.json',lint=lambda c:None)
        up.update(root=root,man=base['MAN'],LOG=t/'journal.json')
        mod.update(SAVE=t/'backup',query_check=lambda *a:None,probe=lambda *a:None,
                   guest=lambda *a:None,restart=lambda *a:None)
        (state/'service').mkdir(parents=True)
        (state/'service/bridge.py').write_bytes(base['SERVICE'].encode())
        manifest={'root':str(root),'files':[]}
        for rel,content in old.items():
            (root/rel).parent.mkdir(parents=True,exist_ok=True)
            (root/rel).write_bytes(content)
            manifest['files'].append([rel,mod['sha'](content),'',0o644,0,33])
        base['MAN'].write_text(json.dumps(manifest))
        up['LOG'].write_text(json.dumps(dict(done=True,next=mod['sha'](base['MAN'].read_bytes()),pin='0'*64)))
        self.paths=mod['paths'](base,up)
        self.before={k:p.read_bytes() for k,p in self.paths.items()}

    def restored(self):
        self.assertEqual({k:p.read_bytes() for k,p in self.paths.items()},self.before)
        self.assertFalse(mod['SAVE'].exists())

    def test_preflight_and_undo(self):
        mod['preflight'](base,up)
        self.restored()
        mod['install'](base,up)
        mod['status'](base,up)
        self.assertEqual(json.loads(up['LOG'].read_bytes())['next'],mod['sha'](base['MAN'].read_bytes()))
        mod['undo'](base,up)
        self.restored()

    def test_rollback(self):
        def fail(*a): raise ValueError()
        for failure in ['restart','query_check','status']:
            with self.subTest(failure=failure),patch.dict(mod,{failure:lambda *args: fail() if args[-1] else None}):
                with self.assertRaises(ValueError):
                    mod['install'](base,up)
                self.restored()

    def test_concurrent_change(self):
        mod['install'](base,up)
        self.paths['controller'].write_bytes(b'changed')
        with self.assertRaises(RuntimeError):
            mod['undo'](base,up)
        self.assertEqual(self.paths['controller'].read_bytes(),b'changed')


if __name__=='__main__': unittest.main()
