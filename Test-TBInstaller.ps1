#requires -Version 5.1
# Optional offline smoke test for the publisher. No game or launcher is run.
[CmdletBinding()]
param([string]$IsccPath)
Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'

if ($env:OS -ne 'Windows_NT') {
    Write-Host '[SKIP] Inno Setup 6 requires Windows.'
    return
}

function Find-TBCompiler {
    if ($IsccPath) {
        $candidates=@($IsccPath)
    } else {
        $candidates=@(
            "$([Environment]::GetEnvironmentVariable('ProgramFiles(x86)'))\Inno Setup 6\ISCC.exe"
            "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
            "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
            foreach ($key in @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
                Get-ItemProperty -Path $key -Name DisplayName,InstallLocation -ErrorAction SilentlyContinue |
                    Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.PSObject.Properties['InstallLocation'] -and
                        $_.DisplayName -like 'Inno Setup*' -and $_.InstallLocation -match '^[A-Za-z]:\\' } |
                    ForEach-Object { Join-Path $_.InstallLocation 'ISCC.exe' }
            }
            Get-Command ISCC.exe -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source }
        )
    }
    foreach ($path in $candidates) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        $file=Get-Item -LiteralPath $path
        if ($file.Name -ne 'ISCC.exe') { continue }
        # Smoke.iss checks the executable compiler's own PREPROCVER before compiling.
        return $file.FullName
    }
}

$iscc=Find-TBCompiler
if (!$iscc) {
    if ($IsccPath) { throw "No ISCC.exe at $IsccPath" }
    Write-Host '[SKIP] ISCC.exe for Inno Setup 6 not found. For a custom installation use -IsccPath.'
    return
}

function Assert-TBDirectory([string]$Path) {
    $dir=[IO.DirectoryInfo]::new($Path)
    while ($null -ne $dir) {
        if (!$dir.Exists -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing or linked directory $($dir.FullName)"
        }
        $dir=$dir.Parent
    }
}
function Get-TBFileHash([string]$Path) {
    $file=[IO.FileInfo]::new($Path)
    Assert-TBDirectory $file.DirectoryName
    if (!$file.Exists -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing or linked file $Path"
    }
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash
}
function Invoke-TBSmokeProcess([string]$Program,[string]$Arguments) {
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$Program
    $info.Arguments=$Arguments
    $info.WorkingDirectory=$folder
    $info.UseShellExecute=$false
    $info.EnvironmentVariables['TBCLIENT_SMOKE_ID']=$id
    $process=[Diagnostics.Process]::Start($info)
    try {
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "$Program exited with code $($process.ExitCode)" }
    } finally { $process.Dispose() }
}
function Assert-TBPayload([string]$RevisionHash) {
    Assert-TBDirectory $payload
    if ([IO.Directory]::GetFileSystemEntries($payload).Length -ne 4) { throw 'Unexpected install contents' }
    if ((Get-TBFileHash "$payload\TBClient.exe") -ne $exeHash) { throw 'Launcher SHA-256 mismatch' }
    if ((Get-TBFileHash "$payload\tb-public.xml") -ne $keyHash) { throw 'Public key SHA-256 mismatch' }
    if ([IO.File]::ReadAllText("$payload\tb-base-250.txt").Trim() -cne 'TBClient-Windows-250-v1') { throw 'Base marker mismatch' }
    if ((Get-TBFileHash $counter) -ne $RevisionHash) { throw 'Revision marker mismatch' }
}

$base=[Environment]::GetFolderPath('LocalApplicationData')
if (!$base -or $base -ne $env:LOCALAPPDATA -or $base -notmatch '^[A-Za-z]:\\') {
    throw 'LOCALAPPDATA must be the local application data directory of the current user.'
}
Assert-TBDirectory $base
$include=[IO.File]::ReadAllText("$PSScriptRoot\TBPack.iss")
if ($include -notmatch '(?im)^\s*#ifndef\s+TBPackNoIcons\s*$' -or
    $include -match '(?im)^\s*\[(?!Files\]|Icons\])') {
    throw 'Use the launcher version of TBPack.iss with the TBPackNoIcons guard.'
}
$pin="$base\TBClientPublisher\tb-public.xml"
$exeHash=Get-TBFileHash "$PSScriptRoot\out-250\TBClient.exe"
$keyHash=Get-TBFileHash $pin
if ([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($pin)) -cnotmatch '\A<RSAKeyValue><Modulus>[A-Za-z0-9+/]{512}</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\z') {
    throw 'Expected the publisher public XML only.'
}
$revHash=Get-TBFileHash "$PSScriptRoot\tb-pack-revision.txt"
if ([IO.File]::ReadAllText("$PSScriptRoot\tb-pack-revision.txt").Trim() -ne '0') { throw 'Expected revision zero' }

$id=[Guid]::NewGuid().ToString('N')
$folder=Join-Path $base "TBClient-Smoke-$id"
$payload=Join-Path $folder 'payload'
$counter=Join-Path $payload 'tb-pack-revision.txt'
$setup=Join-Path $folder 'Smoke.exe'
$flags='/SP- /VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
# New-Item without -Force stops if the directory already exists.
New-Item -ItemType Directory -Path $folder -ErrorAction Stop | Out-Null
try {
    New-Item -ItemType Directory -Path $payload -ErrorAction Stop | Out-Null
    Assert-TBDirectory $payload
    Write-Host "[CHECK] Compiling Smoke.iss with $iscc"
    Invoke-TBSmokeProcess $iscc ('"' + $PSScriptRoot + '\Launcher\Smoke.iss"')
    $setupHash=Get-TBFileHash $setup
    Assert-TBDirectory $payload
    if ([IO.Directory]::GetFileSystemEntries($payload).Length) { throw 'Test destination must be empty.' }
    Invoke-TBSmokeProcess $setup $flags
    Assert-TBPayload $revHash
    Write-Host '[OK] Fresh install. Launcher, public key and initial revision match.'
    [IO.File]::WriteAllText($counter,'42',[Text.Encoding]::ASCII)
    $newHash=Get-TBFileHash $counter
    if ((Get-TBFileHash $setup) -ne $setupHash) { throw 'Test installer changed.' }
    Invoke-TBSmokeProcess $setup $flags
    Assert-TBPayload $newHash
    Write-Host '[OK] Repeat install preserved revision 42. No client was started.'

    # Delete only the four verified files. Never recurse into unknown content.
    if ((Get-TBFileHash $setup) -ne $setupHash) { throw 'Test installer changed.' }
    foreach ($path in @("$payload\TBClient.exe","$payload\tb-public.xml","$payload\tb-base-250.txt",$counter,$setup)) {
        [IO.File]::Delete($path)
    }
    [IO.Directory]::Delete($payload,$false)
    [IO.Directory]::Delete($folder,$false)
} catch {
    Write-Warning "Test stopped. Inspect the temporary folder $folder"
    throw
}
