"""TBClient signed Windows releases for the existing nDirect TBClient panel.
Run as root on topboost alongside exactly the original tb-integrate.py.
No changes to Caddy, credentials, databases, Composer or the collector.
"""
import argparse, fcntl, hashlib, json, os, re, runpy, secrets, shutil, socket, sys, time
from pathlib import Path

BASE_HASH='7f49c22059bf74afd15a446785ed5f955b996760457ccb86ddcd524135250e23'
DIR=Path('/opt/tbadmin-releases-v1')
LOG=DIR/'journal.json'
WORK='storage/app/tbpack-v1'
PIN='storage/framework/tbpack-public.xml'
PUB='public/tb/releases'
METHODS=r'''    private static function manifestDer(int $tag, string $bytes): string
    {
        $n = strlen($bytes);
        if ($n < 128) {
            $length = chr($n);
        } elseif ($n < 256) {
            $length = "\x81" . chr($n);
        } else {
            $length = "\x82" . pack('n', $n);
        }
        return chr($tag) . $length . $bytes;
    }

    private static function publicPem(string $xml): string
    {
        // Accept only the exact public-only form emitted by ToXmlString(false).
        $error = 'Нужен открытый ключ TBClient в формате RSA-3072 XML.';
        if (strlen($xml) > 1024 || !preg_match(
            '~\A<RSAKeyValue><Modulus>([A-Za-z0-9+/]{512})</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\z~',
            $xml,
            $match
        )) {
            throw new \InvalidArgumentException($error);
        }
        $n = base64_decode($match[1], true);
        if ($n === false || strlen($n) !== 384 || ord($n[0]) < 128 || (ord($n[383]) & 1) !== 1) {
            throw new \InvalidArgumentException($error);
        }
        // X.509 SubjectPublicKeyInfo, rsaEncryption with NULL parameters.
        $algorithm = hex2bin('300d06092a864886f70d0101010500');
        $rsa = self::manifestDer(48, self::manifestDer(2, "\x00" . $n) . self::manifestDer(2, "\x01\x00\x01"));
        $spki = self::manifestDer(48, $algorithm . self::manifestDer(3, "\x00" . $rsa));
        $pem = "-----BEGIN PUBLIC KEY-----\n" . chunk_split(base64_encode($spki), 64, "\n")
             . "-----END PUBLIC KEY-----\n";
        if (openssl_pkey_get_public($pem) === false) {
            throw new \InvalidArgumentException($error);
        }
        return $pem;
    }

    private static function manifestKeys(mixed $object, array $names): bool
    {
        return is_object($object) && count((array) $object) === count($names)
            && !array_diff($names, array_keys((array) $object));
    }

    private static function manifestKeyCount(string $json): int
    {
        // json_decode silently overwrites duplicate keys. Count all key tokens,
        // skipping escaped quotes and colons inside arbitrary JSON strings.
        $pattern = '~"(?:[^"\\\\]++|\\\\.)*"\s*(:)?~s';
        if (preg_match_all($pattern, $json, $matches) === false) {
            return -1;
        }
        return count(array_filter($matches[1]));
    }

    private static function manifestPath(string $path): bool
    {
        if (strlen($path) > 150 || str_contains($path, '..')) {
            return false;
        }
        if (in_array($path, [
            'cstrike.exe', 'FileSystem_Proxy.dll', 'next_engine_mini.dll',
            'nitro_api2.dll', 'vgui2.dll', 'cstrike/cl_dlls/client_mini.dll',
            'cstrike/cl_dlls/GameUI.dll',
        ], true)) {
            return true;
        }
        if (!preg_match('~\Acstrike/(?:resource|gfx)/tbclient/.+\.(?:tga|bmp|png|jpg|jpeg|res|txt|wav)\z~', $path)) {
            return false;
        }
        foreach (explode('/', $path) as $component) {
            if (!preg_match('~\A[A-Za-z0-9_-][A-Za-z0-9_.-]{0,62}\z~', $component)
                || str_ends_with($component, '.')
                || preg_match('~\A(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|\z)~i', $component)) {
                return false;
            }
        }
        return true;
    }

    private static function verifyManifest(string $bytes, string $xml): array
    {
        $bad = 'Некорректный манифест обновления TBClient.';
        if (strlen($bytes) > 131072) {
            throw new \InvalidArgumentException('Размер release.json превышает 128 КиБ.');
        }
        try {
            $env = json_decode($bytes, false, 4, JSON_THROW_ON_ERROR);
            if (!self::manifestKeys($env, ['payload', 'signature']) || !is_string($env->payload)
                || !is_string($env->signature) || self::manifestKeyCount($bytes) !== 2) {
                throw new \InvalidArgumentException($bad);
            }
            $payload = base64_decode($env->payload, true);
            $sig = base64_decode($env->signature, true);
            if ($payload === false || $payload === '' || base64_encode($payload) !== $env->payload
                || $sig === false || strlen($sig) !== 384 || base64_encode($sig) !== $env->signature
                || openssl_verify($payload, $sig, self::publicPem($xml), OPENSSL_ALGO_SHA256) !== 1) {
                throw new \InvalidArgumentException('Подпись обновления не прошла проверку.');
            }
            $doc = json_decode($payload, false, 8, JSON_THROW_ON_ERROR);
        } catch (\JsonException) {
            throw new \InvalidArgumentException($bad);
        }
        if (!self::manifestKeys($doc, ['channel','revision','notes','files'])
            || $doc->channel !== 'TBClient-Windows-v1'
            || !is_int($doc->revision) || $doc->revision < 1 || $doc->revision > 2147483647
            || !is_string($doc->notes) || !preg_match('~\A[^\p{Cc}]{0,240}\z~u', $doc->notes)
            || !is_array($doc->files) || count($doc->files) < 1 || count($doc->files) > 256
            || self::manifestKeyCount($payload) !== 4 + 3 * count($doc->files)) {
            throw new \InvalidArgumentException($bad);
        }
        $files = $paths = $dirs = $sizes = [];
        $total = 0;
        foreach ($doc->files as $item) {
            if (!self::manifestKeys($item, ['path','size','sha256'])
                || !is_string($item->path) || !self::manifestPath($item->path)
                || !is_int($item->size) || $item->size < 1 || $item->size > 33554432
                || !is_string($item->sha256) || !preg_match('~\A[a-f0-9]{64}\z~', $item->sha256)) {
                throw new \InvalidArgumentException('Недопустимый путь, размер или SHA-256 файла.');
            }
            $total += $item->size;
            if ($total > 134217728) {
                throw new \InvalidArgumentException('Пакет превышает 128 МиБ.');
            }
            if (($sizes[$item->sha256] ?? $item->size) !== $item->size) {
                throw new \InvalidArgumentException($bad);
            }
            $sizes[$item->sha256] = $item->size;
            $path = strtolower($item->path);
            if (isset($paths[$path]) || isset($dirs[$path])) {
                throw new \InvalidArgumentException('Повтор или конфликт путей в пакете.');
            }
            $paths[$path] = true;
            while (($slash = strrpos($path, '/')) !== false) {
                $path = substr($path, 0, $slash);
                if (isset($paths[$path])) {
                    throw new \InvalidArgumentException('Путь файла использован как каталог.');
                }
                $dirs[$path] = true;
            }
            $files[] = (array) $item;
        }
        if (!isset($paths['cstrike/cl_dlls/gameui.dll'])) {
            throw new \InvalidArgumentException('В пакете отсутствует GameUI.dll.');
        }
        return ['channel'=>$doc->channel, 'revision'=>$doc->revision, 'notes'=>$doc->notes, 'files'=>$files];
    }


    // File names are either constants or signed, normalized digests. No archive extraction.
    private const WORK = 'app/tbpack-v1';
    private const PUBLIC_PACK = 'tb/releases';
    private const MIN_FREE = 2147483648;

    private static function ensure(bool $ok, string $msg): void
    {
        if (!$ok) throw new \InvalidArgumentException($msg);
    }

    private static function saveAtomic(string $file, string $data): void
    {
        $tmp = storage_path(self::WORK.'/incoming.tmp');
        self::ensure(!is_link($tmp) && file_put_contents($tmp, $data) === strlen($data), 'Ошибка записи');
        chmod($tmp,0644);
        self::ensure(rename($tmp,$file), 'Ошибка замены файла');
    }

    private static function packInfo(array $pack, bool $stage = false): array
    {
        $bytes=0;
        $missing=[];
        $build='';
        foreach ($pack['files'] as $f) {
            $hash=$f['sha256'];
            $bytes+=$f['size'];
            if ($f['path']==='cstrike/cl_dlls/GameUI.dll') $build=strtoupper(substr($hash,0,16));
            if ($stage && !is_file(public_path(self::PUBLIC_PACK.'/files/'.$hash.'.bin'))
                && !is_file(storage_path(self::WORK.'/'.$hash.'.ready'))) $missing[$hash]=true;
        }
        return ['revision'=>$pack['revision'],'files'=>count($pack['files']),'hash'=>$build,
            'notes'=>$pack['notes'],'bytes'=>$bytes,'missing'=>array_keys($missing)];
    }

    private static function clearParts(string $root): void
    {
        foreach (scandir($root) as $file) {
            if (preg_match('/^[a-f0-9]{64}\.(part|ready)$/D',$file)) unlink($root.'/'.$file);
        }
    }

    private static function checkFile(string $path, array $file): void
    {
        clearstatcache(true,$path);
        self::ensure(!is_link($path) && is_file($path) && filesize($path)===$file['size']
            && hash_equals($file['sha256'],hash_file('sha256',$path)), 'Модуль отсутствует или повреждён');
    }

    private static function piece(string $root, array $stage): array
    {
        $hash=request()->post('hash');
        $offset=request()->post('offset');
        self::ensure(is_string($hash) && is_string($offset) && preg_match('/^(0|[1-9][0-9]{0,7})$/D',$offset)===1,'Неверное смещение');
        $offset=(int)$offset;
        $file=null;
        foreach ($stage['files'] as $candidate) {
            if ($candidate['sha256']===$hash) { $file=$candidate; break; }
        }
        self::ensure($file!==null,'Хеш отсутствует в подписанном манифесте');
        $part=request()->file('part');
        self::ensure($part instanceof \Illuminate\Http\UploadedFile && $part->isValid()
            && $part->getSize()>0 && $part->getSize()<=393216 && $offset+$part->getSize()<=$file['size'],'Некорректный фрагмент');
        $tmp=$root.'/'.$hash.'.part';
        $ready=$root.'/'.$hash.'.ready';
        if (is_file($ready)) return ['ok'=>true];
        self::ensure(disk_free_space($root)>self::MIN_FREE+393216,'Для работы VDS необходимо оставить 2 ГиБ');
        self::ensure(!is_link($tmp) && (!$offset || (is_file($tmp) && filesize($tmp)===$offset)),'Повтори загрузку папки с начала');
        $bytes=file_get_contents($part->getRealPath());
        self::ensure(file_put_contents($tmp,$bytes,$offset ? FILE_APPEND : 0)===strlen($bytes),'Ошибка записи');
        if ($offset+strlen($bytes)===$file['size']) {
            self::checkFile($tmp,$file);
            rename($tmp,$ready);
        }
        return ['ok'=>true];
    }

    private static function manage(string $xml, string $op): array
    {
        $root=storage_path(self::WORK);
        $pub=public_path(self::PUBLIC_PACK);
        $live=$pub.'/release.json';
        $draft=$root.'/staged.json';
        $paused=$root.'/paused.json';
        self::ensure(!(is_file($live) && is_file($paused)),'Конфликт состояния публикации');
        $current=is_file($paused) ? $paused : $live;
        $read=fn($path)=>is_file($path) ? self::verifyManifest(file_get_contents($path),$xml) : null;
        $active=$read($current);
        $stage=$read($draft);
        // A restart after the final atomic rename may leave the same staged manifest.
        if ($stage && $active && $active['revision']===$stage['revision'] && hash_file('sha256',$current)===hash_file('sha256',$draft)) {
            if ($op!=='state') unlink($draft);
            $stage=null;
        }
        if ($op==='stage') {
            $item=request()->file('manifest');
            self::ensure($item instanceof \Illuminate\Http\UploadedFile && $item->isValid()
                && $item->getSize()>0 && $item->getSize()<=131072,'Требуется release.json до 128 КиБ');
            $text=file_get_contents($item->getRealPath());
            $pack=self::verifyManifest($text,$xml);
            self::ensure(!$active || $pack['revision']>$active['revision'],'Нужен больший номер ревизии');
            self::ensure(!$stage || hash_equals(hash_file('sha256',$draft),hash('sha256',$text)),'Уже загружен другой черновик');
            if (!$stage) {
                self::ensure(disk_free_space($root)>self::MIN_FREE+134217728,'На VDS осталось слишком мало места');
                self::clearParts($root);
                self::saveAtomic($draft,$text);
            }
        } elseif (in_array($op,['chunk','publish','discard'],true)) {
            self::ensure($stage && request()->post('revision')===(string)$stage['revision'],'Обнови страницу, черновик изменился');
            if ($op==='chunk') return self::piece($root,$stage);
            if ($op==='publish') {
                self::ensure(!$active || $stage['revision']>$active['revision'],'Повторная публикация запрещена');
                // Verify every content hash before moving any file into the public tree.
                $moves=[];
                foreach ($stage['files'] as $file) {
                    $h=$file['sha256'];
                    $target=$pub.'/files/'.$h.'.bin';
                    $src=is_file($target)?$target:$root.'/'.$h.'.ready';
                    self::checkFile($src,$file);
                    if ($src!==$target) $moves[$src]=$target;
                }
                foreach ($moves as $from=>$to) {
                    chmod($from,0644);
                    self::ensure(rename($from,$to),'Ошибка публикации файла');
                }
                if ($active) self::saveAtomic($root.'/history-'.$active['revision'].'.json',file_get_contents($current));
                // Preserve a deliberate pause when publishing a new revision.
                self::saveAtomic($current,file_get_contents($draft));
            }
            unlink($draft);
            self::clearParts($root);
        } elseif ($op==='pause' || $op==='resume') {
            self::ensure($active && request()->post('revision')===(string)$active['revision'],'Активная ревизия изменилась');
            self::ensure(($op==='pause')===is_file($live),'Статус уже изменился');
            if ($op==='resume') foreach ($active['files'] as $f) self::checkFile($pub.'/files/'.$f['sha256'].'.bin',$f);
            self::ensure(rename($current,$op==='pause'?$paused:$live),'Не удалось сменить статус');
        } else self::ensure($op==='state','Неизвестная команда');
        clearstatcache();
        $active=$read(is_file($paused)?$paused:$live);
        $stage=$read($draft);
        if ($stage && $active && $stage['revision']===$active['revision']) $stage=null;
        $history=[];
        $files=glob($root.'/history-*.json') ?: [];
        rsort($files,SORT_NATURAL);
        foreach (array_slice($files,0,10) as $f) {
            $row=$read($f);
            if ($row && $active && $row['revision']<$active['revision']) $history[]=self::packInfo($row);
        }
        return ['enabled'=>true,'fingerprint'=>hash('sha256',$xml),'paused'=>is_file($paused),
            'active'=>$active?self::packInfo($active):null,'staged'=>$stage?self::packInfo($stage,true):null,
            'history'=>$history,'free'=>(int)disk_free_space($root)];
    }

    public function release(): \Illuminate\Http\JsonResponse
    {
        abort_unless(TbClientConsole::canAccess() && request()->ajax(),403);
        $op='state';
        if (request()->isMethod('post')) {
            $csrf=request()->header('X-CSRF-TOKEN');
            abort_unless(is_string($csrf) && strlen($csrf)>20 && hash_equals(request()->session()->token(),$csrf),403);
            $op=request()->post('op');
            abort_unless(is_string($op),400);
        } else abort_unless(request()->isMethod('get'),405);
        $lock=null;
        try {
            $xml=file_get_contents(storage_path('framework/tbpack-public.xml'));
            self::ensure(hash_equals('__PUBLIC_HASH__',hash('sha256',$xml)),'Открытый ключ изменился');
            self::publicPem($xml);
            $lock=fopen(storage_path(self::WORK.'/pack.lock'),'c');
            self::ensure($lock && flock($lock,LOCK_EX|LOCK_NB),'Выполняется другая операция, повтори позже');
            return response()->json(self::manage($xml,$op),200,self::HEADERS);
        } catch (\InvalidArgumentException $e) {
            return response()->json(['error'=>$e->getMessage()],422,self::HEADERS);
        } catch (\Throwable $e) {
            return response()->json(['error'=>'Не удалось обработать выпуск. Проверь ключ и место на VDS.'],503,self::HEADERS);
        } finally {
            if (is_resource($lock)) fclose($lock);
        }
    }
'''
SELFTEST=r'''class ProbeFile {
    function __construct(public string $name) {}
    function getSize() {clearstatcache();return filesize($this->name);}
    function getRealPath() {return $this->name;}
    function isValid() {return true;}
}
class_alias(ProbeFile::class,'Illuminate\Http\UploadedFile');
class ProbeRequest {
    public array $fields=[];
    function post($name){return $this->fields[$name]??null;}
    function file($name){return $this->fields[$name]??null;}
}
function request(){static $r;return $r??=new ProbeRequest;}
function storage_path($relative){return TMPROOT.'/private'.substr($relative,strlen('app/tbpack-v1'));}
function public_path($relative){return TMPROOT.'/public'.substr($relative,strlen('tb/releases'));}
function expectOk($v){if(!$v)throw new RuntimeException('Unexpected check result');}
function expectDenied($fn){
    try {$fn();} catch (InvalidArgumentException $e){return;}
    throw new RuntimeException('Negative test failed');
}
class ReleaseTest {
    // METHODS
    public static function probe(string $pin): void {
        self::publicPem($pin);
        $k=openssl_pkey_new(['private_key_type'=>OPENSSL_KEYTYPE_RSA,'private_key_bits'=>3072]);
        $xml='<RSAKeyValue><Modulus>'.base64_encode(openssl_pkey_get_details($k)['rsa']['n']).'</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>';
        $body=str_repeat('abc',1024);
        $sha=hash('sha256',$body);
        $doc=['channel'=>'TBClient-Windows-v1','revision'=>1,'notes'=>'Тест "x": всё','files'=>[
            ['path'=>'cstrike/cl_dlls/GameUI.dll','size'=>strlen($body),'sha256'=>$sha]
        ]];
        $signed=function($d)use($k){
            $payload=json_encode($d,JSON_UNESCAPED_SLASHES|JSON_UNESCAPED_UNICODE);
            expectOk(openssl_sign($payload,$sig,$k,OPENSSL_ALGO_SHA256));
            return json_encode(['payload'=>base64_encode($payload),'signature'=>base64_encode($sig)]);
        };
        $json=$signed($doc);
        expectOk(self::verifyManifest($json,$xml)===$doc);
        expectDenied(fn()=>self::verifyManifest($json,$pin));
        $bad=$doc;$bad['files'][]=['path'=>'cstrike/gfx/tbclient/../x.txt','size'=>4,'sha256'=>$sha];
        expectDenied(fn()=>self::verifyManifest($signed($bad),$xml));
        expectDenied(fn()=>self::verifyManifest('{"payload":"","payload":"a",'.substr($json,1),$xml));
        $in=TMPROOT.'/upload';
        $file=new ProbeFile($in);
        $act=function($op,$fields=[])use($xml){
            request()->fields=$fields+['revision'=>'1'];
            clearstatcache();
            return self::manage($xml,$op);
        };
        file_put_contents($in,$json);
        expectOk($act('stage',['manifest'=>$file])['staged']['missing']===[$sha]);
        expectDenied(fn()=>$act('publish'));
        $piece=fn($off)=>$act('chunk',['hash'=>$sha,'offset'=>$off,'part'=>$file]);
        file_put_contents($in,str_repeat('x',strlen($body)));
        expectDenied(fn()=>$piece('0'));
        file_put_contents($in,substr($body,0,500));$piece('0');
        file_put_contents($in,substr($body,500));$piece('500');
        expectOk($act('state')['staged']['missing']===[]);
        expectOk(!file_exists(public_path('tb/releases/release.json')));
        expectOk($act('publish')['active']['revision']===1);
        expectOk($act('pause')['paused']);
        expectOk(!file_exists(public_path('tb/releases/release.json')));
        file_put_contents($in,$json);
        expectDenied(fn()=>$act('stage',['manifest'=>$file]));
        $doc['revision']=2;
        file_put_contents($in,$signed($doc));
        expectOk($act('stage',['manifest'=>$file])['staged']['missing']===[]);
        expectOk($act('publish',['revision'=>'2'])['paused']);
        expectOk(!$act('resume',['revision'=>'2'])['paused']);
        expectOk($act('state')['history'][0]['revision']===1);
        expectOk(file_get_contents(public_path('tb/releases/files/'.$sha.'.bin'))===$body);
    }
}
define('TMPROOT',sys_get_temp_dir().'/tb-test-'.bin2hex(random_bytes(16)));
expectOk(mkdir(TMPROOT,0700));
try {
    mkdir(TMPROOT.'/public');mkdir(TMPROOT.'/public/files');mkdir(TMPROOT.'/private');
    ReleaseTest::probe('__PIN__');
    echo 'ok';
} finally {
    foreach ([TMPROOT.'/public/files',TMPROOT.'/public',TMPROOT.'/private',TMPROOT] as $dir) {
        if (is_dir($dir)) {
            foreach (glob($dir.'/*') as $f) if(is_file($f))unlink($f);
            rmdir($dir);
        }
    }
}
'''
JS=r'''function builds(){
    const versions=groups(D.people,'build').map(([b,n])=>tr(
        esc(labelFor(b)||'Без названия')+'<br><code>'+esc(b)+'</code>',n,
        pct(n,D.people.length),date(D.people.find(x=>x.build===b).last),
        '<button data-label="'+esc(b)+'">Назвать</button>'))
    return `<section id="tbReleases">
    <div id="tbDeck" aria-live="polite"><article class="empty">Проверяем состояние обновлений…</article></div>
    <article class="rp-upload">
      <div class="row"><h2>Подписанный пакет Windows</h2><button data-pack="reload">Обновить статус</button></div>
      <div class="rp-chooser">
        <div>${ico(4)}<div><b id="tbFolderName">Выбери папку pack-N</b><small id="tbFolderInfo">Внутри должны быть release.json и папка files. Ключи остаются на ПК издателя.</small></div></div>
        <div><input hidden id="tbFiles" type="file" webkitdirectory multiple><button data-pack="pick" disabled>Выбрать папку</button>
        <button data-pack="upload" class="rp-primary" disabled>Загрузить</button></div>
      </div>
      <div id="tbList"></div>
      <progress id="tbMeter" hidden max="100" value="0" aria-label="Выполнение"></progress>
      <div class="row"><div role="status" id="tbNotice"></div><button data-pack="stop" hidden>Остановить</button></div>
      <details class="rp-help"><summary>Как подписать и выпустить обновление</summary>
        <p>На ПК издателя собери в отдельной папке все управляемые файлы с путями от корня игры, включая cstrike\\cl_dlls\\GameUI.dll. Из каталога проекта выполни команду в PowerShell. Подставь путь к своей папке и свободный номер ревизии.</p>
        <pre>.\\Publish-TBPack.ps1 -Revision <span id="tbNext">N</span> -Source "C:\\TBRelease" -Notes "Обновление меню"</pre>
        <p>Сверь Public XML SHA256 с отпечатком на этой странице. Выбери только созданную папку pack-N из %LOCALAPPDATA%\\TBClientPublisher. После загрузки проверь черновик и нажми «Опубликовать». При следующем запуске обновление получат клиенты с новым лаунчером и доверенным открытым ключом издателя.</p>
        <p>Пауза останавливает выдачу новых обновлений и сохраняется после публикации. Для отката подпиши прежний комплект с большим номером ревизии. Файлы, отсутствующие в пакете, остаются на ПК игрока.</p>
      </details>
    </article>
    <div id="tbHistory"></div></section>`+
    panel('Версии GameUI у игроков',table(['Сборка / SHA-256','Профили','Доля','Последний сигнал','Название'],versions))+
    '<p class="legend">Названия хранятся в этом браузере. Доля учитывает последнюю версию GameUI каждого профиля за 30 дней. У нескольких ревизий может быть одинаковый модуль GameUI.</p>'
}
function setupReleases(){
    const root=$('tbReleases')
    if(!root?.querySelector)return
    const button=name=>root.querySelector('[data-pack="'+name+'"]')
    const here=()=>!expired&&tab===4&&$('tbReleases')===root
    const size=n=>n>=1073741824?(n/1073741824).toLocaleString('ru-RU',{maximumFractionDigits:1})+' ГиБ':
        n>=1048576?(n/1048576).toLocaleString('ru-RU',{maximumFractionDigits:1})+' МиБ':Math.ceil(n/1024)+' КиБ'
    const meter=$('tbMeter'),hint=$('tbNotice'),input=$('tbFiles')
    let state=null,pack=null,busy=false,cancel=false,request=null
    function say(message,kind='',percent=null){
        if(!here())return
        hint.textContent=message
        hint.className=kind
        meter.hidden=percent===null
        if(percent!==null)meter.value=Math.round(percent)
    }
    function checkpoint(){
        if(cancel||!here())throw Error('Операция остановлена. Для продолжения выбери ту же папку.')
    }
    async function apiPack(form){
        checkpoint()
        const headers={'X-Requested-With':'XMLHttpRequest',Accept:'application/json'}
        if(form){
            const csrf=document.querySelector('meta[name="csrf-token"]')?.content
            if(!csrf)throw Error('Обнови страницу nDirect, чтобы получить токен сеанса.')
            headers['X-CSRF-TOKEN']=csrf
        }
        const ctrl=new AbortController(),timer=setTimeout(()=>ctrl.abort(),60000)
        request=ctrl
        try{
            const r=await fetch(new URL('./release',location.href),{method:form?'POST':'GET',headers,body:form,
                credentials:'same-origin',mode:'same-origin',cache:'no-store',redirect:'manual',signal:ctrl.signal})
            if(expired||[401,403,419].includes(r.status)||r.type==='opaqueredirect'||r.redirected||
                (r.status>=300&&r.status<400))endSession()
            const json=(r.headers.get('Content-Type')||'').includes('application/json')
            if(!json&&r.ok)endSession()
            const answer=json?await r.json():{}
            if(!r.ok||answer.error)throw Error(answer.error||('Ошибка HTTP '+r.status))
            checkpoint()
            return answer
        }catch(err){
            checkpoint()
            if(err.name==='AbortError')throw Error('Сервер не ответил вовремя. Обнови статус перед повтором.')
            throw err
        }finally{clearTimeout(timer);request=null}
    }
    function post(op,fields){
        const f=new FormData()
        f.append('op',op)
        for(const [k,v] of Object.entries(fields)){
            if(k==='part')f.append(k,v,'part.bin')
            else if(k==='manifest')f.append(k,v,'release.json')
            else f.append(k,String(v))
        }
        return apiPack(f)
    }
    function lock(value,stoppable=false){
        busy=value
        if(!here())return
        root.querySelectorAll('button').forEach(b=>b.disabled=busy||(!state?.enabled&&b.dataset.pack!=='reload'))
        button('stop').hidden=!stoppable
        button('stop').disabled=!stoppable
        button('pick').disabled=busy||!state?.enabled
        button('upload').disabled=busy||!state?.enabled||!pack
        document.querySelectorAll('#nav button,#view [data-label],#reload').forEach(b=>b.disabled=busy)
    }
    const notes=r=>'<p class="rp-notes">'+esc(r.notes||'Без описания')+'</p>'
    function card(r,live){
        const active=live&&!state.paused
        const count=live?0:r?.missing?.length||0
        const badgeText=live?(state.paused?'На паузе':'Опубликовано'):(count?'Ожидает файлов · '+count:'Готово к выпуску')
        const title=live?'Выпуск для игроков':'Черновик'
        if(!r)return `<article class="rp-card"><h2>${title}</h2><p class="dim">${live?'Обновлений ещё нет':'Загрузи подписанный пакет для проверки.'}</p></article>`
        const hash=String(r.hash||'').toUpperCase()
        const buttons=live?
            `<button data-pack="${active?'pause':'resume'}">${active?'Приостановить':'Возобновить'}</button>`:
            `<button data-pack="discard">Удалить черновик</button>${count?'':'<button class="rp-primary" data-pack="publish">Опубликовать</button>'}`
        return `<article class="rp-card ${live?'rp-live':''}"><div class="row"><h2>${title}</h2><span class="badge ${active||(!live&&!count)?'':'amber'}"><i class="dot"></i>${esc(badgeText)}</span></div>
        <div class="rp-rev">Ревизия ${esc(r.revision)} <small>${esc(labelFor(hash))}</small></div>
        <small>Файлов · ${esc(r.files)}　 ${size(r.bytes)}　 GameUI · <code>${esc(hash)}</code></small>${notes(r)}
        ${count?'<p class="dim">Выбери ту же папку, чтобы догрузить недостающие файлы.</p>':''}
        <div class="rp-buttons">${buttons}</div></article>`
    }
    function show(s){
        checkpoint()
        if(!s||typeof s.enabled!=='boolean')throw Error('Не удалось прочитать состояние выпусков.')
        state=s
        const fp=String(s.fingerprint||'')
        const rows=(s.history||[]).map(r=>tr('#'+esc(r.revision),esc(r.files),size(r.bytes),'<code>'+esc(r.hash)+'</code>','<div class="rp-entry">'+esc(r.notes||'—')+'</div>'))
        $('tbDeck').innerHTML=(s.enabled?'':'<p class="notice">Публикация отключена. Проверь открытый ключ издателя на сервере.</p>')+
            '<div class="rp-grid">'+card(s.active,true)+card(s.staged,false)+'</div>'+
            '<div class="rp-foot">'+(fp?'<details><summary>Ключ издателя · SHA-256　<code>'+esc(fp.slice(0,16))+'…</code></summary><code>'+esc(fp)+'</code></details>':'<small>Ключ не настроен</small>')+
            '<small>Свободно на сервере · '+(Number.isFinite(s.free)?size(s.free):'—')+'</small></div>'
        $('tbHistory').innerHTML=rows.length?panel('Последние выпуски',table(['Ревизия','Файлы','Размер','GameUI','Изменения'],rows)):''
        $('tbNext').textContent=1+Math.max(0,...[s.active,s.staged,...(s.history||[])].map(r=>Number(r?.revision)||0))
    }
    async function readPack(files){
        if(!files.length||files.length>257)throw Error('Выбери одну папку pack-N с файлами обновления.')
        const folder=files[0].webkitRelativePath?.split('/')[0]
        if(!/^pack-[1-9][0-9]{0,9}$/.test(folder))throw Error('Выбери только папку выпуска с названием pack-N.')
        const blobs=new Map()
        let manifest=null
        for(const file of files){
            const path=file.webkitRelativePath
            if(!path.startsWith(folder+'/'))throw Error('Разрешена одна папка выпуска.')
            const rel=path.slice(folder.length+1)
            if(rel==='release.json'&&!manifest&&file.size<=131072){manifest=file;continue}
            const match=/^files\/([0-9a-f]{64})\.bin$/.exec(rel)
            if(!match||blobs.has(match[1]))throw Error('Обнаружены лишние файлы. Оставь только release.json и files с содержимым пакета.')
            blobs.set(match[1],file)
        }
        if(!manifest)throw Error('В выбранной папке отсутствует release.json.')
        let data
        try{
            const env=JSON.parse(await manifest.text())
            if(typeof env.signature!=='string'||atob(env.signature).length!==384||typeof env.payload!=='string'||
                Object.keys(env).some(k=>!['signature','payload'].includes(k)))throw Error()
            data=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(Uint8Array.from(atob(env.payload),c=>c.charCodeAt(0))))
        }catch{throw Error('Не удалось прочитать подписанный манифест.')}
        if(data.channel!=='TBClient-Windows-v1'||!Number.isInteger(data.revision)||data.revision<1||data.revision>2147483647||
            folder!=='pack-'+data.revision||!Array.isArray(data.files)||!data.files.length||data.files.length>256||
            !data.files.some(f=>f.path==='cstrike/cl_dlls/GameUI.dll'))throw Error('Некорректный канал, ревизия или список файлов.')
        const expected=new Set()
        let total=0
        for(const f of data.files){
            if(typeof f.path!=='string'||!Number.isInteger(f.size)||f.size<1||f.size>33554432||blobs.get(f.sha256)?.size!==f.size)
                throw Error('Неполный пакет или неверный размер файла. Пересобери пакет.')
            total+=f.size;expected.add(f.sha256)
        }
        if(expected.size!==blobs.size||total>134217728)throw Error('Лишние файлы или пакет больше 128 МиБ.')
        let done=0
        for(const [hash,file] of blobs){
            checkpoint()
            say('Проверка SHA-256 · '+(done+1)+' из '+blobs.size,'',done*100/blobs.size)
            const bytes=await crypto.subtle.digest('SHA-256',await file.arrayBuffer())
            if(Array.from(new Uint8Array(bytes),x=>x.toString(16).padStart(2,'0')).join('')!==hash)
                throw Error('Контрольная сумма не совпала. Пересобери пакет.')
            done++
        }
        checkpoint()
        return {data,manifest,blobs,folder,total}
    }
    function selected(){
        $('tbFolderName').textContent=pack?pack.folder:'Выбери папку pack-N'
        $('tbFolderInfo').textContent=pack?'Файлов · '+pack.data.files.length+'　'+size(pack.total):'Внутри должны быть release.json и папка files. Ключи остаются на ПК издателя.'
        $('tbList').innerHTML=pack?notes(pack.data)+'<details><summary>Состав пакета</summary><div class="rp-paths">'+pack.data.files.map(f=>'<div><code>'+esc(f.path)+'</code><small>'+size(f.size)+'</small></div>').join('')+'</div></details>':''
    }
    async function sendPack(){
        say('Сервер проверяет подпись…','',0)
        const s=await post('stage',{manifest:pack.manifest})
        show(s);lock(true,true)
        const revision=pack.data.revision
        if(s.staged?.revision!==revision||!Array.isArray(s.staged.missing))throw Error('Сервер не подтвердил черновик.')
        const need=new Set(s.staged.missing)
        let sent=0,total=0
        for(const hash of need){
            if(!pack.blobs.has(hash))throw Error('Состав черновика изменился. Перепроверь ревизию.')
            total+=pack.blobs.get(hash).size
        }
        for(const hash of need){
            const file=pack.blobs.get(hash)
            for(let offset=0;offset<file.size;offset+=393216){
                checkpoint()
                const part=file.slice(offset,offset+393216)
                await post('chunk',{revision,hash,offset,part})
                sent+=part.size
                say('Загрузка · '+size(sent)+' из '+size(total),'',100*sent/total)
            }
        }
        show(await apiPack())
        if(state.staged?.revision!==revision||state.staged.missing?.length)throw Error('Загрузка не завершена. Проверь состояние черновика.')
        pack=null;selected()
        say('Черновик проверен и готов к публикации.'+(state.paused?' Выдача обновлений на паузе.':''),'ok')
    }
    async function task(op,files){
        if(busy||!here())return
        cancel=false
        lock(true,op==='upload'||op==='verify')
        try{
            say('Получаем данные…')
            if(op==='reload'){show(await apiPack());say('');return}
            if(op==='verify'){
                pack=null;selected()
                pack=await readPack(files)
                selected()
                say('Контрольные суммы совпали. Загрузка создаст черновик без публикации.','ok')
                return
            }
            if(op==='upload'&&pack){await sendPack();return}
            const revision=(['pause','resume'].includes(op)?state.active:state.staged)?.revision
            if(!revision)throw Error('Обнови статус перед продолжением.')
            const messages={
                publish:['Опубликовать ревизию '+revision+' для всех клиентов канала Windows? '+(state.paused?'Выдача останется на паузе.':'Они смогут загрузить обновление при следующем запуске.'),'Ревизия '+revision+' опубликована.'],
                pause:['Приостановить выдачу ревизии '+revision+'? Уже установленные файлы сохранятся.','Выдача обновлений приостановлена.'],
                resume:['Возобновить выдачу ревизии '+revision+' игрокам?','Обновления снова доступны.'],
                discard:['Удалить черновик '+revision+'? Действующая версия сохранится.','Черновик удалён.']
            }
            if(!messages[op]||!window.confirm(messages[op][0])){say('');return}
            say('Сохраняем изменение…')
            show(await post(op,{revision}))
            say(messages[op][1],'ok')
        }catch(e){
            if(!here())return
            const message=cancel?'Остановлено. Заново выбери тот же пакет для продолжения.':e.message
            if(op==='reload'&&!state)$('tbDeck').textContent='Состояние выпусков недоступно.'
            if(!['reload','verify'].includes(op)){
                cancel=false
                lock(true)
                try{show(await apiPack())}catch{if(here())$('tbDeck').textContent='Обнови статус перед продолжением.'}
            }
            say(message,'notice')
        }finally{lock(false)}
    }
    root.onclick=e=>{
        const b=e.target.closest('button[data-pack]')
        if(!b||b.disabled)return
        const op=b.dataset.pack
        if(op==='stop'){cancel=true;request?.abort();return}
        if(op==='pick'){input.value='';input.click();return}
        task(op)
    }
    input.onchange=()=>{if(input.files.length)task('verify',Array.from(input.files))}
    task('reload')
}
'''
CSS=r'''#tbReleases{container-type:inline-size;overflow-wrap:anywhere}
#tbReleases .rp-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:16px}
#tbReleases .rp-card{display:flex;flex-direction:column;gap:8px}
#tbReleases .rp-card .row{gap:8px}
#tbReleases .rp-live{border-top:2px solid var(--orange)}
#tbReleases .rp-rev{font-size:24px;font-weight:700;letter-spacing:-.6px;margin:3px 0 -7px}
#tbReleases .rp-rev small{letter-spacing:0;color:#ffbf84}
#tbReleases .rp-notes{white-space:pre-wrap;color:#d0d9e9;font-size:13px;margin:4px 0 8px;max-height:11em;overflow:auto}
#tbReleases .rp-buttons,#tbReleases .rp-chooser>div:last-child{display:flex;flex-wrap:wrap;gap:9px;margin-top:auto}
#tbReleases .rp-foot,#tbReleases .rp-chooser,#tbReleases .rp-paths>div{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap}
#tbReleases .rp-foot{margin:12px 3px 18px;font-size:12px;color:var(--dim)}
#tbReleases summary{cursor:pointer;width:fit-content}
#tbReleases summary:hover,#tbReleases summary:focus-visible{color:var(--orange)}
#tbReleases .rp-foot details>code{display:block;padding:8px 0;color:var(--fg)}
#tbReleases .rp-upload,#tbHistory{margin-bottom:17px}
#tbReleases .rp-chooser{border:1px dashed #465369;border-radius:10px;background:#101722;padding:18px;margin-top:14px;gap:16px}
#tbReleases .rp-chooser>div:first-child{display:flex;align-items:center;gap:14px;flex:1 1 290px}
#tbReleases .rp-chooser>div:last-child{margin-top:0}
#tbReleases .rp-chooser small{display:block;margin-top:3px}
#tbReleases .rp-chooser svg{flex:none;width:28px;height:28px;color:var(--orange)}
#tbReleases .rp-primary{color:#1f1308;background:var(--orange);font-weight:700;border-color:var(--orange)}
#tbReleases .rp-primary:enabled:hover,#tbReleases .rp-primary:enabled:focus-visible{background:#ffad60}
#tbReleases button:disabled{opacity:.5;cursor:default}
#tbReleases button:focus-visible,#tbReleases summary:focus-visible{outline:2px solid #fff;outline-offset:3px}
#tbReleases [hidden]{display:none!important}
#tbReleases .rp-help{margin-top:14px;border-top:1px solid var(--line);padding-top:14px;color:#acb9ca;font-size:13px}
#tbReleases .rp-help summary{color:#ffbf84}
#tbReleases .rp-help pre{padding:12px 15px;background:#0c1017;border-radius:7px;overflow:auto;color:#e4ebf5}
#tbReleases .rp-help p{margin:10px 0 0}
#tbList:not(:empty){margin-top:12px}
#tbList summary{font-size:13px}
#tbReleases .rp-paths{max-height:215px;overflow:auto;margin-top:8px}
#tbReleases .rp-paths>div{border-bottom:1px solid var(--line);padding:6px 8px}
#tbMeter{width:100%;height:9px;accent-color:var(--orange);margin-top:14px}
#tbNotice{flex:1;font-size:13px}
#tbNotice:not(:empty){margin:10px 0 0}
#tbHistory .rp-entry{max-width:36em;white-space:pre-wrap}
@container (max-width:670px){
    #tbReleases .rp-grid{grid-template-columns:minmax(0,1fr)}
    #tbReleases .rp-chooser{padding:13px}
    #tbReleases .rp-chooser>div{width:100%}
    #tbReleases .rp-chooser svg{display:none}
    #tbReleases button{font-size:13px;padding:8px 12px}
}
'''


