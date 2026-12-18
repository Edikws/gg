"""Read-only combined connection report for the existing TOP-BOOST nDirect admin.
Install after tb-integrate.py and tb-updates.py. No player DB or release writes.
"""
import argparse
import fcntl
import hashlib
import json
import os
import re
import runpy
import secrets
import socket
import stat
import sys
import time
from pathlib import Path

UPDATES_SHA = '200c1617c95c2cf6fe9822986c12196b0312dab633fc673472be86dd74b43c50'
SAVE = Path('/opt/tbadmin-joint-v1')
CTRL = r'''    public function data(): Response
    {
        if (request()->query('scope') !== 'joint') {
            return $this->load('data');
        }
        abort_unless(TbClientConsole::canAccess() && request()->ajax(), 403);
        $headers = self::HEADERS + ['Content-Type' => 'application/json; charset=utf-8'];
        try {
            return response(self::jointConnections(), 200, $headers);
        } catch (\Throwable $error) {
            return response('{"error":"Нет данных nDirect"}', 503, $headers);
        }
    }

    // event_time is the same start timestamp used by nDirect's ConnectsController.
    // build_version is a profile attribute, never an observed session version.
    private static function jointConnections(): string
    {
        $now = time();
        $zone = new \DateTimeZone('Europe/Kyiv');
        $start = (new \DateTimeImmutable('@'.$now))->setTimezone($zone)
            ->setTime(0, 0)->modify('-29 days')->getTimestamp();
        $max = 18000;
        $query = \Illuminate\Support\Facades\DB::table('player_sessions as s')
            ->leftJoin('players as p', 'p.id', '=', 's.player_id')
            ->whereRaw('s.event_time BETWEEN FROM_UNIXTIME(?) AND FROM_UNIXTIME(?)', [$start, $now])
            ->select(['s.player_id','s.username','s.server','s.map','s.connection_source',
                       's.is_connected','s.duration','p.uid','p.client','p.build_version'])
            ->selectRaw('UNIX_TIMESTAMP(s.event_time) as started, UNIX_TIMESTAMP(s.disconnected_at) as finished')
            ->orderByDesc('s.event_time')->orderByDesc('s.id')->limit($max+1);
        $sources = ['unknown','console','internet','favorites','history','menu','menu2'];
        $out = '{"now":'.$now.',"nd":[';
        $count = 0;
        $limited = false;
        foreach ($query->cursor() as $r) {
            $at = (int)$r->started;
            $end = isset($r->finished) && $r->finished >= $at ? (int)$r->finished : null;
            $ok = isset($r->is_connected) ? (bool)(int)$r->is_connected : null;
            $loading = isset($r->duration) ? (int)$r->duration : null;
            $play = $ok && $end !== null && $loading !== null && $end >= $at + $loading
                ? $end - $at - $loading : null;
            $client = strtolower((string)$r->client);
            $row = json_encode([
                'player'=>(string)$r->player_id,'uid'=>(string)$r->uid,
                'client'=>in_array($client,['nextclient','spaceclient'],true) ? $client : 'unknown',
                'name'=>(string)$r->username,'server'=>(string)$r->server,'map'=>(string)$r->map,
                'source'=>$sources[(int)$r->connection_source] ?? 'unknown',
                'at'=>$at,'end'=>$end,'ok'=>$ok,'loading'=>$loading,'play'=>$play,
                'result'=>$ok ? ($end === null ? 'connected' : 'leave') : ($ok === false ? 'failed' : 'unknown'),
                'build'=>'','lastBuild'=>(string)$r->build_version,
            ], JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE | JSON_UNESCAPED_UNICODE);
            if ($count >= $max || strlen($out) + strlen($row) > 10485000) {
                $limited = true;
                break;
            }
            if ($count++) $out .= ',';
            $out .= $row;
        }
        return $out.'],"limited":'.($limited ? 'true' : 'false').'}';
    }
'''
CORE = r'''// Group reported installation IDs, never nicknames or player IP addresses.
// All matching is scoped to this snapshot. No profile or session is modified.
function mergedSessions(tb, nd) {
    function guid(value) {
        if (typeof value !== 'string') return ''
        let s = value.trim().toUpperCase()
        if (s.startsWith('{') && s.endsWith('}')) s = s.slice(1, -1)
        if (/^[\dA-F]{32}$/.test(s))
            s = [s.slice(0,8), s.slice(8,12), s.slice(12,16), s.slice(16,20), s.slice(20)].join('-')
        return /^[\dA-F]{8}(?:-[\dA-F]{4}){3}-[\dA-F]{12}$/.test(s) && /[1-9A-F]/.test(s) ? s : ''
    }
    const owners = new Map(), conflicts = new Set(), known = new Map()
    const left = tb.map(r => ({...r, uid:guid(r.uid)}))
    const right = nd.map(r => ({...r, uid:guid(r.uid)}))
    for (const {uid,id} of left) {
        if (!uid || !id) continue
        if (owners.has(uid) && owners.get(uid) !== id) conflicts.add(uid)
        owners.set(uid,id)
        known.set(id,known.has(id) && known.get(id)!==uid ? null : uid)
    }

    // A bucket holds one report, or null for two or more. Only seven lookups
    // per side, even if thousands of reports share the same timestamp.
    function eligible(r, isTB) {
        return r.uid && !r.inferred && !r.conflict && r.server && Number.isSafeInteger(r.at) &&
            r.client === (isTB ? 'tbclient' : 'nextclient')
    }
    function index(rows, isTB) {
        const buckets = new Map()
        rows.forEach((r,i) => {
            // A TB profile can predate NextClient. Group its older attempts only
            // on an unambiguous one-to-one link, never collapse those attempts.
            const linked = isTB && r.id && known.get(r.id)
            if (!r.uid && linked && !conflicts.has(linked)) {
                r.uid = linked
                r.inferred = true
            }
            r.conflict = conflicts.has(r.uid)
            const fallback = isTB ? r.id : r.player
            r.key = r.uid && !r.conflict ? 'uid:' + r.uid :
                (isTB ? 'tb:' : 'nd:') + (fallback || '?row:' + i)
            r.merged = r.ambiguous = false
            if (!eligible(r,isTB)) return
            const k = r.uid + '|' + r.server + '|' + r.at
            buckets.set(k,buckets.has(k) ? null : r)
        })
        return buckets
    }
    const tbIndex = index(left,true), ndIndex = index(right,false)
    function candidate(row, otherIndex) {
        const prefix = row.uid + '|' + row.server + '|'
        let match
        for (let delta = -3; delta <= 3; ++delta) {
            const item = otherIndex.get(prefix + (row.at + delta))
            if (item === undefined) continue
            if (match || item === null) return null
            match = item
        }
        return match
    }
    function level(name) {
        return String(name || '').trim().toLowerCase().split(/[\\/]/).pop().replace(/\.bsp$/,'')
    }
    function compatible(a,b) {
        const x = level(a.map), y = level(b.map)
        if (x && y && x !== y) return false
        if (a.ok != null && b.ok != null && a.ok !== b.ok) return false
        if (a.end != null && b.end != null && Math.abs(a.end - b.end) > 3) return false
        return b.end == null || b.end >= a.at
    }
    const used = new Set()
    for (const a of left) {
        if (!eligible(a,true)) continue
        const b = candidate(a,ndIndex)
        if (b === undefined) continue
        // Never remove matches from the index while resolving later attempts.
        // A quick reconnect must not become 'unique' due to iteration order.
        if (!b || candidate(b,tbIndex) !== a || !compatible(a,b)) {
            a.ambiguous = true
            continue
        }
        used.add(b)
        a.merged = true
        a.player = b.player
        if (!a.name) a.name = b.name
        if (!a.map) a.map = b.map
        if (!a.source || a.source === 'unknown') a.source = b.source
        if ((a.ok == null && b.ok != null) || (a.end == null && b.end != null && b.ok)) a.result = b.result
        for (const field of ['ok','loading','end','play']) if (a[field] == null) a[field] = b[field] ?? null
    }
    const rows = left
    for (const b of right) {
        if (used.has(b)) continue
        if (eligible(b,false))
            b.ambiguous = candidate(b,tbIndex) !== undefined
        rows.push(b)
    }
    rows.sort((a,b) => b.at - a.at)
    return {rows, merged:used.size, ambiguous:rows.filter(r => r.ambiguous).length, conflicts:conflicts.size}
}
'''
LOAD = r'''let J=null, jointMessage='', jointSerial=0
function jointClear(){
    ++jointSerial
    J=null
    jointMessage=''
    jointReset()
}
function jointAttempt(g){
    // Always use metadata from the attempt, never the most recent profile snapshot.
    const joined=g.join!=null
    const failed=['error','disconnected','cancel','replaced'].includes(g.result)
    return {uid:g.uid,id:g.id,client:'tbclient',at:g.at,server:g.server,source:g.source,
        map:g.map,name:g.name,build:g.build,ok:joined?true:failed?false:null,
        loading:joined?g.join-g.at:null,end:g.end,play:joined&&g.end!=null?g.end-g.join:null,
        result:g.result,changes:g.changes||[]}
}
async function jointLoad(){
    if(expired||tab!==6||!D)return
    const serial=++jointSerial, source=D
    if(!J)jointMessage='Загружаем подключения из nDirect и TBClient…'
    try {
        if(source.attemptMeta!==1)throw Error('Сервис TBClient ещё не обновлён.')
        const data=await api('./data?scope=joint')
        if(expired||tab!==6||serial!==jointSerial)return
        if(!Array.isArray(data.nd)||!Number.isSafeInteger(data.now))throw Error('Не удалось получить подключения из nDirect.')
        J={...mergedSessions(source.games.map(jointAttempt),data.nd),
           now:source.now,limited:!!(source.limited||data.limited)}
        jointMessage=''
    }catch(e){
        if(expired||tab!==6||serial!==jointSerial)return
        J=null
        jointMessage='Общая статистика недоступна. '+e.message
    }
    if(!$('details').open)render()
}
'''
UI = r'''// The filters stay mounted while render() replaces only the results.
const {jointControls,jointView,jointBind,jointReset}=(()=>{
    const clients=new Map([['tbclient','TBClient'],['nextclient','NextClient'],['spaceclient','SpaceClient'],['unknown','Неизвестно']])
    const origin=new Map(Object.entries({...sources,console:'Консоль',menu2:'Меню 2'}))
    const modes=['Игроки','Коннекты','Сборки']
    const number=n=>n.toLocaleString('ru-RU')
    const counts=rows=>rows.reduce((n,r)=>n+Number(r.ok===true),0)
    const attr=(k,v)=>'data-j'+k+'="'+v+'"'
    const size=20
    let state,links
    function jointReset(){
        state={days:7,client:'',q:'',mode:0,page:0}
        links=[]
    }
    jointReset()
    function jointControls(){
        return '<div id="jointFilter" class="row">'+
            '<input type="search" id="jointQuery" autocomplete="off" placeholder="Ник, UID, сервер, карта, сборка" aria-label="Поиск по подключениям">'+
            '<select id="jointClient" aria-label="Клиент"><option value="">Все клиенты</option>'+
            [...clients].map(([k,v])=>'<option value="'+k+'">'+v+'</option>').join('')+'</select>'+
            '<div class="tabs">'+[1,7,30].map(n=>'<button '+attr('days',n)+'>'+ (n===1?'Сегодня':n+' дней')+'</button>').join('')+'</div></div>'
    }
    // Subtract dates on the calendar, so a 23-hour day still counts as one day in Kyiv.
    function period(){
        const today=dayFmt.format(J.now*1000)
        const start=new Date(Date.parse(today+'T00:00:00Z')-(state.days-1)*86400000).toISOString().slice(0,10)
        return J.rows.filter(r=>r.at<=J.now && dayFmt.format(r.at*1000)>=start)
    }
    function group(rows,key){
        const m=new Map()
        for(const r of rows){
            const k=key(r)
            if(!m.has(k))m.set(k,[])
            m.get(k).push(r)
        }
        return m
    }
    function client(c){
        const key=clients.has(c)?c:'unknown'
        return '<span class="badge j-'+key+'">'+clients.get(key)+'</span>'
    }
    function exact(r){return r.client==='tbclient'?r.build:''}
    function latest(r){return r.client==='tbclient'?'':r.lastBuild}
    function alias(b){
        try{return b?labelFor(b):''}catch{return ''}
    }
    function build(r){
        const b=exact(r),label=alias(b)
        if(b)return (label?esc(label)+'<br>':'')+'<code>'+esc(b)+'</code>'
        return latest(r)?esc(latest(r))+' <small>по профилю</small>':'<small>Неизвестно</small>'
    }
    function identity(r){
        if(r.uid)return 'UID '+r.uid+(r.inferred?' (по TB ID)':'')
        if(r.id)return 'TB ID '+r.id
        return r.player?'nDirect #'+r.player:'Без UID'
    }
    function player(r,name){
        // Only a page-local integer goes in the button attribute.
        const index=links.push(r.key)-1
        const id=identity(r)
        return '<button class="link" '+attr('who',index)+'>'+esc(name||r.name||'Без ника')+'</button>'+
            '<small class="mono">'+esc(id.length>20?id.slice(0,14)+'…':id)+'</small>'+
            (r.inferred?'<small>UID по TB ID</small>':'')+(r.conflict?'<small class="j-caution">Спорный UID</small>':'')
    }
    function server(r){
        return esc(r.server||'—')+'<small>'+esc([r.map,...(r.changes||[])].filter(Boolean).join(' → ')||'—')+'</small>'
    }
    function outcome(r){
        const label=r.ok===true?'Вход':r.ok===false?'Нет входа':'Нет данных'
        const note=r.merged?'Совпало с nDirect':r.ambiguous?'Возможный дубль':''
        const more=['cancel','error','disconnected','replaced','pending','gap'].includes(r.result)?status[r.result]:''
        return '<span class="badge '+(r.ok===true?'':r.ok===false?'amber':'gray')+'">'+label+'</span>'+
            (more?'<small>'+esc(more)+'</small>':'')+(note?'<small class="'+(r.ambiguous?'j-caution':'')+'">'+note+'</small>':'')
    }
    function games(rows,detail=false){
        return table(['Начало / выход','Игрок','Клиент / сборка','Сервер / карта','Источник','Загрузка','Игра','Результат'],
            rows.map(r=>tr(date(r.at)+'<small>'+(r.end!=null?date(r.end):'—')+'</small>',
                detail?esc(r.name||'Без ника'):player(r),client(r.client)+'<div class="j-build">'+build(r)+'</div>',server(r),
                esc(origin.get(r.source)||'Неизвестно'),esc(dur(r.loading)),esc(dur(r.play)),outcome(r))))
    }
    function people(groups){
        return table(['Игрок','Клиенты','Попытки','Входы','Последняя попытка','Сервер / карта','Последняя сборка'],
            groups.map(rows=>{
                const r=rows[0]
                return tr(player(r,rows.find(x=>x.name)?.name),[...new Set(rows.map(x=>x.client))].map(client).join(' '),
                    number(rows.length),number(counts(rows)),date(r.at),server(r),client(r.client)+'<div class="j-build">'+build(r)+'</div>')
            }))
    }
    function versions(groups){
        return table(['Клиент','Сборка','Уникальные игроки','Попытки','Входы','Доля входов','Последняя попытка'],
            groups.map(rows=>{
                const r=rows[0],n=counts(rows)
                return tr(client(r.client),build(r),number(new Set(rows.map(x=>x.key)).size),number(rows.length),number(n),pct(n,rows.length),date(r.at))
            }))
    }
    function pages(rows,index,draw,detail=false){
        const total=Math.max(1,Math.ceil(rows.length/size)),i=Math.min(total-1,Math.max(0,index))
        const start=i*size,end=Math.min(rows.length,start+size)
        if(!detail)state.page=i
        const key=detail?'timeline':'page'
        return draw(rows.slice(start,end))+(rows.length>size?
            '<div class="row pages"><small>'+number(start+1)+'–'+number(end)+' из '+number(rows.length)+'</small><div class="tabs">'+
            '<button '+attr(key,i-1)+(i?'':' disabled')+' aria-label="Предыдущая страница">←</button>'+
            '<span>'+(i+1)+' / '+total+'</span><button '+attr(key,i+1)+(i+1<total?'':' disabled')+' aria-label="Следующая страница">→</button></div></div>':'')
    }
    function timeline(key,index){
        if(expired||!J)return
        const rows=period().filter(r=>r.key===key),r=rows[0]
        if(!r)return
        const ids=[...new Set(rows.map(x=>x.id).filter(Boolean))]
        $('caption').textContent=rows.find(x=>x.name)?.name||'История игрока'
        $('detail').innerHTML='<section id="jointProfile" class="j-list"><div class="mono">'+esc(identity(r))+
            (r.uid&&ids.length?'<br>TB ID '+esc(ids.join(', ')):'')+'</div><p class="dim">Все клиенты за выбранный период · попыток '+number(rows.length)+
            ' · входов '+number(counts(rows))+'</p>'+pages(rows,index,a=>games(a,true),true)+'</section>'
        $('jointProfile').onclick=e=>{
            const p=e.target.closest('button')?.dataset.jtimeline
            if(p!=null)timeline(key,+p)
        }
        if(!$('details').open)$('details').showModal()
        $('details').scrollTop=0
    }
    function overview(rows,players){
        const entered=counts(rows),merged=rows.filter(r=>r.merged).length
        const shared=players.filter(list=>list.some(r=>r.client==='tbclient')&&list.some(r=>r.client==='nextclient')).length
        const unresolved=players.filter(list=>!list[0].uid).length
        const cards=[
            ['Уникальные игроки',players.length,'Без UID · '+number(unresolved),1],
            ['Попытки',rows.length,'Объединено дублей · '+number(merged),2],
            ['Успешные входы',entered,pct(entered,rows.length)+' от всех попыток',3],
            state.client?['Без результата',rows.filter(r=>r.ok==null).length,'Итог не получен',0]:
                ['Оба клиента',shared,'Через NextClient и TBClient',5]
        ]
        const breakdown=group(rows,r=>r.client)
        const byClient=[...clients.keys()].filter(c=>!state.client?(breakdown.has(c)||['tbclient','nextclient'].includes(c)):c===state.client)
        return '<div class="cards">'+cards.map(([h,n,sub,i])=>'<article><div class="row"><span class="dim">'+h+'</span>'+ico(i)+'</div><b>'+
            number(n)+'</b><small>'+sub+'</small></article>').join('')+'</div>'+
            '<div class="j-comparison">'+byClient.map(c=>{
                const list=breakdown.get(c)||[],n=new Set(list.map(r=>r.key)).size
                return '<div>'+client(c)+'<span>Игроки <b>'+number(n)+'</b></span><span>Попытки <b>'+number(list.length)+
                    '</b></span><span>Входы <b>'+number(counts(list))+'</b></span></div>'
            }).join('')+'</div>'
    }
    function jointView(){
        links=[]
        if(expired)return ''
        const message=jointMessage?'<div class="notice" role="status">'+esc(jointMessage)+'</div>':''
        if(!J)return message||'<article class="empty">Загружаем подключения…</article>'
        const q=state.q,labels=new Map()
        const rows=period().filter(r=>{
            if(state.client&&state.client!==r.client)return false
            if(!q)return true
            const b=exact(r)
            if(b&&!labels.has(b))labels.set(b,alias(b))
            return [r.name,r.uid,r.uid?.replaceAll('-',''),r.id,r.server,r.map,b,labels.get(b),latest(r),clients.get(r.client)]
                .join(' ').toLowerCase().includes(q)
        })
        const players=[...group(rows,r=>r.key).values()]
        const builds=[...group(rows,r=>JSON.stringify([r.client,exact(r)||latest(r)||''])).values()].sort((a,b)=>b.length-a.length)
        const lists=[players,rows,builds]
        const doubtful=rows.filter(r=>r.ambiguous).length
        const conflicts=new Set(rows.filter(r=>r.conflict).map(r=>r.uid)).size
        const warnings=[J.limited?'Достигнут лимит записей. Итоги могут быть неполными.':'',
            doubtful?'Неоднозначные совпадения учтены раздельно. Записей · '+number(doubtful)+'.':'',
            conflicts?'Один UID указан у нескольких профилей TBClient. Такие профили разделены. Спорных UID · '+number(conflicts)+'.':''].filter(Boolean)
        return '<section id="joint" class="j-list">'+message+(warnings.length?'<div class="notice">'+warnings.join(' ')+'</div>':'')+
            overview(rows,players)+'<article><div class="row"><div class="tabs">'+
            modes.map((m,i)=>'<button '+attr('mode',i)+' aria-pressed="'+(i===state.mode)+'" class="'+(i===state.mode?'active':'')+'">'+m+' · '+number(lists[i].length)+'</button>').join('')+
            '</div><small>Киев · '+date(J.now)+'</small></div>'+
            (state.mode===2?'<p class="legend">TBClient передаёт отпечаток GameUI при запуске. Версия «по профилю» отражает последний известный билд nDirect и могла отличаться при входе.</p>':'')+
            pages(lists[state.mode],state.page,[people,games,versions][state.mode])+'</article>'+
            '<details class="legend"><summary>Как считаются игроки и подключения</summary>'+
            '<p>Счётчики учитывают попытки по выбранным фильтрам. При совпадении UID игрок учитывается один раз в общем итоге и отдельно у каждого клиента. UID сообщает клиент. У попыток без UID возможна привязка по тому же TB ID, если он однозначно связан с одним UID. Остальные профили без UID считаются раздельно.</p>'+
            '<p>Если совпали UID, сервер и время начала с допуском 3 секунды, одна пара совместимых отчётов считается попыткой TBClient. Спорные совпадения и попытки без собственного UID остаются раздельными. Несколько входов одного игрока сохраняются. Нажми на ник, чтобы увидеть историю за выбранный период.</p></details></section>'
    }
    function jointBind(){
        if(expired)return
        const controls=$('jointFilter'),view=$('joint')
        if(!controls?.querySelectorAll)return
        $('jointQuery').oninput=e=>{state.page=0;state.q=e.target.value.trim().toLowerCase();render()}
        $('jointClient').onchange=e=>{state.page=0;state.client=e.target.value;render()}
        for(const b of controls.querySelectorAll('[data-jdays]')){
            const active=+b.dataset.jdays===state.days
            b.classList.toggle('active',active)
            b.setAttribute('aria-pressed',String(active))
            b.onclick=()=>{state.page=0;state.days=+b.dataset.jdays;render()}
        }
        if(view)view.onclick=e=>{
            const button=e.target.closest('button')
            if(!button||button.disabled||expired)return
            const d=button.dataset
            if(d.jwho!=null)timeline(links[+d.jwho],0)
            if(d.jmode!=null){state.page=0;state.mode=+d.jmode;render()}
            if(d.jpage!=null){state.page=+d.jpage;render()}
        }
    }
    return {jointControls,jointView,jointBind,jointReset}
})()
'''
CSS = r'''#jointFilter{gap:8px;max-width:100%}
#jointFilter input,#jointFilter select{font-size:13px;padding:7px 10px}
#jointQuery{width:247px;flex:1 1 215px;min-width:0}
#joint .cards{margin-bottom:12px;gap:12px}
#joint .cards article{padding:16px 18px}
#joint .cards b{margin:5px 0 0}
#joint .cards article:first-child{border-top-color:var(--orange)}
#joint .cards article:nth-child(3) b{color:var(--green)}
.j-comparison{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(370px,100%),1fr));gap:12px;margin-bottom:18px}
.j-comparison>div{display:flex;align-items:center;justify-content:space-between;gap:7px;flex-wrap:wrap;background:#121925;border:1px solid var(--line);border-radius:10px;padding:12px 16px}
.j-comparison span:not(.badge){font-size:12px;color:var(--dim)}
.j-comparison b{color:var(--fg);font-size:14px;margin-left:3px}
.j-list .j-tbclient{color:#ffb367;background:#392a1e}
.j-list .j-nextclient{color:#b9c5ff;background:#26314b}
.j-list .j-unknown{color:#c0cada;background:#283444}
.j-list .j-caution{color:#ffbd85}
.j-list .badge{padding:3px 7px}
.j-list td,.j-list th{padding:10px 14px}
.j-list td>small,.j-build{display:block;margin-top:3px;font-size:12px}
.j-list .j-build{white-space:normal;overflow-wrap:anywhere;min-width:137px;max-width:220px}
#joint summary{cursor:pointer;color:#c7d1de}
#joint summary:hover{color:var(--orange)}
#jointProfile .scroll{margin:12px 0 0}
#jointProfile td:first-child,#jointProfile th:first-child{padding-left:6px}
#jointProfile .mono{margin:8px 0}
#jointFilter :focus-visible,.j-list :focus-visible{outline:2px solid var(--orange);outline-offset:2px}
@media(max-width:780px){
  #jointFilter{width:100%}
  #joint .cards,.j-comparison{gap:8px}
  #joint .cards article,.j-comparison>div{padding:12px}
  .j-list td,.j-list th{padding:9px 10px}
}
@media(max-width:450px){
  #jointFilter .tabs,.j-comparison .badge{flex-basis:100%;justify-content:center}
  #jointFilter button{flex:1 1 auto}
  #joint .tabs button{padding:6px 9px}
}
'''


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def once(text, marker, replacement):
    require(text.count(marker) == 1, 'Unexpected panel template: ' + marker[:34])
    return text.replace(marker, replacement)


