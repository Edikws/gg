#requires -Version 5.1
# Read the prepared native 2.4.0 artwork and write a new resource overlay only.
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$Source=(Join-Path $env:LOCALAPPDATA 'TBClient-Test-240'),
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$Output,
    [switch]$ShowMenuFirst
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Use Windows PowerShell 5.1.' }

function Assert-Directory([IO.DirectoryInfo]$Directory) {
    while ($null -ne $Directory) {
        $Directory.Refresh()
        if (!$Directory.Exists -or ($Directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing directory or link: $($Directory.FullName)"
        }
        $Directory=$Directory.Parent
    }
}
function Assert-Resource([IO.FileInfo]$File,[long]$MaxBytes=262162) {
    Assert-Directory $File.Directory
    $File.Refresh()
    if (!$File.Exists -or ($File.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $File.Length -gt $MaxBytes) { throw "Unexpected resource: $($File.FullName)" }
}

$src=[IO.DirectoryInfo]::new($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Source))
$dest=[IO.DirectoryInfo]::new($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output))
if ($src.FullName -notmatch '\A[A-Za-z]:\\' -or $dest.FullName -notmatch '\A[A-Za-z]:\\' -or
    !$src.Parent -or !$dest.Parent) { throw 'Use local folders on Windows.' }