def require(ok,msg):
    if not ok: raise RuntimeError(msg)

def sha(b): return hashlib.sha256(b).hexdigest()

def once(s,src,dest):
    require(s.count(src)==1,'Unexpected template version')
    return s.replace(src,dest)

def render(d,fingerprint):
    page=d['PAGE'].replace('__ADMIN_ID__','1')
    key="            foreach (['screen'"
    page=once(page,key,"""            Route::get('release', [TbClientViewV1::class, 'release'])->name('tbclient.release');
            Route::post('release', [TbClientViewV1::class, 'release'])->name('tbclient.release.save');
"""+key)
    ctrl=once(d['CTRL'],"        return response(str_replace('NONCE'", """        $html=str_replace('TBCSRF',htmlspecialchars(csrf_token(), ENT_QUOTES, 'UTF-8'),$html);
        return response(str_replace('NONCE'""")
    require(ctrl.endswith("}\n"),'Unexpected controller')
    ctrl=ctrl[:-2]+METHODS.replace('__PUBLIC_HASH__',fingerprint)+"}\n"
    html=once(d['SCREEN'],'<title>','<meta name="csrf-token" content="TBCSRF"><title>')
    html=once(html,'</style>',CSS+'</style>')
    html=html[:html.index('function builds()')]+JS+'\n'+html[html.index('function matches('):]
    html=once(html,"if(tab===4)$('verify').onclick=verify","if(tab===4)setupReleases()")
    return {d['PAGEPATH']:page.encode(),d['CTRL_PATH']:ctrl.encode(),d['HTMLPATH']:html.encode()}

