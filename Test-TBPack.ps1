#requires -Version 5.1
[CmdletBinding()]
param([ValidateRange(1,2147483647)][int]$Revision=1)
$ErrorActionPreference='Stop'
& "$PSScriptRoot\Test-TBLauncher.ps1" -Revision $Revision
