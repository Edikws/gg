#requires -Version 5.1
# TBClient publisher. Run on the Windows account that owns private.dpapi.
[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(Mandatory=$true,ParameterSetName='Build')]
    [ValidateRange(1,2147483647)][int]$Revision,
    [Parameter(Mandatory=$true,ParameterSetName='Build')]
    [ValidateNotNullOrEmpty()][string]$Source,
    [Parameter(ParameterSetName='Build')][AllowEmptyString()][string]$Notes='',
    [Parameter(Mandatory=$true,ParameterSetName='Key')][switch]$InitOnly,
    [switch]$Initialize
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT') { throw 'This tool needs Windows DPAPI.' }
Add-Type -AssemblyName System.Security
$utf8=[Text.UTF8Encoding]::new($false,$true)
$publisher=Join-Path $env:LOCALAPPDATA 'TBClientPublisher'
$privateFile=Join-Path $publisher 'private.dpapi'
$publicFile=Join-Path $publisher 'tb-public.xml'
$required='cstrike/cl_dlls/GameUI.dll'
$binaryNames=@('cstrike.exe','FileSystem_Proxy.dll','next_engine_mini.dll','nitro_api2.dll',
               'vgui2.dll','cstrike/cl_dlls/client_mini.dll',$required)
$dirs=@('cstrike','cstrike/cl_dlls','cstrike/resource','cstrike/gfx')
$sourceFiles=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)

function Assert-Plain([IO.FileSystemInfo]$Entry) {
    $Entry.Refresh()
    if (!$Entry.Exists -or ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected an existing non-link path: $($Entry.FullName)"
    }
}
function Assert-Folder([IO.DirectoryInfo]$Dir) {
    while ($null -ne $Dir) { Assert-Plain $Dir; $Dir=$Dir.Parent }
}
function Get-Sha256([byte[]]$Data) {
    $algo=[Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($algo.ComputeHash($Data)).Replace('-','').ToLowerInvariant() }
    finally { $algo.Dispose() }
}
function Write-New([string]$Target,[byte[]]$Data) {
    $f=[IO.File]::Open($Target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $f.Write($Data,0,$Data.Length); $f.Flush($true) }
    finally { $f.Dispose() }
}
function Find-PackFiles([IO.DirectoryInfo]$Dir,[string]$Prefix) {
    Assert-Plain $Dir
    foreach ($item in $Dir.EnumerateFileSystemInfos()) {
        Assert-Plain $item
        $part=$item.Name
        $name=$Prefix+$part
        if ($name.Length -gt 150 -or $part -cnotmatch '\A[A-Za-z0-9_-][A-Za-z0-9_.-]{0,62}\z' -or
            $part.EndsWith('.') -or $part.Contains('..') -or
            $part -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)' -or
            $part -match '(^|[_.-])(admin|private|credentials?|secret[s]?|api[-_]?key|token|passwords?|profile|config|autoexec|users?|players?)([_.-]|$)') {
            throw "Unsafe path: $name"
        }
        $resource=$name -cmatch '\Acstrike/(resource|gfx)/tbclient(?:/|\z)'
        if ($item -is [IO.DirectoryInfo]) {
            if (!$resource -and $dirs -cnotcontains $name) { throw "Unexpected folder: $name" }
            Find-PackFiles $item ($name+'/')
            continue
        }
        if ($binaryNames -cnotcontains $name -and
            !($resource -and $name -cmatch '\.(tga|bmp|png|jpg|jpeg|res|txt|wav)\z')) {
            throw "File outside the release allowlist: $name"
        }
        if ($sourceFiles.Count -ge 256) { throw 'More than 256 files' }
        if ($sourceFiles.ContainsKey($name)) { throw "Duplicate path: $name" }
        $sourceFiles.Add($name,$item.FullName)
    }
}
function Assert-Pe32([byte[]]$Data,[string]$Name) {
    $bad="Invalid x86 PE32 module: $Name"
    if ($Data.Length -lt 256 -or [BitConverter]::ToUInt16($Data,0) -ne 0x5A4D) { throw $bad }
    $pe=[BitConverter]::ToInt32($Data,60)
    if ($pe -lt 64 -or $pe -gt $Data.Length-120 -or
        [BitConverter]::ToUInt32($Data,$pe) -ne 0x4550 -or
        [BitConverter]::ToUInt16($Data,$pe+4) -ne 0x14c -or
        [BitConverter]::ToUInt16($Data,$pe+24) -ne 0x10b) { throw $bad }
    $count=[BitConverter]::ToUInt16($Data,$pe+6)
    $opt=[BitConverter]::ToUInt16($Data,$pe+20)
    $flags=[BitConverter]::ToUInt16($Data,$pe+22)
    $hdr=[BitConverter]::ToUInt32($Data,$pe+84)
    if ($count -lt 1 -or $count -gt 96 -or $opt -lt 96 -or
        $pe+24+$opt+40*$count -gt $hdr -or $hdr -gt $Data.Length -or
        ($flags -band 2) -eq 0 -or ([bool]($flags -band 0x2000) -ne $Name.EndsWith('.dll'))) { throw $bad }
    for ($i=0;$i -lt $count;$i++) {
        $s=$pe+24+$opt+40*$i
        $size=[int64][BitConverter]::ToUInt32($Data,$s+16)
        $offset=[int64][BitConverter]::ToUInt32($Data,$s+20)
        if ($size -gt 0 -and ($offset -lt $hdr -or $offset+$size -gt $Data.Length)) { throw $bad }
    }
}

