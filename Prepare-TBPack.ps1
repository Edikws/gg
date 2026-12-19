#requires -Version 5.1
# Sign the native menu from this checkout. No build or game installation needed.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateRange(1,2147483647)][int]$Revision,
    [AllowEmptyString()][string]$Notes='TBClient 2.4.0 native menu'
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$signer=[IO.FileInfo]::new("$PSScriptRoot\Publish-TBPack.ps1")
for ($path=$signer; $null -ne $path;) {
    if (!$path.Exists -or ($path.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing publisher or unexpected link: $($path.FullName)"
    }
    if ($path -is [IO.FileInfo]) { $path=$path.Directory } else { $path=$path.Parent }
}
& ($signer.FullName) -Source "$PSScriptRoot\Native240\GameMenu.res" -Revision $Revision -Notes $Notes
