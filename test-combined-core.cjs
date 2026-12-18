const {test} = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const js = fs.readFileSync(path.join(__dirname,'tb-unified.py'),'utf8').split("CORE = r'''")[1].split("'''")[0]
const merge = Function('"use strict";\n'+js+'\nreturn mergedSessions')()

const uid = 'AE36C15B-93B6-48FE-9A74-0123456789AB'
const other = '77141112-1212-4111-81C8-FEDCBA987654'
const common = {uid,at:1800000000,server:'192.0.2.1:27015',name:'Player',source:'internet',
    map:'de_dust',ok:true,loading:2,end:1800000082,play:80,result:'leave'}
const tb = args => Object.freeze({...common,client:'tbclient',id:'ta',build:'ABC123',...args})
const nd = args => Object.freeze({...common,client:'nextclient',player:'42',build:'',lastBuild:'2.5.0',...args})
const players = stats => new Set(stats.rows.map(r => r.key)).size

test('one player, two clients, three attempts, two different TB builds', () => {
    const report = merge([tb({uid:'{'+uid.toLowerCase()+'}'}),tb({at:common.at+200,build:'DEF456'})],
        [nd({at:common.at-500,uid:uid.replaceAll('-','')})])
    assert.equal(players(report),1)
    assert.equal(report.merged,0)
    assert.deepEqual(report.rows.map(r => r.build),['DEF456','ABC123',''])
    assert.equal(report.rows.at(-1).lastBuild,'2.5.0')
    assert.ok(report.rows.every(r => r.uid === uid))
})

test('a reciprocal match keeps TB build, uses known fields, and preserves a zero', () => {
    const report = merge([tb({name:'',source:'quick',play:null,end:null,ok:null,result:'missing',loading:0})],
        [nd({at:common.at+3,map:'MAPS\\DE_DUST.BSP'})])
    assert.equal(report.merged,1)
    assert.equal(report.rows.length,1)
    assert.equal(report.ambiguous,0)
    const [r] = report.rows
    assert.equal(r.client,'tbclient')
    assert.equal(r.player,'42')
    assert.equal(r.source,'quick')
    assert.equal(r.map,'de_dust')
    assert.equal(r.name,'Player')
    assert.equal(r.build,'ABC123')
    assert.equal(r.lastBuild,undefined)
    assert.equal(r.ok,true)
    assert.equal(r.end,common.end)
    assert.equal(r.loading,0)
    assert.equal(r.play,80)
    assert.equal(r.result,'leave')
    assert.ok(r.merged && !r.ambiguous)
})

test('identity does not rely on name, IP, or malformed UIDs', () => {
    for (const bad of ['',null,'00000000-0000-0000-0000-000000000000',uid+'}',uid+'X','NaN','{}']) {
        const report = merge([tb({uid:bad}),tb({uid:bad,id:'tb'})],[nd({uid:bad}),nd({uid:bad})])
        assert.equal(players(report),3)
        assert.equal(report.merged,0)
        assert.ok(report.rows.every(r => !r.uid))
    }
    assert.equal(players(merge([tb()],[nd({uid:other})])),2)
})

test('distinct TB profiles claiming one UID are isolated and flagged', () => {
    const report = merge([tb(),tb({id:'tb',uid:uid.toLowerCase()})],[nd()])
    assert.equal(report.conflicts,1)
    assert.equal(players(report),3)
    assert.equal(report.merged,0)
    assert.ok(report.rows.every(r => r.conflict))
})

test('same UID alone is insufficient for a mirrored connection', () => {
    for (const args of [{server:'192.0.2.1:27016'},{client:'spaceclient'},{client:'unknown'},
        {at:common.at+4},{at:common.at-4},{map:'de_nuke'},{ok:false},{end:common.end+4}]) {
        const report = merge([tb()],[nd(args)])
        assert.equal(report.rows.length,2)
        assert.ok(report.rows.every(r => !r.merged))
    }
    assert.equal(merge([tb({map:''})],[nd()]).merged,1)
    assert.equal(merge([tb(),tb()],[nd({at:common.at+5}),nd({at:common.at+5})]).rows.length,4)
})

test('multiple possible mirrors remain separate irrespective of iteration order', () => {
    const a = [tb(),tb({at:common.at+3})], b = [nd(),nd({at:common.at+6})]
    for (const [x,y] of [[a,b],[ [...a].reverse(),b.slice(0,1)],[a.slice(1),b]]) {
        const report = merge(x,y)
        assert.equal(report.merged,0)
        assert.equal(report.ambiguous,x.length+y.length)
    }
    const separate = merge([tb(),tb({at:common.at+8})],b)
    assert.equal(separate.merged,2)
})

test('dense groups do not produce a Cartesian join', () => {
    const report = merge(Array(10000).fill(tb()),Array(10000).fill(nd()))
    assert.equal(report.rows.length,20000)
    assert.equal(report.ambiguous,20000)
})

test('one TB profile before and after NextClient, no inferred connection pairing', () => {
    const report = merge([tb({uid:''}),tb({at:common.at+700})],[nd()])
    assert.equal(players(report),1)
    assert.equal(report.merged,0)
    assert.equal(report.rows.filter(r=>r.inferred).length,1)
    for(const extra of [tb({id:'another'}),tb({uid:other})]) {
        const mixed = merge([tb({uid:''}),tb(),extra],[])
        assert.ok(mixed.rows.every(r=>!r.inferred))
    }
})
