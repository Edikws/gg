#requires -Version 5.1
# Inspect the public Search list and a local, optional NextClient cache.
# No game launch, A2S probes, registry, upload or edits. Cache order is NOT display order.
[CmdletBinding()]
param([switch]$SelfTest)
Set-StrictMode -Version 2
$ErrorActionPreference='Stop'

function Read-TB250Search([string]$Text) {
    if (!$Text -or $Text.Length -gt 262144) { throw 'Check the Search response size.' }
    $Text=$Text.TrimStart([char]0xFEFF)
    foreach ($row in ($Text -split '\r?\n')) {
        $address=$row.Trim()
        if (!$address) { continue }
        if (!($address -cmatch '^((?:[0-9]{1,3}\.){3}[0-9]{1,3}):([1-9][0-9]{0,4})$')) {
            throw 'Expected plain IPv4:port lines from Search.'
        }
        $ip=$null
        if (![Net.IPAddress]::TryParse($Matches[1],[ref]$ip) -or $ip.ToString() -cne $Matches[1] -or
            [int]$Matches[2] -gt 65535) { throw 'Invalid Search address.' }
        $address
    }
}
function Read-TB250Cache([byte[]]$Data) {
    # Public FileMasterClient.cpp uses host-order uint32 IP followed by uint16 port on x86.
    if (!$Data.Length -or $Data.Length -gt 60000 -or ($Data.Length % 6)) { throw 'Unknown cache format.' }
    for ($i=0; $i -lt $Data.Length; $i+=6) {
        $port=[BitConverter]::ToUInt16($Data,$i+4)
        '{0}.{1}.{2}.{3}:{4}' -f $Data[$i+3],$Data[$i+2],$Data[$i+1],$Data[$i],$port
    }
}
function Get-TB250Counts([string[]]$List) {
    $table=@{}
    foreach ($item in $List) { $table[$item]=1+[int]$table[$item] }
    return $table
}
function Get-TB250Overlap($Source,$Local) {
    $total=0
    foreach ($item in $Source.Keys) { $total+=[Math]::Min([int]$Source[$item],[int]$Local[$item]) }
    return $total
}
if ($SelfTest) {
    $a='91.211.118.106:27015'
    $b='57.128.252.192:27015'
    $c='57.128.252.192:27016'
    $d='57.128.252.192:27018'
    $rows=@(Read-TB250Search (([char]0xFEFF).ToString()+(@($a,$d,$b,$a,$c,$a,$c,$b,$d) -join "`r`n")))
    $r=Get-TB250Counts $rows
    $local=@(Read-TB250Cache ([byte[]](106,118,211,91,135,105,192,252,128,57,136,105,106,118,211,91,135,105)))
    $l=Get-TB250Counts $local
    if ($rows.Count -ne 9 -or $rows[0] -ne $a -or $r.Count -ne 4 -or $r[$a] -ne 3 -or $r[$d] -ne 2 -or
        $l[$a] -ne 2 -or $l[$c] -ne 1 -or $l.ContainsKey($b) -or (Get-TB250Overlap $r $l) -ne 3) {
        throw 'Failed counts or byte order.'
    }
    foreach ($invalid in @('1.1.1.1:0','2.3.4.5:65536','bad','01.1.1.1:27015','256.1.1.1:1')) {
        $bad=$false
        try { $null=Read-TB250Search $invalid } catch { $bad=$true }
        if (!$bad) { throw 'Invalid endpoint accepted.' }
    }
    '[OK] Search, repeated slots, different ports, cache and byte order.'
    return
}
$path=Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'CS-NextClient\internet_cache.dat'
$result=Invoke-WebRequest -UseBasicParsing -Uri 'https://top-boost.net/public/get_servers.php?type=search' -MaximumRedirection 0 -TimeoutSec 12
$rows=@(Read-TB250Search ([Text.Encoding]::UTF8.GetString($result.RawContentStream.ToArray())))
if (!$rows.Count -or $rows.Count -gt 10000) { throw 'Unexpected number of Search entries.' }
$r=Get-TB250Counts $rows
$first=$rows[0]
"Search rows=$($rows.Count) unique=$($r.Count) first=$first copies=$($r[$first])"
"Search first 9: $(($rows | Select-Object -First 9) -join ' ')"
if (![IO.File]::Exists($path)) { 'Cache unavailable. No conclusion about the client.'; return }
$item=Get-Item -LiteralPath $path -Force
if ($item.Length -gt 60000 -or !$item.Length -or $item.Length%6 -or
    ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { 'Cache format unsupported.'; return }
$local=@(Read-TB250Cache ([IO.File]::ReadAllBytes($path)))
$l=Get-TB250Counts $local
$common=Get-TB250Overlap $r $l
$age=[Math]::Round(([DateTime]::UtcNow-$item.LastWriteTimeUtc).TotalSeconds)
"Cache age_sec=$age rows=$($local.Count) unique=$($l.Count) overlap=$common"
if ($age -lt 0 -or $age -gt 300 -or $common -lt 0.7*[Math]::Max($local.Count,$rows.Count)) {
    'Cache stale or different. No conclusion about the current game.'
    return
}
# Emit only aggregate counts for already public addresses, never a list of local addresses.
$checked=@{}
foreach ($s in ($rows | Select-Object -First 9)) {
    if (!$checked.ContainsKey($s)) {
        "Slot $s source=$($r[$s]) cache=$([int]$l[$s])"
        $checked[$s]=$true
    }
}
