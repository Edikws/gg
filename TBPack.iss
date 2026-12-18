; Optional include for your own Inno Setup installer.
; Put this .iss and the launcher files next to the main .iss file.
; {app} must be a writable per-user game directory. Install the game separately.
; Compile as the publisher after checking the public XML fingerprint.
; This snippet includes no game files, statistics consent or private key.
#define TBPackPublic GetEnv("LOCALAPPDATA") + "\TBClientPublisher\tb-public.xml"
[Files]
Source: "TBClient.cmd"; DestDir: "{app}"; Flags: ignoreversion
Source: "TBClient.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "Update-TBPack.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#TBPackPublic}"; DestName: "tb-public.xml"; DestDir: "{app}"; Flags: onlyifdoesntexist
Source: "tb-pack-revision.txt"; DestDir: "{app}"; Flags: onlyifdoesntexist

[Icons]
Name: "{userprograms}\TBClient"; Filename: "{app}\TBClient.cmd"; Parameters: "-Game ""{app}"""; WorkingDir: "{app}"; IconFilename: "{app}\cstrike.exe"
