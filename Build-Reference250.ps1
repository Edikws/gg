#requires -Version 5.1
# Invoked by build.cmd --reference in the existing x86 VS environment.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$commit='e040cc6fcfe46a78b105103d8193bcfbb092d4de'
$src="$PSScriptRoot\upstream-250"
$build="$src\build\vs2022"
$cache="$build\CMakeCache.txt"
$modern="$src\out\bin\Release\cstrike\cl_dlls\GameUI.dll"
$out="$PSScriptRoot\out-250\reference"
$target="$out\GameUI.dll"
$utf8=[Text.UTF8Encoding]::new($false,$true)
function Assert-Directory([IO.DirectoryInfo]$Dir) {
    while ($null -ne $Dir) {
        if (!$Dir.Exists -or ($Dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing folder or unexpected link: $($Dir.FullName)"
        }
        $Dir=$Dir.Parent
    }
}
function Get-Digest([IO.FileInfo]$File) {
    Assert-Directory $File.Directory
    if (!$File.Exists -or ($File.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing file or unexpected link: $($File.FullName)"
    }
    return (Get-FileHash -LiteralPath $File.FullName -Algorithm SHA256).Hash
}
Assert-Directory $build
$prior=Get-Digest $modern
$settings=[IO.File]::ReadAllText($cache)
if ($settings -match '(?m)^CMAKE_PROJECT_gameui_INCLUDE:' -or
    $settings -match '(?m)^NEXTCLIENT_INSTALL_DIR:[^=]+=[^\r\n]+' -or $env:NEXTCLIENT_INSTALL_DIR) {
    throw 'A custom project include or install path is already set. No changes made.'
}
$leaf='ref-'+[guid]::NewGuid().ToString('N').Substring(0,10)
$job="$build\$leaf"
$hook="$job\add.cmake"
$zip="$job\src.zip"
$dll="$job\b\ref\Release\GameUI.dll"
Add-Type -AssemblyName System.IO.Compression.FileSystem
Push-Location -LiteralPath $src
try {
    $head=& git.exe rev-parse --verify HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $commit) { throw 'Expected the pinned NextClient 2.5.0 checkout.' }
    if (Test-Path -LiteralPath $job) { throw 'Reference directory collision.' }
    [void][IO.Directory]::CreateDirectory($job)
    Assert-Directory $job
    & git.exe archive --format=zip "--output=$zip" ($commit+':nextclient/gameui')
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read original GameUI sources.' }
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,"$job\s")
    $list="$job\s\CMakeLists.txt"
    $text=[IO.File]::ReadAllText($list)
    $cut=$text.IndexOf('# Export library headers',[StringComparison]::Ordinal)
    $project='project(gameui VERSION 2.4.0)'
    $runtime='RUNTIME_OUTPUT_DIRECTORY "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/$<CONFIG>/cstrike/cl_dlls"'
    if ($cut -lt 1 -or !$text.Contains($project) -or !$text.Contains($runtime)) { throw 'Unexpected GameUI CMake layout.' }
    $text=$text.Substring(0,$cut).Replace($project,'project(tb250_reference VERSION 2.4.0)')
    $text=$text.Replace($runtime,'RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/ref/$<CONFIG>"')
    $text+=@'
set_target_properties(tb250_reference PROPERTIES
    LIBRARY_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/ref/$<CONFIG>"
    ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/ref/$<CONFIG>"
    PDB_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/ref/$<CONFIG>")
if(MSVC)
    target_link_libraries(tb250_reference PRIVATE "${NEXTCLIENT_ROOT}/dep/yy-thunks/x86/YY_Thunks_for_Win7.obj")
endif()
'@
    [IO.File]::WriteAllText($list,$text,$utf8)
    # project(gameui) runs after its dependencies. The renamed copy never re-enters this hook.
    [IO.File]::WriteAllText($hook,'add_subdirectory("${CMAKE_CURRENT_LIST_DIR}/s" "${CMAKE_CURRENT_LIST_DIR}/b" EXCLUDE_FROM_ALL)',$utf8)
    try {
        & cmake.exe --preset vs2022 "-DCMAKE_PROJECT_gameui_INCLUDE:FILEPATH=$hook" '-DNEXTCLIENT_INSTALL_DIR:PATH='
        if ($LASTEXITCODE -ne 0) { throw 'Cannot configure the reference target.' }
        $vcx="$job\b\tb250_reference.vcxproj"
        if (![IO.File]::Exists($vcx)) { throw 'Missing generated reference project' }
        # The reference is excluded from ALL_BUILD. Build its own Win32 project by full path.
        & msbuild.exe $vcx '/nologo' '/p:Configuration=Release' '/p:Platform=Win32' '/verbosity:minimal'
        if ($LASTEXITCODE -ne 0) { throw 'Cannot build the reference target.' }
        $hash=Get-Digest $dll
        if ($hash -eq $prior) { throw 'Unexpected reference output identical to Modern.' }
    } finally {
        & cmake.exe --preset vs2022 '-UCMAKE_PROJECT_gameui_INCLUDE' '-DNEXTCLIENT_INSTALL_DIR:PATH='
        if ($LASTEXITCODE -ne 0) { throw 'Restore with cmake --preset vs2022 -UCMAKE_PROJECT_gameui_INCLUDE -DNEXTCLIENT_INSTALL_DIR:PATH=' }
        if ((Get-Digest $modern) -ne $prior) { throw 'Modern GameUI changed during the build.' }
    }
} finally { Pop-Location }
foreach ($dir in @("$PSScriptRoot\out-250",$out)) {
    [void][IO.Directory]::CreateDirectory($dir)
    Assert-Directory $dir
}
if (Test-Path -LiteralPath $target) {
    [void](Get-Digest $target)
    [IO.File]::Move($target,"$job\previous.dll")
}
[IO.File]::Copy($dll,$target,$false)
if ((Get-Digest $target) -ne $hash) { throw 'Reference copy verification failed.' }
Write-Host "[OK] Reference GameUI $hash"
Write-Host "[OK] Modern unchanged $prior"
Write-Host "[OK] $target"