def render(d, original):
    html = original[d['HTMLPATH']].decode()
    ctrl = original[d['CTRL_PATH']].decode()
    bridge = once(d['SERVICE'], 'g=dict(id=pid,sid=s,seq=e[', "g=dict(id=pid,sid=s,uid=e['uid'],build=e['build'],seq=e[")
    bridge = once(bridge, 'days=activity,pulse=enabled', 'days=activity,attemptMeta=1,pulse=enabled')
    ctrl = once(ctrl, "    public function data(): Response { return $this->load('data'); }", CTRL)
    html = once(html, '</style>', CSS+'\n</style>')
    html = once(html, "'Сборки','nDirect'],paths=", "'Сборки','nDirect','Общая статистика'],paths=")
    html = once(html, 'const ico=i=>', "paths.push('M3 20h18M5 16V9h3v7zM11 16V4h3v12zM17 16v-5h3v5z');\nconst ico=i=>")
    html = once(html, 'function endSession(){', 'function endSession(){\n    jointClear()')
    html = once(html, '(?:data|stats|compare', r'(?:data(?:\?scope=joint)?|stats|compare')
    html = once(html, "else if(!$('details').open&&tab!==4) render()",
                "else if(!$('details').open&&tab===6)jointLoad()\n        else if(!$('details').open&&tab!==4) render()")
    html = once(html, 'function navigate(i){tab=i;', 'function navigate(i){jointClear();tab=i;')
    html = once(html, "$('filters').innerHTML=[0,3]", "$('filters').innerHTML=i===6?jointControls():[0,3]")
    html = once(html, 'render()}\nfunction chart(days)', 'if(i===6)jointLoad()\nrender()}\nfunction chart(days)')
    html = once(html, 'if(tab===4)s=builds()', 'if(tab===4)s=builds()\nif(tab===6)s=jointView()')
    html = once(html, 'if(tab===4)setupReleases()', 'if(tab===4)setupReleases()\nif(tab===6)jointBind()')
    html = once(html, 'function matches(...a)', '\n'.join([CORE,LOAD,UI,'function matches(...a)']))
    return {'controller':ctrl.encode(), 'screen':html.encode(), 'bridge':bridge.encode()}


