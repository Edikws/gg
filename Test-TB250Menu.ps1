#requires -Version 5.1
# Run a diagnostic GameUI in a disposable copy. No rebuild or publication.
[CmdletBinding()]
param([ValidateNotNullOrEmpty()][string]$Reuse, [switch]$Reference)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$local=[Environment]::GetFolderPath('LocalApplicationData')
if ($env:OS -ne 'Windows_NT' -or $local -notmatch '\A[A-Za-z]:\\') { throw 'A local Windows profile is required.' }
$source="$local\TBClient-Test-250"
$ui='cstrike\cl_dlls\GameUI.dll'
$compiled="$PSScriptRoot\upstream-250\out\bin\Release\$ui"
if ($Reference) { $compiled="$PSScriptRoot\out-250\reference\GameUI.dll" }
$channel='TBClient-Windows-250-v1'
$again=$PSBoundParameters.ContainsKey('Reuse')
if ($again) {
    if ($Reuse -notmatch ('\A'+[regex]::Escape($local)+'\\TB250-UITest-[a-f0-9]{32}\z')) {
        throw 'Use the exact full directory printed by this test.'
    }
    $root=$Reuse
} else { $root="$local\TB250-UITest-$([guid]::NewGuid().ToString('N'))" }
$stamp="$root\.tb250-ui-test"
$log="$root\tb250-start.log"

