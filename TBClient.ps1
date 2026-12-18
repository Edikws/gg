# Windows PowerShell 5.1
param([string]$Game="$env:LOCALAPPDATA\TBClient-Test-010",
      [switch]$Profile,[switch]$Forget,[switch]$LocalTrace,[switch]$CheckOnly)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Security
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$homeDir="$env:LOCALAPPDATA\TBClientProfile"
$queue="$homeDir\pending"
$utf=[Text.Encoding]::UTF8
function HashBytes([byte[]]$bytes) {
    return [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-','').ToLowerInvariant()
}
function Fetch([string]$url,[int]$limit) {
    if (([uri]$url).Scheme -ne 'https') { throw 'HTTPS required' }
    $req=[Net.WebRequest]::Create($url)
    $req.AllowAutoRedirect=$false
    $req.Timeout=5000
    $req.ReadWriteTimeout=5000
    $res=$req.GetResponse()
    try {
        if ([int]$res.StatusCode -ne 200 -or $res.ContentLength -gt $limit) { throw 'HTTP error or size limit' }
        $stream=$res.GetResponseStream()
        $buffer=New-Object byte[] 32768
        $mem=New-Object IO.MemoryStream
        $watch=[Diagnostics.Stopwatch]::StartNew()
        while (($n=$stream.Read($buffer,0,$buffer.Length)) -gt 0) {
            if ($mem.Length+$n -gt $limit -or $watch.Elapsed.TotalSeconds -gt 25) { throw 'Download limit' }
            $mem.Write($buffer,0,$n)
        }
        return ,$mem.ToArray()
    } finally { $res.Dispose() }
}
function UpdateGame {
    $pin="$Game\tb-public.xml"
    if (!(Test-Path $pin)) { Write-Host 'Local build. No release public key installed.'; return }
    $base='https://top-boost.net/public/tbclient'
    $envData=$utf.GetString((Fetch "$base/release.json" 16384)) | ConvertFrom-Json
    $payload=[Convert]::FromBase64String($envData.payload)
    $csp=New-Object Security.Cryptography.CspParameters(24)
    $rsa=New-Object Security.Cryptography.RSACryptoServiceProvider($csp)
    $rsa.PersistKeyInCsp=$false
    $rsa.FromXmlString([IO.File]::ReadAllText($pin))
    if ($rsa.KeySize -lt 3072 -or !$rsa.VerifyData($payload,'SHA256',[Convert]::FromBase64String($envData.signature))) { throw 'Invalid signature' }
    $release=$utf.GetString($payload) | ConvertFrom-Json
    $rev=[long]$release.revision
    if ($release.channel -cne 'TBClient-R3-GameUI' -or $rev -le 0 -or $release.hash -cnotmatch '^[0-9a-f]{64}$') { throw 'Invalid release' }
    $counter="$Game\tb-revision.txt"
    $current=0
    if (Test-Path $counter) { $current=[long][IO.File]::ReadAllText($counter) }
    if ($rev -le $current) { return }
    $dll="$Game\cstrike\cl_dlls\GameUI.dll"
    $bytes=Fetch "$base/GameUI-$rev.bin" 16777216
    if ((HashBytes $bytes) -cne $release.hash) { throw 'Invalid file hash' }
    $tmp="$dll.$([guid]::NewGuid()).new"
    try {
        [IO.File]::WriteAllBytes($tmp,$bytes)
        [IO.File]::Replace($tmp,$dll,"$dll.previous")
        [IO.File]::WriteAllText($counter,"$rev")
        Write-Host "GameUI updated to revision $rev"
    } finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp } }
}
function SendPending {
    foreach ($meta in (Get-ChildItem $queue -Filter '*.json' | Sort-Object LastWriteTime | Select-Object -First 10)) {
        $info=[IO.File]::ReadAllText($meta.FullName) | ConvertFrom-Json
        $log=Join-Path $queue ($meta.BaseName+'.tsv')
        if (!(Test-Path $log)) { continue }
        $all=[IO.File]::ReadAllText($log)
        $list=$all.Split([char]10)
        $total=$list.Length-1
        $offset=[int]$info.start
        if ($offset -ge $total) { continue }
        $lines=@()
        for ($i=$offset; $i -lt $total -and $lines.Count -lt 50; $i++) {
            $parts=$list[$i].Split([char]9)
            if ($parts.Length -ne 6) { if ($lines.Count) { break }; $offset++; continue }
            if ($parts[2]) {
                # Do not transmit LAN and special-use endpoints.
                $ip=$parts[2].Split(':')[0]
                if ($ip -notmatch '^([0-9]{1,3}\.){3}[0-9]{1,3}$') { if ($lines.Count) { break }; $offset++; continue }
                $oct=[int[]]$ip.Split('.')
                if ($oct[0] -in 0,10,127 -or $oct[0] -ge 224 -or
                    ($oct[0] -eq 100 -and $oct[1] -ge 64 -and $oct[1] -le 127) -or
                    ($oct[0] -eq 169 -and $oct[1] -eq 254) -or
                    ($oct[0] -eq 172 -and $oct[1] -ge 16 -and $oct[1] -le 31) -or
                    ($oct[0] -eq 192 -and $oct[1] -in 0,88,168) -or
                    ($oct[0] -eq 198 -and $oct[1] -in 18,19,51) -or
                    ($oct[0] -eq 203 -and $oct[1] -eq 0)) { if ($lines.Count) { break }; $offset++; continue }
            }
            $lines+=$list[$i]
        }
        if (!$lines.Count) { continue }
        $last=$offset+$lines.Count-1
        $body=@{session=$meta.BaseName;uid=$info.uid;build=$info.build;start=$offset;lines=$lines} | ConvertTo-Json -Compress
        $reply=Invoke-RestMethod -Uri 'https://gc.top-boost.net/tb/events' -Method Post -Body ($utf.GetBytes($body)) -ContentType 'application/json; charset=utf-8' -Headers @{'X-TB-Token'=$token} -TimeoutSec 5 -MaximumRedirection 0 -UseBasicParsing
        if ($reply.profile -cne $id) { throw 'Profile mismatch' }
        $info.start=$last+1
        if ($info.start -eq $total -and $lines[-1] -match '\texit\t') {
            Remove-Item -LiteralPath $meta.FullName,$log
        } else {
            [IO.File]::WriteAllText($meta.FullName+'.tmp',($info | ConvertTo-Json))
            [IO.File]::Replace($meta.FullName+'.tmp',$meta.FullName,$meta.FullName+'.bak')
            Remove-Item -LiteralPath ($meta.FullName+'.bak')
        }
    }
}
function SendPulse {
    $json=@{pulse=$true;session=$session} | ConvertTo-Json -Compress
    $reply=Invoke-RestMethod -Uri 'https://gc.top-boost.net/tb/events' -Method Post -Body ($utf.GetBytes($json)) -ContentType 'application/json; charset=utf-8' -Headers @{'X-TB-Token'=$token} -TimeoutSec 5 -MaximumRedirection 0 -UseBasicParsing
    if ($reply.profile -cne $id) { throw 'Unexpected pulse reply' }
}
$mutex=New-Object Threading.Mutex($false,'Local\TBClientModernLauncher')
if (!$mutex.WaitOne(0)) { throw 'TBClient launcher already running' }
try {
    Remove-Item Env:TBCLIENT_SESSION_FILE -ErrorAction SilentlyContinue
    if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close cstrike first' }
    if ($Forget) {
        if (Test-Path $homeDir) { Remove-Item -LiteralPath $homeDir -Recurse -Force }
        return
    }
    $Game=(Resolve-Path -LiteralPath $Game).Path
    if (!$Profile) {
        if ((Test-Path -LiteralPath "$Game\tb-pack-revision.txt") -or (Test-Path -LiteralPath "$Game\.tbpack-work")) {
            # A failed recovery must stop launch. A network error is handled by the updater.
            & "$PSScriptRoot\Update-TBPack.ps1" -Game $Game -CheckOnly:$CheckOnly
        } else {
            try { UpdateGame } catch { if ($CheckOnly) { throw }; Write-Warning "Update skipped. $_" }
        }
    }
    if (!(Test-Path -LiteralPath "$Game\cstrike.exe" -PathType Leaf)) { throw 'Missing cstrike.exe' }
    if ($CheckOnly -and !$Profile) { return }
    [void][IO.Directory]::CreateDirectory($queue)
    $key="$homeDir\profile.key"
    if (!(Test-Path $key)) {
        $random=New-Object byte[] 32
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($random)
        [IO.File]::WriteAllBytes($key,[Security.Cryptography.ProtectedData]::Protect($random,$null,'CurrentUser'))
    }
    $token=HashBytes ([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($key),$null,'CurrentUser'))
    $id=(HashBytes ($utf.GetBytes($token))).Substring(0,32)
    Write-Host "TB ID $id"
    $consent="$homeDir\sharing.txt"
    $enabled=Test-Path "$Game\tb-collector.enabled"
    if ($enabled -and ($Profile -or !(Test-Path $consent)) -and !$LocalTrace) {
        Add-Type -AssemblyName System.Windows.Forms
        $msg="Share TB ID, NextClient UID, game nickname, launch, browser, server address, map, connection source and times with TOP-BOOST for 30 days for statistics and nDirect comparison? Optional. Choose No to stop and clear pending uploads."
        $choice=[Windows.Forms.MessageBox]::Show($msg,'TBClient | '+$id,'YesNo','Question','Button2')
        [IO.File]::WriteAllText($consent,[string]$choice)
        if ($choice -ne 'Yes') { Get-ChildItem $queue -File | Remove-Item -Force }
    }
    $share=$enabled -and !$LocalTrace -and (Test-Path $consent) -and ([IO.File]::ReadAllText($consent) -eq 'Yes')
    Write-Host "Sharing $share"
    $presence="$homeDir\presence.txt"
    if ($Profile -and $share) {
        $answer=[Windows.Forms.MessageBox]::Show('Also show your online status in TOP-BOOST admin? Sends a session signal every 30 seconds while the game is open. Optional.','TBClient | Online status','YesNo','Question','Button2')
        [IO.File]::WriteAllText($presence,[string]$answer)
    }
    if (!$share -and $Profile) { Remove-Item -LiteralPath $presence -ErrorAction SilentlyContinue }
    $live=$share -and (Test-Path $presence) -and ([IO.File]::ReadAllText($presence) -eq 'Yes')
    $nextPulse=[DateTime]::MinValue
    Write-Host "Presence $live"
    $nickname="$homeDir\nickname.txt"
    if ($Profile) {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $existing=''
        if (Test-Path $nickname) { $existing=[IO.File]::ReadAllText($nickname) }
        $newName=[Microsoft.VisualBasic.Interaction]::InputBox('Nickname (1-31 ASCII characters). Enter - to use game settings.','TB ID '+$id,$existing)
        if ($newName -eq '-') { Remove-Item -LiteralPath $nickname -ErrorAction SilentlyContinue }
        elseif ($newName) {
            if ($newName -notmatch '^[a-zA-Z0-9 _~|.\[\]-]{1,31}$') { throw 'Unsupported nickname' }
            [IO.File]::WriteAllText($nickname,$newName)
        }
        return
    }
    $launchArgs='-game cstrike'
    if (Test-Path $nickname) {
        $nick=[IO.File]::ReadAllText($nickname)
        if ($nick -match '^[a-zA-Z0-9 _~|.\[\]-]{1,31}$') { $launchArgs+=' +name "'+$nick+'"' }
    }
    if ($share -or $LocalTrace) {
        $session=[guid]::NewGuid().ToString('N')
        $file="$queue\$session.tsv"
        if ($LocalTrace) { $file="$homeDir\local.tsv"; Write-Host $file }
        if ($share) {
            Get-ChildItem $queue -File | Where-Object LastWriteTime -lt ((Get-Date).AddDays(-29)) | Remove-Item
            $uid=[string](Get-ItemPropertyValue -LiteralPath 'HKCU:\Software\Valve\Half-Life\nextclient\global' -Name uid -ErrorAction SilentlyContinue)
            $uid=([string]$uid).Trim([char[]]'{}')
            if ($uid -notmatch '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$') { $uid='' }
            $build=(Get-FileHash "$Game\cstrike\cl_dlls\GameUI.dll").Hash.Substring(0,16)
            [IO.File]::WriteAllText("$queue\$session.json",(@{uid=$uid;build=$build;start=0}|ConvertTo-Json))
        }
        [IO.File]::WriteAllText($file,"$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())`tlaunch`t`t`t`t`n")
        $env:TBCLIENT_SESSION_FILE=$file
    }
    $gameProcess=Start-Process "$Game\cstrike.exe" -ArgumentList $launchArgs -WorkingDirectory $Game -PassThru
    if ($share -or $LocalTrace) {
        do {
            if ($share) {
                try { SendPending } catch { Write-Warning 'Delivery pending. Will retry.' }
                if ($live -and !$gameProcess.HasExited -and [DateTime]::UtcNow -ge $nextPulse) {
                    $nextPulse=[DateTime]::UtcNow.AddSeconds(30)
                    try { SendPulse } catch { Write-Warning 'Presence unavailable. Retrying later.' }
                }
            }
        } until ($gameProcess.WaitForExit(15000))
        [IO.File]::AppendAllText($file,"$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())`texit`t`t`t`t`n")
        if ($share) { try { SendPending } catch { Write-Warning 'Saved offline.' } }
    }
} finally {
    Remove-Item Env:TBCLIENT_SESSION_FILE -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