def load():
    updates = Path(__file__).resolve().with_name('tb-updates.py')
    require(updates.is_file() and not updates.is_symlink() and sha(updates.read_bytes())==UPDATES_SHA,
            'Expected original tb-updates.py beside tb-unified.py')
    u = runpy.run_path(str(updates))['main'].__globals__
    d = u['load_base']()
    u['setup'](d)
    return d,u


def paths(d,u):
    return dict(bridge=d['STATE']/'service/bridge.py',
                controller=d['ROOT']/d['CTRL_PATH'], screen=d['ROOT']/d['HTMLPATH'],
                manifest=d['MAN'], journal=u['LOG'])


def validate(d,u):
    require(not SAVE.is_symlink(), 'Unexpected backup path')
    for name,p in paths(d,u).items():
        require(p.resolve()==p and p.is_file(), 'Missing file or unexpected link: '+name)
    label = d['run']('docker','inspect','-f','{{index .Config.Labels "'+d['LABEL']+'"}}',d['NAME']).decode().strip()
    require(label==json.loads(d['MAN'].read_bytes())['label'],'Unexpected bridge container label')


def probe(d, updated=True):
    token = (d['ROOT']/d['TOKEN']).read_bytes()
    require(re.fullmatch(b'[0-9a-f]{64}',token),'Unexpected bridge token format')
    for attempt in range(20):
        try:
            with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as s:
                s.settimeout(12)
                s.connect(str(d['ROOT']/d['CHAN']/'bridge.sock'))
                s.sendall(token+b' data\n')
                with s.makefile('rb') as f:
                    reply=json.load(f)
            games=reply['games']
            require(isinstance(games,list) and (reply.get('attemptMeta')==1)==updated,
                    'Bridge version mismatch')
            if updated:
                require(all('uid' in g and 'build' in g for g in games),'Missing attempt metadata')
            print('TBClient attempts:',len(games),'limited:',bool(reply.get('limited')))
            return
        except (ConnectionError,FileNotFoundError,json.JSONDecodeError):
            if attempt==19: raise RuntimeError('Bridge did not become ready')
            time.sleep(1)


