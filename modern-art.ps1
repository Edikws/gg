# Stage only versioned TGA textures in the local test installation.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$dest = Join-Path $env:LOCALAPPDATA 'TBClient-Test-010\cstrike\resource\tbmodern1'
[IO.Directory]::CreateDirectory($dest) | Out-Null
function Export-TBTexture($file,$x,$y,$width,$height,$w,$h) {
    $format = [Drawing.Imaging.PixelFormat]::Format32bppArgb
    $tile = [Drawing.Bitmap]::new($w,$h,$format)
    $rect = [Drawing.Rectangle]::new(0,0,$w,$h)
    $g = [Drawing.Graphics]::FromImage($tile)
    try {
        $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.DrawImage($picture,$rect,[int]$x,[int]$y,[int]$width,[int]$height,[Drawing.GraphicsUnit]::Pixel)
    } finally { $g.Dispose() }
    $data = $tile.LockBits($rect,[Drawing.Imaging.ImageLockMode]::ReadOnly,$format)
    try {
        $bytes = [byte[]]::new(18+4*$w*$h)
        $bytes[2]=2
        [BitConverter]::GetBytes([uint16]$w).CopyTo($bytes,12)
        [BitConverter]::GetBytes([uint16]$h).CopyTo($bytes,14)
        $bytes[16]=32
        $bytes[17]=8
        for ($row=0;$row -lt $h;$row++) {
            $ptr=[IntPtr]::Add($data.Scan0,($h-1-$row)*$data.Stride)
            [Runtime.InteropServices.Marshal]::Copy($ptr,$bytes,(18+4*$w*$row),(4*$w))
        }
        [IO.File]::WriteAllBytes("$dest\$file.tga",$bytes)
    } finally { $tile.UnlockBits($data); $tile.Dispose() }
}
foreach ($item in 'modern','harbor') {
    $bytes=[Convert]::FromBase64String([IO.File]::ReadAllText("$PSScriptRoot\art\$item.jpg.b64"))
    $sha=[BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-','')
    $stream=[IO.MemoryStream]::new($bytes)
    $picture=[Drawing.Bitmap]::new($stream)
    try {
        if ($item -eq 'modern') {
            if ($sha -ne '54c1fd49cee42c474fd882a4afec2e17424c1c6050975b65ff28fe90461e3985') { throw 'Invalid card artwork' }
            Export-TBTexture snow 6 18 872 402 512 256
            Export-TBTexture winter 895 18 872 402 512 256
            Export-TBTexture industrial 6 461 872 402 512 256
            Export-TBTexture courtyard 895 461 872 402 512 256
        } else {
            if ($sha -ne 'aeca931e43dba389ee4008b44a4f68cc7dd45377470c95270c6383d7ef11f3b7') { throw 'Invalid harbor artwork' }
            Export-TBTexture profile 995 14 560 560 128 128
            Export-TBTexture harbor 341 358 710 318 512 256
        }
    } finally { $picture.Dispose(); $stream.Dispose() }
}
Write-Host '[OK] Modern artwork ready.'
