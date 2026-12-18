#requires -Version 5.1
# Exercise the compiled GUI executable against the same public feed as players.
# The only files changed are in an isolated per-run folder. No gameplay / consent / stats.
[CmdletBinding()]
param([ValidateRange(1,2147483647)][int]$Revision=1, [switch]$PathsOnly)
Set-StrictMode -Version 2
$ErrorActionPreference='Stop'
$exe=Join-Path $PSScriptRoot 'out\TBClient.exe'
$base=[Environment]::GetFolderPath('LocalApplicationData')
$key="$base\TBClientPublisher\tb-public.xml"
$json="$base\TBClientPublisher\pack-$Revision\release.json"
$stage="$base\TBLauncher-Test-$([guid]::NewGuid().ToString('N'))"
$marker="$stage\tb-pack-revision.txt"
$target="$stage\cstrike\cl_dlls\GameUI.dll"
$pin="$stage\tb-public.xml"
function Assert-Path([string]$Path) {
    $item=Get-Item -LiteralPath $Path -Force
    while ($null -ne $item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Link: $Path" }
        if ($item -is [IO.DirectoryInfo]) { $item=$item.Parent }
        else { $item=$item.Directory }
    }
}
function Invoke-TestGui {
    $p=Start-Process -FilePath $exe -WorkingDirectory $PSScriptRoot -ArgumentList ('--check --auto-close --game "'+$stage+'"') -PassThru
    try {
        if (!$p.WaitForExit(240000)) { throw 'Launcher still active. Check the launcher window.' }
        return $p.ExitCode
    } finally { $p.Dispose() }
}
function Test-DefaultGame {
    # Exercise only the path resolver. Never start an executable from this fixture.
    $type=[Reflection.Assembly]::Load($bin).GetType('TBClientLauncher.Options',$true)
    $method=$type.GetMethod('DefaultGame',[Reflection.BindingFlags]'NonPublic,Static')
    if (!$method) { throw 'Rebuild TBClient.exe to test DefaultGame.' }
    $desktop="$stage\Desktop"
    $testLocal="$stage\Local"
    $copy="$testLocal\TBClient-Test-010"
    foreach ($d in @("$desktop\Sub","$stage\Other",$copy)) { [void][IO.Directory]::CreateDirectory($d) }
    [IO.File]::Copy($key,"$copy\tb-public.xml")
    function Assert-DefaultGame([string]$launcher,[string]$expected) {
        $actual=$method.Invoke($null,[object[]]@("$launcher\",$desktop,$testLocal))
        if ($actual -cne $expected) { throw "Unexpected game directory: $actual (expected $expected)" }
    }
    Assert-DefaultGame $desktop $desktop
    [void][IO.Directory]::CreateDirectory("$copy\.tbpack-work")
    [IO.File]::WriteAllText("$copy\.tbpack-work\pending",'')
    Assert-DefaultGame $desktop $copy
    [IO.File]::Delete("$copy\.tbpack-work\pending")
    [IO.Directory]::Delete("$copy\.tbpack-work")
    [IO.File]::WriteAllText("$copy\cstrike.exe",'')
    Assert-DefaultGame $desktop $desktop
    [IO.File]::WriteAllText("$copy\tb-pack-revision.txt",'0')
    Assert-DefaultGame $desktop $copy
    foreach ($d in @("$desktop\Sub","$stage\Other")) { Assert-DefaultGame $d $d }
    $outDir="$stage\Other\out"
    [void][IO.Directory]::CreateDirectory($outDir)
    Assert-DefaultGame $outDir $outDir
    [IO.File]::WriteAllText("$stage\Other\Build-TBLauncher.ps1",'')
    Assert-DefaultGame $outDir $copy
    [void][IO.Directory]::CreateDirectory("$outDir\.tbpack-work")
    Assert-DefaultGame $outDir $outDir
    [IO.Directory]::Delete("$outDir\.tbpack-work")
    [IO.Directory]::Delete($outDir)
    [IO.File]::Delete("$stage\Other\Build-TBLauncher.ps1")
    foreach ($name in @('cstrike.exe','cstrike','tb-public.xml','tb-pack-revision.txt','.tbpack-work')) {
        $path="$desktop\$name"
        $folder=$name -in @('cstrike','.tbpack-work')
        if ($folder) { [void][IO.Directory]::CreateDirectory($path) } else { [IO.File]::WriteAllText($path,'') }
        Assert-DefaultGame $desktop $desktop
        if ($folder) { [IO.Directory]::Delete($path) } else { [IO.File]::Delete($path) }
    }
    [IO.File]::Delete("$copy\tb-public.xml")
    Assert-DefaultGame $desktop $desktop
    foreach ($name in @('cstrike.exe','tb-pack-revision.txt')) { [IO.File]::Delete("$copy\$name") }
    foreach ($d in @("$desktop\Sub",$desktop,"$stage\Other",$copy,$testLocal)) { [IO.Directory]::Delete($d) }
    Write-Host '[OK] Desktop, missing files, recovery, other folders and all five local markers.'
}
foreach ($f in @($exe,$key)) { Assert-Path $f }
$bin=[IO.File]::ReadAllBytes($exe)
$pe=[BitConverter]::ToInt32($bin,60)
if ([BitConverter]::ToUInt16($bin,$pe+24+68) -ne 2) { throw 'Not a Windows GUI executable' }
if ([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($key)) -cnotmatch '\A<RSAKeyValue><Modulus>[a-zA-Z0-9+/]{512}</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\z') {
    throw 'Expected a public-only key'
}
if ($PathsOnly) {
    New-Item -Path $stage -ItemType Directory | Out-Null
    Test-DefaultGame
    [IO.Directory]::Delete($stage,$false)
    return
}
Assert-Path $json
$envData=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($json))
$bytes=[Convert]::FromBase64String($envData.payload)
$csp=[Security.Cryptography.CspParameters]::new(24)
$csp.Flags=[Security.Cryptography.CspProviderFlags]::CreateEphemeralKey
$rsa=[Security.Cryptography.RSACryptoServiceProvider]::new($csp)
try {
    $rsa.PersistKeyInCsp=$false
    $rsa.FromXmlString([IO.File]::ReadAllText($key))
    if (!$rsa.VerifyData($bytes,'SHA256',[Convert]::FromBase64String($envData.signature))) { throw 'Bad local signature' }
} finally { $rsa.Dispose() }
$pack=ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($bytes))
if ($pack.channel -cne 'TBClient-Windows-v1' -or $pack.revision -ne $Revision) { throw 'Incorrect local revision' }
Write-Host "[OK] Windows GUI, local signature and revision $Revision."
New-Item -Path $stage -ItemType Directory | Out-Null
Write-Host "Test folder: $stage"
Test-DefaultGame
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
[IO.File]::Copy($key,$pin)
[IO.File]::WriteAllText($marker,'0')
[IO.File]::WriteAllText($target,'placeholder')
foreach ($round in @(1,2)) {
    $code=Invoke-TestGui
    if ($code -ne 0) {
        Write-Host "For the launcher error open: $exe --check --game $stage"
        throw "TBClient.exe exited with code $code"
    }
    if ([IO.File]::ReadAllText($marker) -ne [string]$Revision -or (Test-Path -LiteralPath "$stage\.tbpack-work")) {
        throw 'Revision mismatch or incomplete transaction. Check the published pack.'
    }
    foreach ($file in $pack.files) {
        $path=[IO.Path]::GetFullPath((Join-Path $stage $file.path))
        if (!$path.StartsWith($stage+'\',[StringComparison]::OrdinalIgnoreCase) -or $file.path.Contains(':')) { throw 'Invalid path' }
        Assert-Path $path
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $file.sha256) { throw 'Package hash mismatch' }
    }
    if ($round -eq 1) { $stamp=[IO.File]::GetLastWriteTimeUtc($target); Write-Host '[OK] Download, signature, replacement and hashes.' }
    elseif ($stamp -ne [IO.File]::GetLastWriteTimeUtc($target)) { throw 'Same revision unexpectedly replaced GameUI.dll' }
}
Write-Host '[OK] Second run kept current files.'
[IO.File]::WriteAllText($marker,'invalid')
if ((Invoke-TestGui) -ne 1 -or [IO.File]::ReadAllText($marker) -ne 'invalid') { throw 'Expected invalid revision to block updating' }
Write-Host '[OK] Broken revision was rejected. No game was started.'
Assert-Path $stage
foreach ($file in $pack.files) { [IO.File]::Delete([IO.Path]::GetFullPath((Join-Path $stage $file.path))) }
foreach ($f in @($pin,$marker)) { [IO.File]::Delete($f) }
Get-ChildItem -LiteralPath $stage -Directory -Recurse | Sort-Object { $_.FullName.Length } -Descending | ForEach-Object { [IO.Directory]::Delete($_.FullName,$false) }
[IO.Directory]::Delete($stage,$false)
