#requires -Version 5.1
# Copy the working 2.4.0 installation once. No writes to that installation.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][ValidatePattern('\A[0-9a-fA-F]{64}\z')][string]$ExpectedHash, [switch]$CompareStartup)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ExpectedHash=$ExpectedHash.ToUpperInvariant()
$local=[Environment]::GetFolderPath('LocalApplicationData')
if ($env:OS -ne 'Windows_NT' -or $local -notmatch '\A[A-Za-z]:\\[^:]+\z') { throw 'Expected local Windows application data.' }
$drive=[IO.DriveInfo]::new($local.Substring(0,3))
if ($drive.DriveType -ne [IO.DriveType]::Fixed) { throw 'Expected a fixed drive.' }
$repo=Split-Path -Parent $PSScriptRoot
$source="$local\TBClient-Test-240"
$dest="$local\TBClient-Modern-240"
$ui='cstrike\cl_dlls\GameUI.dll'
$compiled="$repo\upstream-240\out\bin\Release\$ui"
$stock='A958CD838426C13EC1EBFFCBE66F644BDA319C1DECB13B9814E9C3AB1CD300CA'
$modules=@{
    'cstrike.exe'='408E17E958DC90028E07051ACB21D21DBC43B15CEC569BE52082A8C9EC1A187F'
    'next_engine_mini.dll'='0E7377EAC34C32486025DAE052DE4F0F0B52D3749B657FD700829E7A46B20ACB'
    'next_lib.dll'='758A88428D71A31DE817BFC655BDAFFF6CE1B01B75FD845CCBB0EBB1B497FC92'
    'cstrike\cl_dlls\client_mini.dll'='721D9715653A21C73DC32B655D3925649D95D7DE20EB703528C95EAF5F78AD80'
    'vgui2.dll'='E3EE6B8D36B94B917F0A0C328BB6C60F0DC946B0156A46BC8261A2B0AC77FFFC'
}