def restart(d, updated):
    d['run']('docker','restart','-t','3',d['NAME'],timeout=55)
    probe(d,updated)


def guest(u):
    code=u['endpoint']('/admin/tbclient/data?scope=joint','-H','Accept: application/json',
                       '-H','X-Requested-With: XMLHttpRequest','-o','/dev/null','-w','%{http_code}')
    require(code in (b'401',b'403',b'302',b'303'),'Guest access check failed: '+code.decode())
    print('Guest access denied.')


def query_check(d, installed=False):
    # Exercise the actual read-only query. Only aggregate counters leave PHP.
    src = d['BOOT']
    if installed:
        src += r"""
        $f = new ReflectionMethod(App\Http\Controllers\TbClientViewV1::class, 'jointConnections');
        $raw = $f->invoke(null);
        """
    else:
        src += 'class JointProbe {\n'+CTRL+'\npublic static function test() {return self::jointConnections();}}\n$raw = JointProbe::test();\n'
    src += r"""
    $s=json_decode($raw,true,512,JSON_THROW_ON_ERROR);
    if (!is_array($s['nd'])) exit(4);
    $known=0; $uids=0; $clients=[];
    foreach($s['nd'] as $r){
        if (array_key_exists('ip',$r) || !is_int($r['at']) || $r['at']<1 || $r['at']>$s['now']) exit(5);
        if ($r['lastBuild']!=='') $known++;
        if (preg_match('/^(?:[0-9A-F]{32}|[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12})$/Di', trim($r['uid'],'{} '))) $uids++;
        $clients[$r['client']]=1+($clients[$r['client']]??0);
    }
    echo json_encode([count($s['nd']),$uids,$known,$s['limited'],$clients]);
    """
    # Keep driver and database details off the terminal on query errors.
    try:
        rows, uids, known, limited, clients = json.loads(d['php'](src,user='33:33'))
    except Exception:
        raise RuntimeError('nDirect read check failed. Verify app access, schema and PHP memory limit.') from None
    print('nDirect attempts:', rows, 'UUID format:', uids,'with profile build:',known,'limited:',limited,'clients:',clients)
    require(not rows or clients.get('nextclient',0)>0,'NextClient was not recognized')


