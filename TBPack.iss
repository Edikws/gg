; Include in a per-user Inno Setup 6 installer after building out-250\TBClient.exe.
; SourceDir must be the project root. The game must be supplied separately.
; Set TBPackNoIcons if your main installer already defines the shortcuts.
; Set TBPackDesktopIcon to also create a desktop shortcut for this user.
; The public verification key must come from the publisher's trusted PC.
; The parent installer must validate the base and target an isolated 2.5.0 folder.
#ifndef TBPackBase250
  #error Use only inside the isolated 2.5.0 installer.
#endif
#define TBPackPublic GetEnv("LOCALAPPDATA") + "\TBClientPublisher\tb-public.xml"
[Files]
Source: "out-250\TBClient.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#TBPackPublic}"; DestName: "tb-public.xml"; DestDir: "{app}"; Flags: onlyifdoesntexist
Source: "tb-base-250.txt"; DestDir: "{app}"; Flags: onlyifdoesntexist
Source: "tb-pack-revision.txt"; DestDir: "{app}"; Flags: onlyifdoesntexist

#ifndef TBPackNoIcons
[Icons]
Name: "{userprograms}\TBClient 2.5"; Filename: "{app}\TBClient.exe"; WorkingDir: "{app}"
Name: "{userprograms}\TBClient 2.5 Profile"; Filename: "{app}\TBClient.exe"; Parameters: "--profile"; WorkingDir: "{app}"
#ifdef TBPackDesktopIcon
Name: "{userdesktop}\TBClient 2.5"; Filename: "{app}\TBClient.exe"; WorkingDir: "{app}"
#endif
#endif
