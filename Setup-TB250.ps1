#requires -Version 5.1
# Publisher PC. Accept only the byte-for-byte 2.5.0 RAR supplied for this port.
[CmdletBinding()]
param([string]$Archive,[ValidateRange(1,2147483647)][int]$Revision=1)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sha='4cf206742f8e75108e7ac15c689bc41b3222b2363d7793fde41f055286dcba77'
$localRoot=[Environment]::GetFolderPath('LocalApplicationData')
$desktop=[Environment]::GetFolderPath('DesktopDirectory')
$sourceRoot=Join-Path $localRoot 'TB250-source'
$installed=Join-Path $localRoot 'TBClient-Test-250'
function Install-Source([string]$Folder) {
    Write-Host "Using source: $Folder"
    & "$PSScriptRoot\Install-TB250.ps1" -Source $Folder -Revision $Revision
}
if (Get-Process cstrike,TBClient -ErrorAction SilentlyContinue) { throw 'Close the game and launcher first.' }
if (Test-Path -LiteralPath $installed) { throw "No files changed. Test copy already exists: $installed" }
if (!$Archive) {
    # Ordinary extracted locations only. Never search an entire drive.
    foreach ($folder in @("$sourceRoot\gamefiles",'C:\games\TB250-source\gamefiles',
            "$desktop\gamefiles","$env:USERPROFILE\Downloads\gamefiles",'D:\mafiacs\gamefiles')) {
        $file="$folder\cstrike\cl_dlls\GameUI.dll"
        if ([IO.File]::Exists($file) -and [IO.File]::Exists("$folder\cstrike.exe") -and
            (Get-FileHash -LiteralPath $file).Hash -eq '37bbbbb150caf203045150fc61ee403321be5384d09f38ea1b6c1fa16dd4ed88') {
            Install-Source $folder
            return
        }
    }
    foreach ($dir in @("$env:USERPROFILE\Downloads",$desktop,'C:\games','D:\mafiacs')) {
        if (![IO.Directory]::Exists($dir)) { continue }
        foreach ($f in ([IO.DirectoryInfo]::new($dir)).GetFiles('*.rar')) {
            if ($f.Length -eq 384192847 -and !($f.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
                (Get-FileHash -LiteralPath $f.FullName).Hash -eq $sha) { $Archive=$f.FullName; break }
        }
        if ($Archive) { break }
    }
}
if (!$Archive) { throw 'Original RAR not found. Save it to Downloads or pass -Archive with its full path.' }
$item=Get-Item -LiteralPath $Archive -Force
if ($item -isnot [IO.FileInfo] -or $item.Length -ne 384192847 -or
    ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected archive.' }
$unrar="$env:ProgramFiles\WinRAR\UnRAR.exe"
$seven="$env:ProgramFiles\7-Zip\7z.exe"
if (![IO.File]::Exists($unrar) -and ${env:ProgramFiles(x86)}) { $unrar="${env:ProgramFiles(x86)}\WinRAR\UnRAR.exe" }
if (![IO.File]::Exists($seven) -and ${env:ProgramFiles(x86)}) { $seven="${env:ProgramFiles(x86)}\7-Zip\7z.exe" }
$tar="$env:SystemRoot\System32\tar.exe"
if (![IO.File]::Exists($unrar) -and ![IO.File]::Exists($seven) -and ![IO.File]::Exists($tar)) {
    throw 'Extract gamefiles from the original RAR and use Install-TB250.ps1 -Source.'
}
if (Test-Path -LiteralPath $sourceRoot) { throw "Source directory is occupied. Check its contents: $sourceRoot" }
$drive=[IO.DriveInfo]::new($localRoot.Substring(0,3))
if ($drive.AvailableFreeSpace -lt 1800MB) { throw 'Allow 1.8 GiB for the original and the test copy.' }
$held=[IO.File]::OpenRead($item.FullName)
try {
    if ((Get-FileHash -InputStream $held -Algorithm SHA256).Hash -ne $sha) { throw 'Unexpected archive hash.' }
    Write-Host "[OK] Original 2.5.0 RAR verified. Extracting gamefiles to $sourceRoot"
    New-Item -ItemType Directory -Path $sourceRoot -ErrorAction Stop | Out-Null
    if ([IO.File]::Exists($unrar)) {
        # Relative destination avoids a quoted path ending in a backslash in Windows PowerShell.
        Push-Location -LiteralPath $sourceRoot
        try { & $unrar x -o- -idq -p- $item.FullName 'gamefiles\*' '.\' }
        finally { Pop-Location }
    } elseif ([IO.File]::Exists($seven)) {
        & $seven x '-aos' '-bso0' "-o$sourceRoot" $item.FullName 'gamefiles\*'
    } else {
        & $tar -xf $item.FullName -C $sourceRoot gamefiles
    }
    if ($LASTEXITCODE -ne 0 -or ![IO.File]::Exists("$sourceRoot\gamefiles\cstrike.exe")) {
        throw 'Extraction failed. Extract the RAR manually in a separate folder and use Install-TB250.ps1 -Source.'
    }
} finally { $held.Dispose() }
Install-Source "$sourceRoot\gamefiles"
