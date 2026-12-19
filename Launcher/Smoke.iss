; Disposable test only. Use Test-TBInstaller.ps1 on the publisher PC.
#ifndef ISCC_INVOKED
  #error Compile this test via Test-TBInstaller.ps1
#endif
#if (PREPROCVER < 0x06000000) || (PREPROCVER >= 0x07000000)
  #error This test targets Inno Setup 6
#endif
#define SmokeId GetEnv("TBCLIENT_SMOKE_ID")
#if Len(SmokeId) != 32
  #error Missing test ID. Run Test-TBInstaller.ps1
#endif
#define TBPackNoIcons 1
#define TBPackBase250 1

[Setup]
AppName=TBClient Launcher Test
AppVersion=1.0
AppId=TBClient-Test-{#SmokeId}
SourceDir={#AddBackslash(SourcePath)}..
OutputDir={#GetEnv("LOCALAPPDATA")}\TBClient-Smoke-{#SmokeId}
OutputBaseFilename=Smoke
PrivilegesRequired=lowest
Uninstallable=no
CreateUninstallRegKey=no
UsePreviousAppDir=no
DefaultDirName={localappdata}\TBClient-Smoke-{#SmokeId}\payload
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableStartupPrompt=yes
CloseApplications=no
RestartApplications=no

#include "..\TBPack.iss"

[Code]
function SmokeRoot: String;
begin
  Result := ExpandConstant('{localappdata}\TBClient-Smoke-{#SmokeId}');
end;

function PlainDirectory(const Path: String): Boolean;
var
  Entry: TFindRec;
begin
  Result := False;
  if FindFirst(Path, Entry) then
  begin
    Result := ((Entry.Attributes and $400) = 0) and DirExists(Path);
    FindClose(Entry);
  end;
end;

function InitializeSetup: Boolean;
var
  Id: String;
  I: Integer;
begin
  Result := False;
  Id := GetEnv('TBCLIENT_SMOKE_ID');
  if (not WizardSilent) or (Id <> '{#SmokeId}') then Exit;
  for I := 1 to Length(Id) do
    if Pos(Copy(Id, I, 1), '0123456789abcdef') = 0 then Exit;
  Result := (CompareText(ExpandConstant('{src}'), SmokeRoot) = 0) and
            PlainDirectory(SmokeRoot) and PlainDirectory(SmokeRoot + '\payload');
end;

// Recheck after command-line /DIR and any saved wizard settings are resolved.
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := 'Test folder mismatch';
  if (CompareText(ExpandConstant('{app}'), SmokeRoot + '\payload') = 0) and
     PlainDirectory(SmokeRoot) and PlainDirectory(SmokeRoot + '\payload') then
    Result := '';
end;