Assert-Directory $src
Assert-Directory $dest.Parent
if (($dest.FullName.TrimEnd('\')+'\').StartsWith(($src.FullName.TrimEnd('\')+'\'),[StringComparison]::OrdinalIgnoreCase) -or
    (Test-Path -LiteralPath $dest.FullName)) { throw 'Choose a new output directory outside the source.' }

$resources=Join-Path $src.FullName 'cstrike\resource'
$menu=Join-Path $resources 'GameMenu.res'
$template=Join-Path $PSScriptRoot 'GameMenu.res'
$schemeName='TrackerScheme_TopBoost.res'
$scheme=Join-Path $resources "schemes\$schemeName"
$settings=Join-Path $src.FullName 'cstrike\MiscellaneousSettings.vdf'
foreach ($file in $menu,$template,$settings) { Assert-Resource $file }
if ((Get-FileHash -LiteralPath $menu).Hash -ne '86EB6A48C2C324139BF5B468530A8C7421A13102240AEB1F06B94B7F529C3469') {
    throw 'Expected the original 2.4.0 GameMenu.res.'
}
# These files use ASCII keys. Preserve all other text byte for byte.
$latin=[Text.Encoding]::GetEncoding(28591)
$useTheme=[IO.File]::Exists($scheme)
if ($useTheme) {
    Assert-Resource $scheme
    $style=$latin.GetString([IO.File]::ReadAllBytes($scheme))
    if ($style -notmatch 'ListPanel\.BgColor"?\s+"18 20 25 255"') { throw 'Expected the staged TopBoost theme.' }
    if ($style -notmatch '"MainMenuFont"' -and [regex]::Matches($style,'"MenuLarge"').Count -eq 1) {
$font=@'
"MainMenuFont"
        {
            "1"
            {
                "name" "Tahoma"
                "tall" "18"
                "weight" "700"
                "antialias" "1"
                "dropshadow" "1"
            }
        }
'@
        $style=$style.Replace('"MenuLarge"',($font+[Environment]::NewLine+'        "MenuLarge"'))
    }
    $palette=@{
        'TextColor'='243 246 250 255'
        'ArmedTextColor'='255 143 40 255'
        'DepressedTextColor'='255 201 145 255'
        'MenuItemHeight'='32'
    }
    foreach ($key in $palette.Keys) {
        $pattern='(?m)^([ \t]*"?MainMenu\.'+$key+'"?[ \t]+)"[^"\r\n]+"'
        if ([regex]::Matches($style,$pattern).Count -ne 1) { Write-Warning "Using default $key."; continue }
        $style=[regex]::Replace($style,$pattern,('$1"'+$palette[$key]+'"'))
    }
}

# NextClient 2.4.0 uses GAMECONFIG/MiscellaneousSettings.vdf.
# The Scheme value is a file name relative to resource/schemes.
function Set-Preference([string]$Text,[string]$Key,[string]$Value) {
    $pattern='(?im)^([ \t]*"'+[regex]::Escape($Key)+'"[ \t]+)"[^"\r\n]*"'
    $n=[regex]::Matches($Text,$pattern).Count
    if ($n -gt 1) { throw "Duplicate setting: $Key" }
    if ($n -eq 1) { return [regex]::Replace($Text,$pattern,('$1"'+$Value+'"')) }
    if ($Text -match ('(?im)^[ \t]*"?'+[regex]::Escape($Key)+'"?[ \t]')) { throw "Malformed setting: $Key" }
    $eol=if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    return $Text.Insert($Text.LastIndexOf('}'),("`t"+'"'+$Key+'"'+"`t`t"+'"'+$Value+'"'+$eol))
}
$cfg=$latin.GetString([IO.File]::ReadAllBytes($settings))
$prefix=''
if ($cfg.StartsWith($latin.GetString([byte[]](239,187,191)))) {
    $prefix=$cfg.Substring(0,3)
    $cfg=$cfg.Substring(3)
}
if ($cfg -notmatch '\A\s*"MiscellaneousSettings"\s*\{[^{}]*\}\s*\z') { throw 'Unexpected 2.4.0 settings format.' }
if ($useTheme) { $cfg=Set-Preference $cfg 'Scheme' $schemeName }
if ($ShowMenuFirst) { $cfg=Set-Preference $cfg 'DisableAutoOpenServerBrowser' '1' }

# Compose the logo across the two top-left tiles. The native renderer needs
# only the original 28 bottom-up BGRA textures, with no extra alpha layer.
Add-Type -AssemblyName System.Drawing
function Read-Tile([string]$Name) {
    $file=Join-Path $resources "tbharbor01\$Name"
    Assert-Resource $file
    $data=[IO.File]::ReadAllBytes($file)
    if ($data.Length -ne 262162 -or $data[0] -ne 0 -or $data[1] -ne 0 -or $data[2] -ne 2 -or
        [BitConverter]::ToUInt16($data,12) -ne 256 -or [BitConverter]::ToUInt16($data,14) -ne 256 -or
        $data[16] -ne 32 -or $data[17] -ne 8) { throw "Unexpected TGA format: $Name" }
    return ,$data
}
function Write-Brand([string]$Directory) {
    $fmt=[Drawing.Imaging.PixelFormat]::Format32bppArgb
    $bounds=[Drawing.Rectangle]::new(0,0,512,256)
    $banner=[Drawing.Bitmap]::new(512,256,$fmt)
    $tiles=@{}
    try {
        $bits=$banner.LockBits($bounds,[Drawing.Imaging.ImageLockMode]::WriteOnly,$fmt)
        try {
            foreach ($x in 0,256) {
                $bytes=Read-Tile "h$($x)_0.tga"
                $tiles[$x]=$bytes
                for ($j=0; $j -lt 256; $j++) {
                    $ptr=[IntPtr]::Add($bits.Scan0,($j*$bits.Stride+4*$x))
                    [Runtime.InteropServices.Marshal]::Copy($bytes,(18+(255-$j)*1024),$ptr,1024)
                }
            }
        } finally { $banner.UnlockBits($bits) }

        $g=[Drawing.Graphics]::FromImage($banner)
        $orange=[Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(255,143,40))
        $head=[Drawing.Font]::new('Arial',74,([Drawing.FontStyle]::Bold -bor [Drawing.FontStyle]::Italic),[Drawing.GraphicsUnit]::Pixel)
        $sub=[Drawing.Font]::new('Arial',21,[Drawing.FontStyle]::Bold,[Drawing.GraphicsUnit]::Pixel)
        $format=[Drawing.StringFormat]::GenericTypographic
        try {
            $g.TextRenderingHint=[Drawing.Text.TextRenderingHint]::AntiAliasGridFit
            $g.DrawString('TB',$head,$orange,[Drawing.PointF]::new(30,39),$format)
            $g.DrawString('CLIENT',$head,[Drawing.Brushes]::White,[Drawing.PointF]::new(132,39),$format)
            $g.FillRectangle($orange,35,141,51,4)
            $g.DrawString('TOP-BOOST.NET    /    2.4.0',$sub,[Drawing.Brushes]::White,[Drawing.PointF]::new(102,131),$format)
            $g.Flush()
        } finally { $format.Dispose(); $head.Dispose(); $sub.Dispose(); $orange.Dispose(); $g.Dispose() }

        $bits=$banner.LockBits($bounds,[Drawing.Imaging.ImageLockMode]::ReadOnly,$fmt)
        try {
            foreach ($x in 0,256) {
                $bytes=$tiles[$x]
                for ($j=0; $j -lt 256; $j++) {
                    $ptr=[IntPtr]::Add($bits.Scan0,($j*$bits.Stride+4*$x))
                    [Runtime.InteropServices.Marshal]::Copy($ptr,$bytes,(18+(255-$j)*1024),1024)
                }
                [IO.File]::WriteAllBytes("$Directory\h$($x)_0.tga",$bytes)
            }
        } finally { $banner.UnlockBits($bits) }
    } finally { $banner.Dispose() }
}

# Directory.Move publishes the complete set only if the target is still absent.
$stage=Join-Path $dest.Parent.FullName ('tb240-res-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
$res="$stage\cstrike\resource"
[void][IO.Directory]::CreateDirectory("$res\schemes")
[void][IO.Directory]::CreateDirectory("$res\tbharbor01")
if ($useTheme) {
    [IO.File]::WriteAllBytes("$res\schemes\$schemeName",$latin.GetBytes($style))
    [IO.File]::WriteAllBytes("$res\TrackerScheme.res",$latin.GetBytes($style))
}
[IO.File]::WriteAllBytes("$stage\cstrike\MiscellaneousSettings.vdf",$latin.GetBytes($prefix+$cfg))
[IO.File]::Copy($template,"$res\GameMenu.res",$false)
Write-Brand "$res\tbharbor01"
$layout=@('resolution 1672 941')
for ($y=0; $y -lt 941; $y+=256) {
    for ($x=0; $x -lt 1672; $x+=256) {
        $name="h$($x)_$($y).tga"
        if ($y -ne 0 -or $x -ge 512) {
            $bytes=Read-Tile $name
            [IO.File]::WriteAllBytes("$res\tbharbor01\$name",$bytes)
        }
        if ([IO.FileInfo]::new("$res\tbharbor01\$name").Length -ne 262162) { throw "Incomplete tile: $name" }
        $layout+="resource/tbharbor01/$name scaled $x $y"
    }
}
if ($layout.Count -ne 29) { throw 'Incomplete background layout.' }
[IO.File]::WriteAllLines("$res\BackgroundLayout.txt",[string[]]$layout,[Text.Encoding]::ASCII)
[IO.File]::Copy("$res\BackgroundLayout.txt","$res\tbharbor01\installed.txt",$false)
[IO.Directory]::Move($stage,$dest.FullName)
Write-Host "[OK] Native 2.4.0 resources: $($dest.FullName)"
