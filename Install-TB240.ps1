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
$dest="$local\TBClient-Test-240"
$store="$local\TBClientPublisher"
$pack="$store\menu-240\pack-$Revision"
$compiled="$PSScriptRoot\Native240\GameMenu.res"
$channel='TBClient-Menu-240-v1'
$ui='cstrike\cl_dlls\GameUI.dll'
$original='A958CD838426C13EC1EBFFCBE66F644BDA319C1DECB13B9814E9C3AB1CD300CA'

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
        'cstrike.exe'='408E17E958DC90028E07051ACB21D21DBC43B15CEC569BE52082A8C9EC1A187F'
        'next_engine_mini.dll'='0E7377EAC34C32486025DAE052DE4F0F0B52D3749B657FD700829E7A46B20ACB'
        'next_lib.dll'='758A88428D71A31DE817BFC655BDAFFF6CE1B01B75FD845CCBB0EBB1B497FC92'
        'cstrike\resource\GameMenu.res'='86EB6A48C2C324139BF5B468530A8C7421A13102240AEB1F06B94B7F529C3469'
        'cstrike\resource\TrackerScheme.res'='E550F74F104E9EA71DB05722F747E6E5777FFAEA7EDAF02D963798D3AD8A73A9'
        'cstrike\resource\BackgroundLayout.txt'='763446B3741CD9221C4BA39E2F7F0D0DDE97FF4DA728E934C60BB54666E720CD'
        'cstrike\resource\schemes\TrackerScheme_ClassicPlus.res'='AF1135D1016D622F32FB42D48700B60C388746B360E97BAC2389DA5782F7D182'
        'cstrike\cl_dlls\GameUI.dll'=$original
        'cstrike\cl_dlls\client_mini.dll'='721D9715653A21C73DC32B655D3925649D95D7DE20EB703528C95EAF5F78AD80'
        'vgui2.dll'='E3EE6B8D36B94B917F0A0C328BB6C60F0DC946B0156A46BC8261A2B0AC77FFFC'
    }
    foreach ($name in $expected.Keys) {
        $hash=Get-Digest "$Root\$name"
        if ($hash -ne $expected[$name]) { throw "Unexpected 2.4.0 file $name SHA256 $hash. Use the original build." }
    }
    # MiscellaneousSettings can change with normal use. Copy the current file.
    Assert-Plain ([IO.FileInfo]::new("$Root\cstrike\MiscellaneousSettings.vdf"))
    foreach ($name in 'tb-public.xml','tb-pack-revision.txt','tb-base-240.txt','tb-base-250.txt','tb-collector.enabled','.tbpack-work','TBClient.exe',
             'cstrike\resource\tbharbor01','cstrike\resource\tbmodern1','cstrike\resource\schemes\TrackerScheme_TopBoost.res') {
        if (Test-Path -LiteralPath "$Root\$name") { throw "Already customized: $name. Use a clean source." }
    }
}
function Measure-GameTree([IO.DirectoryInfo]$From) {
    Assert-Plain $From
    [long]$bytes=0
    foreach ($entry in $From.EnumerateFileSystemInfos()) {
        Assert-Plain $entry
        if ($entry -is [IO.DirectoryInfo]) { $bytes+=(Measure-GameTree $entry) }
        else { $bytes+=($entry.Length+4096) }
    }
    return $bytes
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
function Install-Overlay([IO.DirectoryInfo]$Folder,[string]$Where) {
    Assert-Plain $Folder
    Assert-Parents ([IO.DirectoryInfo]::new($Where))
    foreach ($entry in $Folder.EnumerateFileSystemInfos()) {
        Assert-Plain $entry
        $to=Join-Path $Where $entry.Name
        if ($entry -is [IO.DirectoryInfo]) {
            # Every destination directory was prepared locally from the clean archive.
            Install-Overlay $entry $to
        } else {
            if ($entry.Extension -notin '.res','.vdf','.txt','.tga') { throw "Unexpected overlay: $entry" }
            if (Test-Path -LiteralPath $to) {
                Assert-Plain ([IO.FileInfo]::new($to))
                [IO.File]::SetAttributes($to,[IO.FileAttributes]::Normal)
            }
            [IO.File]::Copy($entry.FullName,$to,$true)
            if ((Get-Digest $to) -ne (Get-Digest $entry.FullName)) { throw "Overlay copy error: $to" }
        }
    }
}
function Assert-Closed {
    if (Get-Process cstrike,TBClient -ErrorAction SilentlyContinue) { throw 'Close TBClient and cstrike first.' }
}

if ($env:OS -ne 'Windows_NT' -or $Source -notmatch '\A[A-Za-z]:\\[^:]+$') { throw 'Use the full path of a local 2.4.0 game directory.' }
$src=[IO.DirectoryInfo]::new($Source)
Assert-Parents $src
Assert-Parents ([IO.DirectoryInfo]::new($local))
$srcPrefix=$src.FullName.TrimEnd('\')+'\'
if (($local+'\').StartsWith($srcPrefix,[StringComparison]::OrdinalIgnoreCase) -or
    $srcPrefix.StartsWith("$local\TBClient-Test-010\",[StringComparison]::OrdinalIgnoreCase) -or
    $srcPrefix.StartsWith("$local\TBClient-Test-250\",[StringComparison]::OrdinalIgnoreCase) -or
    $srcPrefix.StartsWith("$dest\",[StringComparison]::OrdinalIgnoreCase) -or
    ($PSScriptRoot+'\').StartsWith($srcPrefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'Use a separate source folder.' }
Assert-Base $src.FullName
# Preserve the working client's server list, partner and input settings exactly.
$keep=@('cstrike.exe',$ui,'next_engine_mini.dll','next_lib.dll','vgui2.dll',
    'cstrike\cl_dlls\client_mini.dll','platform\config\backend.json',
    'platform\config\ServerBrowser.vdf','platform\config\serverbrowser.dat','partner.id')
$before=@{}
foreach ($name in $keep) { $before[$name]=Get-Digest (Join-Path $src.FullName $name) }
$preferences=Get-Digest (Join-Path $src.FullName 'cstrike\MiscellaneousSettings.vdf')
$builtHash=Get-Digest $compiled
$pin=Get-Digest "$store\tb-public.xml"
Write-Host '[OK] Source matches 2.4.0. The original folder will stay unchanged.'
if (!$CheckOnly) {
    Assert-Closed
    if (Test-Path -LiteralPath $dest) { throw "Test copy already exists. Nothing overwritten: $dest" }
    $shortcut=Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'TBClient 2.4 - Play.lnk'
    if (Test-Path -LiteralPath $shortcut) { throw "Existing shortcut preserved: $shortcut" }
    $need=(Measure-GameTree $src) + 160MB
    if ([IO.DriveInfo]::new($local.Substring(0,3)).AvailableFreeSpace -lt $need) {
        throw "Allow $([Math]::Ceiling($need/1GB)) GiB free for the separate game copy."
    }
}
& "$PSScriptRoot\server_tests\Test-Customization.ps1" -Root $PSScriptRoot
& "$PSScriptRoot\Build-TBLauncher.ps1"
& "$PSScriptRoot\server_tests\Test-ServerFeed.ps1" -Root $PSScriptRoot
if (!(Test-Path -LiteralPath $pack)) {
    if ($CheckOnly) { throw 'No signed pack yet. Prepare the pack first.' }
    & "$PSScriptRoot\Prepare-TBPack.ps1" -Revision $Revision
}
# Run the compiled verifier even when resuming a previous interrupted installation.
& "$PSScriptRoot\Test-TBLauncher.ps1" -OfflineInstall -Revision $Revision
$blob="$pack\files\$($builtHash.ToLowerInvariant()).bin"
if (!(Test-Path -LiteralPath $blob) -or (Get-Digest $blob) -ne $builtHash) {
    throw "Local package does not match the native menu. Use a new -Revision."
}
$outer=ConvertFrom-Json -InputObject ([IO.File]::ReadAllText("$pack\release.json"))
$inner=ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($outer.payload)))
if ($inner.files[0].sha256 -ne $builtHash) { throw 'Signed package differs from this build. Choose a new -Revision.' }
if ($CheckOnly) { Write-Host '[OK] No game files installed.'; return }

$staging="$local\tb240-$([guid]::NewGuid().ToString('N'))"
Write-Host "Copying game to a new staging directory: $staging"
Assert-Closed
Copy-GameTree $src $staging
Assert-Base $staging
if ((Get-Digest "$staging\cstrike\MiscellaneousSettings.vdf") -ne $preferences) {
    throw 'Preferences changed while copying. Close the game and retry.'
}
[IO.File]::WriteAllText("$staging\tb-base-240.txt",$channel,[Text.Encoding]::ASCII)
[IO.File]::Copy("$store\tb-public.xml","$staging\tb-public.xml",$false)
[IO.File]::WriteAllText("$staging\tb-pack-revision.txt",[string]$Revision,[Text.Encoding]::ASCII)
# Make the optional consent dialog available. No permission is preselected.
if (![IO.File]::Exists("$staging\tb-collector.enabled")) {
    [IO.File]::WriteAllBytes("$staging\tb-collector.enabled",[byte[]]@())
}
& "$PSScriptRoot\background.ps1" -Stage $staging
& "$PSScriptRoot\theme.ps1" -Stage $staging
$overlay="$local\tb240-overlay-$([guid]::NewGuid().ToString('N'))"
& "$PSScriptRoot\Native240\New-TB240Resources.ps1" -Source $staging -Output $overlay -ShowMenuFirst
Install-Overlay ([IO.DirectoryInfo]::new("$overlay\cstrike")) "$staging\cstrike"
if ((Get-Digest "$staging\$ui") -ne $original -or
    (Get-Digest "$staging\cstrike\resource\GameMenu.res") -ne $builtHash -or
    (Get-Digest "$staging\tb-public.xml") -ne $pin -or
    (Get-Digest "$($src.FullName)\$ui") -ne $original -or
    (Get-Digest "$staging\cstrike.exe") -ne (Get-Digest "$($src.FullName)\cstrike.exe")) {
    throw 'Final verification failed. No game directory was replaced.'
}
Assert-Closed
foreach ($name in $keep) {
    if ((Get-Digest (Join-Path $staging $name)) -ne $before[$name] -or
        (Get-Digest (Join-Path $src.FullName $name)) -ne $before[$name]) {
        throw "Changed during setup: $name. No activation."
    }
}
Assert-Base $src.FullName
if ((Get-Digest (Join-Path $src.FullName 'cstrike\MiscellaneousSettings.vdf')) -ne $preferences) {
    throw 'Source preferences changed during setup. No activation.'
}
Write-Host '[OK] Original game files, nDirect address, partner and browser settings verified.'
if (Test-Path -LiteralPath $dest) { throw 'Target appeared during setup.' }
[IO.Directory]::Move($staging,$dest)
try {
    & "$PSScriptRoot\Native240\Add-TB240Radar.ps1" -Game $dest
    & "$PSScriptRoot\Build-TBLauncher.ps1" -ShortcutOnly
}
catch {
    [IO.Directory]::Move($dest,$staging)
    throw
}
Write-Host "[OK] TBClient 2.4.0 menu revision $Revision. Original GameUI A958CD838426C13E"
Write-Host '[OK] Original game unchanged. No release published. No game launched.'