def load_base():
    path=Path(__file__).resolve().with_name('tb-integrate.py')
    require(path.is_file() and not path.is_symlink() and sha(path.read_bytes())==BASE_HASH,'Missing or unexpected tb-integrate.py')
    return runpy.run_path(str(path))['main'].__globals__

def setup(d):
    global root,man,atom,run,php,host
    d['bind']()
    root,man,atom,run,php,host=[d[k] for k in ('ROOT','MAN','atomic','run','php','HOST')]
    require(man.is_file() and not man.is_symlink() and not DIR.is_symlink(),'Check installation paths')
    for rel in [WORK,PIN,PUB,PUB+'/files',PUB+'/release.json',WORK+'/pack.lock']:
        p=root/rel
        require(p==p.resolve() and not p.is_symlink(),'Unexpected link: '+rel)
    require((root/'public').is_dir() and (root/'storage/app').is_dir(),'Missing application folders')
    require((root/'public').stat().st_dev==(root/'storage/app').stat().st_dev,'Release directories must be on one volume')

def state():
    s=json.loads(man.read_bytes())
    require(str(root)==s['root'],'Application moved')
    for rel,h,*_ in s['files']:
        p=root/rel
        require(p.is_file() and not p.is_symlink() and sha(p.read_bytes())==h,'Unexpected changes: '+rel)
    return s

