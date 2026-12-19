#requires -Version 5.1
# Local, read-only comparison. Never start the clients or copy files between them.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Clean240)
Set-StrictMode -Version 2
$ErrorActionPreference='Stop'

function Get-GameFolder([string]$Folder) {
    $Folder=$Folder.Trim().Trim('"').TrimEnd('\')
    if ($Folder -notmatch '^[a-zA-Z]:\\[^:]+$') { throw 'Use a local game folder.' }
    if ([IO.File]::Exists($Folder)) { $Folder=[IO.Path]::GetDirectoryName($Folder) }
    foreach ($path in @($Folder,"$Folder\gamefiles")) {
        if ([IO.Directory]::Exists("$path\cstrike\cl_dlls")) { return [IO.Path]::GetFullPath($path) }
    }
    throw 'Expected cstrike\cl_dlls inside the selected game folder.'
}
function Get-LocalFile([string]$Root,[string]$Name) {
    $path=Join-Path $Root $Name
    if (![IO.File]::Exists($path)) { return }
    $item=[IO.FileInfo]::new($path)
    $parent=$item.Directory
    while ($null -ne $parent) {
        if (($parent.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
        $parent=$parent.Parent
    }
    if (!($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $item }
}
function Read-Config([string]$Root,[string]$Name) {
    $item=Get-LocalFile $Root $Name
    if ($item -and $item.Length -gt 0 -and $item.Length -lt 128KB) {
        return [IO.File]::ReadAllText($item.FullName)
    }
    return ''
}
function Get-Summary([string]$Root,[string]$Name) {
    $item=Get-LocalFile $Root $Name
    if (!$item) { return '-' }
    if (!$item.Length) { return 'empty' }
    if ($Name -eq 'partner.id' -or $Name.EndsWith('.dat')) { return 'present' }
    if ($item.Length -gt 100MB) { return 'large' }
    $hash=(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
    return $hash.Substring(0,12)
}
function Get-Backend([string]$Root,[string]$Part) {
    $cfg=Read-Config $Root "platform\$Part\backend.json"
    if (!$cfg) { return '-' }
    try {
        $json=ConvertFrom-Json -InputObject $cfg
        $endpoints=foreach ($value in @($json.payload.addresses)) {
            $u=[Uri]$value
            if ($u.Host -in @('gc.top-boost.net','client.cs16nextclient.com','ms.top-boost.net') -and
                $u.Scheme -in @('http','https') -and $u.IsDefaultPort -and $u.AbsolutePath -in @('/','/gc','/gc/')) {
                $u.Scheme+'://'+$u.Host+$u.AbsolutePath
            } else { 'other' }
        }
        return ($endpoints -join ',')
    } catch { return 'unknown' }
}
function Get-BrowserFlags([string]$Root) {
    $cfg=Read-Config $Root 'cstrike\MiscellaneousSettings.vdf'
    $browser=Read-Config $Root 'platform\config\ServerBrowser.vdf'
    $values=@()
    foreach ($key in @('DisableAutoOpenServerBrowser','ServerBrowserInitialTab')) {
        if ($cfg -match ('"'+$key+'"\s+"([0-9]{1,2})"')) { $values+=$Matches[1] }
        else { $values+='-' }
    }
    $tab='-'
    if ($browser -match '"gamelist"\s+"(internet|favorites|history|unique|lan)"') { $tab=$Matches[1] }
    $flags='-'
    if ($browser -match '(?is)"(?:InternetGames|Internet)"\s*\{([^{}]*)\}') {
        $section=$Matches[1]
        $enabled=@()
        foreach ($key in @('NoFull','NoEmpty','NoPassword','ping')) {
            if ($section -match ('"'+$key+'"\s+"([1-9][0-9]{0,3})"')) { $enabled+=($key+'='+$Matches[1]) }
        }
        $flags=if ($enabled.Count) { $enabled -join ',' } else { 'none' }
    }
    return "autoOff=$($values[0]) initialTab=$($values[1]) tab=$tab filters=$flags"
}

$local=[Environment]::GetFolderPath('LocalApplicationData')
$roots=@((Get-GameFolder $Clean240),(Get-GameFolder "$local\TB250-source\gamefiles"),(Get-GameFolder "$local\TBClient-Test-250"))
if (@($roots | Select-Object -Unique).Count -ne 3) { throw 'Use three separate folders.' }
$names=@('Clean240','Stock250','TB250')
$files=@('cstrike.exe','next_engine_mini.dll','next_lib.dll','vgui2.dll','cstrike\cl_dlls\client_mini.dll',
    'cstrike\cl_dlls\GameUI.dll','valve\cl_dlls\GameUI.dll','platform\config\MasterServer.vdf',
    'platform\defaults\MasterServer.vdf','platform\config\ServerBrowser.vdf','platform\config\serverbrowser.dat',
    'cstrike\resource\GameMenu.res','partner.id')
'[Order] File                              Clean240     Stock250     TB250'
foreach ($f in $files) {
    $h=@(foreach ($root in $roots) { Get-Summary $root $f })
    '{0,-41} {1,-12} {2,-12} {3}' -f $f,$h[0],$h[1],$h[2]
}
for ($i=0;$i -lt $roots.Count;$i++) {
    $root=$roots[$i]
    "[Order] $($names[$i]) config=$(Get-Backend $root 'config') defaults=$(Get-Backend $root 'defaults')"
    "[Order] $($names[$i]) $(Get-BrowserFlags $root)"
}
'[OK] Local comparison only. No game started, files copied or settings changed.'
