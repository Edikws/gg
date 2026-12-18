#requires -Version 5.1
# Publisher shortcuts. Only -Enroll makes changes to the local test client.
[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(Mandatory=$true,ParameterSetName='Build')]
    [ValidateRange(1,2147483647)][int]$Revision,
    [Parameter(ParameterSetName='Build')][AllowEmptyString()][string]$Notes='',
    [Parameter(ParameterSetName='Build')][switch]$Core,
    [Parameter(ParameterSetName='Build')][switch]$NoExplorer,
    [Parameter(Mandatory=$true,ParameterSetName='Enroll')][switch]$Enroll
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT' -or $env:LOCALAPPDATA -notmatch '\A[A-Za-z]:\\[^:]+$') {
    throw 'Run from the publisher account on Windows with a local profile.'
}
$localDir=[IO.Path]::GetFullPath($env:LOCALAPPDATA).TrimEnd('\')
$game="$localDir\TBClient-Test-010"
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
function Assert-Idle {
    if ([Diagnostics.Process]::GetProcessesByName('cstrike').Length -gt 0) { throw 'Close cstrike first.' }
    if (Test-Entry $localDir 'TBClient-Test-010') {
        Assert-DirectoryChain $game
        if (Test-Entry $game '.tbpack-work') { throw 'Pending update. Run the launcher to recover first.' }
    } elseif ($Enroll) { throw "Missing test client: $game" }
}
function Install-NewFile([string]$Target,[byte[]]$Data) {
    Assert-DirectoryChain $game
    $tmp="$game\.tb-enroll-$([guid]::NewGuid().ToString('N')).tmp"
    $stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try {
        try { $stream.Write($Data,0,$Data.Length); $stream.Flush($true) }
        finally { $stream.Dispose() }
        Assert-RegularFile $tmp
        [IO.File]::Move($tmp,$Target)
    } catch {
        if ([IO.File]::Exists($tmp)) { Assert-RegularFile $tmp; [IO.File]::Delete($tmp) }
        throw
    }
}
function Register-TestClient {
    Assert-RegularFile "$game\cstrike.exe"
    $pub="$store\tb-public.xml"
    Assert-RegularFile $pub
    # Keep the XML stable while the signer verifies it against private.dpapi.
    $held=[IO.File]::OpenRead($pub)
    try {
        if ($held.Length -lt 1 -or $held.Length -gt 4096) { throw 'Invalid public key size.' }
        & $signer -InitOnly
        $bytes=[IO.File]::ReadAllBytes($pub)
        $pin="$game\tb-public.xml"
        $marker="$game\tb-pack-revision.txt"
        $hasKey=Test-Entry $game 'tb-public.xml'
        $hasMarker=Test-Entry $game 'tb-pack-revision.txt'
        if ($hasKey) {
            Assert-RegularFile $pin
            if ([IO.FileInfo]::new($pin).Length -ne $bytes.Length -or
                [Convert]::ToBase64String([IO.File]::ReadAllBytes($pin)) -cne [Convert]::ToBase64String($bytes)) {
                throw 'Test client already trusts a different key. No changes made.'
            }
        }
        $number='0'
        if ($hasMarker) {
            Assert-RegularFile $marker
            if ([IO.FileInfo]::new($marker).Length -gt 32) { throw 'Oversized revision marker.' }
            $number=[Text.UTF8Encoding]::new($false,$true).GetString([IO.File]::ReadAllBytes($marker)).TrimStart([char]0xfeff).Trim()
            if ($number -cnotmatch '\A(?:0|[1-9][0-9]{0,9})\z' -or [long]$number -gt 2147483647) {
                throw 'Invalid revision marker. No changes made.'
            }
            if (!$hasKey -and $number -ne '0') { throw 'Missing original trust key. Restore it first.' }
        }
        Assert-Idle
        if (!$hasMarker) { Install-NewFile $marker ([Text.Encoding]::ASCII.GetBytes('0')) }
        if (!$hasKey) { Install-NewFile $pin $bytes }
        Write-Host "Enrolled test client at revision $number. $game"
    } finally { $held.Dispose() }
}
function New-BuildPack {
    $release="$PSScriptRoot\upstream\out\bin\Release"
    $files=@('cstrike\cl_dlls\GameUI.dll')
    if ($Core) {
        $files+=@('cstrike.exe','FileSystem_Proxy.dll','next_engine_mini.dll','nitro_api2.dll',
                  'vgui2.dll','cstrike\cl_dlls\client_mini.dll')
    }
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
    $dest="$store\pack-$Revision"
    Assert-RegularFile "$dest\release.json"
    if (!$NoExplorer) {
        try { Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList ('"'+$dest+'"') }
        catch { Write-Warning "Open the completed pack manually: $dest" }
    }
}

Assert-DirectoryChain $localDir
Assert-RegularFile $signer
Assert-RegularFile "$store\private.dpapi"
if ($PSCmdlet.ParameterSetName -eq 'Build') {
    # This uses only the compiler output. It never opens the running game.
    New-BuildPack
    return
}
$guard=[Threading.Mutex]::new($false,'Local\TBClientModernLauncher')
$owned=$false
try {
    $owned=$guard.WaitOne(0)
    if (!$owned) { throw 'Close the TBClient launcher first.' }
    Assert-Idle
    if (!$Enroll) { throw 'Specify -Enroll to register the local test client.' }
    Register-TestClient
} finally {
    if ($owned) { $guard.ReleaseMutex() }
    $guard.Dispose()
}