def checkpin(path,expected):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size==583,'Expected a public RSA-3072 XML file')
    key=path.read_bytes()
    require(re.fullmatch(rb'<RSAKeyValue><Modulus>[a-zA-Z0-9+/]{512}</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>',key),'Only public XML allowed')
    require(expected and sha(key)==expected.lower(),'Fingerprint differs from Windows. No key installed.')
    print('Public XML SHA256:',sha(key))
    return key

def preflight(d,expected):
    require(not DIR.exists(),'Run --status or --undo first')
    s=state()
    key=checkpin(Path('/root/tb-public.xml'),expected)
    require(shutil.disk_usage(root).free>2300000000,'At least 2.3 GB free space required')
    for rel,kind in [(d['PAGEPATH'],'PAGE'),(d['CTRL_PATH'],'CTRL'),(d['HTMLPATH'],'SCREEN')]:
        require((root/rel).read_bytes()==d[kind].replace('__ADMIN_ID__','1').encode(),'Unexpected panel code or owner')
    for rel in [WORK,PIN,'public/tb']:
        require(not (root/rel).exists(),'Destination occupied: '+rel)
    out=render(d,sha(key))
    for name,content in out.items():
        if name.endswith('.php'): d['lint'](content)
    prior=json.loads(php(d['ROUTECHECK']))
    require('GET|HEAD admin/tbclient/screen' in prior and not any(k.endswith(' admin/tbclient/release') for k in prior),'Routes do not match R1')
    src=SELFTEST.replace('// METHODS',METHODS).replace('__PIN__',key.decode())
    require(php(src,user='33:33')=='ok','PHP release self-test failed')
    print('PHP tests OK: signatures, paths, corrupt upload, draft, publish, pause, replay, resume.')
    return s,key,out,prior

