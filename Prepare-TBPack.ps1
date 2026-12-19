#requires -Version 5.1
# Publish only the 2.5.0 menu compiled by build.cmd. No game is modified.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateRange(1,2147483647)][int]$Revision,
    [AllowEmptyString()][string]$Notes='TBClient 2.5.0 Modern R3.2'
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT' -or $env:LOCALAPPDATA -notmatch '\A[A-Za-z]:\\[^:]+$') {
    throw 'Run from the publisher account on Windows with a local profile.'
}
$localDir=[IO.Path]::GetFullPath($env:LOCALAPPDATA).TrimEnd('\')
$store="$localDir\TBClientPublisher"
$signer="$PSScriptRoot\Publish-TBPack.ps1"

function Assert-DirectoryChain([IO.DirectoryInfo]$Dir) {
    while ($null -ne $Dir) {
        $Dir.Refresh()
        if (!$Dir.Exists -or ($Dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing directory or unexpected link: $($Dir.FullName)"
        }
        $Dir=$Dir.Parent
    }
}
function Assert-RegularFile([IO.FileInfo]$File) {
    Assert-DirectoryChain $File.Directory
    $File.Refresh()
    if (!$File.Exists -or ($File.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing file or unexpected link: $($File.FullName)"
    }
}
function Test-Entry([string]$Parent,[string]$Name) {
    # Enumerating the parent also detects dangling links.
    return ([IO.DirectoryInfo]::new($Parent).GetFileSystemInfos($Name).Length -gt 0)
}
Assert-DirectoryChain $localDir
Assert-RegularFile $signer
Assert-RegularFile "$store\private.dpapi"
$release="$PSScriptRoot\upstream-250\out\bin\Release"
$files=@('cstrike\cl_dlls\GameUI.dll')
$stage="$localDir\tbpack-src-$([guid]::NewGuid().ToString('N'))"
$copied=[Collections.Generic.List[string]]::new()
$created=[Collections.Generic.List[string]]::new()
try {
    foreach ($dir in @($stage,"$stage\cstrike","$stage\cstrike\cl_dlls")) {
        $d=[IO.DirectoryInfo]::new($dir)
        Assert-DirectoryChain $d.Parent
        if (Test-Entry $d.Parent.FullName $d.Name) { throw 'Staging name collision.' }
        $d.Create()
        Assert-DirectoryChain $d
        $created.Add($dir)
    }
    $total=0L
    foreach ($name in $files) {
        $file=[IO.FileInfo]::new("$release\$name")
        Assert-RegularFile $file
        $total+=$file.Length
        if ($file.Length -lt 1 -or $file.Length -gt 32MB -or $total -gt 128MB) {
            throw "File or package size out of bounds: $name"
        }
        $to="$stage\$name"
        Assert-DirectoryChain ([IO.FileInfo]::new($to).Directory)
        [IO.File]::Copy($file.FullName,$to,$false)
        $copied.Add($to)
    }
    & $signer -Source $stage -Revision $Revision -Notes $Notes
} finally {
    # Never remove unknown files, and never recurse through a directory.
    try {
        foreach ($path in $copied) { Assert-RegularFile $path; [IO.File]::Delete($path) }
        for ($i=$created.Count-1;$i -ge 0;$i--) {
            Assert-DirectoryChain $created[$i]
            [IO.Directory]::Delete($created[$i],$false)
        }
    } catch { Write-Warning "Incomplete temporary cleanup. Inspect $stage" }
}
$dest="$store\250\pack-$Revision"
Assert-RegularFile "$dest\release.json"
