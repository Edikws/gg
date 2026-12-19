# Windows PowerShell 5.1. Use a separate layout in cstrike, never edit valve.
param([Parameter(Mandatory=$true)][string]$Stage)
$ErrorActionPreference = 'Stop'
# Only a fresh staging directory created by Install-TB250.ps1 is allowed.
if ([IO.Path]::GetDirectoryName($Stage) -ne [Environment]::GetFolderPath('LocalApplicationData') -or
    [IO.Path]::GetFileName($Stage) -cnotmatch '\Atb250-[a-f0-9]{32}\z' -or
    ![IO.File]::Exists("$Stage\cstrike.exe") -or
    [IO.File]::ReadAllText("$Stage\tb-base-250.txt") -cne 'TBClient-Windows-250-v1') {
    throw 'Use Install-TB250.ps1 for a fresh test installation.'
}
$root = $Stage
if (!(Test-Path -LiteralPath "$root\cstrike.exe")) { throw "Missing test client: $root" }
if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close cstrike.exe first.' }
$layout = Join-Path $root 'cstrike\resource\BackgroundLayout.txt'
$dir = Join-Path $root 'cstrike\resource\tbharbor01'
$stamp = Join-Path $dir 'installed.txt'
if (Test-Path -LiteralPath $dir) { throw 'Expected a clean 2.5.0 source.' }
if (Test-Path -LiteralPath $layout) { [IO.File]::SetAttributes($layout,[IO.FileAttributes]::Normal) }
Add-Type -AssemblyName System.Drawing
$bytes = [Convert]::FromBase64String([IO.File]::ReadAllText("$PSScriptRoot\art\harbor.jpg.b64"))
$hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-','')
if ($hash -ne 'aeca931e43dba389ee4008b44a4f68cc7dd45377470c95270c6383d7ef11f3b7') {throw 'Unexpected artwork checksum.'}
$stream = [IO.MemoryStream]::new($bytes)
$image = [Drawing.Bitmap]::new($stream)
if ($image.Width -ne 1672 -or $image.Height -ne 941) {throw 'Unexpected artwork size.'}
$tiles = "$dir-" + [guid]::NewGuid().ToString('N')
New-Item -ItemType Directory -Path $tiles | Out-Null
$lines = @('resolution 1672 941')
$format = [Drawing.Imaging.PixelFormat]::Format32bppArgb
$tile = [Drawing.Bitmap]::new(256,256,$format)
$g = [Drawing.Graphics]::FromImage($tile)
$rect = [Drawing.Rectangle]::new(0,0,256,256)
try {
    for ($y=0; $y -lt 941; $y+=256) {
        for ($x=0; $x -lt 1672; $x+=256) {
            $g.Clear([Drawing.Color]::Black)
            $g.DrawImageUnscaled($image, -$x, -$y)
            $g.Flush()
            $data = $tile.LockBits($rect,[Drawing.Imaging.ImageLockMode]::ReadOnly,$format)
            try {
                # TGA type 2, 256 x 256, BGRA rows from bottom to top.
                $out = [byte[]]::new(262162)
                $out[2]=2; $out[13]=1; $out[15]=1; $out[16]=32; $out[17]=8
                for ($row=0; $row -lt 256; $row++) {
                    $ptr = [IntPtr]::Add($data.Scan0, (255-$row)*$data.Stride)
                    [Runtime.InteropServices.Marshal]::Copy($ptr,$out,(18+1024*$row),1024)
                }
            } finally { $tile.UnlockBits($data) }
            $file = "h$($x)_$($y).tga"
            [IO.File]::WriteAllBytes("$tiles\$file",$out)
            $lines += "resource/tbharbor01/$file scaled $x $y"
        }
    }
} finally { $g.Dispose(); $tile.Dispose(); $image.Dispose(); $stream.Dispose() }
if ($lines.Count -ne 29) { throw 'Incomplete tile set.' }
[IO.File]::WriteAllLines("$tiles\installed.txt",[string[]]$lines,[Text.Encoding]::ASCII)
[IO.Directory]::Move($tiles,$dir)
Copy-Item -LiteralPath $stamp -Destination $layout -Force
if ((Get-FileHash -LiteralPath $layout).Hash -ne (Get-FileHash -LiteralPath $stamp).Hash) {throw 'Layout verification failed.'}
Write-Host '[OK] Harbor installed. 28 tiles ready.'
