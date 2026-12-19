#requires -Version 5.1
# First installation on the publisher PC. Never update the supplied game in place.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$Source,
    [ValidateRange(1,2147483647)][int]$Revision=1,
    [switch]$CheckOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$local=[Environment]::GetFolderPath('LocalApplicationData')
$dest="$local\TBClient-Test-250"
$store="$local\TBClientPublisher"
$pack="$store\250\pack-$Revision"
$compiled="$PSScriptRoot\upstream-250\out\bin\Release\cstrike\cl_dlls\GameUI.dll"
$channel='TBClient-Windows-250-v1'
$ui='cstrike\cl_dlls\GameUI.dll'
$original='37bbbbb150caf203045150fc61ee403321be5384d09f38ea1b6c1fa16dd4ed88'

function Assert-Plain([IO.FileSystemInfo]$Entry) {
    $Entry.Refresh()
    if (!$Entry.Exists -or ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing path or unexpected link: $($Entry.FullName)"
    }
}
function Assert-Parents([IO.DirectoryInfo]$Dir) {
    while ($null -ne $Dir) { Assert-Plain $Dir; $Dir=$Dir.Parent }
}
function Get-Digest([string]$Path) {
    $file=[IO.FileInfo]::new($Path)
    Assert-Parents $file.Directory
    Assert-Plain $file
    return (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
}
function Assert-Base([string]$Root) {
    $expected=@{
        'cstrike\cl_dlls\GameUI.dll'=$original
        'cstrike\cl_dlls\client_mini.dll'='5c1073fbb8574bcbc302c1f637decbda1252fce8651ec97aeeab1f51b65bb91d'
        'vgui2.dll'='ffdd5c9de1457e58b2d36c2944f49d17fdff00c9f90c36a33de41773374ba005'
    }
    foreach ($name in $expected.Keys) {
        $hash=Get-Digest "$Root\$name"
        if ($hash -ne $expected[$name]) { throw "Unexpected 2.5.0 file $name SHA256 $hash. Use the original build." }
    }
    foreach ($name in 'cstrike.exe','cstrike\resource\schemes\TrackerScheme_ClassicPlus.res','cstrike\resource\TrackerScheme.res') {
        Assert-Plain ([IO.FileInfo]::new("$Root\$name"))
    }
    foreach ($name in 'tb-public.xml','tb-pack-revision.txt','tb-base-250.txt','.tbpack-work','TBClient.exe',
             'cstrike\resource\tbharbor01','cstrike\resource\tbmodern1','cstrike\resource\schemes\TrackerScheme_TopBoost.res') {
        if (Test-Path -LiteralPath "$Root\$name") { throw "Already customized: $name. Use a clean source." }
    }
}
function Copy-GameTree([IO.DirectoryInfo]$From,[string]$To) {
    Assert-Plain $From
    if (Test-Path -LiteralPath $To) { throw "Unexpected target: $To" }
    [void][IO.Directory]::CreateDirectory($To)
    Assert-Plain ([IO.DirectoryInfo]::new($To))
    foreach ($entry in $From.EnumerateFileSystemInfos()) {
        Assert-Plain $entry
        $path=Join-Path $To $entry.Name
        if ($entry -is [IO.DirectoryInfo]) {
            Copy-GameTree $entry $path
        } else {
            # Copy bytes, never links to a file in the source installation.
            [IO.File]::Copy($entry.FullName,$path,$false)
        }
    }
}
function Assert-Closed {
    if (Get-Process cstrike,TBClient -ErrorAction SilentlyContinue) { throw 'Close TBClient and cstrike first.' }
}

if ($env:OS -ne 'Windows_NT' -or $Source -notmatch '\A[A-Za-z]:\\[^:]+$') { throw 'Use the full path of a local 2.5.0 game directory.' }
$src=[IO.DirectoryInfo]::new($Source)
Assert-Parents $src
Assert-Parents ([IO.DirectoryInfo]::new($local))
$srcPrefix=$src.FullName.TrimEnd('\')+'\'
if (($local+'\').StartsWith($srcPrefix,[StringComparison]::OrdinalIgnoreCase) -or
    $srcPrefix.StartsWith("$local\TBClient-Test-010\",[StringComparison]::OrdinalIgnoreCase) -or
    $srcPrefix.StartsWith("$dest\",[StringComparison]::OrdinalIgnoreCase) -or
    ($PSScriptRoot+'\').StartsWith($srcPrefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Use a separate source folder.' }
Assert-Base $src.FullName
$builtHash=Get-Digest $compiled
$pin=Get-Digest "$store\tb-public.xml"
Write-Host '[OK] Source matches 2.5.0. The original folder will stay unchanged.'
if (!$CheckOnly) {
    if (Test-Path -LiteralPath $dest) { throw "Test copy exists. Nothing overwritten: $dest" }
    Assert-Closed
}
& "$PSScriptRoot\Build-TBLauncher.ps1"
if (!(Test-Path -LiteralPath $pack)) {
    if ($CheckOnly) { throw 'No signed pack yet. Prepare the pack first.' }
    & "$PSScriptRoot\Prepare-TBPack.ps1" -Revision $Revision
}
# Run the compiled verifier even when resuming a previous interrupted installation.
& "$PSScriptRoot\Test-TBLauncher.ps1" -LocalOnly -Revision $Revision
$blob="$pack\files\$($builtHash.ToLowerInvariant()).bin"
if (!(Test-Path -LiteralPath $blob) -or (Get-Digest $blob) -ne $builtHash) {
    throw "Local package does not match the compiled menu. Use a new -Revision."
}
$outer=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText("$pack\release.json"))
$inner=ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($outer.payload)))
if ($inner.files[0].sha256 -ne $builtHash) { throw 'Signed package differs from this build. Choose a new -Revision.' }
if ($CheckOnly) { Write-Host '[OK] No game files installed.'; return }

$staging="$local\tb250-$([guid]::NewGuid().ToString('N'))"
Write-Host "Copying game to a new staging directory: $staging"
Assert-Closed
Copy-GameTree $src $staging
Assert-Base $staging
[IO.File]::WriteAllText("$staging\tb-base-250.txt",$channel,[Text.Encoding]::ASCII)
[IO.File]::Copy("$store\tb-public.xml","$staging\tb-public.xml",$false)
[IO.File]::WriteAllText("$staging\tb-pack-revision.txt",[string]$Revision,[Text.Encoding]::ASCII)
# Make the optional consent dialog available. No permission is preselected.
if (![IO.File]::Exists("$staging\tb-collector.enabled")) {
    [IO.File]::WriteAllBytes("$staging\tb-collector.enabled",[byte[]]@())
}
& "$PSScriptRoot\background.ps1" -Stage $staging
& "$PSScriptRoot\modern-art.ps1" -Stage $staging
& "$PSScriptRoot\theme.ps1" -Stage $staging
[IO.File]::SetAttributes("$staging\$ui",[IO.FileAttributes]::Normal)
[IO.File]::Copy($blob,"$staging\$ui",$true)
if ((Get-Digest "$staging\$ui") -ne $builtHash -or
    (Get-Digest "$staging\tb-public.xml") -ne $pin -or
    (Get-Digest "$($src.FullName)\$ui") -ne $original -or
    (Get-Digest "$staging\cstrike.exe") -ne (Get-Digest "$($src.FullName)\cstrike.exe")) {
    throw 'Final verification failed. No shortcut created.'
}
Assert-Closed
[IO.Directory]::Move($staging,$dest)
Write-Host "[OK] TBClient 2.5.0 revision $Revision. GameUI $($builtHash.Substring(0,16))"
& "$PSScriptRoot\Build-TBLauncher.ps1" -ShortcutOnly
Write-Host '[OK] Original game unchanged. No release published. No game launched.'
