# Keep the private key in the publisher's Windows profile. Never ship it.
param([Parameter(Mandatory=$true)][long]$Revision,
      [string]$Dll="$PSScriptRoot\upstream\out\bin\Release\cstrike\cl_dlls\GameUI.dll",
      [switch]$Initialize)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Security
$folder="$env:LOCALAPPDATA\TBClientPublisher"
$key="$folder\private.dpapi"
$out="$folder\public-$Revision"
if ($Revision -lt 1 -or (Test-Path $out)) { throw 'Use a fresh positive revision' }
[void][IO.Directory]::CreateDirectory($folder)
$bytes=[IO.File]::ReadAllBytes((Resolve-Path $Dll).Path)
if ($bytes.Length -gt 16777216 -or $bytes[0] -ne 77 -or $bytes[1] -ne 90) { throw 'Invalid module' }
$csp=New-Object Security.Cryptography.CspParameters(24)
$csp.Flags=[Security.Cryptography.CspProviderFlags]::CreateEphemeralKey
$rsa=New-Object Security.Cryptography.RSACryptoServiceProvider(3072,$csp)
$rsa.PersistKeyInCsp=$false
if ($Initialize) {
    if (Test-Path $key) { throw 'Key already exists' }
    [IO.File]::WriteAllBytes($key,[Security.Cryptography.ProtectedData]::Protect($rsa.ExportCspBlob($true),$null,'CurrentUser'))
}
$rsa.ImportCspBlob([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($key),$null,'CurrentUser'))
$hash=[BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($bytes)).Replace('-','').ToLowerInvariant()
$data=[Text.Encoding]::UTF8.GetBytes((@{channel='TBClient-R3-GameUI';revision=$Revision;hash=$hash} | ConvertTo-Json -Compress))
$sig=$rsa.SignData($data,'SHA256')
if (!$rsa.VerifyData($data,'SHA256',$sig)) { throw 'Self-check failed' }
[void][IO.Directory]::CreateDirectory($out)
[IO.File]::WriteAllText("$folder\tb-public.xml",$rsa.ToXmlString($false))
[IO.File]::WriteAllBytes("$out\GameUI-$Revision.bin",$bytes)
[IO.File]::WriteAllText("$out\release.json",(@{payload=[Convert]::ToBase64String($data);signature=[Convert]::ToBase64String($sig)} | ConvertTo-Json))
$rsa.Dispose()
Write-Host "Upload only $out (binary first, release.json last)."
Write-Host "Bundle $folder\tb-public.xml in the trusted initial installer."