def preflight(d,u):
    require(not SAVE.exists(), 'Already installed or interrupted. Use --status or --undo.')
    m=u['state']()
    files=paths(d,u)
    stamp=files['journal'].read_bytes()
    prior=files['manifest'].read_bytes()
    j=json.loads(stamp)
    require(j.get('done') and j['next']==sha(prior) and json.loads(prior)==m,'Incomplete release integration')
    original=u['render'](d,j['pin'])
    for rel,data in original.items():
        require((d['ROOT']/rel).read_bytes()==data, 'Unexpected nDirect extension: '+rel)
    require(files['bridge'].read_bytes()==d['SERVICE'].encode(),'Unexpected bridge version')
    new=render(d,original)
    compile(new['bridge'],'bridge.py','exec')
    d['lint'](new['controller'])
    query_check(d)
    probe(d,False)
    guest(u)
    for role,rel in [('screen',d['HTMLPATH']),('controller',d['CTRL_PATH'])]:
        row=next(r for r in m['files'] if r[0]==rel)
        row[1]=sha(new[role])
    new['manifest']=json.dumps(m,indent=2).encode()
    # Keep the predecessor's original file hashes so its undo cannot cross this layer.
    j['next']=sha(new['manifest'])
    new['journal']=json.dumps(j,indent=2).encode()
    require(stamp==files['journal'].read_bytes() and prior==files['manifest'].read_bytes(),
            'Configuration changed during preflight')
    expected={'bridge':d['SERVICE'].encode(),'controller':original[d['CTRL_PATH']],
              'screen':original[d['HTMLPATH']],'manifest':prior,'journal':stamp}
    return expected,new


