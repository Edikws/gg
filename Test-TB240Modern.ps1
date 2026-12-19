#requires -Version 5.1
# Build and run an isolated Modern preview. Nothing is published.
[CmdletBinding()]
param([switch]$BuildOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$local=[Environment]::GetFolderPath('LocalApplicationData')
$source="$local\TBClient-Test-240"
$game="$local\TBClient-Modern-240"
$ui='cstrike\cl_dlls\GameUI.dll'
$out="$PSScriptRoot\out-240"
$dll="$PSScriptRoot\upstream-240\out\bin\Release\$ui"
$launcher="$out\modern\TBClient.exe"
if ($env:OS -ne 'Windows_NT') { throw 'Use Windows PowerShell 5.1.' }
if (Get-Process TBClient,cstrike,hl -ErrorAction SilentlyContinue) { throw 'Close the game and TBClient first.' }

function Assert-Local([string]$Path) {
    $item=Get-Item -LiteralPath $Path -Force
    while ($null -ne $item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $($item.FullName)" }
        if ($item -is [IO.FileInfo]) { $item=$item.Directory } else { $item=$item.Parent }
    }
}
function Digest([string]$Path) {
    Assert-Local $Path
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
function Test-Cards {
    $csc="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    if (![IO.File]::Exists($csc)) { $csc="$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe" }
    $test="$out\test-cards-$([guid]::NewGuid().ToString('N')).exe"
    try {
        & $csc /nologo /target:exe /codepage:65001 /langversion:5 "/out:$test" "$PSScriptRoot\Launcher\ServerFeed.cs" "$PSScriptRoot\Modern240\ModernCards.cs" "$PSScriptRoot\Modern240\ModernCardsTests.cs"
        if ($LASTEXITCODE -ne 0) { throw 'Cannot compile the card tests.' }
        & $test
        if ($LASTEXITCODE -ne 0) { throw 'Card tests failed.' }
    } finally { if ([IO.File]::Exists($test)) { [IO.File]::Delete($test) } }
}
function New-ModernShortcut {
    $desktop=[Environment]::GetFolderPath('DesktopDirectory')
    Assert-Local $desktop
    $path=Join-Path $desktop 'TBClient 2.4 - Modern.lnk'
    $shell=New-Object -ComObject WScript.Shell
    $argsText='--game "'+$game+'"'
    if (!(Test-Path -LiteralPath $path)) {
        $temp=Join-Path $desktop ('.tb240-'+[guid]::NewGuid().ToString('N')+'.lnk')
        $link=$shell.CreateShortcut($temp)
        $link.TargetPath=$launcher
        $link.Arguments=$argsText
        $link.WorkingDirectory=$game
        $link.Description='TBClient Modern 2.4.0'
        $link.Save()
        try { [IO.File]::Move($temp,$path) }
        finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    }
    Assert-Local $path
    $saved=$shell.CreateShortcut($path)
    if ($saved.TargetPath -ne $launcher -or $saved.Arguments -ne $argsText -or $saved.WorkingDirectory -ne $game) {
        throw "Unexpected shortcut. Preserved: $path"
    }
    Write-Host "[OK] Desktop shortcut: $path"
}

Assert-Local $PSScriptRoot
Assert-Local $out
$native=Digest "$source\$ui"
if ($native -ne 'A958CD838426C13EC1EBFFCBE66F644BDA319C1DECB13B9814E9C3AB1CD300CA') {
    throw 'Expected a working 2.4.0 native installation. No changes.'
}
if (Test-Path -LiteralPath "$PSScriptRoot\upstream-240") { Assert-Local "$PSScriptRoot\upstream-240" }
Test-Cards

# Reuse only the same build with an unchanged panel and build recipe. Linking
# from scratch can change the DLL timestamp even when inputs are identical.
$stamp="$out\modern-compile.txt"
$inputs=@('Build-Modern.cmd','modern-240.patch','ModernPanel.inc','CardBridge.inc','CardData.h')
$fingerprint=($inputs | ForEach-Object { Digest "$PSScriptRoot\Modern240\$_" }) -join '-'
$reuse=$false
if ([IO.File]::Exists($stamp) -and [IO.File]::Exists($dll)) {
    Assert-Local $stamp
    $reuse=([IO.File]::ReadAllText($stamp) -ceq ($fingerprint+' '+(Digest $dll)))
}
if (!$reuse) {
    if (Test-Path -LiteralPath $game) {
        throw "Existing Modern copy preserved. Move it aside before testing a different build: $game"
    }
    $log="modern-$([guid]::NewGuid().ToString('N')).log"
    Write-Host "[Modern] Building GameUI only. First build can take several minutes. Log: $out\$log"
    $cmd='/d /s /c "Modern240\Build-Modern.cmd > out-240\'+$log+' 2>&1"'
    $build=Start-Process -FilePath $env:ComSpec -ArgumentList $cmd -WorkingDirectory $PSScriptRoot -NoNewWindow -Wait -PassThru
    if ($build.ExitCode -ne 0) {
        Get-Content -LiteralPath "$out\$log" -Tail 120 | Select-String 'fatal|error|FAILED:|\[ERROR\]|CMake Error' | Select-Object -First 8 | ForEach-Object { Write-Host $_.Line }
        Get-Content -LiteralPath "$out\$log" -Tail 6 | ForEach-Object { Write-Host $_ }
        throw "Cannot build Modern. See $out\$log"
    }
    $hash=Digest $dll
    if (Test-Path -LiteralPath $stamp) { Assert-Local $stamp }
    [IO.File]::WriteAllText($stamp,($fingerprint+' '+$hash),[Text.Encoding]::ASCII)
} else { $hash=Digest $dll }
if (![Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes($dll)).Contains('2.4.0  /  MODERN R3.2')) {
    throw 'GameUI is missing the Modern 2.4.0 label.'
}
Write-Host "[Modern] GameUI SHA256 $hash"
if (!$BuildOnly) { & "$PSScriptRoot\Modern240\New-ModernCopy.ps1" -ExpectedHash $hash }
& "$PSScriptRoot\Build-TBLauncher.ps1" -ModernHash $hash
if ($BuildOnly) { Write-Host '[OK] Build only. No copy or launch.'; return }
if ((Digest "$game\$ui") -ne $hash -or (Digest "$source\$ui") -ne $native) { throw 'GameUI changed during preparation.' }

$eventName='Local\TB240Ready'+[guid]::NewGuid().ToString('N')
$signal=[Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$eventName)
try {
    $info=[Diagnostics.ProcessStartInfo]::new($launcher,('--game "'+$game+'"'))
    $info.WorkingDirectory=$game
    $info.UseShellExecute=$false
    $info.EnvironmentVariables['TB240_READY']=$eventName
    Write-Host '[Modern] Click Play in the launcher. Waiting for the first in-game card.'
    $process=[Diagnostics.Process]::Start($info)
    try {
        for ($i=0; $i -lt 180; $i++) {
            if ($signal.WaitOne(1000)) {
                if ($process.WaitForExit(2500) -and $process.ExitCode -ne 0) { throw 'Early exit after first frame.' }
                if ((Digest "$game\$ui") -ne $hash) { throw 'Menu changed during launch.' }
                Write-Host '[Modern] First in-game card drawn. GameUI verified.'
                New-ModernShortcut
                return
            }
            if ($process.HasExited) {
                Write-Host "[Modern] Launcher exit $($process.ExitCode). No first card detected. Native shortcut preserved."
                exit 10
            }
        }
        Write-Warning 'No menu confirmation in 3 minutes. No processes stopped. Original shortcut preserved.'
        exit 11
    } finally { $process.Dispose() }
} finally { $signal.Dispose() }