def endpoint(path,*opts):
    return run('curl','-q','-sS','--max-time','12','--noproxy','*','--resolve',host+':443:127.0.0.1',
               *opts,'https://'+host+path)

def guest():
    for method in ['GET','POST']:
        code=endpoint('/admin/tbclient/release','-X',method,'-H','Accept: application/json','-H','X-Requested-With: XMLHttpRequest',
                      '-o','/dev/null','-w','%{http_code}')
        require(code in ([b'401',b'403',b'302',b'303']+([b'419'] if method=='POST' else [])),'Guest check '+method+' HTTP '+code.decode())
    print('Guest GET and POST denied.')

def static_test():
    nonce=secrets.token_hex(24)
    for rel,body in [('files/'+sha(nonce.encode())+'.bin',nonce.encode()),('probe-'+nonce+'.json',json.dumps({'probe':nonce}).encode())]:
        p=root/PUB/rel
        require(not p.exists() and not p.is_symlink(),'Probe collision')
        try:
            atom(p,body,0o644)
            result=endpoint('/tb/releases/'+rel,'--max-filesize','102400')
            require(result==body,'Static HTTPS response did not match '+p.suffix+' probe')
        finally:
            if p.is_file() and p.read_bytes()==body:p.unlink()
    print('HTTPS static files OK (.bin, .json).')

