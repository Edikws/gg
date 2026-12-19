#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Play')]
param(
    [Parameter(ParameterSetName='Check')][switch]$CheckOnly,
    [Parameter(ParameterSetName='Edit')][switch]$Profile
)
$ErrorActionPreference='Stop'
$exe="$PSScriptRoot\out-250\TBClient.exe"
if (![IO.File]::Exists($exe)) { throw 'Install the isolated client with Install-TB250.ps1 first.' }
$argv=@()
if ($CheckOnly) { $argv+='--check' }
if ($Profile) { $argv+='--profile' }
$game=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TBClient-Test-250'
$argv+=@('--game',('"'+$game+'"'))
$process=Start-Process -FilePath $exe -PassThru -ArgumentList $argv -Wait
exit $process.ExitCode
