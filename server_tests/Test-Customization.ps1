#requires -Version 5.1
# Test each module on synthetic data. No game is needed for these tests.
[CmdletBinding()]
param([string]$Root=(Split-Path -Parent $PSScriptRoot))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$csc="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (![IO.File]::Exists($csc)) { $csc="$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe" }
$work=Join-Path ([IO.Path]::GetTempPath()) ("TB240Tests-"+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
try {
    foreach ($name in @('HudSettings','MenuStyle','RadarStyle')) {
        $exe=Join-Path $work ($name+'Tests.exe')
        try {
            & $csc /nologo /target:exe /langversion:5 /codepage:65001 "/out:$exe" "$Root\Launcher\$name.cs" "$PSScriptRoot\${name}Tests.cs"
            if ($LASTEXITCODE -ne 0) { throw "Could not compile $name tests." }
            & $exe
            if ($LASTEXITCODE -ne 0) { throw "$name tests failed." }
        } finally {
            if ([IO.File]::Exists($exe)) { [IO.File]::Delete($exe) }
        }
    }
} finally { [IO.Directory]::Delete($work,$false) }
