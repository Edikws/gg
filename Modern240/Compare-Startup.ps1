#requires -Version 5.1
# Called by New-ModernCopy after pinning both installations. Only the disposable
# copy is ever launched. Keep the original log files and both shortcuts intact.
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Native,
      [Parameter(Mandatory=$true)][string]$Modern,
      [Parameter(Mandatory=$true)][string]$Expected)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if (!$CompareStartup -or $Native -ne "$local\TBClient-Test-240" -or $Modern -ne "$local\TBClient-Modern-240") {
    throw 'Run Test-TB240Startup.ps1.'
}
function Write-Phases([string]$Root,[string]$Label) {
    $launch=''; $nitro=''
    foreach ($dir in @($Root,"$Root\cstrike")) {
        foreach ($name in 'launcher.log','nitro_api.log') {
            $file=[IO.FileInfo]::new("$dir\$name")
            if (!$file.Exists) { continue }
            Assert-Parents $file.Directory
            Assert-Plain $file
            $tail=(Get-Content -LiteralPath $file.FullName -Encoding UTF8 -Tail 2000) -join [char]10
            if ($name -eq 'launcher.log') { $launch+=$tail } else { $nitro+=$tail }
        }
    }
    $marks=@()
    if ($launch -match 'RunGame') { $marks+='RunGame' }
    if ($nitro -match 'GameUI:') { $marks+='GameUI' }
    if ($launch -match 'IEngineAPI::Run') { $marks+='EngineRun' }
    if ($launch -match 'IEngineAPI::Run done') { $marks+='EngineDone' }
    if ($launch -match '\[INFO\]\s+Exit\b') { $marks+='Exit' }
    if (($launch+$nitro) -match 'Sys_Error|LoadModule Error') { $marks+='ModuleOrEngineError' }
    Write-Host ("[Startup] {0} phases: {1}" -f $Label,($marks -join ' '))
}
function Invoke-Trial([string]$Label,[string]$MenuHash) {
    Assert-Closed
    Assert-Base $trial $MenuHash
    foreach ($file in @('launcher.log','nitro_api.log','cstrike\launcher.log','cstrike\nitro_api.log')) {
        $path="$trial\$file"
        if ([IO.File]::Exists($path)) {
            Assert-Parents ([IO.FileInfo]::new($path).Directory)
            Assert-Plain ([IO.FileInfo]::new($path))
            [IO.File]::Move($path,($path+'.before-'+$Label))
        }
    }
    $info=[Diagnostics.ProcessStartInfo]::new("$trial\cstrike.exe",'-game cstrike')
    $info.WorkingDirectory=$trial
    $info.UseShellExecute=$false
    [void]$info.EnvironmentVariables.Remove('TB240_CARDS')
    $name='Local\TB240Ready'+[guid]::NewGuid().ToString('N')
    $ready=[Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$name)
    $info.EnvironmentVariables['TB240_READY']=$name
    Write-Host "[Startup] $Label direct. If a menu appears, close the game through Exit."
    try {
        $p=[Diagnostics.Process]::Start($info)
        try {
            $stillRunning=!$p.WaitForExit(15000)
            if ($stillRunning) {
                Write-Host "[Startup] $Label running after 15s. Waiting for you to close the game."
                $p.WaitForExit()
            }
            $painted=$ready.WaitOne(0)
            $status=$p.ExitCode
            Write-Host ('[Startup] {0} exit 0x{1:X8} modernCard={2}' -f $Label,$status,$painted)
        } finally { $p.Dispose() }
    } finally { $ready.Dispose() }
    Start-Sleep -Seconds 2
    Assert-Closed
    Write-Phases $trial $Label
    Assert-Base $trial $MenuHash
    return ($painted -or $stillRunning -or $status -eq 0)
}
function Set-TrialMenu([string]$From,[string]$OldHash,[string]$NewHash) {
    Assert-Closed
    Assert-Base $trial $OldHash
    if ((Get-Digest $From) -ne $NewHash) { throw 'Unexpected input DLL.' }
    # Same-directory replace with a real backup path for Windows PowerShell 5.1.
    $id=[guid]::NewGuid().ToString('N')
    $entry="$trial\$ui"
    $temp="$entry.$id.tmp"
    [IO.File]::Copy($From,$temp,$false)
    if ((Get-Digest $temp) -ne $NewHash) { throw 'Incomplete trial copy.' }
    [IO.File]::SetAttributes($entry,[IO.FileAttributes]::Normal)
    [IO.File]::Replace($temp,$entry,"$entry.$id.bak")
    Assert-Base $trial $NewHash
}

Write-Phases $Modern 'Launcher'
$source=$Modern
$tree=[IO.DirectoryInfo]::new($Modern)
$trial="$local\TB240-Compare-$([guid]::NewGuid().ToString('N'))"
$need=(Copy-Tree $tree) + 64MB
if ($drive.AvailableFreeSpace -lt $need) { throw "Allow $([math]::Ceiling($need/1GB)) GiB for comparison." }
Write-Host "[Startup] Disposable copy: $trial"
[void](Copy-Tree $tree $trial)
Assert-Modern $trial
if (Invoke-Trial Modern $Expected) {
    Write-Host '[Startup] No immediate failure reproduced. Check the visible menu before drawing conclusions.'
} else {
    Set-TrialMenu "$Native\$ui" $Expected $stock
    if (Invoke-Trial Native $stock) {
        Write-Host '[Startup] Checking unmodified source on the same base.'
        $log="reference-$([guid]::NewGuid().ToString('N')).log"
        $cmd='/d /s /c "Modern240\Reference.cmd > out-240\'+$log+' 2>&1"'
        Write-Host "[Startup] Compiling the stock source locally. Log: $repo\out-240\$log"
        $build=Start-Process -FilePath $env:ComSpec -ArgumentList $cmd -WorkingDirectory $repo -NoNewWindow -Wait -PassThru
        if ($build.ExitCode -ne 0) {
            Get-Content -LiteralPath "$repo\out-240\$log" -Tail 100 | Select-String 'error|failed|fatal|unexpected|cannot|missing' | Select-Object -First 6 | ForEach-Object { Write-Host $_.Line }
            Get-Content -LiteralPath "$repo\out-240\$log" -Tail 8 | ForEach-Object { Write-Host $_ }
            throw "Reference build failed. See $repo\out-240\$log"
        }
        $ref="$repo\out-240\reference\GameUI.dll"
        $refHash=Get-Digest $ref
        if ($refHash -in $stock,$Expected) { throw 'Expected an independent source reference.' }
        Set-TrialMenu $ref $stock $refHash
        [void](Invoke-Trial Reference $refHash)
    } else {
        Write-Host '[Startup] Native also exited early. Skipping the reference build.'
    }
}
Assert-Modern $Modern
Assert-Base $Native $stock
Write-Host '[OK] Native and Modern installations preserved. No publication.'
