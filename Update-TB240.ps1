#requires -Version 5.1
# Upgrade an existing pilot without recopying the game or publishing a menu.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$game=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TBClient-Test-240'
$module="$game\cstrike\cl_dlls\GameUI.dll"
$marker="$game\tb-base-240.txt"
if (Get-Process TBClient,cstrike,hl -ErrorAction SilentlyContinue) { throw 'Close TBClient and the game first.' }
if (!(Test-Path -LiteralPath $marker -PathType Leaf) -or
    [IO.File]::ReadAllText($marker).Trim() -cne 'TBClient-Menu-240-v1' -or
    (Get-FileHash -LiteralPath $module).Hash -ne 'A958CD838426C13EC1EBFFCBE66F644BDA319C1DECB13B9814E9C3AB1CD300CA') {
    throw 'Expected the isolated 2.4.0 installation with native GameUI.'
}
function Read-GameState {
    foreach ($name in @('cstrike.exe','next_engine_mini.dll','next_lib.dll','vgui2.dll',
        'cstrike\cl_dlls\client_mini.dll','cstrike\cl_dlls\GameUI.dll','cstrike\resource\GameMenu.res',
        'platform\config\backend.json','platform\config\ServerBrowser.vdf','partner.id','tb-pack-revision.txt')) {
        (Get-FileHash -LiteralPath (Join-Path $game $name)).Hash
    }
}
$before=(Read-GameState) -join ','
& "$PSScriptRoot\server_tests\Test-Customization.ps1" -Root $PSScriptRoot
& "$PSScriptRoot\server_tests\Test-ServerFeed.ps1" -Root $PSScriptRoot
& "$PSScriptRoot\Build-TBLauncher.ps1"
& "$PSScriptRoot\Test-TBLauncher.ps1" -OfflineInstall -Revision 1
& "$PSScriptRoot\Native240\Add-TB240Radar.ps1" -Game $game
if (((Read-GameState) -join ',') -cne $before) { throw 'Game, menu or browser changed. Close all games before retrying.' }
& "$PSScriptRoot\Build-TBLauncher.ps1" -ShortcutOnly
Write-Host '[OK] TBClient 2.4.0 v0.1.6. Menu, crosshair and radar controls ready.'
Write-Host '[OK] Game modules, signed menu and server browser unchanged. No publication.'