def record(d,j):
    d['atomic'](SAVE/'state.json',json.dumps(j,indent=2).encode(),0o600)


def read_record(d):
    p=SAVE/'state.json'
    require(p.is_file() and p==p.resolve(),'Cannot find combined report backup')
    j=json.loads(p.read_bytes())
    require(j.get('root')==str(d['ROOT']),'Application moved')
    return j


def status(d,u):
    j=read_record(d)
    require(j.get('done'),'Installation incomplete. Use --undo.')
    for k,p in paths(d,u).items():
        require(sha(p.read_bytes())==j['files'][k]['next'],'Unexpected installed file: '+k)
    u['state']()
    probe(d)
    query_check(d,True)
    guest(u)
    print('Combined stats ready. Open https://'+d['HOST']+'/admin/tbclient')


def undo(d,u):
    j=read_record(d)
    files=paths(d,u)
    for k,p in files.items():
        entry=j['files'][k]
        backup=SAVE/k
        require(backup==backup.resolve() and sha(backup.read_bytes())==entry['old'],'Damaged backup: '+k)
        require(sha(p.read_bytes()) in (entry['old'],entry['next']),'Concurrent change. Preserving backup: '+k)
    for k in ('screen','controller','bridge','manifest','journal'):
        p=files[k]
        entry=j['files'][k]
        if sha(p.read_bytes())==entry['next']:
            d['atomic'](p,(SAVE/k).read_bytes(),*entry['permissions'])
    if j['bridgeTouched']:
        restart(d,False)
    u['state']()
    dest=SAVE.with_name(SAVE.name+'.removed.'+secrets.token_hex(4))
    SAVE.rename(dest)
    print('Original panel restored. Backup:',dest)


