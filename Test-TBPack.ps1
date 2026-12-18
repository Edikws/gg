#requires -Version 5.1
# Publisher-side end-to-end check. Downloads into a disposable directory.
# Does not launch any installed game or load any of the downloaded modules.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][ValidateRange(1,2147483647)][int]$Revision)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 2.0
if ($env:OS -ne 'Windows_NT') { throw 'Windows required' }
$publisher=Join-Path $env:LOCALAPPDATA 'TBClientPublisher'
$manifest="$publisher\pack-$Revision\release.json"
$publicXml="$publisher\tb-public.xml"
if (!(Test-Path -LiteralPath $manifest -PathType Leaf)) { throw 'Local signed pack not found' }
if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close cstrike first' }
$guard=[Threading.Mutex]::new($false,'Local\TBClientModernLauncher')
$locked=$false
$folder=Join-Path $env:LOCALAPPDATA ("TBClient-Probe-"+[Guid]::NewGuid().ToString('N'))
try {
    $locked=$guard.WaitOne(0)
    if (!$locked) { throw 'Close the launcher first.' }
    if (Test-Path -LiteralPath $folder) { throw 'Probe directory already exists' }
    $currentDir=[IO.DirectoryInfo]::new($env:LOCALAPPDATA)
    while ($null -ne $currentDir) {
        if (!$currentDir.Exists -or ($currentDir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Use a local directory without links' }
        $currentDir=$currentDir.Parent
    }
    $pin=[IO.File]::ReadAllText($publicXml)
    if ($pin -cnotmatch '\A<RSAKeyValue><Modulus>[a-zA-Z0-9+/]{512}</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\z') { throw 'Invalid public key' }
    $envData=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($manifest))
    $bytes=[Convert]::FromBase64String($envData.payload)
    $csp=[Security.Cryptography.CspParameters]::new(24)
    $csp.Flags=[Security.Cryptography.CspProviderFlags]::CreateEphemeralKey
    $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new($csp)
    try {
        $rsa.PersistKeyInCsp=$false
        $rsa.FromXmlString($pin)
        if (!$rsa.VerifyData($bytes,'SHA256',[Convert]::FromBase64String($envData.signature))) { throw 'Local signature check failed' }
    } finally { $rsa.Dispose() }
    $pack=ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($bytes))
    if ($pack.channel -cne 'TBClient-Windows-v1' -or $pack.revision -ne $Revision) { throw 'Wrong local package' }
    $uiPath='cstrike/cl_dlls/GameUI.dll'
    $uiFile=@($pack.files | Where-Object { $_.path -ceq $uiPath })
    if ($uiFile.Count -ne 1) { throw 'Missing GameUI' }
    Write-Host "Local signature OK. Revision $Revision, $($pack.files.Count) file(s)."
    Write-Host "Probe folder: $folder"
    [void][IO.Directory]::CreateDirectory("$folder\cstrike\cl_dlls")
    [IO.File]::Copy($publicXml,"$folder\tb-public.xml")
    [IO.File]::WriteAllText("$folder\tb-pack-revision.txt",'0')
    # Existing placeholder exercises File.Replace even when the real client is up to date.
    [IO.File]::WriteAllText("$folder\cstrike\cl_dlls\GameUI.dll",'probe only')
    & "$PSScriptRoot\Update-TBPack.ps1" -Game $folder -CheckOnly
    $rev=[IO.File]::ReadAllText("$folder\tb-pack-revision.txt")
    if ($rev -cne [string]$Revision) { throw "Expected $Revision. Server delivered $rev." }
    foreach ($f in $pack.files) {
        $path=[IO.Path]::GetFullPath((Join-Path $folder $f.path))
        if (!$path.StartsWith($folder+'\',[StringComparison]::OrdinalIgnoreCase) -or $f.path.Contains(':') -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $f.sha256) { throw 'Downloaded release differs from local signed package' }
    }
    & "$PSScriptRoot\Update-TBPack.ps1" -Game $folder -CheckOnly
    if ((Test-Path -LiteralPath "$folder\.tbpack-work") -or [IO.File]::ReadAllText("$folder\tb-pack-revision.txt") -cne $rev) { throw 'Unexpected changes at second launch' }
    Write-Host "[OK] HTTPS, signature, all hashes, replacement and second check. Revision $rev."
    [IO.Directory]::Delete($folder,$true)
} finally {
    if ($locked) { $guard.ReleaseMutex() }
    $guard.Dispose()
}
