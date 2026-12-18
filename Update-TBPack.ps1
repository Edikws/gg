#Requires -Version 5.1
# The launcher holds its mutex. Only Test-TBPack uses an isolated probe folder.
# A failure escaping this script
# MUST prevent launch. -CheckOnly installs a verified pack without launching.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Game,[switch]$CheckOnly)

$ErrorActionPreference='Stop'
Set-StrictMode -Version 2.0
Add-Type -AssemblyName System.Security
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$feed='https://gc.top-boost.net/tb/releases'
$utf8=[Text.UTF8Encoding]::new($false,$true)
$root=[IO.Path]::GetFullPath($Game).TrimEnd('\')
if ($root -notmatch '\A[A-Za-z]:\\[^:]+' -or $root.IndexOf([char]':',2) -ge 0) { throw 'Use a local game folder' }
$work="$root\.tbpack-work"
$pending="$work\pending"
$pin="$root\tb-public.xml"
$counter="$root\tb-pack-revision.txt"
$entropy=$utf8.GetBytes('TBClient-Windows-v1|'+$root.ToUpperInvariant())
$targets=@('cstrike.exe','FileSystem_Proxy.dll','next_engine_mini.dll','nitro_api2.dll','vgui2.dll',
           'cstrike/cl_dlls/client_mini.dll','cstrike/cl_dlls/GameUI.dll')
$ui=$null
$cancelled=$false

# Check every ancestor. Only genuine missing paths are allowed. Never follow
# junctions or symlinks into a different game (or another user's files).
function Test-LocalPath([string]$path,[switch]$Folder) {
    if ($path.Length -gt 248 -or [IO.Path]::GetFullPath($path) -cne $path -or
        ($path -cne $root -and !$path.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase))) {
        throw 'Unsafe or overlong path'
    }
    $part=$path.Substring(0,3)
    foreach ($name in $path.Substring(3).Split('\')) {
        if (!$name -or $name.EndsWith('.') -or $name.EndsWith(' ') -or $name.Contains(':')) { throw 'Unsafe path component' }
        $part=[IO.Path]::Combine($part,$name)
        try { $attr=[IO.File]::GetAttributes($part) }
        catch {
            $ex=$_.Exception.GetBaseException()
            if ($ex -is [IO.FileNotFoundException] -or $ex -is [IO.DirectoryNotFoundException]) { return $false }
            throw
        }
        if ($attr -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link at $part" }
        if ([bool]($attr -band [IO.FileAttributes]::Directory) -ne ($part -cne $path -or $Folder.IsPresent)) {
            throw "Unexpected path type at $part"
        }
    }
    return $true
}

function Resolve-Target([string]$name) {
    if ($name.Length -gt 150 -or $name -cnotmatch '\A[a-zA-Z0-9_./-]+\z') { throw 'Non-canonical pack path' }
    if ($targets -cnotcontains $name) {
        if ($name -cnotmatch '\Acstrike/(?:resource|gfx)/tbclient/.+\.(?:tga|bmp|png|jpg|jpeg|res|txt|wav)\z') {
            throw 'File not permitted in pack'
        }
        foreach ($item in $name.Split('/')) {
            if ($item -cnotmatch '\A[A-Za-z0-9_-][A-Za-z0-9_.-]{0,62}\z' -or $item.EndsWith('.') -or
                $item.Contains('..') -or $item -match '\A(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|\z)') {
                throw 'Reserved or ambiguous name'
            }
        }
    }
    $result=$root+'\'+$name.Replace('/','\')
    [void](Test-LocalPath $result)
    return $result
}

function Get-Digest([string]$path) {
    if (!(Test-LocalPath $path)) { return '-' }
    $file=[IO.File]::OpenRead($path)
    try {
        $sha=[Security.Cryptography.SHA256]::Create()
        try { return [BitConverter]::ToString($sha.ComputeHash($file)).Replace('-','').ToLowerInvariant() }
        finally { $sha.Dispose() }
    } finally { $file.Dispose() }
}

function Read-Small([string]$path,[int]$limit) {
    if (!(Test-LocalPath $path) -or [IO.FileInfo]::new($path).Length -gt $limit) { throw "Missing or oversized $path" }
    return ,([IO.File]::ReadAllBytes($path))
}

function Write-New([string]$path,[byte[]]$bytes) {
    if (Test-LocalPath $path) { throw 'Staging conflict' }
    $out=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $out.Write($bytes,0,$bytes.Length); $out.Flush($true) } finally { $out.Dispose() }
}

function Read-Counter {
    $n=$utf8.GetString((Read-Small $counter 32)).TrimStart([char]0xfeff).Trim()
    if ($n -cnotmatch '\A(?:0|[1-9][0-9]{0,9})\z' -or [long]$n -gt 2147483647) { throw 'Invalid TBClient revision marker' }
    return [int]$n
}

function Assert-Fields($value,[string[]]$expected) {
    if ($value -isnot [pscustomobject]) { throw 'Expected JSON object' }
    $names=@($value.PSObject.Properties.Name)
    if ($names.Count -ne $expected.Count) { throw 'Unexpected manifest fields' }
    foreach ($field in $expected) {
        if ($names -cnotcontains $field) { throw "Missing field $field" }
    }
}
function Test-Number($n) { return ($n -is [int] -or $n -is [long]) }

function Assert-KeyCount([string]$json,[int]$expected) {
    # ConvertFrom-Json can silently collapse duplicate properties. Count keys,
    # skipping quoted values (including embedded escapes) as whole tokens.
    $count=0
    foreach ($token in [regex]::Matches($json,'"(?>[^"\\]+|\\.)*"\s*(:)?')) {
        if ($token.Groups[1].Success) { $count++ }
    }
    if ($count -ne $expected) { throw 'Unexpected or duplicate JSON keys' }
}

function Read-Pack([byte[]]$bytes) {
    if (!$bytes.Length -or $bytes.Length -gt 131072) { throw 'Invalid manifest length' }
    $json=$utf8.GetString($bytes)
    if (!$json.Trim().StartsWith('{')) { throw 'Invalid release envelope' }
    Assert-KeyCount $json 2
    $envData=ConvertFrom-Json -InputObject $json
    Assert-Fields $envData @('payload','signature')
    if ($envData.payload -isnot [string] -or $envData.signature -isnot [string]) { throw 'Invalid envelope' }
    $payload=[Convert]::FromBase64String($envData.payload)
    $sig=[Convert]::FromBase64String($envData.signature)
    if ($sig.Length -ne 384 -or !$payload.Length -or
        [Convert]::ToBase64String($sig) -cne $envData.signature -or
        [Convert]::ToBase64String($payload) -cne $envData.payload -or
        !$rsa.VerifyData($payload,'SHA256',$sig)) { throw 'Release signature invalid' }
    $json=$utf8.GetString($payload)
    if (!$json.Trim().StartsWith('{')) { throw 'Invalid signed payload' }
    $pack=ConvertFrom-Json -InputObject $json
    Assert-Fields $pack @('channel','revision','notes','files')
    if ($pack.channel -isnot [string] -or $pack.channel -cne 'TBClient-Windows-v1' -or
        !(Test-Number $pack.revision) -or $pack.revision -lt 1 -or $pack.revision -gt 2147483647 -or
        $pack.notes -isnot [string] -or $pack.notes -match '\p{Cc}' -or [Text.Encoding]::UTF32.GetByteCount($pack.notes) -gt 960 -or
        $pack.files -isnot [array] -or $pack.files.Count -lt 1 -or $pack.files.Count -gt 256) { throw 'Invalid release fields' }
    Assert-KeyCount $json (4+3*$pack.files.Count)
    $names=@{}
    $dirs=@{}
    $sizes=@{}
    $total=0L
    foreach ($f in $pack.files) {
        Assert-Fields $f @('path','size','sha256')
        if ($f.path -isnot [string] -or $f.sha256 -isnot [string] -or $f.sha256 -cnotmatch '\A[a-f0-9]{64}\z' -or
            !(Test-Number $f.size) -or $f.size -lt 1 -or $f.size -gt 33554432) { throw 'Invalid pack file' }
        [void](Resolve-Target $f.path)
        if ($names.ContainsKey($f.path) -or $dirs.ContainsKey($f.path)) { throw 'Conflicting destination' }
        $names[$f.path]=$true
        $dir=$f.path
        while ($dir.Contains('/')) {
            $dir=$dir.Substring(0,$dir.LastIndexOf('/'))
            if ($names.ContainsKey($dir)) { throw 'File used as directory' }
            $dirs[$dir]=$true
        }
        if ($sizes.ContainsKey($f.sha256) -and $sizes[$f.sha256] -ne $f.size) { throw 'Inconsistent blob length' }
        $sizes[$f.sha256]=$f.size
        $total+=$f.size
    }
    if ($total -gt 134217728 -or !$names.ContainsKey('cstrike/cl_dlls/GameUI.dll')) { throw 'Oversized or incomplete pack' }
    return $pack
}

# Nothing outside this reserved directory is removed during cleanup.
function Clear-Stage {
    if (!(Test-LocalPath $work -Folder)) { return }
    if (Test-LocalPath $pending) { throw 'Recovery pending' }
    foreach ($path in [IO.Directory]::GetFileSystemEntries($work)) {
        if ([IO.Path]::GetFileName($path) -cnotmatch '\A(?:(?:new|old|undo)-[0-9]{1,3}|prepare|counter|prior)\z') {
            throw 'Unknown item in .tbpack-work'
        }
        if (Test-LocalPath $path) { [IO.File]::Delete($path) }
    }
    [IO.Directory]::Delete($work)
}

# File.Replace keeps the actual previous version in old-N. The counter is
# moved last and acts as the commit point. A rollback is itself restartable.
function Restore-Stage {
    if (!(Test-LocalPath $pending)) { return }
    Write-Host 'Checking interrupted TBClient update...'
    $bytes=[Security.Cryptography.ProtectedData]::Unprotect((Read-Small $pending 524288),$entropy,'CurrentUser')
    $record=ConvertFrom-Json -InputObject $utf8.GetString($bytes)
    Assert-Fields $record @('from','envelope','old')
    $pack=Read-Pack ([Convert]::FromBase64String($record.envelope))
    if (!(Test-Number $record.from) -or $record.from -lt 0 -or $record.from -ge $pack.revision -or
        $record.old -isnot [array] -or $record.old.Count -ne $pack.files.Count) { throw 'Invalid recovery metadata' }
    if (!(Test-LocalPath $counter) -and (Test-LocalPath "$work\prior")) {
        [IO.File]::Move("$work\prior",$counter)
    }
    $rev=Read-Counter
    if ($rev -ne $record.from -and $rev -ne $pack.revision) { throw 'Inconsistent installation revision' }
    for ($i=$pack.files.Count-1; $i -ge 0; $i--) {
        $f=$pack.files[$i]
        $path=Resolve-Target $f.path
        $had=$record.old[$i]
        if ($had -isnot [string] -or $had -cnotmatch '\A(?:-|[a-f0-9]{64})\z') { throw 'Invalid recovery digest' }
        $live=Get-Digest $path
        if ($rev -eq $pack.revision) {
            if ($live -cne $f.sha256) { throw "Committed file changed: $path" }
            continue
        }
        if ($live -ceq $had) { continue }
        if ($live -ne '-' -and $live -cne $f.sha256) { throw "External change detected: $path" }
        if ($had -eq '-') {
            [IO.File]::Delete($path)
        } else {
            $backup="$work\old-$i"
            if ((Get-Digest $backup) -cne $had) { throw "Backup missing or damaged: $path" }
            if ($live -eq '-') {
                [IO.File]::Move($backup,$path)
            } else {
                $discard="$work\undo-$i"
                if (Test-LocalPath $discard) { throw 'Rollback staging conflict' }
                [IO.File]::Replace($backup,$path,$discard)
            }
        }
        if ((Get-Digest $path) -cne $had) { throw "Could not restore $path" }
    }
    [IO.File]::Delete($pending)
    Write-Host "Recovery complete. Revision $rev."
}

function Show-UpdateUI {
    if (![Environment]::UserInteractive) { return }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $form=[Windows.Forms.Form]::new()
        $form.Text='TBClient | TOP-BOOST.NET'
        $form.FormBorderStyle='FixedDialog'
        $form.ControlBox=$false
        $form.StartPosition='CenterScreen'
        $form.ClientSize=[Drawing.Size]::new(494,170)
        $form.BackColor=[Drawing.Color]::FromArgb(17,22,31)
        $form.ForeColor=[Drawing.Color]::White
        $form.Font=[Drawing.Font]::new('Segoe UI',10)
        $title=[Windows.Forms.Label]::new()
        $title.ForeColor=[Drawing.Color]::FromArgb(255,142,43)
        $title.Font=[Drawing.Font]::new('Segoe UI',13,[Drawing.FontStyle]::Bold)
        $title.SetBounds(19,16,450,31)
        $title.Text='TBCLIENT   /   ' + [regex]::Unescape('\u041e\u0411\u041d\u041e\u0412\u041b\u0415\u041d\u0418\u0415')
        $label=[Windows.Forms.Label]::new()
        $label.SetBounds(19,54,450,23)
        $label.AutoEllipsis=$true
        $label.UseMnemonic=$false
        $track=[Windows.Forms.Panel]::new()
        $track.SetBounds(22,85,448,7)
        $track.BackColor=[Drawing.Color]::FromArgb(53,61,74)
        $bar=[Windows.Forms.Panel]::new()
        $bar.SetBounds(0,0,0,7)
        $bar.BackColor=$title.ForeColor
        $track.Controls.Add($bar)
        $percent=[Windows.Forms.Label]::new()
        $percent.SetBounds(19,115,260,29)
        $stop=[Windows.Forms.Button]::new()
        $stop.SetBounds(327,107,143,41)
        $stop.FlatStyle='Flat'
        $stop.Text=[regex]::Unescape('\u041e\u0442\u043c\u0435\u043d\u0430')
        $stop.Add_Click({$script:cancelled=$true})
        $form.Controls.AddRange([Windows.Forms.Control[]]@($title,$label,$track,$percent,$stop))
        $script:ui=@{form=$form;label=$label;bar=$bar;percent=$percent;stop=$stop}
        $form.Show()
    } catch {
        if ($null -ne $script:ui) { $script:ui.form.Dispose() }
        $script:ui=$null
    }
}
function Show-Transfer([string]$message,[long]$done,[long]$total) {
    if ($null -ne $ui) {
        $ui.label.Text=$message
        $ui.bar.Width=[int](448*$done/$total)
        $ui.percent.Text=('{0:N1} / {1:N1} MB    {2:P0}' -f ($done/1MB),($total/1MB),($done/$total))
        [Windows.Forms.Application]::DoEvents()
    }
    if ($script:cancelled) { throw 'Download cancelled' }
}

