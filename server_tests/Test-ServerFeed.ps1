[CmdletBinding()]
param([string]$Root = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
if (!(Test-Path -LiteralPath "$Root\Launcher\ServerFeed.cs")) { $Root = Join-Path $Root 'port240' }
$source = (Resolve-Path -LiteralPath "$Root\Launcher\ServerFeed.cs").ProviderPath
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (![IO.File]::Exists($csc)) { $csc = "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe" }
$work = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ("TBFeedTest-" + [guid]::NewGuid().ToString('N'))))
try {
    $exe = Join-Path $work.FullName 'Test.exe'
    & $csc /nologo /target:exe /codepage:65001 /langversion:5 "/out:$exe" $source "$PSScriptRoot\ServerFeedTests.cs"
    if ($LASTEXITCODE -ne 0) { throw 'ServerFeed tests compilation failed.' }
    & $exe
    if ($LASTEXITCODE -ne 0) { throw 'ServerFeed offline tests failed.' }
} finally {
    if ([IO.File]::Exists($exe)) { [IO.File]::Delete($exe) }
    [IO.Directory]::Delete($work.FullName)
}