function Assert-Closed {
    if (Get-Process cstrike,TBClient,hl -ErrorAction SilentlyContinue) { throw 'Close the game and TBClient first.' }
}
function Assert-Plain([IO.FileSystemInfo]$Entry) {
    $Entry.Refresh()
    if (!$Entry.Exists -or ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing file or linked path: $($Entry.FullName)"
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
function Test-Entry([string]$Root,[string]$Name) {
    return ([IO.DirectoryInfo]::new($Root).GetFileSystemInfos($Name).Length -gt 0)
}
function Assert-Base([string]$Root,[string]$MenuHash) {
    Assert-Parents ([IO.DirectoryInfo]::new($Root))
    Assert-Plain ([IO.FileInfo]::new("$Root\tb-base-240.txt"))
    if ([IO.File]::ReadAllText("$Root\tb-base-240.txt") -cne 'TBClient-Menu-240-v1') {
        throw "Unexpected 2.4.0 marker: $Root"
    }
    if (Test-Entry $Root '.tbpack-work') {
        Assert-Plain ([IO.DirectoryInfo]::new("$Root\.tbpack-work"))
        if (Test-Entry "$Root\.tbpack-work" 'pending') { throw "Finish pending updates first: $Root" }
    }
    foreach ($name in $modules.Keys) {
        if ((Get-Digest "$Root\$name") -ne $modules[$name]) { throw "Unexpected 2.4.0 module: $name" }
    }
    if ((Get-Digest "$Root\$ui") -ne $MenuHash) { throw "Different GameUI.dll. Folder preserved: $Root" }
}
function Assert-Modern([string]$Root) {
    Assert-Base $Root $ExpectedHash
    Assert-Plain ([IO.FileInfo]::new("$Root\tb-modern-240.txt"))
    if ([IO.File]::ReadAllText("$Root\tb-modern-240.txt") -cne $ExpectedHash) {
        throw "Another Modern build exists. Folder preserved: $Root"
    }
    foreach ($name in 'snow','winter','industrial','courtyard','profile','harbor') {
        $texture=[IO.FileInfo]::new("$Root\cstrike\resource\tbmodern1\$name.tga")
        Assert-Parents $texture.Directory
        Assert-Plain $texture
        $size=if ($name -eq 'profile') { 65554 } else { 262162 }
        if ($texture.Length -ne $size) { throw "Invalid texture: $name" }
    }
}
# With no destination, count the same files before creating a directory.
function Copy-Tree([IO.DirectoryInfo]$From,[string]$To) {
    Assert-Plain $From
    if ($To) {
        [void](New-Item -Path $To -ItemType Directory -ErrorAction Stop)
        Assert-Plain ([IO.DirectoryInfo]::new($To))
    }
    [long]$bytes=4096
    foreach ($entry in $From.EnumerateFileSystemInfos()) {
        Assert-Plain $entry
        if ($entry.FullName -eq "$source\.tbpack-work") { continue }
        if (!$CompareStartup -and $entry.FullName -eq "$source\cstrike\resource\tbharbor01") { continue }
        $path=if ($To) { Join-Path $To $entry.Name } else { '' }
        if ($entry -is [IO.DirectoryInfo]) {
            if ($entry.Name -notin 'crashes','logs') { $bytes+=(Copy-Tree $entry $path) }
        } elseif ($entry.Extension -notin '.dmp','.mdmp','.log') {
            if ($To) { [IO.File]::Copy($entry.FullName,$path,$false) }
            $bytes+=($entry.Length+4096)
        }
    }
    return $bytes
}

Assert-Closed
Assert-Base $source $stock
if ($ExpectedHash -eq $stock -or (Get-Digest $compiled) -ne $ExpectedHash) { throw 'Modern build missing or changed.' }
if ($CompareStartup) {
    Assert-Modern $dest
    & "$PSScriptRoot\Compare-Startup.ps1" -Native $source -Modern $dest -Expected $ExpectedHash
    return
}
if (Test-Entry $local 'TBClient-Modern-240') {
    Assert-Modern $dest
    if ((Get-Digest "$dest\tb-public.xml") -ne (Get-Digest "$local\TBClientPublisher\tb-public.xml")) {
        throw 'Different Modern update key. Existing copy preserved.'
    }
    Write-Host '[OK] Reusing verified Modern copy. Keeping its own preferences.'
    return
}
if (Test-Entry $source 'tb-modern-240.txt') { throw 'Expected the native working copy.' }

$keep=@('platform\config\backend.json','platform\config\ServerBrowser.vdf','platform\config\serverbrowser.dat',
        'partner.id','tb-public.xml','tb-pack-revision.txt','cstrike\resource\GameMenu.res',
        'cstrike\MiscellaneousSettings.vdf','cstrike\resource\TrackerScheme.res',
        'cstrike\resource\schemes\TrackerScheme_TopBoost.res')
if (Test-Entry $source 'tb240-hud.txt') { $keep+='tb240-hud.txt' }
$before=@{}
foreach ($name in $keep) { $before[$name]=Get-Digest "$source\$name" }
if ($before['tb-public.xml'] -ne (Get-Digest "$local\TBClientPublisher\tb-public.xml")) {
    throw 'The public key does not match the 2.4.0 publisher.'
}
if ([IO.File]::ReadAllText("$source\tb-pack-revision.txt").Trim() -eq '1' -and
    $before['cstrike\resource\GameMenu.res'] -ne (Get-Digest "$repo\Native240\GameMenu.res")) {
    throw 'The installed revision 1 menu differs from the 2.4.0 package.'
}
$tree=[IO.DirectoryInfo]::new($source)
$need=(Copy-Tree $tree) + 64MB
if ($drive.AvailableFreeSpace -lt $need) {
    throw "Allow $([math]::Ceiling($need/1GB)) GiB free for the Modern copy."
}
$stage="$local\tb240-$([guid]::NewGuid().ToString('N'))"
Write-Host "[Modern] Staging in $stage"
[void](Copy-Tree $tree $stage)
Assert-Closed
Assert-Base $stage $stock
& "$repo\background.ps1" -Stage $stage
& "$PSScriptRoot\Install-Art.ps1" -Stage $stage
Assert-Closed
Assert-Base $stage $stock
[IO.File]::SetAttributes("$stage\$ui",[IO.FileAttributes]::Normal)
[IO.File]::Copy($compiled,"$stage\$ui",$true)
[IO.File]::WriteAllText("$stage\tb-modern-240.txt",$ExpectedHash,[Text.Encoding]::ASCII)
Assert-Modern $stage
Assert-Base $source $stock
foreach ($name in $keep) {
    if ((Get-Digest "$source\$name") -ne $before[$name] -or (Get-Digest "$stage\$name") -ne $before[$name]) {
        throw "Changed while preparing Modern: $name. No activation."
    }
}
Assert-Closed
# A same-volume move fails if another process created the destination.
[IO.Directory]::Move($stage,$dest)
Write-Host "[OK] Modern copy ready: $dest"
Write-Host '[OK] Native game intact. Browser, partner, menu and settings copied.'