def cache(d,prior):
    stage='bootstrap/cache/tb-'+secrets.token_hex(8)
    folder=root/stage
    folder.mkdir(mode=0o700)
    try:
        os.chown(folder,33,33);os.chmod(folder,0o755)
        path=d['BASE']+'/'+stage+'/routes.php'
        require(php(d['BOOT']+'echo $app->getCachedRoutesPath();',env=path)==path,'Alternate route cache unavailable')
        run('docker','exec','-e','APP_ROUTES_CACHE='+path,d['APP'],'php','artisan','route:cache','--no-ansi',timeout=100)
        routes=folder/'routes.php'
        require(routes.is_file() and not routes.is_symlink(),'Missing route cache')
        after=json.loads(php(d['ROUTECHECK'],env=path))
        require(set(after)==set(prior)|{'GET|HEAD admin/tbclient/release','POST admin/tbclient/release'},'Unexpected change to routes')
        data=routes.read_bytes()
        d['lint'](data)
        return data,after
    finally: shutil.rmtree(folder)

def validate_storage():
    result=php(r"""
    foreach (['storage/app/tbpack-v1','public/tb/releases','public/tb/releases/files'] as $p) {
        if(!is_writable($p))throw new RuntimeException('Storage permissions');
    }
    echo hash_file('sha256','storage/framework/tbpack-public.xml');
    """,user='33:33')
    require(result==sha((root/PIN).read_bytes()),'Web user cannot read public XML')