function Assert-Plain([IO.FileSystemInfo]$Entry) {
    $Entry.Refresh()
    if (!$Entry.Exists -or ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing path or unexpected link: $($Entry.FullName)"
    }
}
function Assert-Parents([IO.DirectoryInfo]$Dir) {
    while ($null -ne $Dir) { Assert-Plain $Dir; $Dir=$Dir.Parent }
}
function Assert-File([IO.FileInfo]$File) {
    Assert-Parents $File.Directory
    Assert-Plain $File
}
function Get-Digest([string]$Path) {
    Assert-File $Path
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Assert-Text([string]$Path,[string]$Expected) {
    Assert-File $Path
    if ([IO.FileInfo]::new($Path).Length -gt 512 -or
        ![IO.File]::ReadAllText($Path).Equals($Expected,[StringComparison]::Ordinal)) {
        throw "Wrong marker: $Path"
    }
}
function Assert-Base([string]$Folder) {
    Assert-Text "$Folder\tb-base-250.txt" $channel
    Assert-Text "$Folder\tb-pack-revision.txt" '1'
    if (Test-Path -LiteralPath "$Folder\.tbpack-work") { throw 'Unfinished update. Stop and check the installation.' }
}
function Measure-Tree([IO.DirectoryInfo]$Dir,[bool]$CheckLinks) {
    Assert-Plain $Dir
    $size=0L
    foreach ($item in $Dir.EnumerateFileSystemInfos()) {
        Assert-Plain $item
        if ($item -is [IO.DirectoryInfo]) { $size+=Measure-Tree $item $CheckLinks }
        else {
            if ($CheckLinks -and (Get-Item -Force -LiteralPath $item.FullName).LinkType) {
                throw "Unexpected link: $($item.FullName)"
            }
            $size+=$item.Length+4096L
        }
    }
    return $size
}
function Copy-Tree([IO.DirectoryInfo]$From,[string]$To) {
    Assert-Plain $From
    if (Test-Path -LiteralPath $To) { throw "Directory collision: $To" }
    Assert-Plain ([IO.Directory]::CreateDirectory($To))
    foreach ($item in $From.EnumerateFileSystemInfos()) {
        Assert-Plain $item
        $path=Join-Path $To $item.Name
        if ($item -is [IO.DirectoryInfo]) { Copy-Tree $item $path }
        else { [IO.File]::Copy($item.FullName,$path,$false) }
    }
}
function Show-Result {
    try {
        Assert-File $log
        if ([IO.FileInfo]::new($log).Length -gt 1MB) { throw 'Log too large.' }
        $labels=@(Get-Content -LiteralPath $log -Encoding ASCII -Tail 14 |
            Where-Object { $_ -cmatch '\A[a-zA-Z0-9_.-]{1,96}\z' })
        if (!$labels.Count) { $labels=@('(none)') }
        Write-Host "[UI] marks $($labels -join ' ')"
    } catch { Write-Warning 'No readable UI markers.' }
    try { $after=Get-Digest "$root\$ui" }
    catch { Write-Warning 'Cannot read GameUI after launch.'; return }
    Write-Host "[UI] GameUI after $after"
    if ($after -ne $built) { Write-Warning 'Diagnostic GameUI changed during startup.' }
}

if (Get-Process cstrike,TBClient -ErrorAction SilentlyContinue) { throw 'Close the game and launcher first.' }
Assert-Base $source
$installed=Get-Digest "$source\$ui"
if ($installed -ne 'CB714E625F230AE16A557BBE194EDEF11F66D89F1E787212AB47D2E4361F85EA') {
    throw "Unexpected 2.5.0 revision 1: $installed"
}
$exeHash=Get-Digest "$source\cstrike.exe"
$built=Get-Digest $compiled
if ($built -eq $installed -or [IO.FileInfo]::new($compiled).Length -gt 32MB) { throw 'Expected a fresh diagnostic build.' }
$latin=[Text.Encoding]::GetEncoding(28591)
$bytes=$latin.GetString([IO.File]::ReadAllBytes($compiled))
$footer=$latin.GetString([Text.Encoding]::Unicode.GetBytes('2.5.0  /  MODERN R3.2'))
$flag=$latin.GetString([Text.Encoding]::Unicode.GetBytes('TB250_UI_DIAG'))
if ($Reference) {
    if ($bytes.Contains($footer) -or $bytes.Contains($flag)) { throw 'Unexpected reference DLL.' }
    Write-Host '[UI] Source reference, without Modern.'
} elseif (!$bytes.Contains($footer) -or !$bytes.Contains($flag)) {
    throw 'Build the 2.5.0 Modern R3.2 diagnostic GameUI first.'
}
$bytes=$null
$tag="UITest-v1|$([IO.Path]::GetFileName($root))|$installed|$exeHash"
$needed=64MB+[IO.FileInfo]::new($compiled).Length
if ($again) {
    Assert-Text $stamp $tag
    [void](Measure-Tree $root $true)
} else {
    $needed+=Measure-Tree $source $false
    foreach ($name in '.tb250-ui-test','tb250-start.log') {
        if (Test-Path -LiteralPath "$source\$name") { throw "Unexpected source file: $name" }
    }
}
if ([IO.DriveInfo]::new($local.Substring(0,3)).AvailableFreeSpace -lt $needed) {
    throw "Not enough disk space. Need $([math]::Ceiling($needed/1MB)) MiB free."
}
Write-Host "[UI] folder $root"
if (!$again) { Copy-Tree $source $root }
Assert-Base $root
if ((Get-Digest "$root\cstrike.exe") -ne $exeHash) { throw 'Test executable differs from the source.' }
if (!$again) {
    if ((Get-Digest "$root\$ui") -ne $installed) { throw 'Incorrect GameUI copy.' }
    $file=[IO.File]::Open($stamp,'CreateNew','Write','None')
    try { $data=[Text.Encoding]::ASCII.GetBytes($tag); $file.Write($data,0,$data.Length) }
    finally { $file.Dispose() }
}
Assert-Text $stamp $tag
# Replace the test directory entry, never write through a previously existing file.
$tmp="$root\ui-$([guid]::NewGuid().ToString('N')).tmp"
[IO.File]::Copy($compiled,$tmp,$false)
if ((Get-Digest $tmp) -ne $built) { throw 'Diagnostic DLL copy failed.' }
if (Test-Path -LiteralPath "$root\$ui") {
    Assert-File "$root\$ui"
    [IO.File]::Delete("$root\$ui")
}
Assert-Parents ([IO.DirectoryInfo]::new("$root\cstrike\cl_dlls"))
[IO.File]::Move($tmp,"$root\$ui")
if (Test-Path -LiteralPath $log) { Assert-File $log; [IO.File]::Delete($log) }
[IO.File]::Open($log,'CreateNew','Write','None').Dispose()
if ((Get-Digest "$root\$ui") -ne $built -or (Get-Digest "$source\$ui") -ne $installed) { throw 'Unexpected UI hash.' }
Write-Host "[UI] GameUI before $built"
$start=[Diagnostics.ProcessStartInfo]::new("$root\cstrike.exe")
$start.WorkingDirectory=$root
$start.UseShellExecute=$false
$start.EnvironmentVariables.Remove('TBCLIENT_SESSION_FILE')
if ($Reference) { $start.EnvironmentVariables.Remove('TB250_UI_DIAG') }
else { $start.EnvironmentVariables['TB250_UI_DIAG']='1' }
$game=[Diagnostics.Process]::Start($start)
if (!$game) { throw 'The test process did not start.' }
try {
    if (!$game.WaitForExit(15000)) {
        Write-Host '[UI] running after 15 s. Check the menu, then close this test game normally.'
        Show-Result
        $game.WaitForExit()
    }
    $gameExit=$game.ExitCode
    Write-Host ('[UI] exit 0x{0:X8}' -f $gameExit)
    Show-Result
} finally { $game.Dispose() }
if ((Get-Digest "$source\$ui") -ne $installed) { throw 'Source GameUI changed outside this test.' }
if ($gameExit -ne 0) { exit 11 }