if (!$InitOnly) {
    [void]$utf8.GetByteCount($Notes)
    if ([Text.Encoding]::UTF32.GetByteCount($Notes) -gt 960 -or $Notes -match '[\x00-\x1F\x7F-\x9F]') {
        throw 'Notes must be one line, up to 240 Unicode characters.'
    }
    $src=Get-Item -Force -LiteralPath $Source
    if ($src -isnot [IO.DirectoryInfo]) { throw 'Source must be a folder of curated files.' }
    Assert-Folder $src
    $srcPath=$src.FullName.TrimEnd([char]92)+'\'
    $storePath=[IO.Path]::GetFullPath($publisher).TrimEnd([char]92)+'\'
    if ($srcPath.StartsWith($storePath,[StringComparison]::OrdinalIgnoreCase) -or
        $storePath.StartsWith($srcPath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Source must be separate from the publisher directory.'
    }
    Find-PackFiles $src ''
    if (!$sourceFiles.ContainsKey($required)) { throw "Required file missing: $required" }
    $dest=Join-Path $publisher "pack-$Revision"
    if (Test-Path -LiteralPath $dest) { throw 'Pack already exists. Choose a fresh revision.' }
}
Assert-Folder ([IO.DirectoryInfo]::new($env:LOCALAPPDATA))
[void][IO.Directory]::CreateDirectory($publisher)
Assert-Folder ([IO.DirectoryInfo]::new($publisher))
$lockFile=Join-Path $publisher 'publisher.lock'
if (Test-Path -LiteralPath $lockFile) { Assert-Plain ([IO.FileInfo]::new($lockFile)) }
$lock=[IO.File]::Open($lockFile,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
$rsa=$null
$blob=$null
$staging=$null
try {
    $csp=[Security.Cryptography.CspParameters]::new(24)
    $csp.Flags=[Security.Cryptography.CspProviderFlags]::CreateEphemeralKey
    $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(3072,$csp)
    $rsa.PersistKeyInCsp=$false
    if (Test-Path -LiteralPath $privateFile) {
        Assert-Plain ([IO.FileInfo]::new($privateFile))
        $blob=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($privateFile),$null,'CurrentUser')
        $rsa.ImportCspBlob($blob)
    } else {
        if (!$Initialize) { throw 'No signing key. For the first release use -InitOnly -Initialize.' }
        if (Test-Path -LiteralPath $publicFile) { throw 'Public key exists. Restore its private key before publishing.' }
        $blob=$rsa.ExportCspBlob($true)
        Write-New $privateFile ([Security.Cryptography.ProtectedData]::Protect($blob,$null,'CurrentUser'))
    }
    [Array]::Clear($blob,0,$blob.Length)
    $blob=$null
    if ($rsa.PublicOnly -or $rsa.KeySize -ne 3072) { throw 'A 3072-bit RSA private key is required.' }
    $pub=$utf8.GetBytes($rsa.ToXmlString($false))
    $fingerprint=Get-Sha256 $pub
    if (Test-Path -LiteralPath $publicFile) {
        Assert-Plain ([IO.FileInfo]::new($publicFile))
        if ((Get-Sha256 ([IO.File]::ReadAllBytes($publicFile))) -cne $fingerprint) {
            throw 'Existing public key bytes differ. Check your Windows profile and key backup.'
        }
    } else {
        Write-New $publicFile $pub
    }
    Write-Host "Public key: $publicFile"
    Write-Host "Public XML SHA256: $fingerprint"
    if ($InitOnly) { return }

    $names=[string[]]@($sourceFiles.Keys)
    [Array]::Sort($names,[StringComparer]::Ordinal)
    $items=[Collections.Generic.List[object]]::new()
    $total=0L
    $staging=Join-Path $publisher ('.building-'+[guid]::NewGuid().ToString('N'))
    $filesDir=Join-Path $staging 'files'
    [void][IO.Directory]::CreateDirectory($filesDir)
    $written=@{}
    foreach ($name in $names) {
        $info=[IO.FileInfo]::new($sourceFiles[$name])
        Assert-Folder $info.Directory
        Assert-Plain $info
        $reader=$info.Open([IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try {
            $len=$reader.Length
            $total+=$len
            if ($len -lt 1 -or $len -gt 32MB -or $total -gt 128MB) { throw "File or package size out of bounds: $name" }
            $bytes=[byte[]]::new([int]$len)
            $pos=0
            while ($pos -lt $len) {
                $n=$reader.Read($bytes,$pos,$bytes.Length-$pos)
                if ($n -le 0) { throw "Short read: $name" }
                $pos+=$n
            }
        } finally { $reader.Dispose() }
        if ($binaryNames -ccontains $name) { Assert-Pe32 $bytes $name }
        $digest=Get-Sha256 $bytes
        if (!$written.ContainsKey($digest)) {
            Write-New (Join-Path $filesDir "$digest.bin") $bytes
            $written[$digest]=$true
        }
        $items.Add([ordered]@{path=$name;size=$len;sha256=$digest})
    }
    $manifest=[ordered]@{
        channel='TBClient-Windows-v1'
        revision=$Revision
        notes=$Notes
        files=$items.ToArray()
    }
    $payload=$utf8.GetBytes((ConvertTo-Json -InputObject $manifest -Depth 6 -Compress))
    $signature=$rsa.SignData($payload,'SHA256')
    if (!$rsa.VerifyData($payload,'SHA256',$signature)) { throw 'Signature self-test failed' }
    $envelope=[ordered]@{
        payload=[Convert]::ToBase64String($payload)
        signature=[Convert]::ToBase64String($signature)
    }
    $json=$utf8.GetBytes((ConvertTo-Json -InputObject $envelope -Compress))
    if ($json.Length -gt 128KB) { throw 'Release manifest exceeds 128 KiB.' }
    Write-New (Join-Path $staging 'release.json') $json
    [IO.Directory]::Move($staging,$dest)
    $staging=$null
    Write-Host "Ready: $dest"
    Write-Host "Revision $Revision. $($items.Count) files, $total bytes, $($written.Count) unique blobs."
} finally {
    if ($null -ne $blob) { [Array]::Clear($blob,0,$blob.Length) }
    if ($null -ne $rsa) { $rsa.Dispose() }
    $lock.Dispose()
    if ($staging -and [IO.Directory]::Exists($staging)) { Write-Warning "Incomplete staging directory. Never upload it: $staging" }
}
