param([Parameter(Mandatory=$true)][string]$Stage)
# Windows PowerShell 5.1. Create a selectable VGUI theme in the test copy only.
$ErrorActionPreference = 'Stop'
# Only a fresh staging directory created by Install-TB240.ps1 is allowed.
if ([IO.Path]::GetDirectoryName($Stage) -ne [Environment]::GetFolderPath('LocalApplicationData') -or
    [IO.Path]::GetFileName($Stage) -cnotmatch '\Atb240-[a-f0-9]{32}\z' -or
    ![IO.File]::Exists("$Stage\cstrike.exe") -or
    [IO.File]::ReadAllText("$Stage\tb-base-240.txt") -cne 'TBClient-Menu-240-v1') {
    throw 'Use Install-TB240.ps1 for a fresh test installation.'
}
$root = $Stage
$folder = Join-Path $root 'cstrike\resource\schemes'
$base = Join-Path $folder 'TrackerScheme_ClassicPlus.res'
$target = Join-Path $folder 'TrackerScheme_TopBoost.res'
if (!(Test-Path -LiteralPath $base -PathType Leaf)) { throw "Missing Classic Plus: $base" }
if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close the game first.' }
$encoding = [Text.Encoding]::GetEncoding(28591)
$source = $encoding.GetString([IO.File]::ReadAllBytes($base))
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
# The 2.4.0 mod can use different color values or quoted property names.
$required = @{
    'ListPanel.BgColor'='18 20 25 255'
    'PropertySheet.SelectedTextColor'='255 149 62 255'
    'Frame.BgColor'='33 36 43 255'
}
foreach ($key in $required.Keys) {
    $pattern='(?m)^([ \t]*"?'+[regex]::Escape($key)+'"?[ \t]+)"[^"\r\n]+"'
    if ([regex]::Matches($source,$pattern).Count -ne 1) {
        Write-Warning "Keeping the original 2.4.0 theme. Cannot identify $key."
        return
    }
    $source=[regex]::Replace($source,$pattern,('$1"'+$required[$key]+'"'))
}
if (Test-Path -LiteralPath $target) {
    if ($encoding.GetString([IO.File]::ReadAllBytes($target)) -cne $source) {throw "Existing custom file preserved: $target"}
} else {
    $stream = [IO.File]::Open($target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write)
    try {
        $bytes = $encoding.GetBytes($source)
        $stream.Write($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
}
if ($encoding.GetString([IO.File]::ReadAllBytes($target)) -cne $source) { throw 'Theme verification failed.' }
# Set a copy of the palette as the default without touching the source game.
$active=Join-Path $Stage 'cstrike\resource\TrackerScheme.res'
[IO.File]::SetAttributes($active,[IO.FileAttributes]::Normal)
[IO.File]::Copy($target,$active,$true)
Write-Host '[OK] Top Boost theme ready.'