def status(d):
    j=json.loads(LOG.read_bytes())
    require(j.get('done') and sha(man.read_bytes())==j['next'],'Incomplete installation. Check --undo')
    state()
    checkpin(root/PIN,j['pin'])
    validate_storage()
    routes=json.loads(php(d['ROUTECHECK']))
    require(all(k+' admin/tbclient/release' in routes for k in ['GET|HEAD','POST']),'Missing release endpoints')
    guest()
    live=root/PUB/'release.json'
    if live.exists():
        require(live.read_bytes()==endpoint('/tb/releases/release.json','--max-filesize','131072'),'Live manifest differs')
    print('Updates ready. Published:',live.exists(),'Paused:',(root/WORK/'paused.json').exists(),'Draft:',(root/WORK/'staged.json').exists())

def write_log(j): atom(LOG,json.dumps(j,indent=2).encode(),0o600)

def undo(d):
    j=json.loads(LOG.read_bytes())
    require(j['root']==str(root),'Root mismatch')
    require(not (root/PUB/'release.json').exists(),'Pause publication before rollback')
    require(not (root/WORK/'staged.json').exists(),'Discard or finish draft before rollback')
    old=(DIR/'state.json').read_bytes()
    require(sha(old)==j['base'] and sha(man.read_bytes()) in (j['base'],j.get('next')),'Panel state changed. Backup preserved.')
    rows=json.loads(old)['files']
    for rel,h,*_ in rows:
        require(sha((root/rel).read_bytes()) in (h,j['files'].get(rel)),'Concurrent changes, refusing restore: '+rel)
        if rel in j['files']:require(sha((DIR/Path(rel).name).read_bytes())==h,'Backup damaged')
    lock=None
    if (root/WORK).is_dir():
        lock=open(root/WORK/'pack.lock','a')
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        require(not any((root/r).exists() for r in [PUB+'/release.json',WORK+'/staged.json']),'Publication changed')
    for rel,h,_,mode,uid,gid in reversed(rows):
        if rel in j['files'] and sha((root/rel).read_bytes())!=h:
            atom(root/rel,(DIR/Path(rel).name).read_bytes(),mode,uid,gid)
    atom(man,old,0o600)
    if (root/PIN).is_file() and sha((root/PIN).read_bytes())==j['pin']:
        (root/PIN).unlink()
    if lock:lock.close()
    if (root/WORK/'pack.lock').is_file() and (root/WORK/'pack.lock').stat().st_size==0:(root/WORK/'pack.lock').unlink()
    for rel in reversed(j['folders']):
        p=root/rel
        if p.is_dir() and not any(p.iterdir()):p.rmdir()
    dest=DIR.with_name(DIR.name+'.removed.'+secrets.token_hex(4))
    DIR.rename(dest)
    print('Original panel restored. Backup:',dest)
    if (root/WORK).exists():print('Published history and files retained. Review existing directories before reinstalling.')

