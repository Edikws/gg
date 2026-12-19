#requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Game,[switch]$CheckOnly)
$ErrorActionPreference='Stop'
$exe="$PSScriptRoot\out-250\TBClient.exe"
$target=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TBClient-Test-250'
if ([IO.Path]::GetFullPath($Game).TrimEnd('\') -ne $target) { throw 'Use the isolated TBClient-Test-250 folder.' }
$p=Start-Process -FilePath $exe -ArgumentList ('--check --auto-close --game "'+$target+'"') -PassThru -Wait
if ($p.ExitCode -ne 0) { throw "2.5.0 update failed or no release is available. Exit code $($p.ExitCode)." }
