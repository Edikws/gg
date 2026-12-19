#requires -Version 5.1
# Offline build for Windows PowerShell and .NET Framework 4.8.
[CmdletBinding()]
param([ValidateNotNullOrEmpty()][string]$Artwork, [switch]$DesktopShortcut, [switch]$ShortcutOnly,
      [ValidatePattern('\A[A-F0-9]{64}\z')][string]$ModernHash)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Use Windows PowerShell 5.1 on Windows.' }
$modern=$PSBoundParameters.ContainsKey('ModernHash')
if ($modern -and ($ShortcutOnly -or $DesktopShortcut)) { throw 'Use Test-TB240Modern.ps1 for a separate Modern shortcut.' }
Add-Type -AssemblyName System.Drawing

function Assert-Local([string]$Path) {
    if ($Path -notmatch '\A[A-Za-z]:\\[^:]*\z' -or
        [IO.DriveInfo]::new($Path.Substring(0,3)).DriveType -ne [IO.DriveType]::Fixed) {
        throw "Use a local fixed drive: $Path"
    }
}
function Assert-Folder([IO.DirectoryInfo]$Dir) {
    Assert-Local $Dir.FullName
    while ($null -ne $Dir) {
        $Dir.Refresh()
        if (!$Dir.Exists -or ($Dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing directory or unexpected link: $($Dir.FullName)"
        }
        $Dir=$Dir.Parent
    }
}
function Assert-File([IO.FileInfo]$File) {
    Assert-Folder $File.Directory
    $File.Refresh()
    if (!$File.Exists -or ($File.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing file or unexpected link: $($File.FullName)"
    }
}
function Test-Entry([string]$Dir,[string]$Name) {
    return ([IO.DirectoryInfo]::new($Dir).GetFileSystemInfos($Name).Length -gt 0)
}

function New-TBDesktopShortcut([string]$Launcher) {
    $desktop=[Environment]::GetFolderPath('DesktopDirectory')
    $game=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TBClient-Test-240'
    Assert-Folder $desktop
    foreach ($name in @('cstrike.exe','tb-public.xml','tb-pack-revision.txt','tb-base-240.txt')) {
        Assert-File (Join-Path $game $name)
    }
    if ([IO.File]::ReadAllText("$game\tb-base-240.txt").TrimEnd([char[]]@(13,10)) -cne 'TBClient-Menu-240-v1') {
        throw 'Incorrect TBClient 2.4.0 installation marker.'
    }
    $leaf='TBClient 2.4 - Play.lnk'
    $path=Join-Path $desktop $leaf
    $arguments='--game "'+$game+'"'
    $shell=New-Object -ComObject WScript.Shell
    if (!(Test-Entry $desktop $leaf)) {
        # Publish without replacing a user's shortcut, even on concurrent builds.
        $tmp=Join-Path $desktop ('.tb-'+[guid]::NewGuid().ToString('N')+'.lnk')
        $link=$shell.CreateShortcut($tmp)
        $link.TargetPath=$Launcher
        $link.Arguments=$arguments
        $link.WorkingDirectory=$game
        $link.Description='TBClient 2.4.0 | TOP-BOOST.NET'
        $link.Save()
        try { [IO.File]::Move($tmp,$path) }
        finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
    }
    Assert-File $path
    $saved=$shell.CreateShortcut($path)
    if ($saved.TargetPath -ne $Launcher -or $saved.Arguments -ne $arguments -or
        $saved.WorkingDirectory -ne $game) {
        throw "Unexpected shortcut target. Check the existing shortcut: $path"
    }
    Write-Host "[OK] Desktop shortcut: $path"
    Write-Host "Game: $game"
}

if ($ShortcutOnly) {
    $launcherFile="$PSScriptRoot\out-240\TBClient.exe"
    Assert-File $launcherFile
    New-TBDesktopShortcut $launcherFile
    return
}

function New-BadgePng([int]$Size) {
    $image=[Drawing.Bitmap]::new($Size,$Size,[Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $canvas=[Drawing.Graphics]::FromImage($image)
    $tile=[Drawing.Drawing2D.GraphicsPath]::new()
    $letterT=[Drawing.Drawing2D.GraphicsPath]::new()
    $letterB=[Drawing.Drawing2D.GraphicsPath]::new()
    $background=[Drawing.Drawing2D.LinearGradientBrush]::new([Drawing.Rectangle]::new(0,0,256,256),
        [Drawing.Color]::FromArgb(36,42,54),[Drawing.Color]::FromArgb(10,13,19),[single]90)
    $edge=[Drawing.Pen]::new([Drawing.Color]::FromArgb(67,76,91),[single]5)
    $accent=[Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(255,128,29))
    $ink=[Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(248,250,253))
    $png=[IO.MemoryStream]::new()
    try {
        $canvas.SmoothingMode=[Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $s=[single]($Size/256.0)
        $canvas.ScaleTransform($s,$s)
        $tile.AddArc(5,5,96,96,180,90)
        $tile.AddArc(155,5,96,96,270,90)
        $tile.AddArc(155,155,96,96,0,90)
        $tile.AddArc(5,155,96,96,90,90)
        $tile.CloseFigure()
        $canvas.FillPath($background,$tile)
        $canvas.DrawPath($edge,$tile)

        # Hand-drawn italic TB. The two closed counters use alternate fill.
        $letterT.AddLine(32,64,132,64)
        $letterT.AddLine(126,94,94,94)
        $letterT.AddLine(76,192,40,192)
        $letterT.AddLine(58,94,26,94)
        $letterT.CloseFigure()
        $letterB.AddLine(144,64,193,64)
        $letterB.AddBezier(193,64,242,64,234,115,206,124)
        $letterB.AddBezier(206,124,235,136,219,192,175,192)
        $letterB.AddLine(175,192,120,192)
        $letterB.CloseFigure()
        $letterB.AddLine(172,89,186,89)
        $letterB.AddBezier(186,89,205,89,199,113,181,113)
        $letterB.AddLine(181,113,167,113)
        $letterB.CloseFigure()
        $letterB.AddLine(163,137,181,137)
        $letterB.AddBezier(181,137,201,137,195,166,174,166)
        $letterB.AddLine(174,166,157,166)
        $letterB.CloseFigure()
        $canvas.FillPath($accent,$letterT)
        $canvas.FillPath($ink,$letterB)
        $image.Save($png,[Drawing.Imaging.ImageFormat]::Png)
        return ,$png.ToArray()
    } finally {
        foreach ($r in @($png,$ink,$accent,$edge,$background,$letterB,$letterT,$tile,$canvas,$image)) { $r.Dispose() }
    }
}

function New-LauncherIcon([string]$Path) {
    $sizes=@(16,32,48,256)
    $frames=@{}
    $offset=6+16*$sizes.Length
    $writer=[IO.BinaryWriter]::new([IO.File]::Open($Path,[IO.FileMode]::CreateNew))
    try {
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]$sizes.Length)
        foreach ($size in $sizes) {
            $frames[$size]=New-BadgePng $size
            $writer.Write([byte]($size % 256))
            $writer.Write([byte]($size % 256))
            $writer.Write([uint16]0)
            $writer.Write([uint16]1)
            $writer.Write([uint16]32)
            $writer.Write([uint32]$frames[$size].Length)
            $writer.Write([uint32]$offset)
            $offset+=$frames[$size].Length
        }
        foreach ($size in $sizes) { $writer.Write([byte[]]$frames[$size]) }
    } finally { $writer.Dispose() }
}

function Export-Artwork([string]$Source,[string]$Target) {
    if ($Source -match '^[\\/]{2}|::') { throw 'Artwork must be a local file.' }
    $path=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Source)
    Assert-Local $path
    Assert-File $path
    $ext=[IO.Path]::GetExtension($path).ToLowerInvariant()
    if ($ext -notin @('.jpg','.jpeg','.png')) { throw 'Use a .jpg, .jpeg or .png image.' }
    $format=[Drawing.Imaging.ImageFormat]::Jpeg
    if ($ext -eq '.png') { $format=[Drawing.Imaging.ImageFormat]::Png }
    $file=[IO.File]::OpenRead($path)
    $image=$flat=$canvas=$encoding=$null
    try {
        if ($file.Length -lt 8 -or $file.Length -gt 12MB) { throw 'Artwork must be at most 12 MiB.' }
        $image=[Drawing.Image]::FromStream($file,$false,$false)
        if ($image.RawFormat.Guid -ne $format.Guid) { throw 'Artwork format does not match its extension.' }
        $w=$image.Width
        $h=$image.Height
        if ($w -lt 1 -or $h -lt 1 -or $w -gt 4096 -or $h -gt 4096 -or $w*$h -gt 12000000) {
            throw 'Maximum 4096 per side and 12 million pixels.'
        }
        # Flatten transparency onto the dark theme and omit source metadata.
        $flat=[Drawing.Bitmap]::new($w,$h,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $canvas=[Drawing.Graphics]::FromImage($flat)
        $canvas.Clear([Drawing.Color]::FromArgb(13,17,24))
        $canvas.DrawImageUnscaled($image,0,0)
        $canvas.Dispose()
        $canvas=$null
        $jpeg=[Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' } | Select-Object -First 1
        $encoding=[Drawing.Imaging.EncoderParameters]::new(1)
        $encoding.Param[0]=[Drawing.Imaging.EncoderParameter]::new([Drawing.Imaging.Encoder]::Quality,[long]90)
        $outStream=[IO.File]::Open($Target,[IO.FileMode]::CreateNew)
        try {
            $flat.Save($outStream,$jpeg,$encoding)
            if ($outStream.Length -gt 12MB) { throw 'Embedded artwork exceeds 12 MiB. Resize the image.' }
        } finally { $outStream.Dispose() }
    } finally {
        foreach ($r in @($encoding,$canvas,$flat,$image,$file)) { if ($null -ne $r) { $r.Dispose() } }
    }
}

Assert-Folder $PSScriptRoot
$src="$PSScriptRoot\Launcher"
$manifest="$src\app.manifest"
Assert-File $manifest
$inputs=@('TBClient.cs','LauncherWindow.cs','ServerWindow.cs','ServerFeed.cs','PackTrust.cs','PackUpdater.cs','PlayerSession.cs','HudSettings.cs','MenuStyle.cs','RadarStyle.cs','SceneArt.cs','HudWindow.cs')
$windir=[Environment]::GetFolderPath('Windows')
$framework="$windir\Microsoft.NET\Framework64\v4.0.30319"
if (![IO.File]::Exists("$framework\csc.exe")) { $framework="$windir\Microsoft.NET\Framework\v4.0.30319" }
$csc="$framework\csc.exe"
Assert-File $csc

# Keep all compiler-owned paths and the assembly name constant. Resource names
# are relative to the private working directory even on paths with commas.
$options=@('/nologo','/noconfig','/langversion:5','/codepage:65001','/target:winexe',
    '/platform:anycpu','/optimize+','/main:TBClientLauncher.Program','/out:TBClient.exe',
    '/win32icon:TBClient.ico',"/win32manifest:$manifest")
foreach ($name in @('System','System.Core','System.Security','System.Web.Extensions',
    'System.Windows.Forms','System.Drawing','System.Xml','System.Runtime.Serialization')) {
    $lib="$framework\$name.dll"
    if (![IO.File]::Exists($lib)) {
        $gac="$windir\Microsoft.NET\assembly\GAC_MSIL\$name"
        Assert-Folder $gac
        $matchesFound=@([IO.Directory]::GetDirectories($gac,'v4.0_4.0.0.0__*'))
        if ($matchesFound.Count -ne 1) { throw "Cannot resolve .NET Framework 4.8 library: $name.dll" }
        $lib="$($matchesFound[0])\$name.dll"
    }
    Assert-File $lib
    $options+="/reference:$lib"
}
foreach ($name in $inputs) {
    Assert-File "$src\$name"
    $options+="$src\$name"
}

$output="$PSScriptRoot\out-240"
if (!(Test-Entry $PSScriptRoot 'out-240')) { [void][IO.Directory]::CreateDirectory($output) }
Assert-Folder $output
if ($modern) {
    $panel="$PSScriptRoot\upstream-240\out\bin\Release\cstrike\cl_dlls\GameUI.dll"
    Assert-File $panel
    if ((Get-FileHash -LiteralPath $panel).Hash -cne $ModernHash) { throw 'Different Modern GameUI build.' }
    $output=Join-Path $output 'modern'
    [void][IO.Directory]::CreateDirectory($output)
    Assert-Folder $output
}
$target="$output\TBClient.exe"
$leaf='.launcher-'+[guid]::NewGuid().ToString('N')
$stage="$output\$leaf"
$built="$stage\TBClient.exe"
$backup="$stage\previous.exe"
if (Test-Entry $output $leaf) { throw 'Build directory collision.' }
[void][IO.Directory]::CreateDirectory($stage)
Assert-Folder $stage
try {
    if ($modern) {
        Assert-File "$PSScriptRoot\Modern240\ModernCards.cs"
        $options+='/define:TB_MODERN_240'
        $options+="$PSScriptRoot\Modern240\ModernCards.cs"
        # The separate executable pins one build, independently of any editable marker.
        $cs='namespace TBClientLauncher { internal static class ModernBuild { internal const string Folder="TBClient-Modern-240"; internal const string MenuHash="'+$ModernHash+'"; } }'
        [IO.File]::WriteAllText("$stage\ModernBuild.cs",$cs,[Text.Encoding]::ASCII)
        $options+="$stage\ModernBuild.cs"
    }
    New-LauncherIcon "$stage\TBClient.ico"
    $sheet="$PSScriptRoot\art\modern.jpg.b64"
    Assert-File $sheet
    $picture=[Convert]::FromBase64String([IO.File]::ReadAllText($sheet))
    $hasher=[Security.Cryptography.SHA256]::Create()
    try { $sum=[BitConverter]::ToString($hasher.ComputeHash($picture)).Replace('-','') }
    finally { $hasher.Dispose() }
    if ($sum -ne '54c1fd49cee42c474fd882a4afec2e17424c1c6050975b65ff28fe90461e3985') { throw 'Unexpected scene artwork.' }
    [IO.File]::WriteAllBytes("$stage\Scenes.jpg",$picture)
    $options+='/resource:Scenes.jpg,TBClient.Scenes'

    if ($PSBoundParameters.ContainsKey('Artwork')) {
        Export-Artwork $Artwork "$stage\Harbor.jpg"
        $options+='/resource:Harbor.jpg,TBClient.Harbor'
    }
    Push-Location -LiteralPath $stage
    try {
        & $csc @options
        if ($LASTEXITCODE -ne 0) { throw "Compilation failed with exit code $LASTEXITCODE." }
    } finally { Pop-Location }
    Assert-File $built
    if ([Reflection.AssemblyName]::GetAssemblyName($built).Name -cne 'TBClient') {
        throw 'Unexpected launcher assembly name.'
    }
    # Render the actual off-screen dialog with a disposable test path before
    # replacing the previous executable. Never start a game or save settings.
    Add-Type -AssemblyName System.Windows.Forms
    $asm=[Reflection.Assembly]::Load([IO.File]::ReadAllBytes($built))
    $sceneType=$asm.GetType('TBClientLauncher.SceneArt',$true)
    $formType=$asm.GetType('TBClientLauncher.HudWindow',$true)
    $sheetArt=[Activator]::CreateInstance($sceneType)
    $preview=$null
    $surface=$null
    try {
        $ctor=$formType.GetConstructor([Type[]]@([string],$sceneType))
        $preview=$ctor.Invoke([object[]]@($stage,$sheetArt))
        if ($preview.Controls.Count -lt 25) { throw 'Incomplete HUD window.' }
        $surface=[Drawing.Bitmap]::new($preview.Width,$preview.Height)
        $preview.DrawToBitmap($surface,[Drawing.Rectangle]::new(0,0,$surface.Width,$surface.Height))
        Write-Host '[OK] HUD preview, settings controls and bundled scene artwork.'
    } finally {
        if ($null -ne $surface) { $surface.Dispose() }
        if ($null -ne $preview) { $preview.Dispose() }
        $sheetArt.Dispose()
    }
    $hash=(Get-FileHash -LiteralPath $built -Algorithm SHA256).Hash
    Assert-Folder $output
    if (Test-Entry $output 'TBClient.exe') {
        Assert-File $target
        try { [IO.File]::Replace($built,$target,$backup) }
        catch {
            if (Test-Entry $stage 'previous.exe') {
                Assert-File $backup
                if (!(Test-Entry $output 'TBClient.exe')) { [IO.File]::Move($backup,$target) }
                else { Write-Warning "Previous launcher retained at $backup" }
            }
            throw
        }
    } else { [IO.File]::Move($built,$target) }
    Assert-File $target
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -cne $hash) {
        throw "Launcher changed during installation. Check $stage before retrying."
    }
    if (Test-Entry $stage 'previous.exe') { Assert-File $backup; [IO.File]::Delete($backup) }
    Write-Host "Built: $target"
    Write-Host "SHA256: $hash"
    if ($DesktopShortcut) { New-TBDesktopShortcut $target }
} finally {
    try {
        Assert-Folder $stage
        foreach ($fileName in @('TBClient.exe','TBClient.ico','Harbor.jpg','Scenes.jpg','ModernBuild.cs')) {
            if (Test-Entry $stage $fileName) {
                Assert-File "$stage\$fileName"
                [IO.File]::Delete("$stage\$fileName")
            }
        }
        [IO.Directory]::Delete($stage,$false)
    } catch { Write-Warning "Check temporary build files at $stage" }
}
