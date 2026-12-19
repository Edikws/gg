#requires -Version 5.1
# Local, stock GameUI from the same checkout. No game directory is opened.
[CmdletBinding()]
param([switch]$Prepared)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if (!$Prepared) {
    & "$PSScriptRoot\Reference.cmd"
    if ($LASTEXITCODE -ne 0) { throw 'Reference build failed. See the first error above.' }
    return
}
if ($env:VSCMD_ARG_TGT_ARCH -ne 'x86' -or $env:NEXTCLIENT_INSTALL_DIR) { throw 'Use Reference.cmd.' }
$rev='1d37cea8e0cf587f7265589767148c623d1ed793'
$root=Split-Path -Parent $PSScriptRoot
$src="$root\upstream-240"
$build="$src\build\tb240"
$cache="$build\CMakeCache.txt"
$modern="$src\out\bin\Release\cstrike\cl_dlls\GameUI.dll"
$out="$root\out-240\reference"
$target="$out\GameUI.dll"
$work="$root\out-240\r-$([guid]::NewGuid().ToString('N').Substring(0,10))"
$dll="$work\bin\cstrike\cl_dlls\GameUI.dll"

function Assert-Dir([IO.DirectoryInfo]$Dir) {
    while ($null -ne $Dir) {
        if (!$Dir.Exists -or ($Dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Missing or linked directory: $($Dir.FullName)"
        }
        $Dir=$Dir.Parent
    }
}
function Get-Digest([IO.FileInfo]$File) {
    Assert-Dir $File.Directory
    if (!$File.Exists -or ($File.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing or linked file: $($File.FullName)"
    }
    return (Get-FileHash -LiteralPath $File.FullName -Algorithm SHA256).Hash
}
Assert-Dir "$root\out-240"
$prior=Get-Digest $modern
$cacheHash=Get-Digest $cache
$head=& git.exe -C $src rev-parse --verify HEAD
if ($LASTEXITCODE -ne 0 -or $head -cne $rev) { throw 'Expected pinned NextClient 2.4.0.' }
& git.exe -C $src diff --quiet $rev -- nextclient/gameui ':(exclude)nextclient/gameui/src/config/library_config.h'
if ($LASTEXITCODE -ne 0) { throw 'Expected the original GameUI sources. Local changes preserved.' }
$extra=@(& git.exe -C $src ls-files --others -- nextclient/gameui/src nextclient/gameui/include)
if ($LASTEXITCODE -ne 0 -or @($extra | Where-Object { $_ -ne 'nextclient/gameui/src/config/library_config.h' }).Count) {
    throw 'Unexpected untracked files in GameUI. Local files preserved.'
}
if ((Get-Digest "$src\nextclient\gameui\src\GameUi\BasePanel.cpp") -ne '86939B8F0F778BCE62A759EABBC3CB9F8C5AB625FCB65BD6223AA1F9F1807996') {
    throw 'BasePanel.cpp does not match the upstream 2.4.0 panel.'
}
$installed="$build\vcpkg_installed"
Assert-Dir "$installed\x86-windows-static"
if (Test-Path -LiteralPath $out) { Assert-Dir $out }
if (Test-Path -LiteralPath $work) { throw 'Reference directory collision.' }
[void][IO.Directory]::CreateDirectory("$work\bin\cstrike\cl_dlls")
Assert-Dir $work
# Resolve the actual output path at generate time and verify it before any build.
$hook="$work\target.cmake"
[IO.File]::WriteAllText($hook,'file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/gameui-path.txt" CONTENT "$<TARGET_FILE:gameui>")',[Text.Encoding]::ASCII)
$options=@('-S',$src,'-B',$work,'-G','Ninja','-DCMAKE_BUILD_TYPE=Release',
    '-DCMAKE_C_COMPILER=cl.exe','-DCMAKE_CXX_COMPILER=cl.exe','-DVCPKG_TARGET_TRIPLET=x86-windows-static',
    '-DVCPKG_MANIFEST_INSTALL=OFF',"-DVCPKG_INSTALLED_DIR:PATH=$installed",'-DFETCHCONTENT_FULLY_DISCONNECTED=ON',
    "-DCMAKE_PROJECT_gameui_INCLUDE:FILEPATH=$hook","-DCMAKE_RUNTIME_OUTPUT_DIRECTORY_RELEASE:PATH=$work\bin",
    "-DCMAKE_LIBRARY_OUTPUT_DIRECTORY_RELEASE:PATH=$work\bin","-DCMAKE_PDB_OUTPUT_DIRECTORY_RELEASE:PATH=$work\pdb")
if (Test-Path -LiteralPath "$build\_deps") {
    Assert-Dir "$build\_deps"
    foreach ($dir in (Get-ChildItem -LiteralPath "$build\_deps" -Directory -Filter '*-src')) {
        Assert-Dir $dir
        $name=$dir.Name.Substring(0,$dir.Name.Length-4).ToUpperInvariant()
        if ($name -notmatch '\A[A-Z0-9_-]+\z') { throw 'Invalid cached dependency name.' }
        $options+="-DFETCHCONTENT_SOURCE_DIR_${name}:PATH=$($dir.FullName)"
    }
}
Write-Host "[Reference] Local build: $work"
try {
    & cmake.exe @options
    if ($LASTEXITCODE -ne 0) { throw 'Cannot configure the isolated reference build.' }
    $resolved=[IO.Path]::GetFullPath([IO.File]::ReadAllText("$work\gameui-path.txt").Trim())
    if ($resolved -ne $dll) { throw "Unexpected GameUI output: $resolved" }
    & cmake.exe --build $work --target gameui --parallel 4
    if ($LASTEXITCODE -ne 0) { throw 'Cannot build the reference target.' }
    $hash=Get-Digest $dll
    $b=[IO.File]::ReadAllBytes($dll)
    $p=[BitConverter]::ToInt32($b,60)
    if ($hash -eq $prior -or [BitConverter]::ToUInt16($b,0) -ne 0x5A4D -or
        [BitConverter]::ToUInt32($b,$p) -ne 0x4550 -or [BitConverter]::ToUInt16($b,$p+4) -ne 0x14C -or
        !([BitConverter]::ToUInt16($b,$p+22) -band 0x2000) -or
        [Text.Encoding]::Unicode.GetString($b).Contains('MODERN R3.2')) { throw 'Invalid stock x86 DLL.' }
} finally {
    if ((Get-Digest $modern) -ne $prior -or (Get-Digest $cache) -ne $cacheHash) {
        throw 'Modern output or original build cache changed. No reference promoted.'
    }
}
[void][IO.Directory]::CreateDirectory($out)
Assert-Dir $out
if (Test-Path -LiteralPath $target) {
    [void](Get-Digest $target)
    [IO.File]::Replace($dll,$target,"$work\previous.dll")
} else { [IO.File]::Move($dll,$target) }
if ((Get-Digest $target) -ne $hash) { throw 'Reference verification failed.' }
Write-Host "[OK] Reference GameUI 2.4.0 x86 SHA256 $hash"
Write-Host "[OK] Modern and primary CMake cache unchanged. $target"
