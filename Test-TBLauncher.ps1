#requires -Version 5.1
# Test the actual 2.4.0 launcher, using only an isolated per-run folder.
# -PathsOnly, -LocalOnly and -OfflineInstall never contact the server. No game is started.
[CmdletBinding(DefaultParameterSetName='Published')]
param(
    [Parameter(ParameterSetName='Published')]
    [Parameter(ParameterSetName='Local')]
    [Parameter(ParameterSetName='Offline')]
    [ValidateRange(1,2147483647)][int]$Revision=1,
    [Parameter(Mandatory=$true,ParameterSetName='Paths')][switch]$PathsOnly,
    [Parameter(Mandatory=$true,ParameterSetName='Local')][switch]$LocalOnly,
    [Parameter(Mandatory=$true,ParameterSetName='Offline')][switch]$OfflineInstall,
    [Parameter(Mandatory=$true,ParameterSetName='Missing')][switch]$ExpectNoRelease
)
Set-StrictMode -Version 2
$ErrorActionPreference='Stop'
$exe=Join-Path $PSScriptRoot 'out-240\TBClient.exe'
$base=[Environment]::GetFolderPath('LocalApplicationData')
$key="$base\TBClientPublisher\tb-public.xml"
$json="$base\TBClientPublisher\menu-240\pack-$Revision\release.json"
$stage="$base\TBLauncher-Test-240-$([guid]::NewGuid().ToString('N'))"
$channel='TBClient-Menu-240-v1'
$baseFile="$stage\tb-base-240.txt"
$marker="$stage\tb-pack-revision.txt"
$target="$stage\cstrike\resource\GameMenu.res"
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
    $type=$launcherAssembly.GetType('TBClientLauncher.Options',$true)
    $method=$type.GetMethod('DefaultGame',[Reflection.BindingFlags]'NonPublic,Static')
    if (!$method) { throw 'Rebuild TBClient.exe to test DefaultGame.' }
    $desktop="$stage\Desktop"
    $testLocal="$stage\Local"
    $copy="$testLocal\TBClient-Test-240"
    foreach ($d in @("$desktop\Sub","$stage\Other",$copy)) { [void][IO.Directory]::CreateDirectory($d) }
    [IO.File]::Copy($key,"$copy\tb-public.xml")
    function Assert-DefaultGame([string]$launcher,[string]$expected) {
        $actual=$method.Invoke($null,[object[]]@("$launcher\",$desktop,$testLocal))
        if ($actual -cne $expected) { throw "Unexpected game directory: $actual (expected $expected)" }
    }
    Assert-DefaultGame $desktop $desktop
    [IO.File]::WriteAllText("$copy\tb-base-240.txt",$channel)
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
    $outDir="$stage\Other\out-240"
    [void][IO.Directory]::CreateDirectory($outDir)
    Assert-DefaultGame $outDir $outDir
    [IO.File]::WriteAllText("$stage\Other\Build-TBLauncher.ps1",'')
    Assert-DefaultGame $outDir $copy
    [void][IO.Directory]::CreateDirectory("$outDir\.tbpack-work")
    Assert-DefaultGame $outDir $outDir
    [IO.Directory]::Delete("$outDir\.tbpack-work")
    [IO.Directory]::Delete($outDir)
    [IO.File]::Delete("$stage\Other\Build-TBLauncher.ps1")
    foreach ($name in @('cstrike.exe','cstrike','tb-public.xml','tb-pack-revision.txt','.tbpack-work','tb-base-240.txt')) {
        $path="$desktop\$name"
        $folder=$name -in @('cstrike','.tbpack-work')
        if ($folder) { [void][IO.Directory]::CreateDirectory($path) } else { [IO.File]::WriteAllText($path,'') }
        Assert-DefaultGame $desktop $desktop
        if ($folder) { [IO.Directory]::Delete($path) } else { [IO.File]::Delete($path) }
    }
    [IO.File]::Delete("$copy\tb-base-240.txt")
    Assert-DefaultGame $desktop $desktop
    [IO.File]::Delete("$copy\tb-public.xml")
    Assert-DefaultGame $desktop $desktop
    foreach ($name in @('cstrike.exe','tb-pack-revision.txt')) { [IO.File]::Delete("$copy\$name") }
    foreach ($d in @("$desktop\Sub",$desktop,"$stage\Other",$copy,$testLocal)) { [IO.Directory]::Delete($d) }
    Write-Host '[OK] Desktop, 2.4.0 output, recovery, other folders and local markers.'
}
function New-TestTrust {
    $type=$launcherAssembly.GetType('TBClientLauncher.PackTrust',$true)
    $constructor=$type.GetConstructor([Reflection.BindingFlags]'NonPublic,Instance',$null,[Type[]]@([string]),$null)
    if (!$constructor) { throw 'Missing PackTrust constructor. Rebuild the 2.4.0 launcher.' }
    return $constructor.Invoke([object[]]@($stage))
}
function Assert-RejectedBase {
    try { [void](New-TestTrust) }
    catch {
        if ($_.Exception.GetBaseException() -is [IO.InvalidDataException]) { return }
        throw
    }
    throw 'Launcher accepted an incorrect or missing 2.4.0 marker.'
}
function Invoke-OfflineUpdate([byte[]]$Envelope,[byte[]]$Menu) {
    $params=[object[]]::new(3)
    $params[0]=$stage
    $params[1]=$Envelope
    $params[2]=$Menu
    return $testInstall.Invoke($null,$params)
}
function Assert-RejectedUpdate([byte[]]$Envelope,[byte[]]$Menu) {
    $rejected=$false
    try { [void](Invoke-OfflineUpdate $Envelope $Menu) }
    catch {
        $reason=$_.Exception.GetBaseException()
        if ($reason -isnot [IO.InvalidDataException] -and $reason -isnot [Security.Cryptography.CryptographicException]) { throw }
        $rejected=$true
    }
    if (!$rejected -or [IO.File]::ReadAllText($marker) -ne '0' -or [IO.FileInfo]::new($target).Length -ne 0 -or
        (Test-Path -LiteralPath "$stage\.tbpack-work")) {
        throw 'Corrupt input was accepted or the launcher left changes behind.'
    }
}
function Remove-TestRoot {
    Assert-Path $stage
    foreach ($f in @($pin,$marker,$baseFile)) { [IO.File]::Delete($f) }
    [IO.Directory]::Delete($stage,$false)
}
foreach ($f in @($exe,$key)) { Assert-Path $f }
$bin=[IO.File]::ReadAllBytes($exe)
$launcherAssembly=[Reflection.Assembly]::Load($bin)
$updater=$launcherAssembly.GetType('TBClientLauncher.PackUpdater',$true)
$feed=$updater.GetField('Feed',[Reflection.BindingFlags]'NonPublic,Static').GetRawConstantValue()
if ($feed -cne 'https://gc.top-boost.net/tb/menu-240') { throw 'Rebuild the launcher for the isolated menu feed.' }
$pe=[BitConverter]::ToInt32($bin,60)
if ([BitConverter]::ToUInt16($bin,$pe+24+68) -ne 2) { throw 'Not a Windows GUI executable' }
if ([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($key)) -cnotmatch '\A<RSAKeyValue><Modulus>[a-zA-Z0-9+/]{512}</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\z') {
    throw 'Expected a public-only key'
}
New-Item -Path $stage -ItemType Directory | Out-Null
Write-Host "Test folder: $stage"
Test-DefaultGame
[IO.File]::Copy($key,$pin)
[IO.File]::WriteAllText($marker,'0')
Assert-RejectedBase
[IO.File]::WriteAllText($baseFile,'wrong-channel')
Assert-RejectedBase
[IO.File]::WriteAllText($baseFile,$channel)
$trust=New-TestTrust
$resolve=$trust.GetType().GetMethod('Target',[Reflection.BindingFlags]'NonPublic,Instance')
if ($resolve.Invoke($trust,[object[]]@('cstrike/resource/GameMenu.res')) -cne $target) { throw 'Unexpected menu destination.' }
foreach ($denied in @('cstrike/cl_dlls/GameUI.dll','cstrike.exe','cstrike/resource/../GameMenu.res','cstrike/resource/gamemenu.res')) {
    try { [void]$resolve.Invoke($trust,[object[]]@($denied)) }
    catch {
        if ($_.Exception.GetBaseException() -is [IO.InvalidDataException]) { continue }
        throw
    }
    throw "Forbidden path accepted: $denied"
}
Write-Host '[OK] Menu feed and isolated marker checked. Only GameMenu.res allowed.'
if ($PathsOnly) { Remove-TestRoot; return }
if ($ExpectNoRelease) {
    if ((Invoke-TestGui) -ne 3 -or [IO.File]::ReadAllText($marker) -ne '0' -or
        (Test-Path -LiteralPath "$stage\.tbpack-work") -or (Test-Path -LiteralPath $target)) {
        throw 'Expected only a missing 2.4.0 manifest (HTTP 404). Check the published feed.'
    }
    Remove-TestRoot
    Write-Host '[OK] Missing release returned exit 3 with no local changes.'
    return
}
Assert-Path $json
$read=$trust.GetType().GetMethod('Read',[Reflection.BindingFlags]'NonPublic,Instance')
$arguments=[object[]]::new(1)
$arguments[0]=[IO.File]::ReadAllBytes($json)
[void]$read.Invoke($trust,$arguments)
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
if ($pack.channel -cne $channel -or $pack.revision -ne $Revision -or
    $pack.files.Count -ne 1 -or $pack.files[0].path -cne 'cstrike/resource/GameMenu.res' -or
    $pack.files[0].size -lt 1 -or $pack.files[0].size -gt 65536) {
    throw 'Incorrect local 2.4.0 release'
}
$blob=Join-Path ([IO.Path]::GetDirectoryName($json)) ('files\'+$pack.files[0].sha256+'.bin')
Assert-Path $blob
if ([IO.FileInfo]::new($blob).Length -ne $pack.files[0].size -or
    (Get-FileHash -LiteralPath $blob -Algorithm SHA256).Hash -ne $pack.files[0].sha256) {
    throw 'Incorrect local package hash or size'
}
Write-Host "[OK] Windows GUI, compiled 2.4.0 verifier, local signature, size and hash. Revision $Revision."
if ($LocalOnly) { Remove-TestRoot; return }
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
[IO.File]::WriteAllBytes($target,[byte[]]@())
if ($OfflineInstall) {
    $testInstall=$updater.GetMethod('TestInstall',[Reflection.BindingFlags]'NonPublic,Static')
    if (!$testInstall) { throw 'Rebuild the current launcher first.' }
    $envelope=[IO.File]::ReadAllBytes($json)
    $menu=[IO.File]::ReadAllBytes($blob)
    $badSignature=[Convert]::FromBase64String($envData.signature)
    $badSignature[0]=$badSignature[0] -bxor 1
    $invalid=@{payload=$envData.payload; signature=[Convert]::ToBase64String($badSignature)}
    $badEnvelope=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $invalid -Compress))
    Assert-RejectedUpdate $badEnvelope $menu
    $badMenu=$menu.Clone()
    $badMenu[0]=$badMenu[0] -bxor 1
    Assert-RejectedUpdate $envelope $badMenu
    Write-Host '[OK] Invalid signature and corrupt menu rejected. Original files intact.'
}
foreach ($round in @(1,2)) {
    if ($OfflineInstall) {
        if ((Invoke-OfflineUpdate $envelope $menu) -ne $Revision) { throw 'Incorrect offline revision.' }
    } else {
        $code=Invoke-TestGui
        if ($code -ne 0) {
            Write-Host "For the launcher error open: $exe --check --game $stage"
            throw "TBClient.exe exited with code $code"
        }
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
    if ($round -eq 1) {
        [IO.File]::SetLastWriteTimeUtc($target,[DateTime]::UtcNow.AddDays(-1))
        $stamp=[IO.File]::GetLastWriteTimeUtc($target)
        Write-Host '[OK] Menu signature, replacement, revision and hash.'
    }
    elseif ($stamp -ne [IO.File]::GetLastWriteTimeUtc($target)) { throw 'Same revision unexpectedly replaced GameMenu.res' }
}
Write-Host '[OK] Second run kept current files.'
[IO.File]::WriteAllText($marker,'invalid')
if ($OfflineInstall) {
    $rejected=$false
    try { [void](Invoke-OfflineUpdate $envelope $menu) }
    catch {
        if ($_.Exception.GetBaseException() -isnot [IO.InvalidDataException]) { throw }
        $rejected=$true
    }
} else { $rejected=(Invoke-TestGui) -eq 1 }
if (!$rejected -or [IO.File]::ReadAllText($marker) -ne 'invalid') { throw 'Expected invalid revision to block updating' }
Write-Host '[OK] Broken revision was rejected. No game was started.'
Assert-Path $stage
foreach ($file in $pack.files) { [IO.File]::Delete([IO.Path]::GetFullPath((Join-Path $stage $file.path))) }
Get-ChildItem -LiteralPath $stage -Directory -Recurse | Sort-Object { $_.FullName.Length } -Descending | ForEach-Object { [IO.Directory]::Delete($_.FullName,$false) }
Remove-TestRoot
