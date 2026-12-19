#requires -Version 5.1
# Local UI only. The game reads cl_radartype on dialog open and applies it on OK.
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$Game=(Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TBClient-Test-240'),
    [switch]$Restore
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Assert-Plain([IO.FileSystemInfo]$Entry) {
    $Entry.Refresh()
    if (!$Entry.Exists -or ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing file or unexpected link: $($Entry.FullName)"
    }
}
function Assert-Closed {
    if (Get-Process cstrike,hl,TBClient -ErrorAction SilentlyContinue) {
        throw 'Close the game and TBClient first.'
    }
}
function Get-Digest([string]$File) {
    Assert-Plain ([IO.FileInfo]::new($File))
    return (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash
}

# Preserve bytes in legacy ANSI, Windows-1251 and UTF-8 prompts. Only ASCII is inserted.
$latin=[Text.Encoding]::GetEncoding(28591)
function Read-Layout([string]$Text) {
    if ($Text.Length -gt 262144 -or $Text -match '[\x00-\x08\x0B\x0C\x0E-\x1F]') { return }
    # Keep original offsets. Do not treat // or braces in quoted prompts as syntax.
    $mask=[Text.RegularExpressions.MatchEvaluator]{
        param($m)
        if ($m.Value.StartsWith('//')) { return (' ' * $m.Length) }
        return $m.Value
    }
    $plain=[regex]::Replace($Text,'"[^"\r\n]*"|//[^\r\n]*',$mask)
    $header=[regex]::Match($plain,'(?i)\A\s*VERSION\s+1\.0\s+DESCRIPTION\s+INFO_OPTIONS\s*\{')
    if (!$header.Success) { return }
    $value='(?:"[^"\r\n]{0,1023}"|[^\s{}"/]{1,255})'
    $number='[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)'
    $type="(?:BOOL|STRING|OBSOLETE|NUMBER\s+$number\s+$number|LIST(?:\s+$value\s+$value)+)"
    $pattern='(?i)\G\s*(?<row>(?<name>"[^"\r\n]{1,127}"|[A-Za-z_][A-Za-z_0-9]*)\s*\{\s*' +
        '"[^"\r\n]{1,255}"\s*\{\s*' + $type + '\s*\}\s*\{\s*' + $value + '\s*\}\s*(?:SetInfo\s*)?\})'
    $row=[regex]::new($pattern,[Text.RegularExpressions.RegexOptions]::None,[TimeSpan]::FromMilliseconds(300))
    $end=[regex]'\G\s*(?<close>\})\s*\z'
    $pos=$header.Length
    $found=$null
    while ($pos -lt $plain.Length) {
        $last=$end.Match($plain,$pos)
        if ($last.Success) {
            return [pscustomobject]@{ Close=$last.Groups['close'].Index; Radar=$found }
        }
        $entry=$row.Match($plain,$pos)
        if (!$entry.Success) { return }
        if ($entry.Groups['name'].Value.Trim('"') -eq 'cl_radartype') {
            if ($null -ne $found) { return }
            $found=$entry.Groups['row']
        }
        $pos+=$entry.Length
    }
}
function Has-RadarLabels([string]$Root) {
    $folder=[IO.DirectoryInfo]::new("$Root\cstrike\resource")
    if (!$folder.Exists) { return $false }
    Assert-Plain $folder
    foreach ($language in 'english','russian') {
        $file=[IO.FileInfo]::new("$($folder.FullName)\cstrike_$language.txt")
        if (!$file.Exists -or $file.Length -gt 4MB) { return $false }
        Assert-Plain $file
        # ReadAllText detects the UTF-16 BOM on GoldSrc localization files.
        $labels=[IO.File]::ReadAllText($file.FullName)
        foreach ($key in 'RadarType','Transparent','Solid') {
            if ($labels -notmatch ('(?m)^[ \t]*"Cstrike_'+$key+'"[ \t]+"[^"\r\n]+"')) { return $false }
        }
    }
    return $true
}
function New-RadarRow([bool]$Localized,[string]$Eol) {
    $title='Radar type'
    $clear='Transparent'
    $solid='Solid'
    if ($Localized) {
        $title='#Cstrike_RadarType'
        $clear='#Cstrike_Transparent'
        $solid='#Cstrike_Solid'
    }
    $lines=@(
        '    "cl_radartype"', '    {', ('        "' + $title + '"'), '        {', '            LIST',
        ('            "' + $clear + '" "0"'), ('            "' + $solid + '" "1"'),
        '        }', '        { "0" }', '    }', '', ''
    )
    return $lines -join $Eol
}

$root=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TBClient-Test-240'
if ($env:OS -ne 'Windows_NT' -or $root -notmatch '\A[A-Za-z]:\\' -or
    ![string]::Equals($Game.TrimEnd('\'),$root,[StringComparison]::OrdinalIgnoreCase) -or
    [IO.DriveInfo]::new($root.Substring(0,3)).DriveType -ne [IO.DriveType]::Fixed) {
    throw 'Only the isolated local TBClient-Test-240 copy is supported.'
}
Assert-Closed
$dir=[IO.DirectoryInfo]::new("$root\cstrike\cl_dlls")
while ($null -ne $dir) { Assert-Plain $dir; $dir=$dir.Parent }
$marker="$root\tb-base-240.txt"
Assert-Plain ([IO.FileInfo]::new($marker))
if ([IO.File]::ReadAllText($marker).Trim() -cne 'TBClient-Menu-240-v1' -or
    (Get-Digest "$root\cstrike\cl_dlls\GameUI.dll") -ne 'A958CD838426C13EC1EBFFCBE66F644BDA319C1DECB13B9814E9C3AB1CD300CA') {
    throw 'Expected the original 2.4.0 GameUI and marker.'
}
$file=[IO.FileInfo]::new("$root\cstrike\user.scr")
if (!$file.Exists -or $file.Length -gt 262144) { Write-Warning 'Missing or oversized cstrike\user.scr. Nothing changed.'; return }
$target=$file.FullName
$before=Get-Digest $target
$text=$latin.GetString([IO.File]::ReadAllBytes($target))
try { $layout=Read-Layout $text }
catch [Text.RegularExpressions.RegexMatchTimeoutException] { $layout=$null }
if ($null -eq $layout) { Write-Warning 'Unknown or ambiguous user.scr layout. Nothing changed.'; return }
$backups=@([IO.Directory]::GetFiles($root,'tb240-radar-*.bak'))
if (!$Restore) {
    if ($null -ne $layout.Radar) { Write-Host '[OK] Existing cl_radartype preserved. Nothing changed.'; return }
    if ($backups.Count) { Write-Warning 'Previous radar backup found. Nothing changed.'; return }
    $eol=if ($text.Contains([Environment]::NewLine)) { [Environment]::NewLine } else { [string][char]10 }
    $localized=Has-RadarLabels $root
    $row=New-RadarRow $localized $eol
    $result=$text.Insert($layout.Close,$row)
    $backup="$root\tb240-radar-$before.bak"
} else {
    if ($backups.Count -ne 1 -or $null -eq $layout.Radar) { Write-Warning 'No unique installed radar change to restore.'; return }
    $saved=$backups[0]
    $signature=[regex]::Match([IO.Path]::GetFileName($saved),'^tb240-radar-([A-F0-9]{64})\.bak$')
    if (!$signature.Success -or (Get-Digest $saved) -ne $signature.Groups[1].Value) { throw 'Backup integrity check failed.' }
    $original=$latin.GetString([IO.File]::ReadAllBytes($saved))
    $base=Read-Layout $original
    if ($null -eq $base -or $null -ne $base.Radar) { throw 'Unexpected backup layout.' }
    $eol=if ($original.Contains([Environment]::NewLine)) { [Environment]::NewLine } else { [string][char]10 }
    $result=$null
    foreach ($localized in $true,$false) {
        $row=New-RadarRow $localized $eol
        if ([string]::Equals($text,$original.Insert($base.Close,$row),[StringComparison]::Ordinal)) {
            $result=$original
            break
        }
        # The game rewrites all of user.scr on OK. Remove only our own recognized
        # row in that case, preserving any other settings the player has saved.
        $block=$layout.Radar
        $current=$text.Substring($block.Index,$block.Length)
        $canonical=$row.Trim() -replace '\s+',' '
        $alternate=$canonical.Replace('{ "0" }','{ "1" }')
        if (($current -replace '\s+',' ') -cin @($canonical,$alternate)) {
            $result=$text.Remove($block.Index,$block.Length)
            break
        }
    }
    if ($null -eq $result) { Write-Warning 'Radar entry has changed. Nothing restored.'; return }
    $backup="$root\tb240-before-restore-$([guid]::NewGuid().ToString('N')).bak"
}

$check=Read-Layout $result
if ($null -eq $check -or ($null -eq $check.Radar) -ne [bool]$Restore) { throw 'Radar layout check failed.' }
$tmp="$root\cstrike\.tb240-$([guid]::NewGuid().ToString('N')).tmp"
$stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try {
    try {
        $data=$latin.GetBytes($result)
        $stream.Write($data,0,$data.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    $after=Get-Digest $tmp
    Assert-Closed
    if ((Get-Digest $target) -ne $before -or (Test-Path -LiteralPath $backup)) { throw 'user.scr or backup changed. Retry.' }
    [IO.File]::Replace($tmp,$target,$backup)
    if ((Get-Digest $target) -ne $after -or (Get-Digest $backup) -ne $before) { throw "Verify user.scr and $backup" }
} finally {
    if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
}
if ($Restore) {
    [IO.File]::Move($saved,"$saved.restored-$([guid]::NewGuid().ToString('N'))")
    Write-Host '[OK] Radar setting removed. Other options preserved.'
} else {
    Write-Host '[OK] Radar type added to Multiplayer > Advanced.'
}
Write-Host "Backup: $backup"
