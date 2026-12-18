# Windows PowerShell 5.1. Only the TBClient test copy is modified.
param([switch]$Undo)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'TBClient-Test-010'
if (!(Test-Path -LiteralPath "$root\cstrike.exe")) { throw "Missing test copy: $root" }
if (Get-Process cstrike -ErrorAction SilentlyContinue) { throw 'Close cstrike.exe first.' }
$backup = Join-Path $root 'tb-backup-010'
$config = Join-Path $root 'platform\config'
$master = Join-Path $config 'MasterServer.vdf'
$theme = Join-Path $root 'cstrike\resource\TrackerScheme.res'
$old = Join-Path $backup 'MasterServer.vdf'
$colors = Join-Path $backup 'TrackerScheme.res'
$marker = Join-Path $backup 'ready'
if ($Undo) {
    if (!(Test-Path -LiteralPath $marker)) { throw 'No complete backup.' }
    Copy-Item -LiteralPath $colors -Destination $theme -Force
    if (Test-Path -LiteralPath $old) {
        Copy-Item -LiteralPath $old -Destination $master -Force
    } elseif (Test-Path -LiteralPath $master) {
        if ((Get-Content -Raw -LiteralPath $master) -notmatch 'ms\.top-boost\.net:27011') {throw 'Master changed externally. Review it manually.'}
        Remove-Item -LiteralPath $master
    }
    Write-Host '[OK] Original theme and master restored.'
    return
}
$encoding = [Text.Encoding]::GetEncoding(28591)
$source = [IO.File]::ReadAllText($theme,$encoding)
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
if (!$source.Contains('"255 149 62 255"') -or !$source.Contains('"18 20 25 255"')) {throw 'Unknown TrackerScheme. No changes made.'}
if (!(Test-Path -LiteralPath $marker)) {
    New-Item -ItemType Directory -Path $backup | Out-Null
    Copy-Item -LiteralPath $theme -Destination $colors
    if (Test-Path -LiteralPath $master) { Copy-Item -LiteralPath $master -Destination $old }
    [IO.File]::WriteAllText($marker,'ready')
}
$vdf = @'
"MasterServer"
{
    "Selected" "0"
    "CacheServers" "false"
    "Servers"
    {
        "TopBoost"
        {
            "address" "ms.top-boost.net:27011"
            "site" "https://top-boost.net/"
            "region" "0xFF"
        }
    }
}
'@
[IO.Directory]::CreateDirectory($config) | Out-Null
[IO.File]::WriteAllText($master,$vdf,[Text.Encoding]::ASCII)
[IO.File]::WriteAllText($theme,$source,$encoding)
if ([IO.File]::ReadAllText($master) -ne $vdf -or [IO.File]::ReadAllText($theme,$encoding) -ne $source) {throw 'Verification failed. Run with -Undo.'}
Write-Host '[OK] Test master and palette written. Network response not tested.'
Write-Host "Backup: $backup"
