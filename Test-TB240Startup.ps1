#requires -Version 5.1
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$compiled="$PSScriptRoot\upstream-240\out\bin\Release\cstrike\cl_dlls\GameUI.dll"
$hash=(Get-FileHash -LiteralPath $compiled -Algorithm SHA256).Hash
& "$PSScriptRoot\Modern240\New-ModernCopy.ps1" -ExpectedHash $hash -CompareStartup