def install(d,u):
    old,new=preflight(d,u)
    files=paths(d,u)
    j={'root':str(d['ROOT']),'done':False,'bridgeTouched':False,'files':{}}
    SAVE.mkdir(mode=0o700)
    try:
        for k,p in files.items():
            st=p.stat()
            require(p.read_bytes()==old[k],'Changed during check: '+k)
            d['atomic'](SAVE/k,old[k],0o600)
            j['files'][k]=dict(old=sha(old[k]),next=sha(new[k]),
                               permissions=[stat.S_IMODE(st.st_mode),st.st_uid,st.st_gid])
        record(d,j)
    except BaseException:
        SAVE.rename(SAVE.with_name(SAVE.name+'.unused.'+secrets.token_hex(4)))
        raise
    try:
        for k,p in files.items():
            if k=='bridge':
                j['bridgeTouched']=True
                record(d,j)
            require(p.resolve()==p and p.read_bytes()==old[k],'Concurrent change: '+k)
            d['atomic'](p,new[k],*j['files'][k]['permissions'])
            if k=='bridge':
                restart(d,True)
            elif k=='controller':
                time.sleep(3)
                query_check(d,True)
                guest(u)
        j['done']=True
        record(d,j)
        status(d,u)
    except BaseException:
        print('Verification failed. Restoring the previous integration.')
        undo(d,u)
        raise


def main():
    parser=argparse.ArgumentParser()
    actions=parser.add_mutually_exclusive_group(required=True)
    for mode in ('check','install','status','undo'):
        actions.add_argument('--'+mode, action='store_true')
    args=parser.parse_args()
    os.umask(0o077)
    require(os.geteuid()==0 and socket.gethostname().split('.')[0]=='topboost','Expected root on topboost')
    with open('/run/tb-ndirect-setup.lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        d,u=load()
        validate(d,u)
        if args.check:
            preflight(d,u)
            print('Check OK. No files installed.')
        elif args.install: install(d,u)
        elif args.status: status(d,u)
        else: undo(d,u)


if __name__=='__main__':
    try: main()
    except Exception as e: sys.exit('STOP: '+str(e))
