#requires -Version 5.1
# Run interactively on the publisher PC. Only closed sessions can be matched.
# Stage ONLY the two diagnostic scripts, envelope and menu on the specified nDirect VDS.
# No publication, service restart, game launch or database writes.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$Vds,
    [ValidateRange(1,2147483647)][int]$Revision=1,
    [ValidateRange(1,168)][int]$Hours=1
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ip=$null
if (![Net.IPAddress]::TryParse($Vds,[ref]$ip) -or
    $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
    $ip.ToString() -cne $Vds) { throw 'Use the IPv4 address of your nDirect VDS.' }
$scp=(Get-Command scp.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$ssh=(Get-Command ssh.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$root=[Environment]::GetFolderPath('LocalApplicationData')
$game=Join-Path $root 'TBClient-Test-240'
$marker=Join-Path $game 'tb-base-240.txt'
if (![IO.File]::Exists($marker) -or [IO.File]::ReadAllText($marker).Trim() -cne 'TBClient-Menu-240-v1') {
    throw 'Install the isolated TBClient 2.4.0 test copy before checking its services.'
}
$sharePath=Join-Path $root 'TBClientProfile\240\sharing.txt'
$enabled=[IO.File]::Exists("$game\tb-collector.enabled") -and
    [IO.File]::Exists($sharePath) -and [IO.File]::ReadAllText($sharePath).Trim() -ceq 'Yes'
if (Get-Process cstrike,TBClient -ErrorAction SilentlyContinue) {
    Write-Host 'Continuing. An open session may appear as missing_exit until the game closes.'
}
$pack="$root\TBClientPublisher\menu-240\pack-$Revision"
# Check the package with the actual 2.4.0 launcher before using its fixed file list.
& "$PSScriptRoot\Test-TBLauncher.ps1" -LocalOnly -Revision $Revision
$manifest=[IO.File]::ReadAllBytes("$pack\release.json")
$envelope=ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($manifest))
$doc=ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($envelope.payload)))
$digest=[string]$doc.files[0].sha256
if ($digest -cnotmatch '\A[a-f0-9]{64}\z' -or $doc.channel -cne 'TBClient-Menu-240-v1' -or
    $doc.revision -ne $Revision -or $doc.files.Count -ne 1 -or
    $doc.files[0].size -lt 1 -or $doc.files[0].size -gt 65536 -or $doc.files[0].path -cne 'cstrike/resource/GameMenu.res') { throw 'Unexpected package.' }
$leaf='tb240-check-'+[guid]::NewGuid().ToString('N')
$local=Join-Path $root $leaf
$remote="/root/$leaf"
$target="root@$Vds"
$publicFiles=@('tb240-publish.py','tb240-native-check.py','release.json',"files/$digest.bin")
New-Item -ItemType Directory -Path $local -ErrorAction Stop | Out-Null
New-Item -ItemType Directory -Path "$local\files" -ErrorAction Stop | Out-Null
$checks=@()
foreach ($file in $publicFiles) {
    $from=if ($file.EndsWith('.py')) { $PSScriptRoot } else { $pack }
    $item=Get-Item -LiteralPath (Join-Path $from $file) -Force
    if ($item -isnot [IO.FileInfo] -or $item.Length -gt 128KB -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unexpected file: $file" }
    $copy=Join-Path $local $file
    [IO.File]::Copy($item.FullName,$copy,$false)
    $hash=(Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($file.EndsWith('.bin') -and $hash -cne $digest) { throw 'Menu changed during staging.' }
    if ($file -eq 'release.json' -and
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($copy)) -cne [Convert]::ToBase64String($manifest)) {
        throw 'Manifest changed during staging.'
    }
    $checks+="'$hash  $file'"
}
Write-Host "Private staging folder: $remote"
Write-Host "Transferring two scripts, release.json and one menu blob to $target."
# No recursive copy of the publisher directory or of an existing game.
& $scp -r $local ($target+':/root/')
if ($LASTEXITCODE -ne 0) { throw 'SCP failed. No checks started.' }
$command="cd $remote && printf '%s\n' "+($checks -join ' ')+" | sha256sum -c - && python3 -I tb240-native-check.py --hours $Hours && python3 -I tb240-publish.py --check $remote"
& $ssh $target $command
if ($LASTEXITCODE -ne 0) { throw 'VDS check failed. Nothing published.' }
Write-Host "TBClient 2.4.0 sharing enabled: $enabled"
Write-Host "[OK] Checked only. No release published. Private folder: $remote"