def install(d,expected):
    s,key,out,prior=preflight(d,expected)
    old=man.read_bytes()
    require(s==json.loads(old),'Panel changed')
    j=dict(root=str(root),pin=sha(key),base=sha(old),files={},folders=[],done=False)
    DIR.mkdir(mode=0o700)
    atom(DIR/'state.json',old,0o600)
    write_log(j)
    def replace(rel,data):
        row=next(r for r in s['files'] if r[0]==rel)
        p=root/rel
        before=p.read_bytes()
        require(sha(before)==row[1],'Concurrent edit: '+rel)
        atom(DIR/p.name,before,0o600)
        row[1]=j['files'][rel]=sha(data)
        write_log(j)
        atom(p,data,*row[3:])
    try:
        for rel,owner,mode in [(WORK,33,0o750),('public/tb',0,0o755),(PUB,33,0o755),(PUB+'/files',33,0o755)]:
            p=root/rel
            p.mkdir(mode=0o700)
            j['folders'].append(rel)
            write_log(j)
            os.chown(p,owner,33);os.chmod(p,mode)
        atom(root/PIN,key,0o640,0,33)
        validate_storage()
        static_test()
        replace(d['CTRL_PATH'],out[d['CTRL_PATH']])
        replace(d['PAGEPATH'],out[d['PAGEPATH']])
        data,after=cache(d,prior)
        replace(d['ROUTES'],data)
        require(json.loads(php(d['ROUTECHECK']))==after,'Live routes mismatch')
        time.sleep(3)
        guest()
        replace(d['HTMLPATH'],out[d['HTMLPATH']])
        next_state=json.dumps(s,indent=2).encode()
        j['next']=sha(next_state)
        write_log(j)
        require(man.read_bytes()==old,'Panel changed')
        atom(man,next_state,0o600)
        state()
        j['done']=True
        write_log(j)
        print('Installed. No releases published. Open https://'+host+'/admin/tbclient')
    except BaseException:
        print('Install stopped. Restoring saved files.')
        undo(d)
        raise

def main():
    parser=argparse.ArgumentParser()
    group=parser.add_mutually_exclusive_group(required=True)
    for op in ['check','install','status','undo']:group.add_argument('--'+op,action='store_true')
    parser.add_argument('--fingerprint',help='Public XML SHA256 from the publisher PC')
    args=parser.parse_args()
    os.umask(0o077)
    require(os.geteuid()==0 and socket.gethostname().split('.')[0]=='topboost','Expected root on topboost')
    lock=open('/run/tb-ndirect-setup.lock','a')
    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    d=load_base()
    setup(d)
    if args.check:
        preflight(d,args.fingerprint)
        print('Check OK. No panel or release changes.')
    elif args.install:install(d,args.fingerprint)
    elif args.status:status(d)
    else:undo(d)

if __name__=='__main__':
    try:main()
    except Exception as e:sys.exit('STOP: '+str(e))
