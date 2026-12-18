# Windows PowerShell 5.1. Create a selectable VGUI theme in the test copy only.
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'TBClient-Test-010'
$folder = Join-Path $root 'cstrike\resource\schemes'
$base = Join-Path $folder 'TrackerScheme_ClassicPlus.res'
$target = Join-Path $folder 'TrackerScheme_TopBoost.res'
if (!(Test-Path -LiteralPath $base -PathType Leaf)) { throw "Missing Classic Plus: $base" }
if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close the game first.' }
$encoding = [Text.Encoding]::GetEncoding(28591)
$source = [IO.File]::ReadAllText($base,$encoding)
$palette = @{
    '76 88 68'='33 36 43'
    '62 70 55'='18 20 25'
    '57 65 50'='23 26 32'
    '136 145 128'='77 83 95'
    '40 46 34'='12 14 18'
    '96 108 88'='47 52 62'
    '50 60 44'='24 27 33'
    '90 106 80'='52 58 68'
    '196 181 80'='255 149 62'
    '192 186 80'='255 149 62'
    '142 137 35'='172 69 6'
}
foreach ($key in $palette.Keys) {
    $source = $source.Replace(('"' + $key + ' 255"'),('"' + $palette[$key] + ' 255"'))
}
$source = $source -replace '(?m)^(\s*(?:MainMenu|Button)\.ArmedTextColor\s+)"White"', '$1"255 149 62 255"'
if ($source -notmatch 'ListPanel\.BgColor\s+"18 20 25 255"' -or
    $source -notmatch 'PropertySheet\.SelectedTextColor\s+"255 149 62 255"' -or
    $source -notmatch 'Frame\.BgColor\s+"33 36 43 255"') {
    throw 'Unexpected Classic Plus palette. Nothing written.'
}
if (Test-Path -LiteralPath $target) {
    if ([IO.File]::ReadAllText($target,$encoding) -cne $source) {throw "Existing custom file preserved: $target"}
} else {
    $stream = [IO.File]::Open($target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write)
    try {
        $bytes = $encoding.GetBytes($source)
        $stream.Write($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
}
if ([IO.File]::ReadAllText($target,$encoding) -cne $source) { throw 'Theme verification failed.' }
Write-Host '[OK] Top Boost theme installed. Select Top Boost in Color Scheme, apply and restart.'