# Receive only from the hard-coded HTTPS origin. No redirected blob downloads.
function Receive-Data([string]$url,[int]$limit,[string]$dest='',[string]$label='',[long]$offset=0,[long]$total=1) {
    $request=[Net.HttpWebRequest]::Create($url)
    $request.AllowAutoRedirect=$false
    $request.Timeout=6000
    $request.ReadWriteTimeout=8000
    $request.CachePolicy=[Net.Cache.RequestCachePolicy]::new([Net.Cache.RequestCacheLevel]::NoCacheNoStore)
    $response=$request.GetResponse()
    try {
        if ([int]$response.StatusCode -ne 200 -or $response.ContentLength -gt $limit -or
            ($dest -and $response.ContentLength -ge 0 -and $response.ContentLength -ne $limit)) { throw 'Unexpected HTTP status or length' }
        $stream=$response.GetResponseStream()
        if ($dest) {
            if (Test-LocalPath $dest) { throw 'Duplicate staged file' }
            $out=[IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            $timeout=180
        } else {
            $out=[IO.MemoryStream]::new()
            $timeout=12
        }
        try {
            $watch=[Diagnostics.Stopwatch]::StartNew()
            $buffer=New-Object byte[] 65536
            $tick=0
            while (($n=$stream.Read($buffer,0,$buffer.Length)) -gt 0) {
                if ($out.Length+$n -gt $limit -or $watch.Elapsed.TotalSeconds -gt $timeout) { throw 'Transfer limit exceeded' }
                $out.Write($buffer,0,$n)
                if ($dest -and $watch.ElapsedMilliseconds -ge $tick) {
                    Show-Transfer $label ($offset+$out.Length) $total
                    $tick=$watch.ElapsedMilliseconds+65
                }
            }
            if (!$dest) { return ,($out.ToArray()) }
            if ($out.Length -ne $limit) { throw 'Partial download' }
            $out.Flush($true)
        } finally { $out.Dispose() }
    } finally { $response.Dispose() }
}

function Invoke-Install($pack,[byte[]]$envelope,[int]$current) {
    $old=@()
    $changed=@()
    $downloaded=@{}
    $total=0L
    for ($i=0; $i -lt $pack.files.Count; $i++) {
        $f=$pack.files[$i]
        $digest=Get-Digest (Resolve-Target $f.path)
        $old+=$digest
        if ($digest -cne $f.sha256) {
            $changed+=$i
            $total+=$f.size
        }
    }
    if (Test-LocalPath $work -Folder) { throw 'Another update in progress' }
    [void][IO.Directory]::CreateDirectory($work)
    Write-Host "TBClient revision $($pack.revision). Changed files: $($changed.Count)."
    if ($changed.Count) { Show-UpdateUI }
    $done=0L
    $number=0
    foreach ($i in $changed) {
        $number++
        $f=$pack.files[$i]
        $dest="$work\new-$i"
        $label="$number/$($changed.Count)  $($f.path)"
        Write-Host $label
        Show-Transfer $label $done $total
        if ($downloaded.ContainsKey($f.sha256)) {
            if (Test-LocalPath $dest) { throw 'Staging conflict' }
            [IO.File]::Copy($downloaded[$f.sha256],$dest,$false)
        } else {
            Receive-Data "$feed/files/$($f.sha256).bin" $f.size $dest $label $done $total
            $downloaded[$f.sha256]=$dest
        }
        if ((Get-Digest $dest) -cne $f.sha256 -or [IO.FileInfo]::new($dest).Length -ne $f.size) {
            throw "Invalid file: $($f.path)"
        }
        $done+=$f.size
        Show-Transfer $label $done $total
    }
    if ($null -ne $ui) {
        $ui.stop.Enabled=$false
        Show-Transfer ([regex]::Unescape('\u0423\u0441\u0442\u0430\u043d\u043e\u0432\u043a\u0430...')) $done $total
    }
    # A publisher probe runs in its own newly created folder, never in a running installation.
    $probe=$CheckOnly -and [IO.Path]::GetDirectoryName($root) -eq $env:LOCALAPPDATA -and
           [IO.Path]::GetFileName($root) -cmatch '\ATBClient-Probe-[a-f0-9]{32}\z' -and
           !(Test-LocalPath "$root\cstrike.exe")
    if ((Read-Counter) -ne $current -or (!$probe -and (Get-Process cstrike -ErrorAction SilentlyContinue))) {
        throw 'Game or update state changed during download'
    }

    # Persist the verified manifest and prior hashes before changing any game file.
    # The journal is scoped to this folder and Windows account. It contains no
    # independently supplied paths, commands or alternate trust roots.
    $record=@{from=$current;envelope=[Convert]::ToBase64String($envelope);old=$old}
    $json=ConvertTo-Json -InputObject $record -Depth 4 -Compress
    $protected=[Security.Cryptography.ProtectedData]::Protect($utf8.GetBytes($json),$entropy,'CurrentUser')
    Write-New "$work\counter" ($utf8.GetBytes([string]$pack.revision))
    Write-New "$work\prepare" $protected
    [IO.File]::Move("$work\prepare",$pending)
    foreach ($i in $changed) {
        $f=$pack.files[$i]
        $path=Resolve-Target $f.path
        $stage="$work\new-$i"
        if ((Get-Digest $path) -cne $old[$i] -or (Get-Digest $stage) -cne $f.sha256) {
            throw 'File changed during download'
        }
        if ($old[$i] -eq '-') {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
            if (Test-LocalPath $path) { throw 'New file already exists' }
            [IO.File]::Move($stage,$path)
        } else {
            $backup="$work\old-$i"
            if (Test-LocalPath $backup) { throw 'Backup conflict' }
            [IO.File]::Replace($stage,$path,$backup)
        }
    }
    foreach ($f in $pack.files) {
        $path=Resolve-Target $f.path
        if ((Get-Digest $path) -cne $f.sha256 -or [IO.FileInfo]::new($path).Length -ne $f.size) {
            throw "Verification failed: $($f.path)"
        }
    }
    if ((Read-Counter) -ne $current -or (Test-LocalPath "$work\prior")) { throw 'Revision conflict' }
    [IO.File]::Replace("$work\counter",$counter,"$work\prior")
    [IO.File]::Delete($pending)
    Write-Host "TBClient updated to revision $($pack.revision)."
}

# Recovery and local trust errors must stop the launcher, even in offline mode.
if (!(Test-LocalPath $root -Folder)) { throw 'Missing game folder' }
$xml=$utf8.GetString((Read-Small $pin 16384)).TrimStart([char]0xfeff).Trim()
if ($xml -cnotmatch '\A<RSAKeyValue><Modulus>[a-zA-Z0-9+/]{512}</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\z') {
    throw 'Invalid TBClient public key'
}
$csp=[Security.Cryptography.CspParameters]::new(24)
$csp.Flags=[Security.Cryptography.CspProviderFlags]::CreateEphemeralKey
$rsa=[Security.Cryptography.RSACryptoServiceProvider]::new($csp)
try {
    $rsa.PersistKeyInCsp=$false
    $rsa.FromXmlString($xml)
    if (!$rsa.PublicOnly -or $rsa.KeySize -ne 3072) { throw 'Invalid TBClient public key' }
    Restore-Stage
    $current=Read-Counter
    try {
        Clear-Stage
        $envelope=Receive-Data "$feed/release.json" 131072
        $pack=Read-Pack $envelope
        if ($pack.revision -lt $current) { throw 'Older release refused' }
        if ($pack.revision -eq $current) {
            Write-Host "TBClient is at revision $current."
            return
        }
        Invoke-Install $pack $envelope $current
    } catch {
        $reason=$_.Exception.Message
        Restore-Stage
        if ($CheckOnly) { throw }
        Write-Warning "TBClient update skipped. $reason"
    } finally {
        if ($null -ne $ui) { $ui.form.Dispose() }
        try {
            if (!(Test-LocalPath $pending)) { Clear-Stage }
        } catch { Write-Warning "Update cleanup skipped. $($_.Exception.Message)" }
    }
} finally { $rsa.Dispose() }

