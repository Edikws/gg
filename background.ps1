# Windows PowerShell 5.1. Use a separate layout in cstrike, never edit valve.
param([switch]$Undo)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'TBClient-Test-010'
if (!(Test-Path -LiteralPath "$root\cstrike.exe")) { throw "Missing test client: $root" }
if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close cstrike.exe first.' }
$layout = Join-Path $root 'cstrike\resource\BackgroundLayout.txt'
$dir = Join-Path $root 'cstrike\resource\tbharbor01'
$backup = Join-Path $dir 'before.txt'
$stamp = Join-Path $dir 'installed.txt'
if (Test-Path -LiteralPath $dir) {
    if (!(Test-Path -LiteralPath $stamp)) { throw "Unrecognized folder or interrupted install: $dir" }
    if (!(Test-Path -LiteralPath $layout) -or ((Get-FileHash -LiteralPath $layout).Hash -ne (Get-FileHash -LiteralPath $stamp).Hash)) {
        throw 'Layout was changed outside this installer. No files changed.'
    }
    if (!$Undo) { Write-Host '[OK] Harbor already installed.'; return }
    if (Test-Path -LiteralPath $backup) {
        Copy-Item -LiteralPath $backup -Destination $layout -Force
    } else {
        Remove-Item -LiteralPath $layout
    }
    Rename-Item -LiteralPath $dir -NewName ('tbharbor-backup-' + [guid]::NewGuid().ToString('N'))
    Write-Host '[OK] Previous background restored.'
    return
}
if ($Undo) { throw 'No Harbor installation to undo.' }
Add-Type -AssemblyName System.Drawing
$bytes = [Convert]::FromBase64String([IO.File]::ReadAllText("$PSScriptRoot\art\harbor.jpg.b64"))
$hash = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-','')
if ($hash -ne 'aeca931e43dba389ee4008b44a4f68cc7dd45377470c95270c6383d7ef11f3b7') {throw 'Unexpected artwork checksum.'}
$stream = [IO.MemoryStream]::new($bytes)
$image = [Drawing.Bitmap]::new($stream)
if ($image.Width -ne 1672 -or $image.Height -ne 941) {throw 'Unexpected artwork size.'}
$stage = "$dir-" + [guid]::NewGuid().ToString('N')
New-Item -ItemType Directory -Path $stage | Out-Null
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
            [IO.File]::WriteAllBytes("$stage\$file",$out)
            $lines += "resource/tbharbor01/$file scaled $x $y"
        }
    }
} finally { $g.Dispose(); $tile.Dispose(); $image.Dispose(); $stream.Dispose() }
if ($lines.Count -ne 29) { throw 'Incomplete tile set.' }
if (Test-Path -LiteralPath $layout) {Copy-Item -LiteralPath $layout -Destination "$stage\before.txt"}
[IO.File]::WriteAllLines("$stage\installed.txt",[string[]]$lines,[Text.Encoding]::ASCII)
[IO.Directory]::Move($stage,$dir)
Copy-Item -LiteralPath $stamp -Destination $layout -Force
if ((Get-FileHash -LiteralPath $layout).Hash -ne (Get-FileHash -LiteralPath $stamp).Hash) {throw 'Layout verification failed.'}
Write-Host '[OK] Harbor installed. 28 tiles ready.'
