#requires -Version 5.1
# TBClient 2.4.0 native menu publisher. Use the existing Windows publisher account.
[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(Mandatory=$true,ParameterSetName='Build')]
    [ValidateRange(1,2147483647)][int]$Revision,
    [Parameter(Mandatory=$true,ParameterSetName='Build')]
    [ValidateNotNullOrEmpty()][string]$Source,
    [Parameter(ParameterSetName='Build')][AllowEmptyString()][string]$Notes='',
    [Parameter(Mandatory=$true,ParameterSetName='Key')][switch]$InitOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT' -or $env:LOCALAPPDATA -notmatch '\A[A-Za-z]:\\[^:]+\z') {
    throw 'Run from the publisher account on Windows with a local profile.'
}
Add-Type -AssemblyName System.Security
$utf8=[Text.UTF8Encoding]::new($false,$true)
$publisher=Join-Path $env:LOCALAPPDATA 'TBClientPublisher'
$privateFile=Join-Path $publisher 'private.dpapi'
$publicFile=Join-Path $publisher 'tb-public.xml'
$required='cstrike/resource/GameMenu.res'
$packs=Join-Path $publisher 'menu-240'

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
if (!$InitOnly) {
    [void]$utf8.GetByteCount($Notes)
    if ([Text.Encoding]::UTF32.GetByteCount($Notes) -gt 960 -or $Notes -match '[\x00-\x1F\x7F-\x9F]') {
        throw 'Notes must be one line, up to 240 Unicode characters.'
    }
    $src=Get-Item -Force -LiteralPath $Source
    if ($src -isnot [IO.FileInfo] -or !$src.Name.Equals('GameMenu.res',[StringComparison]::Ordinal)) {
        throw 'Source must be the file GameMenu.res.'
    }
    Assert-Folder $src.Directory
    Assert-Plain $src
    $storePath=[IO.Path]::GetFullPath($publisher).TrimEnd([char]92)+'\'
    if ($src.FullName.StartsWith($storePath,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Source must be separate from the publisher directory.'
    }
    $reader=$src.Open([IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        $len=$reader.Length
        if ($len -lt 1 -or $len -gt 65536) { throw 'GameMenu.res must be 1..65536 bytes.' }
        $bytes=[byte[]]::new([int]$len)
        $pos=0
        while ($pos -lt $len) {
            $n=$reader.Read($bytes,$pos,$bytes.Length-$pos)
            if ($n -le 0) { throw 'Short read of GameMenu.res.' }
            $pos+=$n
        }
    } finally { $reader.Dispose() }

    $menu=$utf8.GetString($bytes)
    if ($menu -cmatch '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]' -or
        $menu -cnotmatch '\A\uFEFF?\s*"GameMenu"\s*\{' -or $menu -cnotmatch '\}\s*\z' -or
        $menu -cnotmatch '"command"\s+"ConnectToRandomServer"' -or
        $menu -cnotmatch '"command"\s+"OpenServerBrowser"') {
        throw 'Expected the native TBClient GameMenu.res with quick play and server browser.'
    }
    $digest=Get-Sha256 $bytes
    $dest=Join-Path $packs "pack-$Revision"
}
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
    # The 2.4.0 branch never creates or replaces the publisher's key pair.
    Assert-Plain ([IO.FileInfo]::new($privateFile))
    Assert-Plain ([IO.FileInfo]::new($publicFile))
    $blob=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($privateFile),$null,'CurrentUser')
    $rsa.ImportCspBlob($blob)
    [Array]::Clear($blob,0,$blob.Length)
    $blob=$null
    if ($rsa.PublicOnly -or $rsa.KeySize -ne 3072) { throw 'A 3072-bit RSA private key is required.' }
    $pub=$utf8.GetBytes($rsa.ToXmlString($false))
    $fingerprint=Get-Sha256 $pub
    if ((Get-Sha256 ([IO.File]::ReadAllBytes($publicFile))) -cne $fingerprint) {
        throw 'Existing public key bytes differ. Check your Windows profile and key backup.'
    }
    Write-Host "Public key: $publicFile"
    Write-Host "Public XML SHA256: $fingerprint"
    if ($InitOnly) { return }

    [void][IO.Directory]::CreateDirectory($packs)
    Assert-Folder ([IO.DirectoryInfo]::new($packs))
    if (Test-Path -LiteralPath $dest) { throw 'Pack already exists. Choose a fresh revision.' }
    $staging=Join-Path $packs ('.building-'+[guid]::NewGuid().ToString('N'))
    $filesDir=Join-Path $staging 'files'
    if (Test-Path -LiteralPath $staging) { throw 'Staging directory collision.' }
    [void][IO.Directory]::CreateDirectory($filesDir)
    Assert-Folder ([IO.DirectoryInfo]::new($filesDir))
    Write-New (Join-Path $filesDir "$digest.bin") $bytes
    $manifest=[ordered]@{
        channel='TBClient-Menu-240-v1'
        revision=$Revision
        notes=$Notes
        files=@([ordered]@{path=$required;size=$len;sha256=$digest})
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
    Write-Host "Revision $Revision. 1 file, $len bytes. GameMenu.res SHA256 $digest"
} finally {
    if ($null -ne $blob) { [Array]::Clear($blob,0,$blob.Length) }
    if ($null -ne $rsa) { $rsa.Dispose() }
    $lock.Dispose()
    if ($staging -and [IO.Directory]::Exists($staging)) { Write-Warning "Incomplete staging directory. Never upload it: $staging" }
}
