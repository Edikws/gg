import io
import json
import unittest
from unittest.mock import patch
import runpy,types
bridge=types.ModuleType('bridge')
exec(runpy.run_path('tb-integrate.py')['SERVICE'],bridge.__dict__)


class Response(io.BytesIO):
    def __init__(self, body, status=200):
        super().__init__(json.dumps(body).encode())
        self.status = status
        self.length = None


class TestStats(unittest.TestCase):
    def setUp(self):
        bridge._STATS_CACHE = None
        self.patch = patch.object(bridge.http.client, "HTTPSConnection")
        self.conn = self.patch.start()
        self.addCleanup(self.patch.stop)
        self.get = self.conn.return_value.getresponse
        self.today = bridge._stats_days()[-1]

    def test_disabled(self):
        self.assertFalse(bridge.stats("")["enabled"])
        self.assertFalse(bridge.stats("bad\r\nvalue")["enabled"])
        self.conn.assert_not_called()

    def test_summary(self):
        self.get.side_effect = [Response([dict(date=self.today, count=3)]),
            Response([]), Response([]), Response({self.today: [
                dict(uid="secret-client", ip="192.0.2.1",is_connected=1),
                dict(is_connected="0"),dict(is_connected=True)]})]
        result = bridge.stats("test")
        self.assertEqual(result['errors'], [])
        self.assertEqual(len(result["days"]), 7)
        self.assertEqual(result["days"][-1], dict(date=self.today, unique=3, installs=0,
            uninstall=0, attempts=3, joined=2))
        self.assertEqual(result["days"][0]["unique"], 0)
        self.assertNotIn("secret-client", str(result))
        self.assertNotIn("192.0.2.1", str(result))
        self.assertEqual(self.conn.call_count,4)
        self.assertEqual(self.conn.call_args.args[0],"gc.top-boost.net")
        method, url = self.conn.return_value.request.call_args.args
        self.assertEqual(method, "GET")
        self.assertIn("/api/v1/connects?", url)
        self.assertIn("tz=Europe%2FKyiv", url)
        result["days"].clear()
        self.assertEqual(len(bridge.stats("test")["days"]),7)
        self.assertEqual(self.conn.call_count,4)

    def test_failure_isolated(self):
        self.get.side_effect = [Response("ignored",302),Response([dict(date=self.today,count=-1)]),
            Response([]), Response({self.today: [dict(is_connected=42)]})]
        result = bridge.stats("demo")
        self.assertEqual(self.conn.call_count,4)
        self.assertEqual(len(result["errors"]),3)
        self.assertEqual(result["days"][0]["uninstall"],0)
        self.assertIsNone(result["days"][0]["installs"])
        self.assertIsNone(result["days"][-1]["joined"])

    def test_auth_and_limit(self):
        self.get.side_effect=[Response("ignored",401),Response("ignored",429)]
        for key in ("wrong","renewed"):
            self.assertEqual(len(bridge.stats(key)["errors"]),1)
        self.assertEqual(self.conn.call_count,2)

    def test_network_and_size(self):
        self.get.side_effect = [Response("x"*70000),TimeoutError(),OSError("private"),
            Response([])]
        result=bridge.stats("test")
        self.assertEqual(len(result["errors"]),3)
        self.assertNotIn("private",str(result))
        self.assertEqual(result["days"][-1]["attempts"],0)


from pathlib import Path
import subprocess

before = r"""
const assert=require('node:assert/strict'), listeners={}, elements={}, requests=[];
let state='ok'
const document={addEventListener(k,f){listeners[k]=f},getElementById(k){return elements[k]??={innerHTML:'',textContent:'',open:false,replaceChildren(){this.innerHTML='';this.textContent=''},showModal(){this.open=true},close(){this.open=false}}}}
const window={addEventListener(){}},location={href:'https://gc.top-boost.net/admin/tbclient/screen'},localStorage={getItem(){return ''}}
const setInterval=()=>{},testRows={now:1797632220,days:[["2026-12-18",1,0,0],["2026-12-19",1,1,1]],people:[{id:"a".repeat(32),name:"test",build:"abc",status:"offline",last:1797632220}],games:[{id:"a".repeat(32),sid:"b".repeat(32),at:1797632220,seq:0,server:"192.0.2.1:27015",source:"internet",result:"cancel"}]}
testRows.gc=true
const fetch=async(url,opts)=>{
    assert.equal(url.origin,'https://gc.top-boost.net')
    assert.match(url.pathname,/^\/admin\/tbclient\/(data|stats|compare\/)/)
    assert.equal(opts.credentials,'same-origin')
    assert.equal(opts.mode,'same-origin')
    assert.equal(opts.redirect,'manual')
    assert.equal(opts.headers['X-Requested-With'],'XMLHttpRequest')
    requests.push(url.pathname)
    const body=url.pathname.endsWith('/data')?testRows:url.pathname.endsWith('/stats')?{enabled:true,fetched:testRows.now,days:[{date:'2026-12-19',unique:41,installs:null,uninstall:1,attempts:50,joined:48}],errors:['<b>test</b>']}:{hits:[[1,1]]}
    return {ok:state==='ok',status:state==='ok'?200:Number(process.argv[2]),type:process.argv[2]==='0'&&state!=='ok'?'opaqueredirect':'basic',headers:{get(){return 'application/json'}},json:async()=>body}
}
"""
after=r"""
setImmediate(async()=>{
 assert.ok($('nav').innerHTML.includes('nDirect'))
 assert.ok($('view').innerHTML.includes('Активные профили'))
 for(let i=1;i<=5;i++){navigate(i);assert.ok($('view').innerHTML)}
 await new Promise(r=>setImmediate(r))
 assert.ok($('summary').innerHTML.includes('nDirect · игроки'))
 assert.ok($('summary').innerHTML.includes('>41<'))
 assert.ok($('summary').innerHTML.includes('>—<'))
 assert.ok($('summary').innerHTML.includes('&lt;b&gt;'))
 assert.equal(requests.length,2)
 const g=D.games[0],b={dataset:{check:g.id+'/'+g.sid+'/'+g.seq}}
 await listeners.click({target:{closest(){return b}}})
 assert.ok($('detail').textContent.includes('подтверждён'))
 assert.equal(requests.length,3)
 state='expired'
 await refresh()
 assert.ok(expired)
 assert.ok(!$('details').open)
 assert.equal($('view').innerHTML,'')
 assert.equal($('detail').textContent,'')
 assert.equal(D,null)
 assert.ok($('err').textContent.includes('Войдите'))
 console.log('OK',process.argv[2])
})
"""
if __name__=='__main__':
    result=unittest.main(exit=False)
    if not result.result.wasSuccessful(): raise SystemExit(1)
    root=Path(__file__).resolve().parent
    browser=runpy.run_path('tb-integrate.py')['SCREEN'].split('<script nonce="NONCE">')[1].split('</script>')[0]
    for status in ['401','403','419','0']:
        subprocess.run(['node','-',status],input=before+browser+after,text=True,cwd=root,check=True)
