#requires -Version 5.1
# Generate VGUI textures in a fresh, private test copy only.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$Stage)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Assert-ArtPath([IO.FileSystemInfo]$Entry) {
    while ($null -ne $Entry) {
        $Entry.Refresh()
        if (!$Entry.Exists -or ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing or linked path: $($Entry.FullName)"
        }
        if ($Entry -is [IO.FileInfo]) { $Entry=$Entry.Directory } else { $Entry=$Entry.Parent }
    }
}

$local=[Environment]::GetFolderPath('LocalApplicationData')
if ($env:OS -ne 'Windows_NT' -or [IO.Path]::GetDirectoryName($Stage) -ne $local -or
    [IO.Path]::GetFileName($Stage) -cnotmatch '\Atb240-[a-f0-9]{32}\z') {
    throw 'Expected a new local 2.4.0 staging directory.'
}
Assert-ArtPath ([IO.FileInfo]::new("$Stage\cstrike.exe"))
Assert-ArtPath ([IO.FileInfo]::new("$Stage\tb-base-240.txt"))
if ([IO.File]::ReadAllText("$Stage\tb-base-240.txt") -cne 'TBClient-Menu-240-v1') {
    throw 'Unexpected 2.4.0 marker.'
}
if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close cstrike.exe first.' }
$resources="$Stage\cstrike\resource"
Assert-ArtPath ([IO.DirectoryInfo]::new($resources))
$dest="$resources\tbmodern1"
if (Test-Path -LiteralPath $dest) { throw "Existing artwork preserved: $dest" }
$art=Join-Path (Split-Path -Parent $PSScriptRoot) 'art'
Add-Type -AssemblyName System.Drawing

function Export-TBTexture([Drawing.Bitmap]$Picture,[string]$Name,[int]$X,[int]$Y,[int]$Width,[int]$Height,[int]$Size) {
    if ($X+$Width -gt $Picture.Width -or $Y+$Height -gt $Picture.Height) { throw "Invalid crop: $Name" }
    $format=[Drawing.Imaging.PixelFormat]::Format32bppArgb
    $rect=[Drawing.Rectangle]::new(0,0,$Size,$Size)
    $tile=[Drawing.Bitmap]::new($Size,$Size,$format)
    try {
        $g=[Drawing.Graphics]::FromImage($tile)
        try {
            $g.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.DrawImage($Picture,$rect,$X,$Y,$Width,$Height,[Drawing.GraphicsUnit]::Pixel)
        } finally { $g.Dispose() }
        # Uncompressed TGA type 2, BGRA, eight alpha bits, bottom row first.
        $stride=4*$Size
        $bytes=[byte[]]::new(18+$stride*$Size)
        $bytes[2]=2
        [BitConverter]::GetBytes([uint16]$Size).CopyTo($bytes,12)
        [BitConverter]::GetBytes([uint16]$Size).CopyTo($bytes,14)
        $bytes[16]=32
        $bytes[17]=8
        $data=$tile.LockBits($rect,[Drawing.Imaging.ImageLockMode]::ReadOnly,$format)
        try {
            for ($row=0;$row -lt $Size;$row++) {
                $ptr=[IntPtr]::Add($data.Scan0,($Size-1-$row)*$data.Stride)
                [Runtime.InteropServices.Marshal]::Copy($ptr,$bytes,(18+$stride*$row),$stride)
            }
        } finally { $tile.UnlockBits($data) }
    } finally { $tile.Dispose() }
    $path="$pending\$Name.tga"
    $file=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try { $file.Write($bytes,0,$bytes.Length) } finally { $file.Dispose() }
    $check=[IO.File]::ReadAllBytes($path)
    if ($check.Length -ne (18+4*$Size*$Size) -or $check[2] -ne 2 -or $check[16] -ne 32 -or $check[17] -ne 8 -or
        [BitConverter]::ToUInt16($check,12) -ne $Size -or [BitConverter]::ToUInt16($check,14) -ne $Size) {
        throw "Texture verification failed: $Name"
    }
}

$pending="$dest-"+[Guid]::NewGuid().ToString('N')
New-Item -ItemType Directory -Path $pending | Out-Null
Assert-ArtPath ([IO.DirectoryInfo]::new($pending))
$expected=@{
    modern='54c1fd49cee42c474fd882a4afec2e17424c1c6050975b65ff28fe90461e3985'
    harbor='aeca931e43dba389ee4008b44a4f68cc7dd45377470c95270c6383d7ef11f3b7'
}
foreach ($item in 'modern','harbor') {
    $source="$art\$item.jpg.b64"
    Assert-ArtPath ([IO.FileInfo]::new($source))
    $jpg=[Convert]::FromBase64String([IO.File]::ReadAllText($source))
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $digest=[BitConverter]::ToString($sha.ComputeHash($jpg)).Replace('-','') } finally { $sha.Dispose() }
    if ($digest -ne $expected[$item]) { throw "Invalid artwork checksum: $item" }
    $stream=[IO.MemoryStream]::new($jpg)
    try {
        $image=[Drawing.Bitmap]::new($stream)
        try {
            if ($item -eq 'modern') {
                if ($image.Width -ne 1774 -or $image.Height -ne 887) { throw 'Unexpected card sheet size.' }
                Export-TBTexture $image snow         6  18 872 402 256
                Export-TBTexture $image winter     895  18 872 402 256
                Export-TBTexture $image industrial   6 461 872 402 256
                Export-TBTexture $image courtyard  895 461 872 402 256
            } else {
                if ($image.Width -ne 1672 -or $image.Height -ne 941) { throw 'Unexpected harbor size.' }
                Export-TBTexture $image profile    995  14 560 560 128
                Export-TBTexture $image harbor     341 358 710 318 256
            }
        } finally { $image.Dispose() }
    } finally { $stream.Dispose() }
}
if ([IO.Directory]::GetFiles($pending).Length -ne 6) { throw 'Incomplete texture set.' }
[IO.Directory]::Move($pending,$dest)
Write-Host '[OK] Modern 2.4.0 artwork ready. Five card textures and profile.'
